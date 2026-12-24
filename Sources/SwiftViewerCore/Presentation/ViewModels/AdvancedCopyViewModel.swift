import AppKit
import Combine
import CoreData
import SwiftUI

@MainActor
class AdvancedCopyViewModel: NSObject, ObservableObject {
    @Published var sourceRootFolders: [FileItem] = [] {
        didSet { sourceTree.setRoots(sourceRootFolders) }
    }
    @Published var destinationRootFolders: [FileItem] = [] {
        didSet { destinationTree.setRoots(destinationRootFolders) }
    }

    /// コピー元・コピー先のフォルダツリー（メイン画面と同じ部品）。開いた状態はそれぞれ別のキーに保存する。
    let sourceTree: FolderTreeModel
    let destinationTree: FolderTreeModel
    private var refreshObserver: NSObjectProtocol?
    private var volumeObservers: [NSObjectProtocol] = []
    private var keyWindowObserver: NSObjectProtocol?
    /// 閉じている間にディスクの抜き差しがあった（次に前面へ出たときに根を読み直す）。
    private var needsRootsReload = false
    private let defaults: UserDefaults
    private let rootsProvider: @Sendable () -> [FileItem]

    @Published var selectedSourceFolder: URL? {
        didSet {
            guard oldValue != selectedSourceFolder else { return }
            if let url = selectedSourceFolder {
                defaults.set(url.path, forKey: Self.sourceDefaultsKey)
            }
            loadFiles()
        }
    }
    @Published var includeSubfolders: Bool = true {
        didSet {
            // コピー元のツリーの件数に、下位フォルダを含めた件数も「12 (340)」のように出す。
            sourceTree.includesSubfolderCounts = includeSubfolders
            if selectedSourceFolder != nil { loadFiles() }
        }
    }

    // Files
    @Published var files: [FileItem] = [] {
        didSet {
            fileIDs = files.map(\.id)
            allFileIDs = Set(fileIDs)
            filesSignature &+= 1
        }
    }
    /// `files` の ID を同じ順に並べたもの（範囲選択で使う）。
    private(set) var fileIDs: [String] = []
    private var allFileIDs: Set<String> = []
    /// コピーするファイル。読み込み直後は全件で、一覧のクリックで外していく。
    @Published var selectedFileIDs: Set<String> = [] {
        didSet {
            updateDestinationChecks()
            // 一覧での操作以外（⌘A・フォルダ単位のチェック・読み込み直しなど）で変わったら、
            // それを確定済みとし、範囲選択の起点をカレントに合わせる（本体の一覧と同じ）。
            guard !isApplyingSelection else { return }
            selection.reset(to: allFileIDs.subtracting(selectedFileIDs), anchor: currentFileID)
        }
    }
    /// カレント（キー操作と範囲選択の基準）。
    @Published var currentFileID: String?
    /// 一覧の読み込み・予定のフォルダ作り・既存ファイルの確認は別々に数える。一つの印を共有すると、
    /// 予定を作っている間に選び直したコピー元が「読み込み中」とみなされて読まれない。
    @Published private var isListing = false
    @Published private var isPreviewing = false
    @Published private var isCheckingExisting = false
    var isLoading: Bool { isListing || isPreviewing || isCheckingExisting }

    /// コピーから外すファイル。範囲（⇧）の扱いは本体の一覧と同じ規則（`ListSelection`）。
    /// ただし普通のクリックも⌘クリックと同じく、押すたびに外す／戻すを切り替える
    /// （全件選んだ状態から、要らないものを順にクリックして外していくため）。
    private var selection = ListSelection<String>()
    private var isApplyingSelection = false
    /// 上下キーで移動する列数（一覧のレイアウトが実際に並べた列数）。
    var gridColumnsCount: Int = 1
    /// キー操作で選択が動いたときだけ、カレントが見えるようにスクロールする。
    private(set) var isAutoScrollEnabled = false

    /// クリック：普通・⌘は外す／戻すの切り替え、⇧は最後の切り替えと同じ向きで範囲をまとめて切り替える。
    func select(id: String, modifier: ListSelectionModifier, autoScroll: Bool = false) {
        apply(id: id, autoScroll: autoScroll) { selection, ids, current in
            selection.select(id, modifier: modifier == .extend ? .extend : .toggle, in: ids, current: current)
        }
    }

    /// 矢印キー：修飾なしはカーソルを動かすだけ。⇧は範囲、⌘は移動先の外す／戻すを切り替える。
    func moveSelection(offset: Int, modifier: ListSelectionModifier = .none) {
        guard !fileIDs.isEmpty else { return }
        let index: Int
        if let current = currentFileID, let i = fileIDs.firstIndex(of: current) {
            index = i + offset
        } else {
            index = offset > 0 ? 0 : fileIDs.count - 1
        }
        let id = fileIDs[max(0, min(index, fileIDs.count - 1))]
        apply(id: id, autoScroll: true) { selection, ids, current in
            switch modifier {
            case .none: selection.moveAnchor(to: id)
            case .toggle, .extend: selection.select(id, modifier: modifier, in: ids, current: current)
            }
        }
    }

    private func apply(id: String, autoScroll: Bool,
                       _ change: (inout ListSelection<String>, [String], String?) -> Void) {
        isAutoScrollEnabled = autoScroll
        isApplyingSelection = true
        defer { isApplyingSelection = false }
        selection.selected = allFileIDs.subtracting(selectedFileIDs)
        change(&selection, fileIDs, currentFileID)
        selectedFileIDs = allFileIDs.subtracting(selection.selected)
        currentFileID = id
    }

    // Destination
    @Published var selectedDestinationFolder: URL? {
        didSet {
            if let url = selectedDestinationFolder {
                defaults.set(url.path, forKey: Self.destinationDefaultsKey)
            }
            updatePreview()
        }
    }
    /// 前回のコピー先。2.118 までは保存と読み出しのキーが食い違い（"advancedCopyDest" と
    /// "advancedCopyDestination"）、前回のコピー先が戻らなかった。保存されている方に揃える。
    static let destinationDefaultsKey = "advancedCopyDest"
    static let sourceDefaultsKey = "advancedCopySource"

    // View Settings
    @Published var thumbnailSize: CGFloat = 100.0

    @Published var virtualFolders: [FileItem] = [] {
        didSet {
            destinationTree.setVirtualFolders(virtualFolders)
            revealPlannedFolders()
        }
    }

    /// 予定のフォルダ（日付フォルダ）が見えるよう、コピー先のフォルダを開いておく。
    private func revealPlannedFolders() {
        guard !virtualFolders.isEmpty, let destination = selectedDestinationFolder else { return }
        destinationTree.reveal(destination, expandingTarget: true)
    }

    // Maps a virtual folder URL to the set of source file IDs that would land in it.
    // Built from ALL source files (not just selected) so the destination preview stays
    // visible even when its files are unchecked via the folder-level checkbox.
    @Published var virtualFolderFileMapping: [URL: Set<String>] = [:] {
        didSet { updateDestinationChecks() }
    }

    /// コピー先のツリーの日付フォルダに、チェック（1 件でもコピーするなら入）とコピーする数を出す。
    private func updateDestinationChecks() {
        let selected = selectedFileIDs
        destinationTree.setAccessories(virtualFolderFileMapping.mapValues { ids in
            let count = ids.intersection(selected).count
            return FolderTreeModel.Accessory(isOn: count > 0, count: count)
        })
    }

    func isVirtualFolderEnabled(_ folder: FileItem) -> Bool {
        guard let fileIDs = virtualFolderFileMapping[folder.url.standardizedFileURL] else { return true }
        return !fileIDs.isDisjoint(with: selectedFileIDs)
    }

    func toggleVirtualFolder(_ folder: FileItem) {
        guard let fileIDs = virtualFolderFileMapping[folder.url.standardizedFileURL] else { return }
        if isVirtualFolderEnabled(folder) {
            selectedFileIDs.subtract(fileIDs)
        } else {
            selectedFileIDs.formUnion(fileIDs)
        }
    }

    // Options
    @Published var addToCatalog: Bool = false
    @Published var selectedCatalog: Catalog?
    // Removed grayOutExisting in Round 5

    private var checkTask: Task<Void, Never>?

    func unselectExistingFiles() {
        guard let dest = selectedDestinationFolder else { return }
        isCheckingExisting = true
        processingStage = "Checking existing files..."

        let selected = files.filter { selectedFileIDs.contains($0.id) }
        let levels = activeFolderLevels
        let split = splitEvents
        let gap = eventSplitGap
        let format = dateFormat
        checkTask?.cancel()
        checkTask = Task.detached(priority: .userInitiated) { [weak self] in
            // コピーと同じ振り分けで行き先を決め、同じ名前のファイルがあれば外す。
            let sources = await Self.planSources(selected, readsExif: true)
            var toDeselect: Set<String> = []
            for group in AdvancedCopyPlanner.plan(
                sources, levels: levels, splitEvents: split, gapMinutes: gap, dayFormat: format)
            {
                let folder = group.path.isEmpty ? dest : dest.appendingPathComponent(group.path)
                for file in group.files
                where FileManager.default.fileExists(atPath: folder.appendingPathComponent(file.url.lastPathComponent).path) {
                    toDeselect.insert(file.id)
                }
            }
            let idsToDeselect = toDeselect
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.selectedFileIDs.subtract(idsToDeselect)
                self.isCheckingExisting = false
                self.statusMessage = "Deselected \(idsToDeselect.count) existing files."
            }
        }
    }

    /// 振り分けに使う日付とメタデータを読む。日付は撮影日時（EXIF）→ ファイルの作成日時の順。
    /// `readsExif` が false なら EXIF を読まず、ファイルの日付だけにする（件数の多いプレビュー）。
    nonisolated static func planSources(_ files: [FileItem], readsExif: Bool) async -> [AdvancedCopyPlanner.Source] {
        var exifData: [URL: ExifMetadata] = [:]
        if readsExif {
            let imageURLs = files.map(\.url).filter {
                FileConstants.allowedImageExtensions.contains($0.pathExtension.lowercased())
            }
            if !imageURLs.isEmpty { exifData = await ExifReader.shared.readExifBatch(from: imageURLs) }
        }
        return files.map { file in
            let metadata = exifData[file.url]
            let date = metadata?.dateTimeOriginal ?? file.creationDate
                ?? (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.creationDate] as? Date)
            return AdvancedCopyPlanner.Source(file: file, date: date, metadata: metadata)
        }
    }

    /// 今の一覧を読んだ結果（予定のフォルダ作り用）。コピー先やフォルダ分けの設定を変えても、一覧が同じなら読み直さない
    /// （`ExifReader` のキャッシュは 4,000 件までで、それを超える一覧では毎回全部読み直しになる）。
    /// コピーと既存の確認には使わない：読めなかった写真の再試行や、本体で書き換えたメタデータを反映するため。
    struct SourceRead {
        let signature: Int
        let readsExif: Bool
        let task: Task<[AdvancedCopyPlanner.Source], Never>
    }
    private(set) var sourceRead: SourceRead?

    /// プレビュー用に今の一覧を読む。1000 件を超えるときは、カメラ・レンズの段が無ければ EXIF を読まない。
    private func readSources(levels: Set<AdvancedCopyPlanner.Level>) -> Task<[AdvancedCopyPlanner.Source], Never> {
        let readsExif = files.count <= 1000 || levels.contains(where: \.needsMetadata)
        if let read = sourceRead, read.signature == filesSignature, read.readsExif || !readsExif { return read.task }
        sourceRead?.task.cancel()
        processingStage = readsExif ? "Reading Metadata (\(files.count))..." : "Generating Preview..."
        let files = files
        let task = Task.detached(priority: .userInitiated) { await Self.planSources(files, readsExif: readsExif) }
        sourceRead = SourceRead(signature: filesSignature, readsExif: readsExif, task: task)
        return task
    }

    /// ⌘A：1件でもコピーから外れていれば全件をコピーに入れ、全件入っていれば全件外す。
    func selectAllFiles() {
        selectedFileIDs = selectedFileIDs.isSuperset(of: allFileIDs) ? [] : allFileIDs
    }

    /// 「Organize into Folders」。切るとコピー先の直下へそのまま入れる。
    @Published var organizeIntoFolders: Bool = true
    /// フォルダ分けの段（保存する）。初期値は今までと同じ Date だけ。
    @Published var folderLevels: Set<AdvancedCopyPlanner.Level> = AdvancedCopyViewModel.savedFolderLevels() {
        didSet {
            UserDefaults.standard.set(folderLevels.map(\.rawValue).sorted(), forKey: Self.folderLevelsKey)
        }
    }
    @Published var splitEvents: Bool = false
    static let folderLevelsKey = "advancedCopyFolderLevels"

    private static func savedFolderLevels() -> Set<AdvancedCopyPlanner.Level> {
        guard let saved = UserDefaults.standard.stringArray(forKey: folderLevelsKey) else { return [.date] }
        return Set(saved.compactMap(AdvancedCopyPlanner.Level.init(rawValue:)))
    }

    /// 実際に使う段（親を切っていれば無し）。
    var activeFolderLevels: Set<AdvancedCopyPlanner.Level> { organizeIntoFolders ? folderLevels : [] }

    @Published var eventSplitGap: Int = UserDefaults.standard.integer(forKey: "advancedCopyEventSplitGap") == 0 ? 30 : UserDefaults.standard.integer(forKey: "advancedCopyEventSplitGap") {
        didSet {
            UserDefaults.standard.set(eventSplitGap, forKey: "advancedCopyEventSplitGap")
        }
    }
    @Published var dateFormat: String = "yyyy-MM-dd"

    // Copy Progress
    @Published var isCopying: Bool = false {
        didSet {
            // Update close button state
            DispatchQueue.main.async { [weak self] in
                self?.updateCloseButtonState()
            }
        }
    }
    @Published var copyProgress: Double = 0.0
    @Published var statusMessage: String = ""
    @Published var processingStage: String = "Processing..."

    // Window Management
    private weak var window: NSWindow?

    public func setWindow(_ window: NSWindow) {
        self.window = window
        configureWindow()
    }

    public func closeWindow() {
        window?.close()
    }

    private func configureWindow() {
        guard window != nil else { return }

        // Ensure standard close button is enabled initially
        // window.styleMask.remove(.closable) // Removed in Round 43

        // No delegate needed
        updateCloseButtonState()
    }

    private func updateCloseButtonState() {
        guard let window = window else { return }
        window.standardWindowButton(.closeButton)?.isEnabled = !isCopying
    }

    // Catalogs (Round 34 Fix: Fetch manually to avoid View crash)
    @Published var catalogs: [Catalog] = []

    /// `loadsFolders` が false なら、カタログとフォルダを読み込まない（テストで一覧だけを使うため）。
    init(
        loadsFolders: Bool = true, defaults: UserDefaults = .standard,
        rootsProvider: @escaping @Sendable () -> [FileItem] = {
            FileSystemService.shared.getRootFolders(calculateCounts: false)
        }
    ) {
        self.defaults = defaults
        self.rootsProvider = rootsProvider
        sourceTree = FolderTreeModel(defaults: defaults, defaultsKey: "advancedCopyExpandedSourceFolders")
        destinationTree = FolderTreeModel(defaults: defaults, defaultsKey: "advancedCopyExpandedDestinationFolders")
        super.init()
        sourceTree.includesSubfolderCounts = includeSubfolders
        // フォルダの作成・コピーの後（`.refreshFileSystem`）は、開いているノードを読み直す。
        refreshObserver = NotificationCenter.default.addObserver(
            forName: .refreshFileSystem, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sourceTree.reloadExpanded()
                self?.destinationTree.reloadExpanded()
            }
        }
        // カード・外付けディスクの抜き差しで、両方のツリーの根を読み直す（メイン画面と同じ）。
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            volumeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    // つないだ直後はボリュームの準備ができていないことがある。
                    if name == NSWorkspace.didMountNotification { try? await Task.sleep(for: .seconds(1)) }
                    await self?.volumesChanged()
                }
            })
        }
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, self.needsRootsReload, let window, window === self.window else { return }
                self.needsRootsReload = false
                Task { await self.loadRootFolders() }
            }
        }
        if loadsFolders { refresh() }
    }

    deinit {
        volumeObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        for observer in [refreshObserver, keyWindowObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func refresh() {
        fetchCatalogs()
        Task {
            await loadRootFolders()
        }
    }

    func fetchCatalogs() {
        let context = PersistenceController.shared.container.viewContext
        context.perform {
            let request: NSFetchRequest<Catalog> = Catalog.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(keyPath: \Catalog.name, ascending: true)]

            do {
                let results = try context.fetch(request)
                DispatchQueue.main.async {
                    self.catalogs = results
                    if self.selectedCatalog == nil, let first = results.first {
                        self.selectedCatalog = first
                    }
                }
            } catch {
                Logger.shared.log("Error fetching catalogs: \(error.localizedDescription)")
            }
        }
    }

    /// 予定のフォルダを決めるものすべて。同じなら作り直さない。
    private struct PreviewKey: Equatable {
        var destination: URL
        var levels: Set<AdvancedCopyPlanner.Level>
        var splitEvents: Bool
        var gap: Int
        var dateFormat: String
        var filesSignature: Int
    }
    /// `virtualFolders` を作ったときの条件。
    private var shownPreview: PreviewKey?

    private var loadingTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?

    private func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
        isPreviewing = false
    }

    func updatePreview() {
        // 作りかけの古い予定が、後から今の予定を上書きしないようにする。
        cancelPreview()
        guard let destination = selectedDestinationFolder else {
            shownPreview = nil
            virtualFolders = []
            virtualFolderFileMapping = [:]
            return
        }

        let key = PreviewKey(
            destination: destination, levels: activeFolderLevels, splitEvents: splitEvents, gap: eventSplitGap,
            dateFormat: dateFormat, filesSignature: filesSignature)
        if key == shownPreview {
            // 予定は同じでも、コピー先やその上のフォルダが閉じられていれば開き直して見せる。
            revealPlannedFolders()
            return
        }

        guard !key.levels.isEmpty, !files.isEmpty else {
            shownPreview = key
            virtualFolders = []
            virtualFolderFileMapping = [:]
            return
        }

        isPreviewing = true
        let read = readSources(levels: key.levels)
        previewTask = Task.detached(priority: .userInitiated) { [weak self] in
            let sources = await read.value
            if Task.isCancelled { return }
            let groups = AdvancedCopyPlanner.plan(
                sources, levels: key.levels, splitEvents: key.splitEvents, gapMinutes: key.gap,
                dayFormat: key.dateFormat)
            let (result, mapping) = Self.previewFolders(groups, destination: destination)

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.shownPreview = key
                self.virtualFolders = result
                self.virtualFolderFileMapping = mapping
                self.isPreviewing = false
                Logger.shared.log(
                    "AdvancedCopyViewModel: Preview updated with \(mapping.count) destination folders.")
            }
        }
    }

    /// コピー先のツリーに出す予定のフォルダと、いちばん下のフォルダ → ファイルの対応。
    /// いちばん下のフォルダは、まだ無ければ灰色、既にあれば赤（`isConflict`）。途中の段は、まだ無ければ
    /// 灰色、既にあれば普通のフォルダとして出す（入れ子の予定を開いて見られるように、一覧に入れておく）。
    nonisolated static func previewFolders(
        _ groups: [(path: String, files: [FileItem])], destination: URL
    ) -> (folders: [FileItem], mapping: [URL: Set<String>]) {
        var mapping: [URL: Set<String>] = [:]
        var folders: [String: FileItem] = [:]
        func exists(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        for group in groups where !group.path.isEmpty {
            let leaf = destination.appendingPathComponent(group.path).standardizedFileURL
            mapping[leaf, default: []].formUnion(group.files.map(\.id))
            var item = FileItem(url: leaf, isDirectory: true, isAvailable: exists(leaf))
            item.isConflict = item.isAvailable
            folders[leaf.path] = item
            var parent = leaf.deletingLastPathComponent()
            while parent.path.count > destination.standardizedFileURL.path.count, folders[parent.path] == nil {
                folders[parent.path] = FileItem(url: parent, isDirectory: true, isAvailable: exists(parent))
                parent = parent.deletingLastPathComponent()
            }
        }
        return (folders.values.sorted { $0.url.path < $1.url.path }, mapping)
    }

    /// 一覧（`files`）が変わるたびに増える番号。
    private var filesSignature: Int = 0
    private var rootsGeneration = 0

    /// 根（ボリュームと標準のフォルダ）を読み直す。選んでいるフォルダが無くなっていれば（ディスクを外した
    /// など）選択を外し、選択が無ければ前回のフォルダに戻す。
    func loadRootFolders() async {
        rootsGeneration += 1
        let generation = rootsGeneration
        let provider = rootsProvider
        let oldSource = selectedSourceFolder
        let oldDestination = selectedDestinationFolder
        // 2.128 までは前回のコピー元が無いと「/」を選んで保存していた。ディスク全体を読むことになるので戻さない。
        let wantedSource = oldSource ?? savedFolder(Self.sourceDefaultsKey).flatMap { $0.path == "/" ? nil : $0 }
        let wantedDestination = oldDestination ?? savedFolder(Self.destinationDefaultsKey)
        let (roots, source, destination) = await Task.detached(priority: .userInitiated) {
            let roots = provider()
            return (roots, wantedSource.flatMap { Self.reachable($0, roots: roots) },
                    wantedDestination.flatMap { Self.reachable($0, roots: roots) })
        }.value
        // 後から始めた読み込みの方が新しい（抜き差しが続いたとき）。
        guard generation == rootsGeneration else { return }

        sourceRootFolders = roots
        destinationRootFolders = roots
        // 読んでいる間にユーザーが選び直していたら、そちらを残す。
        if selectedSourceFolder == oldSource, source != oldSource { selectedSourceFolder = source }
        if selectedDestinationFolder == oldDestination, destination != oldDestination {
            selectedDestinationFolder = destination
        }

        // 選んでいるフォルダまで祖先を開き、行を選んで見える位置へ出す。
        if let destination = selectedDestinationFolder {
            destinationTree.reveal(destination, expandingTarget: !virtualFolders.isEmpty)
        }
        if let source = selectedSourceFolder {
            sourceTree.reveal(source)
        }
    }

    /// 閉じたウインドウは再利用のため残るので、見えない間はカードを読み始めない（取り出しの邪魔にもなる）。
    private func volumesChanged() async {
        if let window, !window.isVisible, !window.isMiniaturized {
            needsRootsReload = true
        } else {
            await loadRootFolders()
        }
    }

    private func savedFolder(_ key: String) -> URL? {
        defaults.string(forKey: key).map { URL(fileURLWithPath: $0) }
    }

    /// 今あるフォルダなら `url`。外したボリュームのパスには触らない（応答が返らないことがあるため）。
    nonisolated private static func reachable(_ url: URL, roots: [FileItem]) -> URL? {
        let components = url.pathComponents
        if components.count > 2, components[1] == "Volumes",
           !roots.contains(where: { $0.url.path == "/Volumes/\(components[2])" }) { return nil }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            ? url : nil
    }

    /// 選んでいるコピー元の一覧を読む。前の読み込みは取り消す。
    private func loadFiles() {
        loadingTask?.cancel()
        loadingTask = nil
        cancelPreview()
        checkTask?.cancel()
        isCheckingExisting = false
        sourceRead?.task.cancel()
        sourceRead = nil
        files = []
        currentFileID = nil

        guard let url = selectedSourceFolder else {
            isListing = false
            selectedFileIDs = []
            updatePreview()
            return
        }

        isListing = true
        processingStage = "Listing Files..."
        let recursive = includeSubfolders
        loadingTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result {
                FileSortService.sortFiles(
                    try FileSystemService.shared.getFiles(in: url, recursive: recursive, fetchMetadata: false),
                    by: .name, ascending: true)
            }
            await MainActor.run { [weak self] in
                // 取り消された読み込みは途中までの一覧を返すので使わない。
                guard let self, !Task.isCancelled else { return }
                self.isListing = false
                switch result {
                case .success(let files):
                    self.files = files
                    // 読み込み直後は全件をコピーする。
                    self.selectedFileIDs = Set(files.map(\.id))
                case .failure(let error):
                    Logger.shared.log("Error loading files: \(error)")
                    self.selectedFileIDs = []
                    self.statusMessage = "Could not read the source folder: \(error.localizedDescription)"
                }
                self.updatePreview()
            }
        }
    }

    func performCopy() {
        guard let destURL = selectedDestinationFolder else {
            statusMessage = "Please select a destination folder."
            return
        }

        let filesToCopy = files.filter { selectedFileIDs.contains($0.id) }

        if filesToCopy.isEmpty {
            statusMessage = "No files selected."
            return
        }

        isCopying = true
        copyProgress = 0.0
        statusMessage = "Preparing to copy \(filesToCopy.count) items..."

        // Capture values for detached task
        let levels = self.activeFolderLevels
        let splitEvents = self.splitEvents
        let eventSplitGap = self.eventSplitGap
        let addToCatalog = self.addToCatalog
        let selectedCatalog = self.selectedCatalog
        let dayFormat = self.dateFormat

        Task.detached(priority: .userInitiated) {
            let total = Double(filesToCopy.count)
            var current = 0.0
            var copiedURLs: [URL] = []
            var lastUpdate = Date()

            // 振り分け（日付・カメラ・レンズ）に使う情報を読む。段が無ければ読まない。
            let events: [(path: String, files: [FileItem])]
            if levels.isEmpty {
                events = [("", filesToCopy)]
            } else {
                await MainActor.run { self.statusMessage = "Reading Metadata (\(filesToCopy.count))..." }
                let sources = await Self.planSources(filesToCopy, readsExif: true)
                events = AdvancedCopyPlanner.plan(
                    sources, levels: levels, splitEvents: splitEvents, gapMinutes: eventSplitGap,
                    dayFormat: dayFormat)
            }

            await MainActor.run { self.statusMessage = "Copying 0 of \(filesToCopy.count)..." }
            var skipped = 0
            var failures: [String] = []
            for event in events {
                let targetFolder =
                    event.path.isEmpty ? destURL : destURL.appendingPathComponent(event.path)
                do {
                    try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
                } catch {
                    // フォルダを作れなければ、その中に入れる全ファイルを失敗として数える。
                    failures += event.files.map { "\($0.url.lastPathComponent): \(error.localizedDescription)" }
                    current += Double(event.files.count)
                    continue
                }

                for group in AdvancedCopyPlanner.pairGroups(event.files.map(\.url)) {
                    for outcome in AdvancedCopyPlanner.copy(group: group, into: targetFolder) {
                        switch outcome {
                        case .copied(let url): copiedURLs.append(url)
                        case .alreadyPresent: skipped += 1
                        case .failed(let reason):
                            failures.append(reason)
                            Logger.shared.log("AdvancedCopy: copy failed: \(reason)")
                        }
                    }
                    current += Double(group.count)

                    // Throttle updates to avoid flooding Main Thread (max 10 updates/sec)
                    let now = Date()
                    if now.timeIntervalSince(lastUpdate) > 0.1 || current == total {
                        let progress = current / total
                        let done = Int(current)
                        await MainActor.run {
                            self.copyProgress = progress
                            self.statusMessage = "Copying \(done) of \(filesToCopy.count)..."
                        }
                        lastUpdate = now
                    }
                }
            }

            // Add to Catalog if requested
            var catalogError: String?
            if addToCatalog, let catalog = selectedCatalog, !copiedURLs.isEmpty {
                await MainActor.run { self.statusMessage = "Adding to Catalog..." }
                do {
                    _ = try await MediaRepository().importMediaItems(from: copiedURLs, to: catalog.objectID)
                } catch {
                    catalogError = error.localizedDescription
                    Logger.shared.log("AdvancedCopy: catalog import failed: \(error)")
                }
            }

            var summary = "Copy complete. \(copiedURLs.count) files copied."
            if skipped > 0 { summary += " \(skipped) already in the destination (skipped)." }
            let failureCount = failures.count
            let failureList = failures
            if failureCount > 0 { summary += " \(failureCount) FAILED — do not erase the card." }
            if let catalogError { summary += " Adding to the catalog failed: \(catalogError)" }
            let finalSummary = summary
            await MainActor.run {
                self.isCopying = false
                self.copyProgress = 1.0
                self.statusMessage = finalSummary
                Logger.shared.log("AdvancedCopyViewModel: \(finalSummary)")
                if failureCount > 0 || catalogError != nil {
                    self.presentCopyProblems(summary: finalSummary, failures: failureList)
                }

                // Refresh destination tree to show new folders
                if let dest = self.selectedDestinationFolder {
                    self.refreshDestinationTree(at: dest)
                    // Also trigger preview update to clear virtual folders that are now real
                    self.updatePreview()
                }

                // Notify main app to refresh
                NotificationCenter.default.post(name: .refreshAll, object: nil)
            }
        }
    }

    /// コピーできなかったファイルがあれば、必ず目に入るように知らせる（カードを消す前に気づけるように）。
    private func presentCopyProblems(summary: String, failures: [String]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "コピーできなかったファイルがあります"
        var text = summary
        if !failures.isEmpty {
            text += "\n\n" + failures.prefix(15).joined(separator: "\n")
            if failures.count > 15 { text += "\n…ほか \(failures.count - 15) 件" }
        }
        alert.informativeText = text
        alert.runModal()
    }

    private func refreshDestinationTree(at url: URL) {
        // 両方のフォルダツリー（とメイン画面）に、開いているノードを読み直させる。
        NotificationCenter.default.post(name: .refreshFileSystem, object: nil)

        // Also, we should probably clear the "virtualFolders" if they now exist,
        // so they don't show as conflicts immediately?
        // Or maybe the user WANTS to see them as conflicts if they try to copy again?
        // User said: "After copy... confirm creation... it remains grayed out".
        // This implies they want to see it as a normal folder.
        // If I return `nil` in updatePreview when it exists, it shows as Normal (Real).
        // If I return `isConflict`, it shows as Red.
        // I should probably switch back to `return nil` (Skip) if it exists,
        // BUT the user asked for "Red if exists" in the previous request.
        // "In copy mode, if the virtual folder... already exists... display in red."
        // So Red is correct.
        // The "Gray" means it didn't detect existence.
    }
    
    func createFolder(at parentURL: URL, name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileTransfer.isValidFolderName(name) else {
            statusMessage = "「\(name)」はフォルダ名に使えません。"
            return
        }
        let newURL = parentURL.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: newURL, withIntermediateDirectories: false)
            Logger.shared.log("AdvancedCopyViewModel: Created folder \(newURL.path)")
            
            // Post notification immediately to refresh tree
            NotificationCenter.default.post(name: .refreshFileSystem, object: nil)
            
            // Refresh folder tree in background
            Task {
                await loadRootFolders()
            }
            
            statusMessage = "Folder '\(name)' created successfully."
        } catch {
            Logger.shared.log("AdvancedCopyViewModel: Failed to create folder: \(error.localizedDescription)")
            statusMessage = "Failed to create folder: \(error.localizedDescription)"
        }
    }
}

extension Notification.Name {
    static let refreshFileSystem = Notification.Name("refreshFileSystem")
}
