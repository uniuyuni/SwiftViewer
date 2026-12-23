import AppKit
import Darwin
import Foundation

class FileOperationService {
    static let shared = FileOperationService()

    func copyFile(at url: URL, to destination: URL) throws {
        try FileManager.default.copyItem(at: url, to: destination)
    }

    func moveFile(at url: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: url, to: destination)
    }

    func deleteFile(at url: URL) throws {
        // 写真ライブラリの中のオリジナルは、このアプリからは消さない。
        if FileTransfer.isInsidePhotosLibrary(url) { throw FileTransfer.TransferError.insidePhotosLibrary(url) }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    func revealInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// ファイル・フォルダのコピーと移動。データを失わないことを最優先にする。
///
/// - 行き先に同じ名前があれば、上書きも合流もせずに `destinationExists` を投げる。
/// - コピーは `copyfile(3)` の `COPYFILE_ALL` で行い、隠しファイル、拡張属性（Finder タグ・
///   カラーラベル）、ACL、日付を保つ。
/// - 別ボリュームへの移動は、コピーが全部終わってから移動元をゴミ箱へ入れる（完全削除しない）。
enum FileTransfer {
    enum TransferError: LocalizedError, Equatable {
        case destinationExists(URL)
        case intoItself(URL)
        case copyFailed(URL, Int32)
        case cancelled
        case insidePhotosLibrary(URL)
        /// コピーはできたが、移動元をゴミ箱へ入れられなかった（移動は成功扱いの警告）。
        case sourceNotTrashed(URL, String)

        var errorDescription: String? {
            switch self {
            case .destinationExists(let url):
                return "「\(url.lastPathComponent)」は行き先に既にあるため、処理しませんでした。"
            case .intoItself(let url):
                return "「\(url.lastPathComponent)」をそれ自身の中へは入れられません。"
            case .copyFailed(let url, let code):
                return "「\(url.lastPathComponent)」をコピーできませんでした（\(String(cString: strerror(code)))）。"
            case .cancelled:
                return "取り消しました。"
            case .insidePhotosLibrary(let url):
                return "「\(url.lastPathComponent)」は写真ライブラリの中にあるため、移動・名前の変更・削除はできません。"
            case .sourceNotTrashed(let url, let reason):
                return "「\(url.lastPathComponent)」はコピーしましたが、元のファイルをゴミ箱に入れられませんでした（\(reason)）。"
            }
        }
    }

    /// `destinationFolder` が `source` 自身か、その中にあるか。名前の前方一致（`/a/foo` と `/a/foobar`）は含めない。
    static func isSameOrInside(_ destinationFolder: URL, of source: URL) -> Bool {
        let src = source.standardizedFileURL.resolvingSymlinksInPath().path
        let dest = destinationFolder.standardizedFileURL.resolvingSymlinksInPath().path
        if dest == src { return true }
        let prefix = src.hasSuffix("/") ? src : src + "/"
        return dest.hasPrefix(prefix)
    }

    /// `url` が写真ライブラリ（.photoslibrary）の中にあるか。ライブラリそのものは含めない。
    static func isInsidePhotosLibrary(_ url: URL) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent().pathComponents
            .contains { $0.lowercased().hasSuffix(".photoslibrary") }
    }

    /// フォルダ名として使えるか（作成・名前の変更で共通）。`a/b` は別の階層になるので使えない。
    static func isValidFolderName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":")
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey]
        guard let va = (try? a.resourceValues(forKeys: keys))?.volumeIdentifier as? NSObject,
            let vb = (try? b.resourceValues(forKeys: keys))?.volumeIdentifier as? NSObject
        else { return false }
        return va == vb
    }

    /// `source` を `folder` の中へコピーし、コピー先の URL を返す。
    @discardableResult
    static func copy(
        _ source: URL, into folder: URL, progress: ((Double) -> Void)? = nil
    ) throws -> URL {
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        try checkDestination(source: source, folder: folder, destination: destination)
        try copyItem(from: source, to: destination, progress: progress)
        return destination
    }

    /// `source` を `folder` の中へ移動し、移動先の URL を返す。
    ///
    /// 別ボリュームへの移動で、コピー後に移動元をゴミ箱へ入れられないときは、移動は成功として
    /// `onWarning` で知らせる（失敗にすると、再試行が `destinationExists` で通らなくなる）。
    /// `sameVolume` と `trash` はテスト用。
    @discardableResult
    static func move(
        _ source: URL, into folder: URL, progress: ((Double) -> Void)? = nil,
        onWarning: ((Error) -> Void)? = nil, sameVolume isSameVolume: Bool? = nil,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> URL {
        if isInsidePhotosLibrary(source) { throw TransferError.insidePhotosLibrary(source) }
        let destination = folder.appendingPathComponent(source.lastPathComponent)
        try checkDestination(source: source, folder: folder, destination: destination)
        if isSameVolume ?? sameVolume(source, folder) {
            // moveItem は行き先が既にあれば失敗するので、上書きは起きない。
            try FileManager.default.moveItem(at: source, to: destination)
            progress?(1)
        } else {
            try copyItem(from: source, to: destination, progress: progress)
            // コピーが全部終わってから、移動元を戻せる形で片付ける。
            do {
                try trash(source)
            } catch {
                onWarning?(TransferError.sourceNotTrashed(source, error.localizedDescription))
            }
        }
        return destination
    }

    private static func checkDestination(source: URL, folder: URL, destination: URL) throws {
        if isSameOrInside(folder, of: source) { throw TransferError.intoItself(source) }
        var folderIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &folderIsDir),
            folderIsDir.boolValue
        else { throw TransferError.copyFailed(source, ENOENT) }
        // 壊れたシンボリックリンクも「ある」とみなす。
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDir)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) != nil
        {
            throw TransferError.destinationExists(destination)
        }
    }

    /// 合計バイト数（進捗の分母）。フォルダは隠しファイルを含めて数える。
    static func totalBytes(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0)
        }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [])
        {
            for case let item as URL in enumerator {
                let values = try? item.resourceValues(forKeys: Set(keys))
                if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
            }
        }
        return total
    }

    private final class ProgressBox {
        let total: Int64
        let handler: ((Double) -> Void)?
        var finishedBytes: Int64 = 0
        var lastReported: Double = -1
        init(total: Int64, handler: ((Double) -> Void)?) {
            self.total = total
            self.handler = handler
        }
        func report(current: Int64) {
            guard total > 0, let handler else { return }
            let value = min(1, Double(finishedBytes + current) / Double(total))
            if value - lastReported >= 0.005 || value >= 1 {
                lastReported = value
                handler(value)
            }
        }
    }

    private static func copyItem(from source: URL, to destination: URL, progress: ((Double) -> Void)?) throws {
        let box = ProgressBox(total: totalBytes(of: source), handler: progress)
        guard let state = copyfile_state_alloc() else { throw TransferError.copyFailed(source, ENOMEM) }
        defer { copyfile_state_free(state) }

        let context = Unmanaged.passRetained(box)
        defer { context.release() }
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return COPYFILE_QUIT }
            // どの段階でもエラーが起きたら打ち切る（CONTINUE を返すとエラーが無視され、成功扱いになる）。
            if stage == COPYFILE_ERR || Task.isCancelled { return COPYFILE_QUIT }
            let box = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
            var copied: off_t = 0
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                box.report(current: Int64(copied))
            } else if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_FINISH {
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                box.finishedBytes += Int64(copied)
                box.report(current: 0)
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context.toOpaque())

        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir)
        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC)
        if isDir.boolValue { flags |= copyfile_flags_t(COPYFILE_RECURSIVE) }

        // 行き先の名前へ直接は書かず、同じフォルダの一時名へコピーしてから置く。失敗時に消すのは
        // 自分が作った一時ファイルだけになる（確認の後で別のプロセスが作ったファイルを消さない）。
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".swiftviewer-copy-\(UUID().uuidString)")
        let result = copyfile(source.path, temporary.path, state, flags)
        if result != 0 {
            let code = errno
            removeTemporary(temporary)
            if Task.isCancelled || code == ECANCELED { throw TransferError.cancelled }
            throw TransferError.copyFailed(source, code)
        }
        do {
            try place(temporary, at: destination)
        } catch {
            removeTemporary(temporary)
            throw error
        }
        progress?(1)
    }

    /// 一時名のコピーを、上書きせずに行き先の名前へ置く。
    static func place(_ temporary: URL, at destination: URL) throws {
        // ロックされた（uchg）ファイルは名前を変えられないので、置く間だけ外す（カメラで保護した写真など）。
        var info = stat()
        let locked = UInt32(UF_IMMUTABLE | UF_APPEND)
        let flags = lstat(temporary.path, &info) == 0 ? info.st_flags : 0
        if flags & locked != 0 { _ = lchflags(temporary.path, flags & ~locked) }

        var placed = renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0
        var code = placed ? 0 : errno
        if !placed, code == ENOTSUP || code == EINVAL {
            // RENAME_EXCL を使えないボリューム（exFAT・SMB など）。moveItem も行き先があれば失敗する。
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
                placed = true
            } catch {
                code = FileManager.default.fileExists(atPath: destination.path) ? EEXIST : EIO
            }
        }
        if flags & locked != 0 { _ = lchflags(placed ? destination.path : temporary.path, flags) }
        guard placed else {
            if code == EEXIST { throw TransferError.destinationExists(destination) }
            throw TransferError.copyFailed(destination, code)
        }
    }

    private static func removeTemporary(_ url: URL) {
        if (try? FileManager.default.removeItem(at: url)) != nil { return }
        // ロックされたファイルまでコピーしていると消せないので、フラグを外して消し直す。
        _ = lchflags(url.path, 0)
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let item as URL in enumerator { _ = lchflags(item.path, 0) }
        }
        try? FileManager.default.removeItem(at: url)
    }
}
