import Foundation

/// フォルダツリーの 1 行。`NSOutlineView` の item なので、同じノードは同じオブジェクトでなければならない。
/// 同じフォルダが 2 か所の根に出る（`/` の下と `~/Pictures`）ため、識別は「根の番号＋パス」。
@MainActor
final class FolderNode {
    enum State { case notLoaded, loading, loaded }

    let rootIndex: Int
    /// 予定のフォルダ（詳細コピーのコピー先）が重なると、同じノードのまま印（`isConflict`）だけ変わる。
    fileprivate(set) var item: FileItem
    let isPlaceholder: Bool
    private(set) weak var parent: FolderNode?
    fileprivate(set) var children: [FolderNode] = []
    /// 読み込んだ実際の子フォルダ（予定のフォルダを混ぜる前）。
    fileprivate var loadedItems: [FileItem] = []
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
        // まだ無い予定のフォルダは中身が無いので、読まずに「子なし」とする。
        if !item.isAvailable { state = .loaded }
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
        /// 枚数・チェックの表示をすべて書き直す（下位フォルダの件数の切り替え、チェックの変化）。
        case refreshVisibleRows
    }

    /// 行の右端に出すチェック（詳細コピーのコピー先の日付フォルダ）。`count` はチェックの左に出す件数。
    struct Accessory: Equatable {
        var isOn: Bool
        var count: Int
    }

    /// 下位フォルダを含めた件数。`isComplete` が false なら上限で数えるのをやめた（「n+」と出す）。
    struct RecursiveCount: Equatable {
        var count: Int
        var isComplete: Bool
    }

    private(set) var roots: [FolderNode] = []
    /// よく使う項目・履歴のツリー：今のフォルダは、同じパスの根の行だけを選ぶ（祖先は開かない）。
    var revealsRootsOnly = false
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
    private let recursiveCountProvider: @Sendable (URL) -> RecursiveCount
    private var revealGeneration = 0

    /// 予定のフォルダ（親のパスごと）。読み込んだ子フォルダに混ぜて出す。
    private var virtualByParent: [String: [FileItem]] = [:]
    /// 予定のフォルダの親。入れ子の予定（`カメラ/レンズ/日付` など）が見えるよう自動で開く（保存しない）。
    private var virtualParents: Set<String> = []
    private(set) var accessories: [String: Accessory] = [:]

    /// 下位フォルダを含めた件数も数えて出す（「下位フォルダの内容を含める」が入っているとき）。
    var includesSubfolderCounts = false {
        didSet {
            guard includesSubfolderCounts != oldValue else { return }
            recursiveCounts = [:]
            recursiveInFlight = []
            recursiveEpoch += 1
            onChange?(.refreshVisibleRows)
        }
    }
    private var recursiveCounts: [String: RecursiveCount] = [:]
    private var recursiveInFlight: Set<String> = []
    private var recursiveEpoch = 0
    private var recursivePathEpoch: [String: Int] = [:]
    private let recursiveQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "FolderTreeModel.recursiveCount"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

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
        countProvider: @escaping @Sendable (URL) -> Int = { FileSystemService.shared.getFileCount(at: $0) },
        recursiveCountProvider: @escaping @Sendable (URL) -> RecursiveCount = {
            let result = FileSystemService.shared.getRecursiveFileCount(at: $0)
            return RecursiveCount(count: result.count, isComplete: result.isComplete)
        }
    ) {
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        self.loader = loader
        self.countProvider = countProvider
        self.recursiveCountProvider = recursiveCountProvider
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
            // 消えた／戻ったフォルダ（よく使う項目・履歴）は読み込みの状態が違うので作り直す。
            if let node = old["\(index):\(item.url.path)"], node.item.isAvailable == item.isAvailable { return node }
            return FolderNode(rootIndex: index, item: item)
        }
        // 根が入れ替わったら（履歴の並びが変わったなど）、選んでいた行を新しい根の同じパスへ付け替える。
        if let selected = selectedNode {
            var top = selected
            while let parent = top.parent { top = parent }
            if !roots.contains(where: { $0 === top }) {
                selectedNode = roots.first { $0.url.path == selected.url.path && $0.item.isAvailable }
            }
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
        // まだ無い予定のフォルダは、下に予定のフォルダがあるときだけ開ける。
        if !node.item.isAvailable { return !node.children.isEmpty }
        return node.state != .loaded || !node.children.isEmpty
    }

    func isExpanded(_ node: FolderNode) -> Bool {
        expandedFolders.contains(node.url.path) || virtualParents.contains(node.url.path)
    }

    // MARK: - 開閉

    /// ユーザー操作（または復元）でノードが開いた。
    func didExpand(_ node: FolderNode) {
        guard !node.isPlaceholder, node.item.isAvailable else { return }
        // 予定のフォルダを見せるために自動で開いたものは、開いた状態として保存しない。
        if !virtualParents.contains(node.url.path) { expandedFolders.insert(node.url.path) }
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
        node.loadedItems = items
        let changed = rebuildChildren(of: node)
        node.state = .loaded
        node.isStale = false
        node.loadTask = nil
        invalidateCount(at: node.url.path)
        onChange?(.reload(node, children: changed))
    }

    /// 読み込んだ子と予定のフォルダを混ぜて `children` を作り直す。同じパスのノードは使い回す。
    /// 子の並び・印が変わったら true。
    @discardableResult
    private func rebuildChildren(of node: FolderNode) -> Bool {
        let items = Self.merge(real: node.loadedItems, virtual: virtualByParent[node.url.path] ?? [])
        let old = Dictionary(node.children.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        var flagsChanged = false
        let newChildren = items.map { item -> FolderNode in
            // 「まだ無い」と「ある」が入れ替わったノードは作り直す（読み込みの状態が違うため）。
            guard let existing = old[item.url.path], existing.item.isAvailable == item.isAvailable else {
                let child = FolderNode(rootIndex: node.rootIndex, item: item, parent: node)
                // まだ無い予定のフォルダは読まないので、下の予定をここで入れる。
                if !item.isAvailable { rebuildChildren(of: child) }
                return child
            }
            if existing.item.isConflict != item.isConflict {
                existing.item = item
                flagsChanged = true
            }
            if !existing.item.isAvailable, rebuildChildren(of: existing) { flagsChanged = true }
            return existing
        }
        let changed = node.state != .loaded || flagsChanged
            || newChildren.map(ObjectIdentifier.init) != node.children.map(ObjectIdentifier.init)
        node.children = newChildren
        return changed
    }

    /// 予定のフォルダを実際の子に混ぜる。実際にあるフォルダは、予定が重なる（`isConflict`）ときだけ
    /// 予定の印を付けて出す。無いものは足して、名前の順に並べ直す。
    nonisolated static func merge(real: [FileItem], virtual: [FileItem]) -> [FileItem] {
        guard !virtual.isEmpty else { return real }
        var merged = real
        var added = false
        for item in virtual {
            if let index = merged.firstIndex(where: { $0.url.path == item.url.path }) {
                if item.isConflict { merged[index] = item }
            } else {
                merged.append(item)
                added = true
            }
        }
        return added ? merged.sorted { $0.name < $1.name } : merged
    }

    // MARK: - 予定のフォルダとチェック（詳細コピーのコピー先）

    /// 予定のフォルダを差し替える。読み込み済みの親だけ作り直し、まだの親は読み込んだときに混ぜる。
    func setVirtualFolders(_ items: [FileItem]) {
        var grouped: [String: [FileItem]] = [:]
        for item in items {
            let url = item.url.standardizedFileURL
            let normalized = FileItem(url: url, isDirectory: true, isAvailable: item.isAvailable)
            var copy = normalized
            copy.isConflict = item.isConflict
            grouped[url.deletingLastPathComponent().path, default: []].append(copy)
        }
        let affected = Set(grouped.keys).union(virtualByParent.keys)
        virtualByParent = grouped
        virtualParents = Set(grouped.keys)
        for path in affected {
            for node in instantiatedNodes(atPath: path) where node.state == .loaded {
                if rebuildChildren(of: node) { onChange?(.reload(node, children: true)) }
            }
        }
    }

    /// 行ごとのチェック（パスごと）。変わったら表示中の行を書き直す。
    func setAccessories(_ values: [URL: Accessory]) {
        let byPath = Dictionary(values.map { ($0.key.standardizedFileURL.path, $0.value) },
                                uniquingKeysWith: { first, _ in first })
        guard byPath != accessories else { return }
        accessories = byPath
        onChange?(.refreshVisibleRows)
    }

    func accessory(for node: FolderNode) -> Accessory? {
        node.isPlaceholder ? nil : accessories[node.url.path]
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

    /// 下位フォルダを含めた件数（切っているとき・まだ数えていないときは nil）。
    func recursiveCount(for node: FolderNode) -> RecursiveCount? {
        includesSubfolderCounts ? recursiveCounts[node.url.path] : nil
    }

    /// 行に出す件数の文字。「12」、下位フォルダを含めるときは「12 (340)」（上限で止めたら「(340+)」）。
    func countText(for node: FolderNode) -> String? {
        guard let direct = fileCount(for: node) else { return nil }
        guard includesSubfolderCounts else { return "\(direct)" }
        guard let total = recursiveCount(for: node) else { return "\(direct)" }
        return "\(direct) (\(total.count)\(total.isComplete ? "" : "+"))"
    }

    /// 表示中の行の件数を数える（直下は `requestFileCount`、下位を含める件数は入っているときだけ）。
    func requestCounts(for node: FolderNode) {
        guard !node.isPlaceholder, node.item.isAvailable else { return }
        if fileCounts[node.url.path] == nil { requestFileCount(for: node) }
        if includesSubfolderCounts, !isVolumeRoot(node) { requestRecursiveCount(for: node) }
    }

    /// ボリュームの根（Macintosh HD・外付けディスク）は下位を数えない。上限で必ず止まって「n+」としか
    /// 出せないうえ、ツリーを開くたびにディスク全体をたどることになるため。
    private func isVolumeRoot(_ node: FolderNode) -> Bool {
        guard node.parent == nil else { return false }
        return (try? node.url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
    }

    private func requestRecursiveCount(for node: FolderNode) {
        let path = node.url.path
        guard recursiveCounts[path] == nil, !recursiveInFlight.contains(path) else { return }
        recursiveInFlight.insert(path)
        let epoch = recursiveEpoch
        let pathEpoch = recursivePathEpoch[path, default: 0]
        let url = node.url
        let provider = recursiveCountProvider
        recursiveQueue.addOperation { [weak self] in
            let result = provider(url)
            Task { @MainActor in
                guard let self, self.recursiveEpoch == epoch,
                      self.recursivePathEpoch[path, default: 0] == pathEpoch else { return }
                self.recursiveInFlight.remove(path)
                self.recursiveCounts[path] = result
                self.onChange?(.fileCount(path: path))
            }
        }
    }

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
        // 下位フォルダを含めた件数は、そのフォルダと祖先のものが変わり得る。
        let stale = Set(recursiveCounts.keys).union(recursiveInFlight).filter { Self.contains(parent: $0, path: path) }
        for key in stale {
            recursiveCounts[key] = nil
            recursiveInFlight.remove(key)
            recursivePathEpoch[key, default: 0] += 1
        }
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
    /// `expandingTarget` なら、そのフォルダ自身も開く（詳細コピーで予定の日付フォルダを見せるため）。
    /// 返す Task は、行を選び終えたら選んだノード（見つからなければ nil）で終わる。
    @discardableResult
    func reveal(_ url: URL, expandingTarget: Bool = false) -> Task<FolderNode?, Never> {
        let path = url.standardizedFileURL.path
        if let selected = selectedNode, selected.url.path == path, isAttached(selected) {
            if expandingTarget {
                // 上のフォルダが閉じられていると、予定のフォルダが見えない。
                var ancestors: [FolderNode] = []
                var node = selected
                while let parent = node.parent { ancestors.append(parent); node = parent }
                ancestors.reversed().forEach(expand)
            }
            onChange?(.select(selected))
            if expandingTarget { expand(selected) }
            return Task { selected }
        }
        if revealsRootsOnly {
            let match = roots.first { $0.url.path == path && $0.item.isAvailable }
            selectedNode = match
            onChange?(.select(match))
            return Task { match }
        }
        guard let root = deepestRoot(containing: path) else { return Task { nil } }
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
            if expandingTarget { expand(node) }
            return node
        }
    }

    /// 今のツリーにつながっているノードか（読み直しで消えて作り直されたフォルダの、古いノードではないか）。
    private func isAttached(_ node: FolderNode) -> Bool {
        var node = node
        while let parent = node.parent {
            guard parent.children.contains(where: { $0 === node }) else { return false }
            node = parent
        }
        return roots.contains { $0 === node }
    }

    private func expand(_ node: FolderNode) {
        guard !node.isPlaceholder, node.item.isAvailable else { return }
        expandedFolders.insert(node.url.path)
        onChange?(.expand(node))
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
