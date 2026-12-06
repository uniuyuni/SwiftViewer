import Foundation

/// フォルダへのドロップで何をするかを決める純関数。
/// フォルダツリー（NSOutlineView）のカーソル表示と実行、カタログのフォルダ行（`FolderDropDelegate`）が
/// 同じ結果を使う。
enum FolderDropOperation: Equatable {
    case copy
    case move
    case forbidden

    /// - Parameters:
    ///   - sources: ドラッグしているもの（内部のドラッグなら選択全体かドラッグした 1 件）。
    ///   - target: ドロップ先のフォルダ。
    ///   - sameVolume: 元と先が同じボリュームか。分からないとき（外部からのドラッグでボリュームを読めない）は nil。
    ///   - option: ⌥ が押されている（コピー）。
    ///   - command: ⌘ が押されている（移動）。
    static func resolve(
        sources: [URL], target: URL, sameVolume: Bool?, option: Bool, command: Bool
    ) -> FolderDropOperation {
        let targetPath = target.standardizedFileURL.path
        for source in sources {
            let sourcePath = source.standardizedFileURL.path
            // 自分自身
            if sourcePath == targetPath { return .forbidden }
            // 自分の下位
            let prefix = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
            if targetPath.hasPrefix(prefix) { return .forbidden }
            // 今いる親フォルダ
            if source.deletingLastPathComponent().standardizedFileURL.path == targetPath { return .forbidden }
        }
        if option { return .copy }
        if command { return .move }
        return sameVolume == true ? .move : .copy
    }

    /// 全部が同じボリュームなら true、一つでも違えば false、読めないものがあれば nil。
    static func sameVolume(sources: [URL], target: URL) -> Bool? {
        guard !sources.isEmpty,
              let targetID = volumeID(of: target) else { return nil }
        var result = true
        for source in sources {
            guard let id = volumeID(of: source) else { return nil }
            if !id.isEqual(targetID) { result = false }
        }
        return result
    }

    /// 内部のドラッグの対象。ドラッグしたものが選択に入っていれば選択全体、そうでなければそれ 1 件。
    static func internalSources(dragged: URL, selected: [URL]) -> [URL] {
        selected.contains(dragged) ? selected : [dragged]
    }

    private static func volumeID(of url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
    }
}
