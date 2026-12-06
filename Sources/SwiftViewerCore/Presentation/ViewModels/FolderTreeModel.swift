import Foundation

/// フォルダツリーの 1 行。`NSOutlineView` の item なので、同じノードは同じオブジェクトでなければならない。
/// 同じフォルダが 2 か所の根に出る（`/` の下と `~/Pictures`）ため、識別は「根の番号＋パス」。
@MainActor
final class FolderNode {
    enum State { case notLoaded, loading, loaded }

    let rootIndex: Int
    let item: FileItem
    let isPlaceholder: Bool
    private(set) weak var parent: FolderNode?
    fileprivate(set) var children: [FolderNode] = []
    fileprivate(set) var state: State = .notLoaded
    /// 読み込み済みだが、閉じている間に変わったかもしれない（次に開くとき読み直す）。
    fileprivate(set) var isStale = false
    fileprivate var generation = 0
    fileprivate var loadTask: Task<Void, Never>?
    /// 「読み込み中」の子行。ノードごとに 1 つ持つ（同じ item を複数の親に置かない）。
    private(set) lazy var placeholder = FolderNode(placeholderFor: self)

    var url: URL { item.url }
    var name: String { item.name }
    var identity: String { "\(rootIndex):\(item.url.path)" }

    init(rootIndex: Int, item: FileItem, parent: FolderNode? = nil) {
        self.rootIndex = rootIndex
        self.item = item
        self.parent = parent
        self.isPlaceholder = false
    }

    private init(placeholderFor owner: FolderNode) {
        rootIndex = owner.rootIndex
        item = owner.item
        parent = owner
        isPlaceholder = true
    }
}

/// フォルダツリーのデータ。`ObservableObject` ではなく、変化は `onChange` で `NSOutlineView` の側へ直接知らせる。
/// 開いている状態は `expandedFolders`（パス文字列、`UserDefaults` の "expandedFolders"）に保存する。
@MainActor
final class FolderTreeModel {
    typealias Loader = @Sendable (URL) async -> [FileItem]

    enum Change {
        /// 根の一覧が変わった（全部作り直す）。
        case reloadRoots
        /// このノードを読み直す。`children` が true なら子の行も。
        case reload(FolderNode, children: Bool)
        /// このノードを開く（祖先から順に通知する）。
        case expand(FolderNode)
        /// 選択行を変える（nil は選択なし）。
        case select(FolderNode?)
        /// このパスの枚数が分かった。
        case fileCount(path: String)
    }

    private(set) var roots: [FolderNode] = []
    private(set) var selectedNode: FolderNode?
    var onChange: ((Change) -> Void)?

    var expandedFolders: Set<String> {
        didSet {
            guard expandedFolders != oldValue else { return }
            defaults.set(Array(expandedFolders), forKey: defaultsKey)
        }
    }

    private let defaults: UserDefaults
    private let defaultsKey: String
    private let loader: Loader
    private let countProvider: @Sendable (URL) -> Int
    private var revealGeneration = 0

    // 枚数（パスごとのキャッシュ）。そのフォルダが読み直されたら捨てる。
    private var fileCounts: [String: Int] = [:]
    private var countsInFlight: Set<String> = []
    private var countEpoch: [String: Int] = [:]
    private let countQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "FolderTreeModel.fileCount"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 3
        return queue
    }()

    init(
        defaults: UserDefaults = .standard,
        defaultsKey: String = "expandedFolders",
        loader: @escaping Loader = FolderTreeModel.defaultLoader,
        countProvider: @escaping @Sendable (URL) -> Int = { FileSystemService.shared.getFileCount(at: $0) }
    ) {
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        self.loader = loader
        self.countProvider = countProvider
        expandedFolders = Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    /// 子フォルダを裏で読む（枚数は数えない）。呼び出し元のタスクが取り消されたら読みも止める。
    nonisolated static let defaultLoader: Loader = { url in
        let work = Task.detached(priority: .userInitiated) {
            FileSystemService.shared.getSubfolders(at: url, calculateCounts: false)
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    // MARK: - 根

    func setRoots(_ items: [FileItem]) {
        let old = Dictionary(roots.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        roots = items.enumerated().map { index, item in
            old["\(index):\(item.url.path)"] ?? FolderNode(rootIndex: index, item: item)
        }
        onChange?(.reloadRoots)
    }

    // MARK: - 表示用

    /// `outlineView(_:numberOfChildrenOfItem:)` 用。読み込み前・読み込み中は「読み込み中」の行を 1 つ返す。
    func outlineChildren(of node: FolderNode?) -> [FolderNode] {
        guard let node else { return roots }
        if node.isPlaceholder { return [] }
        return node.state == .loaded ? node.children : [node.placeholder]
    }

    /// 読むまでは「子がある」として開閉印を出し、読んで空なら消す。
    func isExpandable(_ node: FolderNode) -> Bool {
        if node.isPlaceholder { return false }
        return node.state != .loaded || !node.children.isEmpty
    }

    func isExpanded(_ node: FolderNode) -> Bool { expandedFolders.contains(node.url.path) }

    // MARK: - 開閉

    /// ユーザー操作（または復元）でノードが開いた。
    func didExpand(_ node: FolderNode) {
        guard !node.isPlaceholder else { return }
        expandedFolders.insert(node.url.path)
        if node.state == .notLoaded || node.isStale { load(node) }
    }

    /// ノードが閉じた。読み込み中なら取り消す。
    func didCollapse(_ node: FolderNode) {
        guard !node.isPlaceholder else { return }
        expandedFolders.remove(node.url.path)
        node.loadTask?.cancel()
        node.loadTask = nil
        node.generation += 1
        if node.state == .loading { node.state = .notLoaded } else if node.state == .loaded { node.isStale = true }
    }

    // MARK: - 読み込み

    /// 子フォルダを読む。古い読み込みの結果は世代番号で捨てる。
    @discardableResult
    func load(_ node: FolderNode) -> Task<Void, Never> {
        node.loadTask?.cancel()
        node.generation += 1
        let generation = node.generation
        if node.state != .loaded { node.state = .loading }
        let url = node.url
        let task = Task { [loader] in
            let items = await loader(url)
            guard !Task.isCancelled, node.generation == generation else { return }
            self.apply(items, to: node)
        }
        node.loadTask = task
        return task
    }

    private func apply(_ items: [FileItem], to node: FolderNode) {
        let old = Dictionary(node.children.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        let newChildren = items.map { old[$0.url.path] ?? FolderNode(rootIndex: node.rootIndex, item: $0, parent: node) }
        let changed = node.state != .loaded || newChildren.map(\.url.path) != node.children.map(\.url.path)
        node.children = newChildren
        node.state = .loaded
        node.isStale = false
        node.loadTask = nil
        invalidateCount(at: node.url.path)
        onChange?(.reload(node, children: changed))
    }

    /// 読み込み済みでなければ読み、終わるまで待つ。
    private func ensureLoaded(_ node: FolderNode) async {
        if node.state == .loaded && !node.isStale { return }
        if node.state != .loading || node.loadTask == nil { load(node) }
        await node.loadTask?.value
    }

    /// 開いているノードをすべて読み直す（`fileSystemRefreshID` が変わったとき）。
    func reloadExpanded() {
        func visit(_ node: FolderNode) {
            guard node.state == .loaded else { return }
            if isExpanded(node) { load(node) }
            node.children.forEach(visit)
        }
        roots.forEach(visit)
    }

    /// このフォルダの中身が変わった（今のフォルダの `FileSystemMonitor` の通知）。そのノードだけ読み直す。
    func reload(url: URL) {
        let path = url.standardizedFileURL.path
        for node in instantiatedNodes(atPath: path) {
            invalidateCount(at: path)
            // 開いている、または空と分かっているもの（子が増えたら開閉印が要る）は読み直す。
            if node.state == .loaded && (isExpanded(node) || node.children.isEmpty) {
                load(node)
            } else {
                if node.state == .loaded { node.isStale = true }
                onChange?(.reload(node, children: false))
            }
        }
    }

    /// 作られ済みのノードのうち、パスが一致するもの（読み込み済みの枝だけをたどる）。
    private func instantiatedNodes(atPath path: String) -> [FolderNode] {
        var found: [FolderNode] = []
        func visit(_ node: FolderNode) {
            let nodePath = node.url.path
            if nodePath == path { found.append(node) }
            guard node.state == .loaded, Self.contains(parent: nodePath, path: path) else { return }
            node.children.forEach(visit)
        }
        roots.forEach(visit)
        return found
    }

    // MARK: - 枚数

    func fileCount(for node: FolderNode) -> Int? { fileCounts[node.url.path] }

    /// 表示中の行の枚数を数える（まだなら）。優先度 `.utility`、同時に 3 件まで。
    func requestFileCount(for node: FolderNode) {
        let path = node.url.path
        guard !node.isPlaceholder, fileCounts[path] == nil, !countsInFlight.contains(path) else { return }
        countsInFlight.insert(path)
        let epoch = countEpoch[path, default: 0]
        let url = node.url
        let provider = countProvider
        countQueue.addOperation { [weak self] in
            let count = provider(url)
            Task { @MainActor in self?.finishCount(count, path: path, epoch: epoch) }
        }
    }

    private func finishCount(_ count: Int, path: String, epoch: Int) {
        guard countEpoch[path, default: 0] == epoch else { return }
        countsInFlight.remove(path)
        fileCounts[path] = count
        onChange?(.fileCount(path: path))
    }

    private func invalidateCount(at path: String) {
        fileCounts[path] = nil
        countsInFlight.remove(path)
        countEpoch[path, default: 0] += 1
    }

    // MARK: - 選択・今のフォルダの表示

    /// ユーザーがツリーの行を選んだ（`openFolder` の `reveal` で選択を動かさないため）。
    func userSelected(_ node: FolderNode) { selectedNode = node }

    func clearSelection() {
        guard selectedNode != nil else { return }
        selectedNode = nil
        onChange?(.select(nil))
    }

    /// そのパスを含む根のうち一番深い根の下で祖先を開き、行を選ぶ。どの根にも入らなければ何もしない。
    /// 返す Task は、行を選び終えたら選んだノード（見つからなければ nil）で終わる。
    @discardableResult
    func reveal(_ url: URL) -> Task<FolderNode?, Never> {
        let path = url.standardizedFileURL.path
        guard let root = deepestRoot(containing: path) else { return Task { nil } }
        if let selected = selectedNode, selected.url.path == path {
            onChange?(.select(selected))
            return Task { selected }
        }
        revealGeneration += 1
        let generation = revealGeneration
        let rootPath = root.url.path
        let relative = path.dropFirst(rootPath == "/" ? 0 : rootPath.count).split(separator: "/").map(String.init)
        return Task {
            var node = root
            for component in relative {
                expandedFolders.insert(node.url.path)
                await ensureLoaded(node)
                guard generation == revealGeneration, node.state == .loaded else { return nil }
                onChange?(.expand(node))
                guard let child = node.children.first(where: { $0.url.lastPathComponent == component })
                        ?? node.children.first(where: {
                            $0.url.lastPathComponent.caseInsensitiveCompare(component) == .orderedSame }) else {
                    selectedNode = nil
                    onChange?(.select(nil))
                    return nil
                }
                node = child
            }
            guard generation == revealGeneration else { return nil }
            selectedNode = node
            onChange?(.select(node))
            return node
        }
    }

    private func deepestRoot(containing path: String) -> FolderNode? {
        var best: FolderNode?
        for root in roots where Self.contains(parent: root.url.path, path: path) {
            if best == nil || root.url.path.count > best!.url.path.count { best = root }
        }
        return best
    }

    /// `path` が `parent` と同じか、その下にあるか。
    nonisolated static func contains(parent: String, path: String) -> Bool {
        if path == parent { return true }
        return path.hasPrefix(parent == "/" ? "/" : parent + "/")
    }
}
