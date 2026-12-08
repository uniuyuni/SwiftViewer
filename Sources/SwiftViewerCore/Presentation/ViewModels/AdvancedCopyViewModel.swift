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

    @Published var selectedSourceFolder: URL? {
        didSet {
            // Immediate feedback
            if let url = selectedSourceFolder {
                // Only load if changed
                if oldValue != url {
                    loadFiles(from: url)
                    UserDefaults.standard.set(url.path, forKey: "advancedCopySource")
                }
            } else {
                isLoading = false
            }
        }
    }
    @Published var includeSubfolders: Bool = true {
        didSet {
            // コピー元のツリーの件数に、下位フォルダを含めた件数も「12 (340)」のように出す。
            sourceTree.includesSubfolderCounts = includeSubfolders
            if let url = selectedSourceFolder {
                loadFiles(from: url)
            }
        }
    }

    // Files
    @Published var files: [FileItem] = [] {
        didSet {
            fileIDs = files.map(\.id)
            allFileIDs = Set(fileIDs)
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
    @Published var isLoading: Bool = false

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
                UserDefaults.standard.set(url.path, forKey: Self.destinationDefaultsKey)
            }
            updatePreview()
        }
    }
    /// 前回のコピー先。2.118 までは保存と読み出しのキーが食い違い（"advancedCopyDest" と
    /// "advancedCopyDestination"）、前回のコピー先が戻らなかった。保存されている方に揃える。
    static let destinationDefaultsKey = "advancedCopyDest"

    // View Settings
    @Published var thumbnailSize: CGFloat = 100.0

    @Published var virtualFolders: [FileItem] = [] {
        didSet {
            destinationTree.setVirtualFolders(virtualFolders)
            // 予定のフォルダ（日付フォルダ）が見えるよう、コピー先のフォルダを開いておく。
            if !virtualFolders.isEmpty, let destination = selectedDestinationFolder {
                destinationTree.reveal(destination, expandingTarget: true)
            }
        }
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
    @Published var selectedCatalog: Catalog? {
        didSet {
            if let url = selectedSourceFolder {
                loadFiles(from: url)
            }
        }
    }
    // Removed grayOutExisting in Round 5

    func unselectExistingFiles() {
        guard let dest = selectedDestinationFolder else { return }

        // This logic needs to mirror the preview logic to know where files *would* go
        // But for simplicity, if organizeByDate is OFF, we just check the root.
        // If organizeByDate is ON, it's complex because we need to calculate the destination path for each file.
        // For now, let's implement a robust check that uses the same logic as preview generation.

        isLoading = true
        processingStage = "Checking existing files..."

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }

            // Capture state
            let currentFiles = await self.files
            let currentSelection = await self.selectedFileIDs
            let organize = await self.organizeByDate
            let split = await self.splitEvents
            let gap = await self.eventSplitGap
            let format = await self.dateFormat

            var toDeselect: Set<String> = []

            // If NOT organizing, simple check
            if !organize {
                for file in currentFiles where currentSelection.contains(file.id) {
                    let destURL = dest.appendingPathComponent(file.url.lastPathComponent)
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        toDeselect.insert(file.id)
                    }
                }
            } else {
                // Complex check with dates
                // We reuse the logic from updatePreview essentially, but just for checking existence
                // 1. Get dates
                // ... (Simplified: just check if ANY file with same name exists in ANY subfolder? No, that's too aggressive)
                // We must calculate the exact path.

                // For the sake of the user request "Unselect existing files", we should probably rely on the "Conflict" status
                // that we already calculate in updatePreview?
                // Actually, updatePreview calculates `virtualFolders` with `isConflict`.
                // But it doesn't map back to individual files easily.

                // Let's do a best-effort check:
                // If we are organizing by date, we check if the file exists in the expected date folder.

                // ... Implementation detail: Re-calculating dates here is expensive.
                // Alternative: The user probably just wants to avoid duplicates.

                // Let's implement the full logic properly.

                // 1. Get dates (Batch)
                let imageFiles = currentFiles.filter {
                    let ext = $0.url.pathExtension.lowercased()
                    return FileConstants.allowedImageExtensions.contains(ext)
                }
                let imageURLs = imageFiles.map { $0.url }
                let exifData = await ExifReader.shared.readExifBatch(from: imageURLs)

                func getDate(for file: FileItem) -> Date? {
                    if let meta = exifData[file.url], let dt = meta.dateTimeOriginal { return dt }
                    return file.creationDate
                }

                let formatter = DateFormatter()
                formatter.dateFormat = format

                // Sort if splitting events
                var filesWithDates: [(FileItem, Date)] = []
                for file in currentFiles where currentSelection.contains(file.id) {
                    let date = getDate(for: file) ?? Date.distantPast
                    filesWithDates.append((file, date))
                }

                if split {
                    filesWithDates.sort { $0.1 < $1.1 }
                    var lastDate: Date?
                    var eventStart: Date?
                    var currentEventFiles: [FileItem] = []

                    // Helper to process event
                    func processEvent(start: Date?, files: [FileItem]) {
                        guard let start = start else { return }
                        formatter.dateFormat = "yyyy-MM-dd_HHmm"
                        let folderName = formatter.string(from: start)
                        let targetFolder = dest.appendingPathComponent(folderName)

                        for file in files {
                            let destFile = targetFolder.appendingPathComponent(
                                file.url.lastPathComponent)
                            if FileManager.default.fileExists(atPath: destFile.path) {
                                toDeselect.insert(file.id)
                            }
                        }
                    }

                    for (file, date) in filesWithDates {
                        if date == Date.distantPast { continue }
                        if let last = lastDate {
                            let diff = date.timeIntervalSince(last)
                            if diff > Double(gap * 60) {
                                processEvent(start: eventStart, files: currentEventFiles)
                                currentEventFiles = []
                                eventStart = date
                            }
                        } else {
                            eventStart = date
                        }
                        currentEventFiles.append(file)
                        lastDate = date
                    }
                    processEvent(start: eventStart, files: currentEventFiles)

                } else {
                    // Simple date grouping
                    for (file, date) in filesWithDates {
                        if date == Date.distantPast { continue }
                        let folderName = formatter.string(from: date)
                        let targetFolder = dest.appendingPathComponent(folderName)
                        let destFile = targetFolder.appendingPathComponent(
                            file.url.lastPathComponent)
                        if FileManager.default.fileExists(atPath: destFile.path) {
                            toDeselect.insert(file.id)
                        }
                    }
                }
            }

            let idsToDeselect = toDeselect // Capture as immutable
            await MainActor.run {
                self.selectedFileIDs.subtract(idsToDeselect)
                self.isLoading = false
                self.statusMessage = "Deselected \(idsToDeselect.count) existing files."
            }
        }
    }

    /// ⌘A：1件でもコピーから外れていれば全件をコピーに入れ、全件入っていれば全件外す。
    func selectAllFiles() {
        selectedFileIDs = selectedFileIDs.isSuperset(of: allFileIDs) ? [] : allFileIDs
    }

    @Published var organizeByDate: Bool = true
    @Published var splitEvents: Bool = false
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
    init(loadsFolders: Bool = true, defaults: UserDefaults = .standard) {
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
        if loadsFolders { refresh() }
    }

    deinit {
        if let refreshObserver { NotificationCenter.default.removeObserver(refreshObserver) }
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

    // Caching
    private var lastProcessedDestination: URL?
    private var lastProcessedOptions: String = ""  // Composite key of options that affect structure
    private var lastProcessedFilesSignature: Int = 0  // Bumped each time `files` is reloaded

    private var loadingTask: Task<Void, Never>?

    private var previewTask: Task<Void, Never>?

    func updatePreview(force: Bool = false) {
        guard let destination = selectedDestinationFolder else {
            virtualFolders = []
            virtualFolderFileMapping = [:]
            return
        }

        Logger.shared.log(
            "AdvancedCopyViewModel: updatePreview called. Files: \(files.count), Dest: \(destination.path)"
        )

        // Construct a unique key for the current options that affect folder structure
        let currentOptions = "\(organizeByDate)-\(splitEvents)-\(eventSplitGap)-\(dateFormat)"
        let currentSignature = filesSignature

        // Check cache (selection no longer affects the structure)
        if !force && destination == lastProcessedDestination
            && currentOptions == lastProcessedOptions
            && currentSignature == lastProcessedFilesSignature
        {
            Logger.shared.log("AdvancedCopyViewModel: Using cached preview.")
            return
        }

        guard organizeByDate, !files.isEmpty else {
            virtualFolders = []
            virtualFolderFileMapping = [:]
            self.lastProcessedDestination = destination
            self.lastProcessedOptions = currentOptions
            self.lastProcessedFilesSignature = currentSignature
            return
        }

        isLoading = true
        processingStage = "Generating Preview..."
        previewTask?.cancel()

        // Capture values to avoid data race
        let currentFiles = files
        let currentDateFormat = dateFormat
        let currentSplitEvents = splitEvents
        let currentGap = eventSplitGap

        previewTask = Task.detached(priority: .userInitiated) {
            if Task.isCancelled { return }

            let filesToProcess = currentFiles
            Logger.shared.log(
                "AdvancedCopyViewModel: Generating preview for \(filesToProcess.count) files.")

            if filesToProcess.isEmpty {
                await MainActor.run {
                    self.virtualFolders = []
                    self.virtualFolderFileMapping = [:]
                    self.isLoading = false
                }
                return
            }

            let formatter = DateFormatter()
            formatter.dateFormat = currentDateFormat

            func getDetachedDate(for url: URL) async -> Date? {
                if let date = await ExifReader.shared.readExif(from: url)?.dateTimeOriginal {
                    return date
                }
                return try? FileManager.default.attributesOfItem(atPath: url.path)[.creationDate]
                    as? Date
            }

            let imageFiles = filesToProcess.filter {
                let ext = $0.url.pathExtension.lowercased()
                return FileConstants.allowedImageExtensions.contains(ext)
            }

            // Optimization: If too many files, skip Exif for preview and use FileSystem date.
            let useFastPreview = filesToProcess.count > 1000
            if useFastPreview {
                Logger.shared.log(
                    "AdvancedCopyViewModel: Large dataset (\(filesToProcess.count) items). Using FileSystem dates for preview."
                )
            }

            var exifData: [URL: ExifMetadata] = [:]
            if !useFastPreview {
                let imageURLs = imageFiles.map { $0.url }
                if !imageURLs.isEmpty {
                    await MainActor.run {
                        self.processingStage = "Reading Metadata (\(imageURLs.count))..."
                    }
                    Logger.shared.log(
                        "AdvancedCopyViewModel: Batch reading Exif for \(imageURLs.count) files.")
                    exifData = await ExifReader.shared.readExifBatch(from: imageURLs)
                }
            }

            var filesWithDates: [(FileItem, Date)] = []
            for file in filesToProcess {
                if Task.isCancelled { return }
                var date: Date?
                if let meta = exifData[file.url], let dt = meta.dateTimeOriginal {
                    date = dt
                } else if let creation = file.creationDate {
                    date = creation
                } else {
                    date = await getDetachedDate(for: file.url)
                }
                filesWithDates.append((file, date ?? Date.distantPast))
            }

            // Group files by destination folder name
            var folderNameToFiles: [String: [FileItem]] = [:]

            if currentSplitEvents {
                let sortedFiles = filesWithDates.sorted { $0.1 < $1.1 }

                var eventStartDate: Date?
                var lastDate: Date?
                var currentEventFiles: [FileItem] = []

                func closeEvent() {
                    if let start = eventStartDate, !currentEventFiles.isEmpty {
                        formatter.dateFormat = "yyyy-MM-dd_HHmm"
                        let name = formatter.string(from: start)
                        folderNameToFiles[name, default: []].append(contentsOf: currentEventFiles)
                    }
                    currentEventFiles = []
                }

                for (file, date) in sortedFiles {
                    if Task.isCancelled { return }
                    if date == Date.distantPast { continue }

                    if let last = lastDate {
                        let gap = date.timeIntervalSince(last)
                        if gap > Double(currentGap * 60) {
                            closeEvent()
                            eventStartDate = date
                        }
                    } else {
                        eventStartDate = date
                    }
                    currentEventFiles.append(file)
                    lastDate = date
                }
                closeEvent()
            } else {
                for (file, date) in filesWithDates {
                    if Task.isCancelled { return }
                    if date != Date.distantPast {
                        let name = formatter.string(from: date)
                        folderNameToFiles[name, default: []].append(file)
                    }
                }
            }

            defer {
                Task { @MainActor in
                    if !Task.isCancelled {
                        self.isLoading = false
                    }
                }
            }

            if Task.isCancelled { return }

            Logger.shared.log("AdvancedCopyViewModel: Generated folder names: \(folderNameToFiles.keys)")

            // Build virtualFolders and the URL → file-IDs mapping in one pass.
            var createdFolders: [FileItem] = []
            var mapping: [URL: Set<String>] = [:]

            for (name, fileItems) in folderNameToFiles {
                if Task.isCancelled { return }
                let url = destination.appendingPathComponent(name).standardizedFileURL
                mapping[url] = Set(fileItems.map { $0.id })

                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                    var item = FileItem(url: url, isDirectory: true, isAvailable: true)
                    item.isConflict = true
                    createdFolders.append(item)
                } else {
                    createdFolders.append(FileItem(url: url, isDirectory: true, isAvailable: false))
                }
            }

            let result = createdFolders.sorted { $0.name < $1.name }

            await MainActor.run {
                guard !Task.isCancelled else { return }
                guard self.selectedDestinationFolder == destination else { return }

                self.virtualFolders = result
                self.virtualFolderFileMapping = mapping

                self.lastProcessedDestination = destination
                self.lastProcessedOptions = currentOptions
                self.lastProcessedFilesSignature = currentSignature
                let conflictCount = result.filter { $0.isConflict }.count
                Logger.shared.log(
                    "AdvancedCopyViewModel: Preview updated with \(result.count) virtual folders (\(conflictCount) conflicts)."
                )
            }
        }
    }

    private var filesSignature: Int = 0

    private func getDate(for url: URL) async -> Date? {
        if let date = await ExifReader.shared.readExif(from: url)?.dateTimeOriginal {
            return date
        }
        return try? FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date
    }

    private let fileSystemService = FileSystemService.shared

    func loadRootFolders() async {
        // Source: Volumes + Standard Folders
        // Disable file counting for performance (Round 9 fix)
        // FileSystemService methods are now nonisolated (synchronous)

        // Move to background to avoid blocking main thread
        let (sourceRoots, destRoots) = await Task.detached(priority: .userInitiated) {
            // getRootFolders now includes volumes, so we don't need to call getMountedVolumes separately
            let roots = FileSystemService.shared.getRootFolders(calculateCounts: false)
            return (roots, roots)
        }.value

        self.sourceRootFolders = sourceRoots
        self.destinationRootFolders = destRoots

        // Auto-select last mounted volume OR last used folder

        // Auto-select last mounted volume OR last used folder
        if let lastSource = UserDefaults.standard.string(forKey: "advancedCopySource") {
            let url = URL(fileURLWithPath: lastSource)

            // Validate if the path is on a currently mounted volume
            var isValid = false
            if url.path.hasPrefix("/Volumes/") {
                // Check if the volume root exists in our detected volumes
                // This prevents accessing stale/unmounted volumes which can hang or crash
                let volumeName = url.pathComponents.count > 2 ? url.pathComponents[2] : ""
                if !volumeName.isEmpty {
                    let volumeRoot = URL(fileURLWithPath: "/Volumes/\(volumeName)")
                    // sourceRoots contains volumes + standard folders.
                    // We can check if the volume root is in sourceRoots
                    if sourceRoots.contains(where: { $0.url.path == volumeRoot.path }) {
                        // Volume is mounted, now check if directory exists
                        var isDir: ObjCBool = false
                        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                            && isDir.boolValue
                        {
                            isValid = true
                        }
                    } else {
                        Logger.shared.log(
                            "Last source volume '/Volumes/\(volumeName)' is not mounted. Resetting to default."
                        )
                    }
                }
            } else {
                // Standard path (e.g. /Users/...)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    && isDir.boolValue
                {
                    isValid = true
                }
            }

            if isValid {
                self.selectedSourceFolder = url
            } else if let firstRoot = sourceRoots.first {
                self.selectedSourceFolder = firstRoot.url
            }
        } else if let firstRoot = sourceRoots.first {
            self.selectedSourceFolder = firstRoot.url
        }

        if let lastDest = UserDefaults.standard.string(forKey: Self.destinationDefaultsKey) {
            Logger.shared.log("AdvancedCopyViewModel: Loading last destination: \(lastDest)")
            let url = URL(fileURLWithPath: lastDest)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                && isDir.boolValue
            {
                self.selectedDestinationFolder = url
            } else {
                self.destinationRootFolders = destRoots
            }
        } else {
            self.destinationRootFolders = destRoots
        }

        if let lastSource = UserDefaults.standard.string(forKey: "advancedCopySource") {
            Logger.shared.log("AdvancedCopyViewModel: Loading last source: \(lastSource)")
        }

        // 選んでいるフォルダまで祖先を開き、行を選んで見える位置へ出す。
        if let dest = self.selectedDestinationFolder {
            destinationTree.reveal(dest, expandingTarget: !virtualFolders.isEmpty)
        }
        if let source = self.selectedSourceFolder {
            sourceTree.reveal(source)
        }
    }

    func loadFiles(from url: URL) {
        // Prevent redundant loading if already processing the same folder
        if isLoading && selectedSourceFolder == url {
            Logger.shared.log("AdvancedCopyViewModel: Already loading \(url.path), skipping.")
            return
        }

        // Cancel previous task
        loadingTask?.cancel()

        // Reset state immediately
        self.isLoading = true
        self.processingStage = "Listing Files..."
        self.files = []
        self.currentFileID = nil

        // Capture values to avoid accessing MainActor properties from detached task
        let recursive = self.includeSubfolders
        // let grayOut = self.grayOutExisting // Removed
        // let catalogID = self.selectedCatalog?.objectID // Unused

        Logger.shared.log("DEBUG: AdvancedCopy loadFiles from \(url.path)")
        loadingTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Background work
            if Task.isCancelled { return }

            do {
                // 1. Get Files (Slow I/O)
                // Use the captured 'recursive' value
                // FileSystemService methods are now nonisolated (synchronous)
                // Add timeout using Task.sleep
                let allFiles: [FileItem]

                allFiles = try await withThrowingTaskGroup(of: [FileItem].self) { group in
                    group.addTask {
                        // Skip metadata for performance
                        return try FileSystemService.shared.getFiles(
                            in: url, recursive: recursive, fetchMetadata: false)
                    }

                    group.addTask {
                        try await Task.sleep(nanoseconds: 10 * 1_000_000_000)  // 10 seconds timeout
                        Logger.shared.log("AdvancedCopyViewModel: loadFiles timed out.")
                        throw CancellationError()
                    }

                    guard let result = try await group.next() else { return [] }
                    group.cancelAll()
                    return result
                }

                if Task.isCancelled { return }

                // 2. Check duplicates (Core Data)
                // mediaFiles is now allFiles since filtering is done in getFiles
                let mediaFiles = allFiles

                let processedFiles: [FileItem]

                // 2. Check duplicates (Core Data) - Removed grayOut logic
                processedFiles = mediaFiles

                if Task.isCancelled { return }

                // 3. Sort
                let sortedFiles = FileSortService.sortFiles(
                    processedFiles, by: .name, ascending: true)

                // 4. Update UI
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    // Double check if we are still looking at the same folder
                    guard self.selectedSourceFolder == url else { return }

                    self.files = sortedFiles
                    self.currentFileID = nil
                    self.filesSignature &+= 1
                    // Auto-select all files by default
                    self.selectedFileIDs = Set(sortedFiles.map { $0.id })
                    self.isLoading = false

                    // Force preview update AFTER state is settled
                    // We dispatch this asynchronously to allow the current layout pass (grid update) to complete first
                    Task { @MainActor in
                        self.updatePreview(force: true)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    Logger.shared.log("Error loading files: \(error)")
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        self.isLoading = false
                    }
                }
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
        statusMessage = "Copying \(filesToCopy.count) items..."

        // Capture values for detached task
        let organizeByDate = self.organizeByDate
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

            // 1. Batch read Exif for ALL images to speed up date analysis
            let imageFiles = filesToCopy.filter {
                let ext = $0.url.pathExtension.lowercased()
                return FileConstants.allowedImageExtensions.contains(ext)
            }

            var exifData: [URL: ExifMetadata] = [:]
            if !imageFiles.isEmpty {
                await MainActor.run {
                    self.statusMessage = "Reading Metadata (\(imageFiles.count))..."
                }
                let imageURLs = imageFiles.map { $0.url }
                exifData = await ExifReader.shared.readExifBatch(from: imageURLs)
            }

            // 撮影日時（EXIF）→ ファイルの作成日時の順で使う。どちらも無ければ「日付不明」にまとめる。
            func getDate(for file: FileItem) -> Date? {
                if let date = exifData[file.url]?.dateTimeOriginal { return date }
                if let creation = file.creationDate { return creation }
                return try? FileManager.default.attributesOfItem(atPath: file.url.path)[.creationDate] as? Date
            }

            let events: [(folderName: String, files: [FileItem])]
            if organizeByDate {
                await MainActor.run { self.statusMessage = "Analyzing dates..." }
                events = AdvancedCopyPlanner.groups(
                    for: filesToCopy.map { ($0, getDate(for: $0)) }, splitEvents: splitEvents,
                    gapMinutes: eventSplitGap, dayFormat: dayFormat)
            } else {
                events = [("", filesToCopy)]
            }

            var skipped = 0
            var failures: [String] = []
            for event in events {
                let targetFolder =
                    event.folderName.isEmpty ? destURL : destURL.appendingPathComponent(event.folderName)
                do {
                    try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
                } catch {
                    // フォルダを作れなければ、その中に入れる全ファイルを失敗として数える。
                    failures += event.files.map { "\($0.url.lastPathComponent): \(error.localizedDescription)" }
                    current += Double(event.files.count)
                    continue
                }

                for file in event.files {
                    switch AdvancedCopyPlanner.copy(file.url, into: targetFolder) {
                    case .copied(let url): copiedURLs.append(url)
                    case .alreadyPresent: skipped += 1
                    case .failed(let reason):
                        failures.append(reason)
                        Logger.shared.log("AdvancedCopy: copy failed: \(reason)")
                    }
                    current += 1

                    // Throttle updates to avoid flooding Main Thread (max 10 updates/sec)
                    let now = Date()
                    if now.timeIntervalSince(lastUpdate) > 0.1 || current == total {
                        let progress = current / total
                        await MainActor.run { self.copyProgress = progress }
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
