import Foundation

/// サイドバーの「よく使う項目」と「履歴」（設計：docs/sidebar-favorites-history.md）。
/// どちらもフォルダのパスの配列で `UserDefaults` に保存する（サンドボックスではないのでブックマークは使わない）。
@MainActor
final class SidebarStore {
    static let favoritesKey = "sidebarFavorites"
    static let historyKey = "sidebarHistory"
    static let historyLimit = 20

    private(set) var favorites: [URL]
    private(set) var history: [URL]
    /// 変わったら呼ぶ（ツリーの根を作り直すため）。
    var onChange: (() -> Void)?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = Self.load(defaults, Self.favoritesKey)
        history = Self.load(defaults, Self.historyKey)
    }

    private static func load(_ defaults: UserDefaults, _ key: String) -> [URL] {
        var seen = Set<String>()
        return (defaults.stringArray(forKey: key) ?? []).compactMap { path in
            let url = URL(fileURLWithPath: path).standardizedFileURL
            return seen.insert(url.path).inserted ? url : nil
        }
    }

    private func save() {
        defaults.set(favorites.map(\.path), forKey: Self.favoritesKey)
        defaults.set(history.map(\.path), forKey: Self.historyKey)
        onChange?()
    }

    // MARK: - よく使う項目

    func isFavorite(_ url: URL) -> Bool { favorites.contains(url.standardizedFileURL) }

    /// `urls` を `index` の位置へ入れる（既にあるものはそこへ動かす。重複させない）。
    /// `index` が nil なら末尾。`index` は動かす前の並びでの位置（行と行の間のドロップの位置）。
    func insertFavorites(_ urls: [URL], at index: Int? = nil) {
        let moving = urls.map(\.standardizedFileURL).reduce(into: [URL]()) { result, url in
            if !result.contains(url) { result.append(url) }
        }
        guard !moving.isEmpty else { return }
        var target = min(max(index ?? favorites.count, 0), favorites.count)
        // 入れる位置より前から抜くものの数だけ、位置を前へずらす。
        target -= favorites.prefix(target).filter { moving.contains($0) }.count
        var remaining = favorites.filter { !moving.contains($0) }
        remaining.insert(contentsOf: moving, at: min(target, remaining.count))
        guard remaining != favorites else { return }
        favorites = remaining
        save()
    }

    func removeFavorite(_ url: URL) {
        let url = url.standardizedFileURL
        guard favorites.contains(url) else { return }
        favorites.removeAll { $0 == url }
        save()
    }

    // MARK: - 履歴

    /// 開いたフォルダを先頭に入れる（あれば先頭へ動かす）。20 件を超えた古いものは捨てる。
    func recordHistory(_ url: URL) {
        let url = url.standardizedFileURL
        guard history.first != url else { return }
        history.removeAll { $0 == url }
        history.insert(url, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        save()
    }

    func removeHistory(_ url: URL) {
        let url = url.standardizedFileURL
        guard history.contains(url) else { return }
        history.removeAll { $0 == url }
        save()
    }

    func clearHistory() {
        guard !history.isEmpty else { return }
        history = []
        save()
    }

    // MARK: - 名前変更・移動の追従

    /// アプリの中でフォルダの名前を変えた・動かしたとき、そのフォルダと下位のパスを書き換える。
    func replacePaths(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path
        let newPath = new.standardizedFileURL.path
        func rewrite(_ url: URL) -> URL {
            guard FolderTreeModel.contains(parent: oldPath, path: url.path) else { return url }
            return URL(fileURLWithPath: newPath + url.path.dropFirst(oldPath.count)).standardizedFileURL
        }
        func dedupe(_ urls: [URL]) -> [URL] {
            var seen = Set<URL>()
            return urls.filter { seen.insert($0).inserted }
        }
        let newFavorites = dedupe(favorites.map(rewrite))
        let newHistory = dedupe(history.map(rewrite))
        guard newFavorites != favorites || newHistory != history else { return }
        favorites = newFavorites
        history = newHistory
        save()
    }

    /// ツリーの根に渡す項目。消えたフォルダ（ディスクを外した・削除した）は `isAvailable` を false にする。
    nonisolated static func items(for urls: [URL]) -> [FileItem] {
        urls.map { url in
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            return FileItem(url: url, isDirectory: true, isAvailable: exists)
        }
    }
}
