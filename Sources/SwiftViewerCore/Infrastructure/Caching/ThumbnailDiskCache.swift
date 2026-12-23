import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// フォルダ表示のサムネイルをディスクに保存する。
///
/// 見えていない項目も先に作っておくため、作った画像はメモリではなくディスクに置く。
/// 色空間（ICC）は画像に埋め込んだまま保存し、8ビットは HEIC、それより深い画像は 16ビット PNG にする。
/// 合計が上限を超えたら、古く使われていないものから消す。
final class ThumbnailDiskCache: @unchecked Sendable {
    static let shared = ThumbnailDiskCache()

    let directory: URL
    private let byteLimit: Int64
    private let ioQueue = DispatchQueue(label: "ThumbnailDiskCache.io", qos: .utility)
    private let lock = NSLock()
    private var writesSinceTrim = 0

    init(directory: URL? = nil, byteLimit: Int64 = 2 * 1024 * 1024 * 1024) {
        if let directory {
            self.directory = directory
        } else if let override = ProcessInfo.processInfo.environment["SWIFTVIEWER_THUMBNAIL_DISK_CACHE"] {
            self.directory = URL(fileURLWithPath: override, isDirectory: true)
        } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                    || NSClassFromString("XCTestCase") != nil {
            // テスト中は利用者のキャッシュに書き込まず、前回の結果にも左右されないよう、実行ごとの一時フォルダを使う。
            self.directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("SwiftViewerTests-Thumbnails-\(ProcessInfo.processInfo.processIdentifier)",
                                        isDirectory: true)
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            self.directory = caches.appendingPathComponent("SwiftViewer/Thumbnails", isDirectory: true)
        }
        self.byteLimit = byteLimit
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        } catch {
            Logger.shared.log("ThumbnailDiskCache: cannot create \(self.directory.path): \(error)")
        }
    }

    private func fileURL(forKey key: String) -> URL {
        // キーが「パス\0…」の形なら、ファイル名の先頭をパスから決め、ファイル単位で消せるようにする。
        let prefix = key.firstIndex(of: "\0").map { Self.pathPrefix(String(key[..<$0])) } ?? ""
        return directory.appendingPathComponent(prefix + String(Self.digest(key).prefix(40)))
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func pathPrefix(_ path: String) -> String {
        String(digest(path).prefix(16)) + "-"
    }

    /// 指定したファイルのサムネイルを、大きさや更新日時を問わずすべて消す。
    func removeEntries(for urls: [URL]) {
        let prefixes = Set(urls.map { Self.pathPrefix($0.path) })
        guard !prefixes.isEmpty else { return }
        // 書き込みと同じ直列キューで消すので、書き込み待ちの分も残らない。
        ioQueue.sync {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where prefixes.contains(String(name.prefix(17))) {
                do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) } catch {
                    Logger.shared.log("ThumbnailDiskCache: failed to remove \(name): \(error)")
                }
            }
        }
    }

    func contains(_ key: String) -> Bool {
        // 0 バイトなど書きかけのファイルは「無い」とみなし、作り直させる。
        let size = (try? fileURL(forKey: key).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return size > 0
    }

    /// 保存したサムネイルをすべて消す（「サムネイルキャッシュを消去」）。
    func removeAll() {
        ioQueue.sync {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files {
                do { try FileManager.default.removeItem(at: file) } catch {
                    Logger.shared.log("ThumbnailDiskCache: failed to remove \(file.lastPathComponent): \(error)")
                }
            }
            lock.withLock { writesSinceTrim = 0 }
        }
    }

    /// 保存済みのサムネイルを読む（見つからなければ nil）。
    func image(forKey key: String) -> CGImage? {
        let url = fileURL(forKey: key)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        // 最近使ったものを残せるよう、更新日時を使用日時として扱う。
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return image
    }

    /// サムネイルを保存する。書き込みはバックグラウンドで行う。
    func store(_ image: CGImage, forKey key: String) {
        let url = fileURL(forKey: key)
        ioQueue.async { [self] in
            guard let data = Self.encode(image) else { return }
            do { try data.write(to: url, options: .atomic) } catch {
                Logger.shared.log("ThumbnailDiskCache: write failed: \(error)")
                return
            }
            let shouldTrim: Bool = lock.withLock {
                writesSinceTrim += 1
                if writesSinceTrim >= 200 { writesSinceTrim = 0; return true }
                return false
            }
            if shouldTrim { trim() }
        }
    }

    static func encode(_ image: CGImage) -> Data? {
        // 浮動小数点・拡張レンジ（HDR）の値は PNG に入らず 1.0 を超える部分が切れるので、保存しない。
        if image.bitmapInfo.contains(.floatComponents)
            || (image.colorSpace.map(CGColorSpaceUsesExtendedRange) ?? false)
            || (image.colorSpace.map(CGColorSpaceUsesITUR_2100TF) ?? false)
        {
            return nil
        }
        let deep = image.bitsPerComponent > 8 || image.bitmapInfo.contains(.floatComponents)
        let type = deep ? UTType.png : UTType.heic
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = deep ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.8]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// 合計が上限を超えていたら、使われていない順に消して上限の 8 割まで減らす。
    func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (URL, Int64, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.1 }
        guard total > byteLimit else { return }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > byteLimit * 8 / 10 {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.1
        }
    }

    /// 書き込み待ちが終わるまで待つ（テスト用）。
    func waitForPendingWrites() {
        ioQueue.sync {}
    }
}
