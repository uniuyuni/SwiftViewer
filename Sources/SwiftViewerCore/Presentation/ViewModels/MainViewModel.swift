import Combine
import AppKit
@preconcurrency import CoreData
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    public static let refreshAll = Notification.Name("refreshAll")
}

@MainActor
public class MainViewModel: ObservableObject {
    @Published var currentFolder: FileItem?
    @Published var selectedCatalogFolder: FileItem? {
        didSet {
            if let url = selectedCatalogFolder?.url {
                UserDefaults.standard.set(url.path, forKey: "lastSelectedCatalogFolder")
            } else {
                UserDefaults.standard.removeObject(forKey: "lastSelectedCatalogFolder")
            }
        }
    }
    @Published var catalogs: [Catalog] = []

    @Published var fileItems: [FileItem] = []
    @Published var allFiles: [FileItem] = []  // Store all files in current folder/catalog before filtering
    @Published var selectedFiles: Set<FileItem> = [] {
        didSet {
            // 選択操作（selectFile）以外で選択が変わったら（全選択・フォルダ切り替えなど）、
            // それを確定済みの選択として、範囲選択の起点をカレントに合わせる。
            guard !isApplyingSelection else { return }
            selectionBase = selectedFiles
            selectionAnchor = currentFile
            selectionMode = .add
        }
    }

    /// 範囲選択（⇧）のモード。起点を選んだ（⌘で足した）なら追加、外したなら解除。
    enum SelectionMode { case add, remove }
    /// 選択操作の修飾。⇧と⌘が同時なら⇧を優先する。
    enum SelectionModifier {
        case none, extend, toggle

        init(_ flags: NSEvent.ModifierFlags) {
            if flags.contains(.shift) { self = .extend }
            else if flags.contains(.command) { self = .toggle }
            else { self = .none }
        }
    }
    /// 確定済みの選択（⇧の範囲を除いた部分）。
    private(set) var selectionBase: Set<FileItem> = []
    /// 範囲選択の起点。
    private(set) var selectionAnchor: FileItem?
    private(set) var selectionMode: SelectionMode = .add
    private var isApplyingSelection = false
    @Published var currentFile: FileItem? {  // The most recently selected item (for DetailView)
        didSet {
            if let url = currentFile?.url {
                UserDefaults.standard.set(url.path, forKey: "lastSelectedFile")
            }
        }
    }
    // thumbnailSize is declared later with default value logic
    /// サイドバーの表示状態。開閉のたびに ViewModel 全体の変更通知を出すと、サイドバーのツリーや
    /// 一覧など ViewModel を観測する全ビューが再評価されるため、別の小さなオブジェクトで通知する。
    let paneState = PaneLayoutState()
    var columnVisibility: NavigationSplitViewVisibility {
        get { paneState.columnVisibility }
        set { paneState.columnVisibility = newValue }
    }
    private let fileSystemService = FileSystemService.shared
    private var cancellables = Set<AnyCancellable>()

    @Published var rootFolders: [FileItem] = []

    enum AppMode {
        case folders
        case catalog
    }

    @Published var appMode: AppMode = .folders
    @Published var currentCatalog: Catalog?
    
    let previewZoom = PreviewZoomReadout()
    let previewCursor = PreviewCursorReadout()
    
    /// 画像切り替え時に維持するズーム状態（nil = Fit表示）
    /// - persistedZoomScale: 画像の表示スケール（1.0=等倍、nil=fit）
    /// - persistedZoomCenterNormalized: 表示中心（画像座標の正規化 0.0〜1.0）。nil の場合は中央(0.5,0.5)扱い。
    var persistedZoomScale: CGFloat?
    var persistedZoomCenterNormalized: CGPoint?
    
    @Published var filterCriteria = FilterCriteria() {
        didSet {
            guard filterCriteria != oldValue else { return }
            saveFilterCriteria()
            var previous = oldValue
            previous.visibleColumns = filterCriteria.visibleColumns
            if previous != filterCriteria, !isFilterDisabled {
                applyFilter()
            }
        }
    }
    @Published var isFilterDisabled: Bool = false {
        didSet {
            if oldValue != isFilterDisabled { applyFilter() }
        }
    }
    @Published var collections: [Collection] = []
    @Published var currentCollection: Collection?

    // Metadata Cache for Locations mode
    @Published public var metadataCache: [URL: ExifMetadata] = [:]
    @Published public var isLoadingMetadata: Bool = false
    @Published public var isLoading: Bool = false
    private var metadataTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?

    // Inspector State
    @Published var isInspectorVisible: Bool = false {
        didSet {
            UserDefaults.standard.set(isInspectorVisible, forKey: "isInspectorVisible")
        }
    }

    @Published var isExifToolAvailable: Bool = false

    // Auto-scroll control
    var isAutoScrollEnabled: Bool = true
    
    // Full Screen State
    @Published var isFullScreen: Bool = false {
        didSet {
            // When entering full screen, ensure preview is visible
            if isFullScreen {
                isPreviewVisible = true
            }
        }
    }
    
    func toggleFullScreen() {
        if isFullScreen {
            exitFullScreen()
        } else {
            // Only enter full screen if we have a file or selection
            if currentFile != nil || !selectedFiles.isEmpty {
                isFullScreen = true
            }
        }
    }
    
    func exitFullScreen() {
        isFullScreen = false
    }

    // Sub View Window
    var subWindow: NSWindow?
    
    func toggleSubView() {
        // If window exists, close it
        if let existing = subWindow {
            existing.close()
            subWindow = nil
            return
        }
        
        // Check for multiple screens
        let screens = NSScreen.screens
        guard screens.count > 1 else {
            // Optional: Show alert or log
            Logger.shared.log("Sub View requires multiple displays.")
            return
        }
        
        // Determine target screen (screen that doesn't have the main window)
        // Default to the second screen if logic fails
        let currentScreen = NSApp.keyWindow?.screen ?? screens.first
        let targetScreen = screens.first(where: { $0 != currentScreen }) ?? screens.last
        
        guard let target = targetScreen else { return }
        
        // Create Window
        let newWindow = NSWindow(
            contentRect: target.frame,
            styleMask: [.borderless], // Full screen feel
            backing: .buffered,
            defer: false
        )
        
        // Set Content
        let hostingController = NSHostingController(rootView: SubPreviewView(viewModel: self))
        newWindow.contentViewController = hostingController
        
        newWindow.level = .normal
        newWindow.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces] // Allow showing on top/spaces
        newWindow.isReleasedWhenClosed = false // We manage lifecycle
        newWindow.displaysWhenScreenProfileChanges = true // 表示プロファイル変更時に再描画
        
        newWindow.setFrame(target.frame, display: true)
        newWindow.makeKeyAndOrderFront(nil)
        
        self.subWindow = newWindow
    }

    /// サイドバーの表示・非表示を切り替える（アニメーションは分割ビュー側が行う）。
    func toggleSidebar() {
        columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
    }

    func toggleInspector() {
        isInspectorVisible.toggle()
    }

    // thumbnailSize is declared at the top

    private var mediaRepository: MediaRepositoryProtocol
    private var collectionRepository: CollectionRepositoryProtocol
    private let persistenceController: PersistenceController

    public init(
        mediaRepository: MediaRepositoryProtocol? = nil,
        collectionRepository: CollectionRepositoryProtocol? = nil,
        persistenceController: PersistenceController = .shared,
        inMemory: Bool = false
    ) {
        self.persistenceController = persistenceController
        self.mediaRepository =
            mediaRepository ?? MediaRepository(context: persistenceController.container.viewContext)
        self.collectionRepository =
            collectionRepository
            ?? CollectionRepository(context: persistenceController.container.viewContext)
        // rootFolders loaded in loadRootFolders()

        // Skip ExifTool check in tests to prevent Process execution crashes
        let isTesting =
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || inMemory

        if !isTesting {
            self.isExifToolAvailable = MetadataService.shared.isExifToolAvailable()
        }

        loadSettings()
    }

    func loadSettings() {
        // Skip in tests
        let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if isTesting { return }

        // Load default sort order
        if let savedSort = UserDefaults.standard.string(forKey: "defaultSortOrder"),
            let order = SortOption(rawValue: savedSort)
        {
            self.sortOption = order
        }

        // Load default thumbnail size
        let savedSize = UserDefaults.standard.double(forKey: "defaultThumbnailSize")
        if savedSize > 0 {
            self.thumbnailSize = savedSize
        }

        // Load inspector visibility
        self.isInspectorVisible = UserDefaults.standard.bool(forKey: "isInspectorVisible")

        // Load column visibility
        // Sync column visibility based on inspector visibility
        if self.isInspectorVisible {
            self.columnVisibility = .all
        } else {
            self.columnVisibility = .doubleColumn
        }

        // Load filters
        // Load filters
        loadFilterCriteria()

        loadExpandedFolders()
        loadExpandedCatalogFolders()
        loadSavedPhotosLibraries()

        setupNotifications()
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleAppDidBecomeActive()
            }
        }

        NotificationCenter.default.addObserver(forName: .refreshAll, object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main
        ) { [weak self] notification in
            Logger.shared.log("Device mounted: \(notification.userInfo ?? [:])")
            Task { @MainActor in
                // Delay to ensure volume is ready
                try? await Task.sleep(nanoseconds: 1_000_000_000)  // 1.0s
                await self?.loadRootFolders()
                // Resume thumbnail generation if needed
                self?.checkForMetadataMismatches()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main
        ) { [weak self] notification in
            Logger.shared.log("Device unmounted: \(notification.userInfo ?? [:])")
            Task { @MainActor in
                await self?.loadRootFolders()
                self?.refreshFolders()  // Check if current folder is valid
            }
        }

        // Setup thumbnailSize persistence
        $thumbnailSize
            .dropFirst()  // Skip initial value
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { size in
                UserDefaults.standard.set(size, forKey: "defaultThumbnailSize")
            }
            .store(in: &cancellables)

        // Listen for core data stack changes
        NotificationCenter.default.publisher(for: .coreDataStackChanged)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleCoreDataStackChange()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .requestNewCatalog)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.createNewCatalog() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .requestOpenCatalog)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.openCatalog() }
            .store(in: &cancellables)
    }

    private func handleCoreDataStackChange() {
        let wasViewingCatalog = appMode == .catalog && selectedPhotosGroupID == nil
        cancelFolderWork()
        currentCatalog = nil
        catalogs = []
        allMediaItems = []
        collections = []
        currentCollection = nil
        selectedCatalogFolder = nil

        let context = persistenceController.container.viewContext
        mediaRepository = MediaRepository(context: context)
        collectionRepository = CollectionRepository(context: context)
        loadCatalogs()
        loadSavedPhotosLibraries()

        if wasViewingCatalog || UserDefaults.standard.string(forKey: "defaultAppMode") == "catalogs" {
            fileItems = []
            metadataCache = [:]
            if let first = catalogs.first { selectCatalog(first) }
        } else if let folder = currentFolder {
            loadFiles(in: folder)
        }
    }

    func createNewCatalog() {
        let panel = NSSavePanel()
        panel.title = "Create New Catalog"
        if let type = UTType(filenameExtension: "svdata") {
            panel.allowedContentTypes = [type]
        }
        panel.nameFieldStringValue = "New Catalog"

        if panel.runModal() == .OK, let url = panel.url {
            CatalogService.shared.createCatalog(at: url)
            NotificationCenter.default.post(name: .requestPresentCatalogManager, object: nil)
        }
    }

    func openCatalog() {
        let panel = NSOpenPanel()
        panel.title = "Open Catalog"
        panel.allowedContentTypes = [.folder, UTType(filenameExtension: "svdata")].compactMap { $0 }
        panel.canChooseDirectories = true
        panel.canChooseFiles = true

        if panel.runModal() == .OK, let url = panel.url {
            Task { @MainActor in
                do {
                    try await CatalogService.shared.openCatalogSafely(at: url)
                    NotificationCenter.default.post(
                        name: .requestPresentCatalogManager,
                        object: nil
                    )
                } catch {
                    // Message must be English (User Request)
                    let alert = NSAlert()
                    alert.alertStyle = .critical
                    alert.messageText = "Cannot Open Catalog"
                    alert.informativeText =
                        "This catalog package appears to be corrupted or incompatible and cannot be opened.\n\nPlease choose another catalog."
                    alert.addButton(withTitle: "OK")
                    alert.runModal()
                }
            }
        }
    }

    func loadCatalogs() {
        let request: NSFetchRequest<Catalog> = Catalog.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(keyPath: \Catalog.name, ascending: true)]

        do {
            catalogs = try persistenceController.container.viewContext.fetch(request)
        } catch {
            print("Failed to load catalogs: \(error)")
        }
    }

    func selectCatalog(_ catalog: Catalog) {
        openCatalog(catalog)
    }

    func closeFolder() {
        guard currentFolder != nil else { return }
        cancelFolderWork()
        currentFolder = nil
        selectedFiles = []
        currentFile = nil
        allFiles = []
        fileItems = []
        metadataCache = [:]
    }

    func refreshFolders() {
        // Refresh current folder contents
        if let folder = currentFolder {
            if FileManager.default.fileExists(atPath: folder.url.path) {
                loadFiles(in: folder)
            } else {
                // Folder deleted externally?
                // Navigate up or clear
                closeFolder()
            }
        }

        // Refresh roots (if they are system folders, they might not change, but mounted volumes might)
        // Also refresh expanded folders?
        // We can't easily refresh all expanded folders without traversing.
        // But we can trigger a view update.
        // But we can trigger a view update.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)  // 0.2s delay for FS update
            self.fileSystemRefreshID = UUID()
        }

        // Also reload root folders to update their counts
        Task {
            await loadRootFolders()
        }
    }

    func refreshAll() {
        Task { @MainActor in
            // Refresh based on current mode
            if selectedPhotosGroupID != nil {
                // Photos Mode
                // Reload metadata for current items
                await loadMetadataForCurrentFolder()
                print("Refreshed Photos View metadata.")
            } else if appMode == .catalog {
                // Refresh Catalog
                if let catalog = currentCatalog {
                    loadMediaItems(from: catalog)
                    loadCollections(for: catalog)
                }
            } else {
                // Folder Mode
                refreshFolders()
            }

            // Clear caches
            ImageCacheService.shared.clearCache()

            print("Refreshed all views.")
        }
    }

    private func handleAppDidBecomeActive() {
        Logger.shared.log("App became active.")
        // Do not rebuild fileItems / allMediaItems here: doing so destroys the
        // user's grid selection (selectedFiles holds FileItem values that no
        // longer equal the freshly-rebuilt ones) and visually resets the filter
        // bar (populateMetadataCache rebuilds the available-options sets).
        // External file system changes are observed by FileSystemMonitor, so a
        // window-activation refresh is not required.
        guard !isLoading, !isLoadingMetadata,
              currentFolder != nil || selectedPhotosGroupID != nil else { return }
        startMetadataLoad(for: allFiles)
    }

    private func saveCurrentCatalogID() {
        if let id = currentCatalog?.id {
            UserDefaults.standard.set(id.uuidString, forKey: "lastUsedCatalogID")
        } else {
            UserDefaults.standard.removeObject(forKey: "lastUsedCatalogID")
        }
    }

    private func loadCurrentCatalogID() {
        guard let idString = UserDefaults.standard.string(forKey: "lastUsedCatalogID"),
            let uuid = UUID(uuidString: idString)
        else { return }

        // Fetch catalog by ID
        // We need a repository method for this, or just fetch all and find.
        // Since we don't have getCatalog(id) exposed easily, let's just fetch all for now.
        // Ideally we should add getCatalog(id) to repository.
        // For now, let's try to fetch all and find it.
        do {
            let catalogs = try collectionRepository.getAllCatalogs()
            if let catalog = catalogs.first(where: { $0.id == uuid }) {
                // Load catalog context without forcing mode switch
                currentCatalog = catalog
                loadCollections(for: catalog)

                // Only switch mode if default is catalog
                if UserDefaults.standard.string(forKey: "defaultAppMode") == "catalogs" {
                    openCatalog(catalog)
                }
            }
        } catch {
            print("Failed to load last used catalog: \(error)")
        }
    }

    @Published var sortOption: SortOption = .name
    @Published var isSortAscending: Bool = true

    public enum SortOption: String, CaseIterable, Identifiable, Sendable {
        case name = "Name"
        case date = "Date"
        case size = "Size"
        case exifDate = "EXIF Date"
        case rating = "Rating"
        case favorite = "Favorite"
        case flag = "Flag"
        case colorLabel = "Color Label"

        public var id: String { rawValue }
    }

    @Published var fileSystemRefreshID = UUID()

    public func openFolder(_ folder: FileItem) {
        cancelFolderWork()
        allFiles = []
        fileItems = []
        metadataCache = [:]
        appMode = .folders
        currentFolder = folder

        // Save to UserDefaults
        UserDefaults.standard.set(folder.url.path, forKey: "lastOpenedFolder")

        // currentCatalog = nil // Keep catalog selected in sidebar as requested
        currentCollection = nil
        selectedPhotosGroupID = nil  // Clear Photos selection
        selectedCatalogFolder = nil  // Clear Catalog folder selection
        selectedFiles.removeAll()
        currentFile = nil
        // Reset filters as requested by user
        // Reset filters (Partial: Clear values, keep layout)
        filterCriteria.resetSelections()
        isFilterDisabled = false

        // Suspend thumbnail generation to prioritize UI/DB for folder loading
        ThumbnailGenerationService.shared.suspend()

        loadFiles(in: folder)

        // Resume after a short delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            ThumbnailGenerationService.shared.resume()
        }
    }

    public func openCatalog(_ catalog: Catalog) {
        // Clear cache from previous catalog/folder to free memory
        ImageCacheService.shared.clearCache()

        // Cancel any running thumbnail generation to prevent freezing/contention
        ThumbnailGenerationService.shared.cancelAll()

        cancelFolderWork()

        appMode = .catalog
        currentCatalog = catalog
        allMediaItems = []
        saveCurrentCatalogID()  // Save selection
        currentFolder = nil  // Clear folder
        currentCollection = nil
        selectedFiles.removeAll()
        currentFile = nil
        selectedPhotosGroupID = nil
        selectedCatalogFolder = nil
        // Reset filters
        // Reset filters (Partial: Clear values, keep layout)
        filterCriteria.resetSelections()
        isFilterDisabled = false

        loadCollections(for: catalog)
        loadMediaItems(from: catalog)
    }

    func selectCatalogFolder(_ url: URL?) {
        cancelFolderWork()
        appMode = .catalog
        currentFolder = nil
        currentCollection = nil  // Clear collection selection
        selectedPhotosGroupID = nil  // Clear Photos selection
        if let url = url {
            selectedCatalogFolder = FileItem(url: url, isDirectory: true)
        } else {
            selectedCatalogFolder = nil
        }
        // Reset filters when changing folder in catalog
        // Reset filters (Partial: Clear values, keep layout)
        filterCriteria.resetSelections()
        isFilterDisabled = false

        // Apply filter immediately to show items in selected folder
        applyFilter()
    }

    // ...

    func importFolderToCatalog(url: URL) {
        startCatalogImport(urls: [url])
    }

    private func startCatalogImport(urls: [URL], fromLightroom: Bool = false) {
        guard let catalog = currentCatalog, importTask == nil, !isSyncingCatalog, !urls.isEmpty else { return }
        let catalogID = catalog.objectID
        let repository = mediaRepository
        let requestID = UUID()
        importRequestID = requestID
        importsLightroomPreviews = fromLightroom
        pendingImports = urls
        importProgress = 0
        importStatusMessage = "取り込み中"
        isImporting = true
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }

        importTask = Task { [weak self] in
            defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
            guard let self else { return }
            defer {
                pendingImports = []
                isImporting = false
                importTask = nil
                importRequestID = nil
                importsLightroomPreviews = false
            }
            let updateProgress: @Sendable (Double) -> Void = { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.importRequestID == requestID else { return }
                    self.importProgress = max(self.importProgress, min(progress, 1))
                    if progress >= 1 {
                        self.importStatusMessage = "一覧を更新中"
                    } else if progress >= 0.8 {
                        self.importStatusMessage = fromLightroom ? "オフラインプレビューを作成中" : "カタログを保存中"
                    } else if progress >= 0.1 {
                        self.importStatusMessage = "メタデータを読み込み中"
                    }
                }
            }

            do {
                let ids: [NSManagedObjectID]
                let previews: LightroomOfflinePreviewImport.Report?
                if fromLightroom {
                    guard let migrationRepository = repository as? MediaRepository else {
                        throw LightroomCatalogExport.ImportError.invalid("このカタログでは Lightroom からの取り込みを利用できません。")
                    }
                    let result = try await migrationRepository.importLightroomCatalog(
                        at: urls[0], to: catalogID, progress: updateProgress)
                    ids = result.itemIDs
                    previews = result.previews
                } else {
                    ids = try await repository.importMediaItems(from: urls, to: catalogID, progress: updateProgress)
                    previews = nil
                }

                if appMode == .catalog, currentCatalog?.objectID == catalogID {
                    if Task.isCancelled {
                        await Task { await self.refreshCatalogAfterImport(catalogID) }.value
                    } else {
                        await refreshCatalogAfterImport(catalogID)
                    }
                    if let active = currentCatalog, active.objectID == catalogID {
                        if fromLightroom { loadCollections(for: active) }
                        if previews == nil { ThumbnailGenerationService.shared.enqueue(items: ids) }
                    }
                } else if let folder = currentFolder, urls.contains(folder.url) {
                    loadFiles(in: folder)
                }
                if Task.isCancelled, previews != nil {
                    importStatusMessage = "プレビュー作成を中止しました。同じ JSON を取り込むと再開できます。"
                } else {
                    importProgress = 1
                    importStatusMessage = "取り込みが完了しました"
                    if let previews, previews.missing > 0 || previews.failed > 0 {
                        importStatusMessage = "取り込み完了（プレビューなし \(previews.missing) 件、保存失敗 \(previews.failed) 件）"
                        if let error = previews.firstError { Logger.shared.log("オフラインプレビューの保存に失敗: \(error)") }
                    }
                }
            } catch is CancellationError {
                importStatusMessage = "取り込みを中止しました"
            } catch {
                importStatusMessage = "取り込みに失敗しました"
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    private var importRequestID: UUID?
    private var importsLightroomPreviews = false

    var canCancelCatalogImport: Bool {
        importProgress < (importsLightroomPreviews ? 1 : 0.95)
    }

    func cancelCatalogImport() {
        guard canCancelCatalogImport else { return }
        importTask?.cancel()
    }

    func presentImportDialog() {
        guard currentCatalog != nil, !isImporting else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "取り込む"
        panel.message = "カタログに取り込むフォルダを選択してください"

        panel.begin { [weak self] response in
            guard response == .OK else { return }
            self?.startCatalogImport(urls: panel.urls)
        }
    }

    func presentLightroomImportDialog() {
        guard currentCatalog != nil, !isImporting else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "取り込む"
        panel.message = "Lightroom Classic で書き出した SwiftViewer 用 JSON を選択してください"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.startCatalogImport(urls: [url], fromLightroom: true)
        }
    }

    func renameFolder(url: URL, newName: String) {
        let newURL = url.deletingLastPathComponent().appendingPathComponent(newName)

        // 1. Rename on Disk
        do {
            try FileManager.default.moveItem(at: url, to: newURL)
        } catch {
            Logger.shared.log("Failed to rename folder: \(error)")
            return
        }

        // 2. Update Catalog (if applicable)
        Task {
            await updateCatalogPaths(from: url, to: newURL)
            await MainActor.run {
                // Refresh
                self.fileSystemRefreshID = UUID()

                // Update current folder if needed
                if self.appMode == .folders {
                    if let current = self.currentFolder, current.url == url {
                        self.openFolder(FileItem(url: newURL, isDirectory: true))
                    } else if let current = self.currentFolder,
                        current.url == url.deletingLastPathComponent()
                    {
                        // If we renamed a sibling/child in current folder, reload
                        self.loadFiles(in: current)
                    }
                }

                // Refresh roots
                let roots = FileSystemService.shared.getRootFolders()
                self.rootFolders = roots
            }
        }
    }

    func renameCatalog(_ catalog: Catalog, newName: String) {
        guard let context = catalog.managedObjectContext else { return }
        context.perform {
            catalog.name = newName
            try? context.save()
            Task { @MainActor in
                self.objectWillChange.send()
            }
        }
    }

    func openCollection(_ collection: Collection) {
        cancelFolderWork()
        currentFolder = nil
        selectedPhotosGroupID = nil
        appMode = .catalog
        currentCollection = collection
        selectedFiles.removeAll()
        currentFile = nil
        // filterCriteria = FilterCriteria() // Reset filters
        applyFilter()
    }

    func createCollection(name: String) {
        // Fallback: If no current catalog, try to use the first available one
        var catalog = currentCatalog
        if catalog == nil {
            // Try to fetch first catalog
            let request: NSFetchRequest<Catalog> = Catalog.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
            request.fetchLimit = 1
            if let first = try? persistenceController.container.viewContext.fetch(request).first {
                catalog = first
                Logger.shared.log(
                    "Warning: No current catalog, using first available: \(first.name ?? "nil")")
            }
        }

        guard let targetCatalog = catalog else {
            Logger.shared.log("Error: No catalog available for createCollection")
            return
        }

        let catalogID = targetCatalog.objectID

        // Use background context to avoid blocking Main Thread
        persistenceController.container.performBackgroundTask { context in
            context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

            do {
                guard let bgCatalog = try context.existingObject(with: catalogID) as? Catalog else {
                    Logger.shared.log("Error: Catalog not found in background context")
                    return
                }

                Logger.shared.log(
                    "Creating collection: \(name) in catalog: \(bgCatalog.name ?? "nil")")

                let collection = Collection(context: context)
                collection.id = UUID()
                collection.name = name
                collection.type = "regular"
                collection.catalog = bgCatalog

                try context.save()
                Logger.shared.log("Collection created successfully in background")

                Task {
                    await MainActor.run {
                        // Force refresh on Main Thread
                        // We need to fetch the new collection or just reload all
                        if let mainCatalog = try? self.persistenceController.container.viewContext
                            .existingObject(with: catalogID) as? Catalog
                        {
                            self.loadCollections(for: mainCatalog)
                            self.objectWillChange.send()
                        }
                    }
                }
            } catch {
                Logger.shared.log("Failed to create collection: \(error)")
            }
        }
    }

    func renameCollection(_ collection: Collection, newName: String) {
        guard let catalog = currentCatalog else { return }
        do {
            try collectionRepository.renameCollection(collection, to: newName)
            loadCollections(for: catalog)
        } catch {
            print("Failed to rename collection: \(error)")
        }
    }

    func addToCollection(_ items: [FileItem], collection: Collection) {
        // Photos Library のアイテムはカタログ未登録のため、コレクション追加は不可
        if isPhotosMode {
            return
        }
        let paths = items.map { $0.url.path }
        let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "originalPath IN %@", paths)

        do {
            let mediaItems = try persistenceController.container.viewContext.fetch(request)
            try collectionRepository.addMediaItems(mediaItems, to: collection)
        } catch {
            print("Failed to add to collection: \(error)")
        }
    }

    func deleteCollection(_ collection: Collection) {
        guard let catalog = currentCatalog else { return }
        do {
            try collectionRepository.deleteCollection(collection)
            loadCollections(for: catalog)
            if currentCollection == collection {
                currentCollection = nil
                fileItems = []
            }
        } catch {
            print("Failed to delete collection: \(error)")
        }
    }

    func removeFromCollection(_ items: [FileItem], collection: Collection) {
        let paths = items.map { $0.url.path }
        let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "originalPath IN %@", paths)

        do {
            let mediaItems = try persistenceController.container.viewContext.fetch(request)
            try collectionRepository.removeMediaItems(mediaItems, from: collection)

            // Refresh view if currently viewing this collection
            if currentCollection == collection {
                openCollection(collection)
            }
        } catch {
            print("Failed to remove from collection: \(error)")
        }
    }

    func clearThumbnailCache() {
        ThumbnailCacheService.shared.clearCache()
        ImageCacheService.shared.clearCache()
        // Force refresh of current view?
        // If we are in grid view, we might need to trigger a redraw.
        // But AsyncThumbnailView uses .task(id: url), so if we change ID or something...
        // Or just let the user scroll or restart app.
        // User asked to "fix" it.
        // Maybe we should clear cache on startup or when requested?
        // Let's just expose this.
    }

    func deleteSelectedFiles() {
        let itemsToDelete = selectedFiles
        for item in itemsToDelete {
            deleteFile(item)
        }
        selectedFiles.removeAll()
        currentFile = nil
    }

    func deleteFile(_ item: FileItem) {
        do {
            if appMode == .catalog || currentCollection != nil {
                guard let catalog = currentCollection?.catalog ?? currentCatalog else { return }
                let context = persistenceController.container.viewContext
                let request = MediaItem.fetchRequest()
                if let uuid = item.uuid {
                    request.predicate = NSPredicate(format: "catalog == %@ AND id == %@", catalog, uuid as CVarArg)
                } else {
                    request.predicate = NSPredicate(format: "catalog == %@ AND originalPath == %@", catalog, item.url.path)
                }
                guard let media = try context.fetch(request).first else { return }
                let uuid = media.id
                let id = media.objectID
                context.delete(media)
                do {
                    try context.save()
                } catch {
                    context.rollback()
                    throw error
                }
                ThumbnailGenerationService.shared.cancelGeneration(for: [id])
                if let uuid { ThumbnailCacheService.shared.deleteThumbnail(for: uuid) }
                allMediaItems.removeAll { $0.objectID == id }
                applyFilter()
            } else {
                // Folder mode: Delete from disk
                try FileOperationService.shared.deleteFile(at: item.url)
                // Remove from list
                if let index = fileItems.firstIndex(where: { $0.id == item.id }) {
                    fileItems.remove(at: index)
                }

                // Also remove from Core Data if it's a MediaItem (optional, but good for consistency)
                let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                request.predicate = NSPredicate(format: "originalPath == %@", item.url.path)
                if let mediaItem = try? persistenceController.container.viewContext.fetch(request)
                    .first
                {
                    persistenceController.container.viewContext.delete(mediaItem)
                }
                try? persistenceController.container.viewContext.save()
            }

        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func loadCollections(for catalog: Catalog) {
        do {
            collections = try collectionRepository.getCollections(in: catalog)
        } catch {
            print("Failed to load collections: \(error)")
            collections = []
        }
    }

    func applyFilter() {
        if let collection = currentCollection, selectedPhotosGroupID == nil {
            let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
            request.predicate = NSPredicate(format: "collections CONTAINS %@", collection)
            request.relationshipKeyPathsForPrefetching = ["exifData"]
            let items = (try? persistenceController.container.viewContext.fetch(request)) ?? []
            applyCatalogFilter(to: items)
        } else if appMode == .catalog, selectedPhotosGroupID == nil, currentCatalog != nil {
            let items: [MediaItem]
            if let folder = selectedCatalogFolder {
                items = allMediaItems.filter {
                    guard let path = $0.originalPath else { return false }
                    return URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL
                        == folder.url.standardizedFileURL
                }
            } else {
                items = allMediaItems
            }
            applyCatalogFilter(to: items)
        } else {
            fileItems = sortItems(isFilterDisabled ? allFiles : filterFileItems(allFiles))
        }

        reconcileCatalogSelection()
    }

    private func reconcileCatalogSelection() {
        guard !selectedFiles.isEmpty || currentFile != nil else { return }
        let selectionIDs = Set(selectedFiles.map(\.id))
        let newSelection = Set(fileItems.filter { selectionIDs.contains($0.id) })
        if selectedFiles != newSelection {
            selectedFiles = newSelection
        }
        if let current = currentFile {
            let visible = fileItems.first { $0.id == current.id } ?? fileItems.first { newSelection.contains($0) }
            if visible != current { currentFile = visible }
        }
    }

    private func applyCatalogFilter(to items: [MediaItem]) {
        let (files, cache) = Self.catalogFilesAndMetadata(from: items)
        metadataCache = cache
        fileItems = sortItems(isFilterDisabled ? files : filterFileItems(files))
    }

    nonisolated private static func catalogFilesAndMetadata(
        from items: [MediaItem]
    ) -> ([FileItem], [URL: ExifMetadata]) {
        var files: [FileItem] = []
        var cache: [URL: ExifMetadata] = [:]
        files.reserveCapacity(items.count)
        cache.reserveCapacity(items.count)
        for item in items {
            guard let path = item.originalPath else { continue }
            let file = FileItem(
                url: URL(fileURLWithPath: path), isDirectory: false, isAvailable: item.fileExists,
                uuid: item.id, colorLabel: item.colorLabel, isFavorite: item.isFavorite,
                flagStatus: item.flagStatus, creationDate: item.captureDate,
                modificationDate: item.modifiedDate, fileSize: item.fileSize,
                orientation: item.orientation == 0 ? nil : Int(item.orientation), rating: Int(item.rating))
            files.append(file)
            cache[file.url] = Self.catalogMetadata(from: item)
        }
        return (files, cache)
    }

    // Flag to prevent FS monitor from reloading during metadata updates
    private var isUpdatingMetadata = false

    // MARK: - Filter Persistence

    private func saveFilterCriteria() {
        if let data = try? JSONEncoder().encode(filterCriteria) {
            UserDefaults.standard.set(data, forKey: "filterCriteria")
        }
    }

    private func loadFilterCriteria() {
        if let data = UserDefaults.standard.data(forKey: "filterCriteria"),
            let criteria = try? JSONDecoder().decode(FilterCriteria.self, from: data)
        {
            self.filterCriteria = criteria
        }
    }

    // MARK: - File Operations (Multi-file)

    private func updateCatalogPath(oldURL: URL, newURL: URL) async {
        let context = persistenceController.container.viewContext
        await context.perform {
            let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
            // Use standardized path for better matching
            let oldPath = oldURL.standardizedFileURL.path
            request.predicate = NSPredicate(format: "originalPath == %@", oldPath)

            do {
                let items = try context.fetch(request)
                if let item = items.first {
                    item.originalPath = newURL.standardizedFileURL.path
                    try context.save()
                    print("Updated Catalog path for \(oldPath) to \(newURL.path)")
                } else {
                    print("Warning: MediaItem not found for path \(oldPath)")
                }
            } catch {
                print("Failed to update catalog path: \(error)")
            }
        }
    }

    private func checkAndImportToCatalog(url: URL) async {
        guard let catalog = currentCatalog else { return }
        let catalogID = catalog.objectID

        // Only import if the parent folder is already in the catalog
        let parentPath = url.deletingLastPathComponent().standardizedFileURL.path
        let context = persistenceController.container.viewContext

        await context.perform {
            guard let bgCatalog = try? context.existingObject(with: catalogID) as? Catalog else {
                return
            }

            let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
            request.predicate = NSPredicate(
                format: "catalog == %@ AND originalPath == %@", bgCatalog, parentPath)
            request.fetchLimit = 1

            if let count = try? context.count(for: request), count > 0 {
                // Parent exists, safe to import
                Task {
                    try? await self.mediaRepository.importMediaItems(
                        from: [url], to: catalogID, progress: nil)
                }
            }
        }
    }

    // MARK: - Metadata Editing

    // Methods moved to extension/bottom to fix redeclaration and add selection update logic.
    // See updateRating and updateColorLabel below.

    @Published var filterTabSelection: Int = 0

    // Computed properties for available metadata

    /// 現在のフォルダ/スコープに属する写真の metadata のみを返す。
    /// Folders / Photos モードは metadataCache が他フォルダ分を蓄積するため allFiles で絞る。
    /// Catalog / Collection モードは populateMetadataCache がスコープ分でキャッシュを丸ごと置換済みのため全体を使う。
    private var metadataInScope: [ExifMetadata] {
        if (appMode == .folders && currentCollection == nil) || selectedPhotosGroupID != nil {
            return allFiles.compactMap { metadataCache[$0.url.standardizedFileURL] }
        }
        return Array(metadataCache.values)
    }

    var availableDates: [String] {
        let scope = metadataInScope
        let dates = scope.compactMap { $0.dateTimeOriginal }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        var result = Array(Set(dates.map { formatter.string(from: $0) })).sorted(by: >)

        let hasUnknown = scope.contains { $0.dateTimeOriginal == nil }
        if hasUnknown {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    var availableFileTypes: [String] {
        let urls = (appMode == .catalog || currentCollection != nil) && selectedPhotosGroupID == nil
            ? Array(metadataCache.keys) : allFiles.map(\.url)
        return Set(urls.map { $0.pathExtension.uppercased() }).sorted()
    }

    var availableMakers: [String] {
        let scope = metadataInScope
        let makers = scope.compactMap { $0.cameraMake }
        var result = Array(Set(makers)).sorted()
        if scope.contains(where: { $0.cameraMake == nil }) {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    var availableCameras: [String] {
        let scope = metadataInScope
        let cameras = scope.compactMap { $0.cameraModel }
        var result = Array(Set(cameras)).sorted()
        if scope.contains(where: { $0.cameraModel == nil }) {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    var availableLenses: [String] {
        let scope = metadataInScope
        let lenses = scope.compactMap { $0.lensModel }
        var result = Array(Set(lenses)).sorted()
        if scope.contains(where: { $0.lensModel == nil }) {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    var availableISOs: [String] {
        let scope = metadataInScope
        let isos = scope.compactMap { $0.iso }.map { String($0) }
        var result = Array(Set(isos)).sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
        if scope.contains(where: { $0.iso == nil }) {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    var availableShutterSpeeds: [String] {
        let scope = metadataInScope
        let speeds = scope.compactMap { $0.shutterSpeed }
        let uniqueValues = Set(speeds)
        var result = uniqueValues.sorted { s1, s2 in
            let v1 = parseShutterSpeed(s1)
            let v2 = parseShutterSpeed(s2)
            return v1 < v2
        }

        if scope.contains(where: { $0.shutterSpeed == nil }) {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    // Helper to parse "1/100", "0.5", "2"" to Double for sorting
    private func parseShutterSpeed(_ s: String) -> Double {
        // Handle "1/X"
        if s.contains("/") {
            let parts = s.split(separator: "/")
            if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den != 0 {
                return num / den
            }
        }

        // Handle "X"" (seconds)
        if s.hasSuffix("\"") {
            let numStr = s.dropLast()
            if let num = Double(numStr) {
                return num
            }
        }

        // Handle plain number
        if let val = Double(s) {
            return val
        }

        return 0
    }

    var availableApertures: [String] {
        let scope = metadataInScope
        let apertures = scope.compactMap { $0.aperture }.sorted()
        var seen = Set<String>()
        var result = apertures.map { String(format: "f/%.1f", $0) }.filter { seen.insert($0).inserted }
        if scope.contains(where: { $0.aperture == nil }) {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    var availableFocalLengths: [String] {
        let scope = metadataInScope
        let lengths = scope.compactMap { $0.focalLength }.sorted()
        var seen = Set<String>()
        var result = lengths.map { String(format: "%.0f mm", $0) }.filter { seen.insert($0).inserted }
        if scope.contains(where: { $0.focalLength == nil }) {
            result.insert("Unknown", at: 0)
        }
        return result
    }

    func filterFileItems(_ items: [FileItem]) -> [FileItem] {
        Self.filterFileItems(items, criteria: filterCriteria, metadataCache: metadataCache)
    }

    private struct ImagePairKey: Hashable {
        let folder: URL
        let stem: String

        init(_ item: FileItem) {
            folder = item.url.deletingLastPathComponent()
            stem = (item.name as NSString).deletingPathExtension
        }
    }

    nonisolated private static func filterFileItems(
        _ items: [FileItem], criteria: FilterCriteria, metadataCache: [URL: ExifMetadata]
    ) -> [FileItem] {
        guard criteria.isActive else { return items }
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"

        func matchesAttributes(_ item: FileItem, metadata: ExifMetadata?) -> Bool {
            if let label = criteria.colorLabel, (metadata?.colorLabel ?? item.colorLabel) != label { return false }
            if criteria.showOnlyFavorites, (metadata?.isFavorite ?? item.isFavorite) != true { return false }
            if (metadata?.rating ?? item.rating ?? 0) < criteria.minRating { return false }

            let flag = metadata?.flagStatus ?? Int(item.flagStatus ?? 0)
            switch criteria.flagFilter {
            case .flagged where flag == 0, .unflagged where flag != 0,
                 .pick where flag != 1, .reject where flag != -1:
                return false
            default:
                return true
            }
        }

        var matchingRAW = Set<ImagePairKey>()
        var matchingRGB = Set<ImagePairKey>()
        if criteria.includeRawRGBPairs, criteria.hasAttributeSelection, criteria.showImages {
            for item in items where !item.isDirectory && matchesAttributes(item, metadata: metadataCache[item.url]) {
                let ext = item.url.pathExtension.lowercased()
                guard FileConstants.allowedImageExtensions.contains(ext) else { continue }
                if FileConstants.rawExtensions.contains(ext) {
                    matchingRAW.insert(ImagePairKey(item))
                } else {
                    matchingRGB.insert(ImagePairKey(item))
                }
            }
        }

        func matchesPair(_ item: FileItem) -> Bool {
            guard !matchingRAW.isEmpty || !matchingRGB.isEmpty,
                  !item.isDirectory else { return false }
            let ext = item.url.pathExtension.lowercased()
            guard FileConstants.allowedImageExtensions.contains(ext) else { return false }
            let opposite = FileConstants.rawExtensions.contains(ext) ? matchingRGB : matchingRAW
            return !opposite.isEmpty && opposite.contains(ImagePairKey(item))
        }

        return items.filter { item in
            if !criteria.searchText.isEmpty,
                !item.name.localizedCaseInsensitiveContains(criteria.searchText) { return false }

            let metadata = metadataCache[item.url]
            guard matchesAttributes(item, metadata: metadata) || matchesPair(item) else { return false }
            let ext = item.url.pathExtension.lowercased()
            if !criteria.showImages, FileConstants.allowedImageExtensions.contains(ext) { return false }
            if !criteria.showVideos, FileConstants.allowedVideoExtensions.contains(ext) { return false }
            if !criteria.selectedFileTypes.isEmpty, !criteria.selectedFileTypes.contains(ext.uppercased()) {
                return false
            }

            func matches(_ selection: Set<String>, _ value: @autoclosure () -> String?) -> Bool {
                selection.isEmpty || selection.contains(value() ?? "Unknown")
            }

            return matches(criteria.selectedMakers, metadata?.cameraMake)
                && matches(criteria.selectedCameras, metadata?.cameraModel)
                && matches(criteria.selectedLenses, metadata?.lensModel)
                && matches(criteria.selectedISOs, metadata?.iso.map(String.init))
                && matches(criteria.selectedDates, metadata?.dateTimeOriginal.map { dateFormatter.string(from: $0) })
                && matches(criteria.selectedShutterSpeeds, metadata?.shutterSpeed)
                && matches(criteria.selectedApertures, metadata?.aperture.map { String(format: "f/%.1f", $0) })
                && matches(criteria.selectedFocalLengths, metadata?.focalLength.map { String(format: "%.0f mm", $0) })
        }
    }

    // Catalog Tree Node
    struct CatalogFolderNode: Identifiable, Hashable, Sendable {
        let id = UUID()
        let url: URL
        var children: [CatalogFolderNode]?  // Optional for OutlineGroup
        let isAvailable: Bool
        let fileCount: Int

        var name: String { url.lastPathComponent }

        init(url: URL, children: [CatalogFolderNode]? = nil, fileCount: Int = 0) {
            self.url = url
            self.children = children
            // Check if folder exists
            var isDir: ObjCBool = false
            self.isAvailable =
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                && isDir.boolValue
            self.fileCount = fileCount
        }
    }

    private var allMediaItems: [MediaItem] = []
    // MARK: - Photos Library Integration
    @Published var photosLibraries: [PhotosLibrary] = []
    @Published var photosLibraryGroups: [UUID: [PhotosDateGroup]] = [:]  // Library ID -> Groups
    @Published var expandedPhotosGroups: Set<String> = []  // "LibraryID/DateID"
    @Published var selectedPhotosGroupID: String?  // "LibraryID/DateID"
    
    /// Security-scoped resource の start/stop 回数を揃えるためのカウンタ
    /// - NOTE: `loadSavedPhotosLibraries()` が複数回呼ばれても start が積み増しにならないようにする
    private var photosLibraryAccessCounts: [UUID: Int] = [:]

    var isPhotosMode: Bool {
        return selectedPhotosGroupID != nil
    }

    var headerTitle: String {
        var baseTitle = "SwiftViewer"
        
        if let groupID = selectedPhotosGroupID {
            // Format: "LibraryID/DateID"
            let components = groupID.components(separatedBy: "/")
            if components.count == 2, let libraryID = UUID(uuidString: components[0]) {
                let dateID = components[1]
                // Find library name
                if let library = photosLibraries.first(where: { $0.id == libraryID }) {
                    baseTitle = "\(library.name) - \(dateID)"
                } else {
                    baseTitle = "Photos Library"
                }
            } else {
                baseTitle = "Photos Library"
            }
        } else if let collection = currentCollection {
            baseTitle = collection.name ?? "Collection"
        } else if let folder = selectedCatalogFolder {
            baseTitle = folder.url.lastPathComponent
        } else if appMode == .catalog, let catalog = currentCatalog {
            baseTitle = catalog.name ?? "Catalog"
        } else if let folder = currentFolder {
            baseTitle = folder.name
        }
        
        // Append file name if exactly one file is selected
        if selectedFiles.count == 1, let file = selectedFiles.first {
            return "\(baseTitle) / \(file.name)"
        }
        
        return baseTitle
    }

    private let photosLibrariesKey = "SavedPhotosLibraries_v2"

    func loadSavedPhotosLibraries() {
        print("Loading saved Photos Libraries...")
        guard let data = UserDefaults.standard.data(forKey: photosLibrariesKey) else {
            print("No saved Photos Libraries found.")
            return
        }

        do {
            let savedLibraries = try JSONDecoder().decode([PhotosLibrary].self, from: data)
            var validLibraries: [PhotosLibrary] = []

            for var library in savedLibraries {
                print("Processing saved library: \(library.name)")
                var isStale = false
                var url = library.url

                // Try to resolve bookmark if available
                if let bookmarkData = library.bookmarkData {
                    do {
                        url = try URL(
                            resolvingBookmarkData: bookmarkData, options: .withSecurityScope,
                            relativeTo: nil, bookmarkDataIsStale: &isStale)
                        print("Resolved bookmark for \(library.name) at \(url.path)")

                        if isStale {
                            print("Bookmark is stale for \(library.name), recreating...")
                            if url.startAccessingSecurityScopedResource() {
                                library.bookmarkData = try url.bookmarkData(
                                    options: .withSecurityScope,
                                    includingResourceValuesForKeys: nil, relativeTo: nil)
                                url.stopAccessingSecurityScopedResource()
                            }
                        }
                    } catch {
                        print("Failed to resolve bookmark for \(library.name): \(error)")
                        // Fallback to original URL if resolution fails
                    }
                }

                // Update library with potentially new URL/Bookmark
                let updatedLibrary = PhotosLibrary(
                    id: library.id, name: library.name, url: url, bookmarkData: library.bookmarkData
                )

                // Attempt to access
                if startPhotosLibraryAccessIfNeeded(libraryID: updatedLibrary.id, url: url) {
                    print("Successfully started accessing \(library.name)")
                    validLibraries.append(updatedLibrary)
                    loadAssets(for: updatedLibrary)
                } else {
                    print(
                        "Failed to start accessing security scoped resource for \(library.name). Attempting to load anyway (might fail if permissions lost)."
                    )
                    // Add it anyway so the user sees it and maybe we can prompt for permission later
                    validLibraries.append(updatedLibrary)
                    // Try loading assets anyway - maybe we still have access or it's not strictly enforced in some contexts
                    loadAssets(for: updatedLibrary)
                }
            }

            self.photosLibraries = validLibraries
            self.objectWillChange.send()  // Force UI update

            // Save updated bookmarks if any changed
            savePhotosLibraries()
        } catch {
            print("Failed to decode saved Photos Libraries: \(error)")
        }
    }

    func savePhotosLibraries() {
        print("Saving Photos Libraries: \(photosLibraries.count) libraries")
        do {
            let data = try JSONEncoder().encode(photosLibraries)
            UserDefaults.standard.set(data, forKey: photosLibrariesKey)
            print("Saved Photos Libraries to UserDefaults.")
        } catch {
            print("Failed to encode Photos Libraries: \(error)")
        }
    }

    func addPhotosLibrary(url: URL) {
        print("Adding Photos Library at \(url.path)")

        // Ensure we have access before creating bookmark
        guard url.startAccessingSecurityScopedResource() else {
            print("Failed to obtain access to Photos Library URL")
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }

        var bookmarkData: Data?
        do {
            bookmarkData = try url.bookmarkData(
                options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            print("Created security scoped bookmark for \(url.lastPathComponent)")
        } catch {
            print("Failed to create bookmark: \(error)")
        }

        // Create library instance (bookmarkData might be nil if failed, but we try anyway)
        let library = PhotosLibrary(
            name: url.deletingPathExtension().lastPathComponent, url: url,
            bookmarkData: bookmarkData)

        // We need to keep accessing it for the session.
        // Since we stopAccessing in defer, we need to start again for the long-lived reference?
        // Actually, for the session, we should hold the access.
        // But `addPhotosLibrary` is called from `fileImporter` which grants access temporarily.
        // To persist access across the app session, we should rely on the bookmark resolution or just start accessing again.

        // Let's re-resolve the bookmark immediately to get a persistent URL reference if possible,
        // or just start accessing the URL we have (assuming fileImporter gave us permission).

        if startPhotosLibraryAccessIfNeeded(libraryID: library.id, url: url) {
            photosLibraries.append(library)
            savePhotosLibraries()  // Persist changes
            loadAssets(for: library)
        } else {
            print("Failed to start persistent access for new library")
        }
    }

    private func loadAssets(for library: PhotosLibrary) {
        Task {
            do {
                let groups = try await PhotosLibraryService.shared.fetchAssets(from: library.url)
                await MainActor.run {
                    self.photosLibraryGroups[library.id] = groups
                }
            } catch {
                print("Failed to load Photos Library: \(error)")
                await MainActor.run {
                    // Set empty array to stop spinner and show "No items" (or we could add an error state)
                    self.photosLibraryGroups[library.id] = []
                }
            }
        }
    }

    func removePhotosLibrary(_ library: PhotosLibrary) {
        stopPhotosLibraryAccessIfNeeded(libraryID: library.id, url: library.url)
        photosLibraries.removeAll { $0.id == library.id }
        photosLibraryGroups.removeValue(forKey: library.id)
        savePhotosLibraries()
    }

    private func startPhotosLibraryAccessIfNeeded(libraryID: UUID, url: URL) -> Bool {
        let current = photosLibraryAccessCounts[libraryID, default: 0]
        if current > 0 {
            // すでにセッション中に access を保持している
            return true
        }
        let ok = url.startAccessingSecurityScopedResource()
        if ok {
            photosLibraryAccessCounts[libraryID] = 1
        }
        return ok
    }
    
    private func stopPhotosLibraryAccessIfNeeded(libraryID: UUID, url: URL) {
        let count = photosLibraryAccessCounts[libraryID, default: 0]
        guard count > 0 else { return }
        for _ in 0..<count {
            url.stopAccessingSecurityScopedResource()
        }
        photosLibraryAccessCounts[libraryID] = 0
    }

    func togglePhotosGroupExpansion(libraryID: UUID, groupID: String) {
        let key = "\(libraryID.uuidString)/\(groupID)"
        if expandedPhotosGroups.contains(key) {
            expandedPhotosGroups.remove(key)
        } else {
            expandedPhotosGroups.insert(key)
        }
    }

    func selectPhotosGroup(_ group: PhotosDateGroup, libraryID: UUID) {
        cancelFolderWork()
        metadataCache = [:]
        self.selectedPhotosGroupID = "\(libraryID.uuidString)/\(group.id)"

        // Convert PhotosAssets to FileItems
        let items = group.assets.map { asset -> FileItem in
            // Use the original URL (hashed path in originals)
            // But we want to display the original filename?
            // FileItem usually takes name from URL.
            // We might need a way to override display name in FileItem, or just use the file on disk.
            // For now, let's use the file on disk.
            let url = asset.originalURL
            let item = FileItem(
                url: url, isDirectory: false, displayName: asset.filename, fileSize: asset.fileSize)
            // TODO: If we want to show original filename, we need to modify FileItem or wrap it.
            return item
        }

        // Apply current sort
        let sortedItems = sortItems(items)

        self.fileItems = sortedItems
        self.allFiles = sortedItems  // Update source of truth for filtering
        self.currentFolder = nil  // Deselect current folder
        self.currentCollection = nil
        self.selectedCatalogFolder = nil  // Clear Catalog folder selection
        // self.currentCatalog = nil // Keep catalog open as requested by user

        applyFilter()
        startMetadataLoad(for: items, needsCatalogOverlay: true)

        // Update UI
        self.objectWillChange.send()
    }

    // MARK: - Import
    @Published var isImporting = false
    @Published var importProgress: Double = 0.0
    @Published var importStatusMessage: String = ""
    @Published var catalogRootNodes: [CatalogFolderNode] = []  // Hierarchical folders
    @Published var pendingImports: [URL] = []  // Folders currently being imported

    private var catalogDisplayTask: Task<Void, Never>?

    private func loadMediaItems(from catalog: Catalog) {
        catalogDisplayTask?.cancel()
        let catalogID = catalog.objectID
        let context = persistenceController.container.viewContext
        let count = MediaItem.fetchRequest()
        count.predicate = NSPredicate(format: "catalog == %@", catalogID)
        if (try? context.count(for: count)).map({ $0 > 5_000 }) == true {
            isLoading = true
            catalogDisplayTask = Task {
                await refreshCatalogAfterImport(catalogID)
                guard !Task.isCancelled, currentCatalog?.objectID == catalogID else { return }
                isLoading = false
                catalogDisplayTask = nil
                checkForMetadataMismatches()
            }
            return
        }
        isLoading = false

        do {
            let items = try mediaRepository.fetchMediaItems(in: catalog)
            allMediaItems = items  // Store all items

            catalogRootNodes = Self.buildCatalogTree(paths: items.compactMap(\.originalPath))

            applyFilter()

            // Resume thumbnail generation if needed
            // Resume thumbnail generation if needed
            self.checkForMetadataMismatches()

        } catch {
            print("Failed to load media items: \(error)")
            fileItems = []
            allMediaItems = []
            catalogRootNodes = []
        }
    }

    /// 保存後の大量の Core Data オブジェクトの読み込み・ツリー構築・ソートは UI の外で行う。
    func refreshCatalogAfterImport(_ catalogID: NSManagedObjectID) async {
        let viewContext = persistenceController.container.viewContext
        let context = persistenceController.newBackgroundContext()

        while appMode == .catalog, currentCatalog?.objectID == catalogID, !Task.isCancelled {
            let collectionID = currentCollection?.objectID
            let folder = selectedCatalogFolder?.url
            let criteria = filterCriteria
            let disabled = isFilterDisabled
            let order = sortOption
            let ascending = isSortAscending
            do {
                let result = try await context.perform {
                    let request = MediaItem.fetchRequest()
                    request.predicate = NSPredicate(format: "catalog == %@", catalogID)
                    request.relationshipKeyPathsForPrefetching = ["exifData"]
                    let all = try context.fetch(request)
                    let tree = Self.buildCatalogTree(paths: all.compactMap(\.originalPath))
                    let scoped: [MediaItem]
                    if let collectionID {
                        request.predicate = NSPredicate(format: "catalog == %@ AND collections CONTAINS %@", catalogID, collectionID)
                        scoped = try context.fetch(request)
                    } else if let folder {
                        scoped = all.filter { item in
                            guard let path = item.originalPath else { return false }
                            return URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL == folder
                        }
                    } else {
                        scoped = all
                    }
                    let (files, cache) = Self.catalogFilesAndMetadata(from: scoped)
                    let filtered = disabled ? files : Self.filterFileItems(files, criteria: criteria, metadataCache: cache)
                    let sorted = FileSortService.sortFiles(filtered, by: order, ascending: ascending, metadataCache: cache)
                    return (all.map(\.objectID), tree, sorted, cache)
                }
                guard !Task.isCancelled, appMode == .catalog, currentCatalog?.objectID == catalogID,
                      viewContext === persistenceController.container.viewContext else { return }
                guard collectionID == currentCollection?.objectID, folder == selectedCatalogFolder?.url,
                      criteria == filterCriteria, disabled == isFilterDisabled,
                      order == sortOption, ascending == isSortAscending else { continue }
                allMediaItems = result.0.compactMap { viewContext.object(with: $0) as? MediaItem }
                catalogRootNodes = result.1
                fileItems = result.2
                metadataCache = result.3
                reconcileCatalogSelection()
                return
            } catch {
                Logger.shared.log("カタログの一覧を更新できませんでした: \(error)")
                return
            }
        }
    }

    nonisolated private static func buildCatalogTree(paths: [String]) -> [CatalogFolderNode] {
        var folders = Set<URL>()
        var counts: [String: Int] = [:]
        for path in paths {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL
            folders.insert(folder)
            counts[folder.path, default: 0] += 1
        }
        return buildTree(urls: folders.sorted { $0.path < $1.path }, fileCounts: counts)
    }

    // Helper Class for building
    private class NodeBuilder {
        let url: URL
        var children: [NodeBuilder] = []
        let fileCount: Int

        init(url: URL, fileCount: Int) {
            self.url = url
            self.fileCount = fileCount
        }

        func toStruct() -> CatalogFolderNode {
            var node = CatalogFolderNode(url: url, fileCount: fileCount)
            if !children.isEmpty {
                node.children = children.map { $0.toStruct() }.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
            return node
        }
    }

    nonisolated private static func buildTree(urls: [URL], fileCounts: [String: Int]) -> [CatalogFolderNode] {
        var nodes: [String: NodeBuilder] = [:]  // Key: Lowercase Path

        for url in urls {
            let key = url.path
            nodes[key] = NodeBuilder(url: url, fileCount: fileCounts[key] ?? 0)
        }

        var roots: [NodeBuilder] = []

        for url in urls {
            let key = url.path
            guard let node = nodes[key] else { continue }

            let parentURL = url.deletingLastPathComponent()
            let parentKey = parentURL.path

            if let parentNode = nodes[parentKey], parentKey != key {  // Ensure we don't parent to self (root)
                parentNode.children.append(node)
            } else {
                // If parent is not in our node list, this is a root
                roots.append(node)
            }
        }

        // Flatten roots: If root is "/" or "/Volumes", replace with children
        var flattenedRoots = roots

        var changed = true
        while changed {
            changed = false
            var newRoots: [NodeBuilder] = []

            for root in flattenedRoots {
                let path = root.url.path
                if path == "/" || path == "/Volumes" {
                    // Promote children
                    newRoots.append(contentsOf: root.children)
                    changed = true
                } else {
                    newRoots.append(root)
                }
            }
            flattenedRoots = newRoots

        }

        return flattenedRoots.map { $0.toStruct() }.sorted { $0.name < $1.name }
    }

    nonisolated private static func catalogMetadata(from item: MediaItem) -> ExifMetadata {
        var metadata = ExifMetadata()
        metadata.orientation = Int(item.orientation)
        metadata.rating = Int(item.rating)
        metadata.isFavorite = item.isFavorite
        metadata.flagStatus = Int(item.flagStatus)
        metadata.width = Int(item.width)
        metadata.height = Int(item.height)
        metadata.colorLabel = item.colorLabel

        if let exif = item.exifData {
            metadata.cameraMake = exif.cameraMake
            metadata.cameraModel = exif.cameraModel
            metadata.lensMake = exif.lensMake
            metadata.lensModel = exif.lensModel
            metadata.focalLength = exif.focalLength > 0 ? exif.focalLength : nil
            metadata.aperture = exif.aperture > 0 ? exif.aperture : nil
            metadata.shutterSpeed = exif.shutterSpeed
            metadata.iso = exif.iso > 0 ? Int(exif.iso) : nil
            metadata.dateTimeOriginal = exif.dateTimeOriginal
            metadata.software = exif.software
            metadata.meteringMode = exif.meteringMode
            metadata.flash = exif.flash
            metadata.whiteBalance = exif.whiteBalance
            metadata.exposureProgram = exif.exposureProgram
            metadata.exposureCompensation = exif.exposureCompensation
        }
        return metadata
    }

    var expandedFolders: Set<String> = [] {
        didSet {
            // Debounce save?
            // For now, just save on change
            UserDefaults.standard.set(Array(expandedFolders), forKey: "expandedFolders")
        }
    }

    private func loadExpandedFolders() {
        if let saved = UserDefaults.standard.stringArray(forKey: "expandedFolders") {
            expandedFolders = Set(saved)
        }
    }

    func toggleExpansion(for folder: FileItem) {
        if expandedFolders.contains(folder.url.path) {
            expandedFolders.remove(folder.url.path)
        } else {
            expandedFolders.insert(folder.url.path)
        }
    }

    // Catalog Expansion Persistence
    var expandedCatalogFolders: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(
                Array(expandedCatalogFolders), forKey: "expandedCatalogFolders")
        }
    }

    func loadExpandedCatalogFolders() {
        if let saved = UserDefaults.standard.stringArray(forKey: "expandedCatalogFolders") {
            expandedCatalogFolders = Set(saved)
        }
    }

    func toggleCatalogExpansion(for url: URL) {
        if expandedCatalogFolders.contains(url.path) {
            expandedCatalogFolders.remove(url.path)
        } else {
            expandedCatalogFolders.insert(url.path)
        }
    }

    private var loadingTask: Task<Void, Never>?

    private func cancelMetadataLoad() {
        metadataTask?.cancel()
        metadataTask = nil
        isLoadingMetadata = false
    }

    private func cancelFolderWork() {
        catalogDisplayTask?.cancel()
        catalogDisplayTask = nil
        loadingTask?.cancel()
        loadingTask = nil
        isLoading = false
        cancelMetadataLoad()
        folderRefreshTask?.cancel()
        FileSystemMonitor.shared.stopMonitoring()
    }

    private var folderRefreshTask: Task<Void, Never>?

    // Internal for testing
    func loadFiles(in folder: FileItem) {
        loadingTask?.cancel()
        cancelMetadataLoad()
        isLoading = true
        let folderURL = folder.url
        let oldFiles = allFiles
        let previousCache = metadataCache
        let order = sortOption
        let ascending = isSortAscending
        let persistence = persistenceController

        loadingTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let items: [FileItem]
            do {
                items = try FileSystemService.shared.getFiles(in: folderURL, fetchMetadata: false)
            } catch {
                Logger.shared.log("フォルダ内のファイルを取得できませんでした: \(error)")
                items = []
            }
            guard !Task.isCancelled else { return }
            let previous = Dictionary(oldFiles.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            let unchanged = Set(items.compactMap { file -> URL? in
                if let old = previous[file.url], old.modificationDate == file.modificationDate,
                    old.fileSize == file.fileSize { return file.url }
                ExifReader.shared.invalidateCache(for: file.url)
                return nil
            })
            let cache = previousCache.filter { unchanged.contains($0.key) }
            let sorted = FileSortService.sortFiles(items, by: order, ascending: ascending, metadataCache: cache)

            await MainActor.run {
                guard !Task.isCancelled, self.currentFolder?.url == folderURL else { return }
                self.isLoading = false
                self.isLoadingMetadata = !sorted.isEmpty
                self.allFiles = sorted
                self.metadataCache = cache
                if self.sortOption == order, self.isSortAscending == ascending {
                    self.fileItems = self.isFilterDisabled ? sorted : self.filterFileItems(sorted)
                    self.reconcileCatalogSelection()
                } else {
                    self.applyFilter()
                }
            }
            guard !Task.isCancelled, !sorted.isEmpty else { return }

            let tagged = sorted.map { file in
                var item = file
                if !Task.isCancelled { item.colorLabel = FileSystemService.shared.getColorLabel(from: file.url) }
                return item
            }
            guard !Task.isCancelled else { return }
            let enriched = self.enrichItemsWithCatalogData(tagged, persistenceController: persistence)
            await MainActor.run {
                guard !Task.isCancelled, self.currentFolder?.url == folderURL else { return }
                let selectedURLs = Set(self.selectedFiles.map(\.url))
                let currentURL = self.currentFile?.url
                let latest = Dictionary(self.allFiles.map { ($0.url, $0) },
                                        uniquingKeysWith: { first, _ in first })
                self.allFiles = enriched.map { file in
                    var item = file
                    if let edit = latest[item.url] {
                        item.rating = edit.rating ?? item.rating ?? previous[item.url]?.rating
                        item.colorLabel = edit.colorLabel ?? item.colorLabel
                        item.isFavorite = edit.isFavorite ?? item.isFavorite
                        item.flagStatus = edit.flagStatus ?? item.flagStatus
                    }
                    return item
                }
                if !selectedURLs.isEmpty {
                    self.selectedFiles = Set(self.allFiles.filter { selectedURLs.contains($0.url) })
                    self.currentFile = self.allFiles.first { $0.url == currentURL }
                }
                self.applyFilter()
                self.startMetadataLoad(for: self.allFiles)
            }
        }

        FileSystemMonitor.shared.startMonitoring(url: folderURL) { [weak self] in
            Task { @MainActor in
                guard let self, !self.isUpdatingMetadata, self.currentFolder?.url == folderURL else { return }
                self.folderRefreshTask?.cancel()
                self.folderRefreshTask = Task {
                    do {
                        try await Task.sleep(for: .milliseconds(500))
                    } catch {
                        return
                    }
                    guard !self.isUpdatingMetadata, let current = self.currentFolder,
                          current.url == folderURL else { return }
                    self.loadFiles(in: current)
                    self.fileSystemRefreshID = UUID()
                }
            }
        }
    }

    /// Enriches FileItems with metadata from the Catalog (Core Data) if available.
    /// This allows "Overlaying" catalog data (Rating, Label, etc.) on top of file system data
    /// when browsing in Folders mode.
    // Internal for testing
    nonisolated func enrichItemsWithCatalogData(
        _ items: [FileItem], persistenceController: PersistenceController
    ) -> [FileItem] {
        guard !items.isEmpty else { return [] }
        let context = persistenceController.newBackgroundContext()

        return context.performAndWait {
            var filesByPath: [String: Int] = [:]
            for (index, item) in items.enumerated() {
                let path = item.url.path
                filesByPath[path] = index
                if path.hasPrefix("/var/") {
                    filesByPath["/private" + path] = index
                } else if path.hasPrefix("/private/var/") {
                    filesByPath[String(path.dropFirst(8))] = index
                }
            }

            var result = items
            var matchedIndices = Set<Int>()
            // 分割して SQLite のバインド変数上限を超えないようにする。
            let folderPaths = Set(items.map { $0.url.deletingLastPathComponent().path })
            let folder = folderPaths.count == 1 ? folderPaths.first : nil
            let groups: [[String]] = filesByPath.count > 400 && folder != nil
                ? [[]] : Array(filesByPath.keys).chunked(into: 400)
            for paths in groups {
                guard !Task.isCancelled else { break }
                let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                if paths.isEmpty, let folder {
                    let prefix = folder == "/" ? "/" : folder + "/"
                    let alias = prefix.hasPrefix("/private/var/") ? String(prefix.dropFirst(8)) : "/private" + prefix
                    request.predicate = NSPredicate(
                        format: "originalPath BEGINSWITH %@ OR originalPath BEGINSWITH %@", prefix, alias)
                } else {
                    request.predicate = NSPredicate(format: "originalPath IN %@", paths)
                }
                request.sortDescriptors = [NSSortDescriptor(key: "id", ascending: true)]
                do {
                    for media in try context.fetch(request) {
                        guard let path = media.originalPath, let index = filesByPath[path],
                              matchedIndices.insert(index).inserted else { continue }
                        result[index].rating = Int(media.rating)
                        result[index].colorLabel = media.colorLabel ?? result[index].colorLabel
                        result[index].isFavorite = media.isFavorite
                        result[index].flagStatus = media.flagStatus
                        result[index].uuid = media.id
                    }
                } catch {
                    Logger.shared.log("カタログの属性を取得できませんでした: \(error)")
                }
            }
            return result
        }
    }

    func loadRootFolders(restoreSelection: Bool = false) async {
        let roots = await Task.detached(priority: .utility) {
            FileSystemService.shared.getRootFolders()
        }.value
        rootFolders = roots
        guard restoreSelection, !Task.isCancelled, currentFolder == nil,
              currentCatalog == nil, selectedPhotosGroupID == nil else { return }

        loadCurrentCatalogID()
        guard UserDefaults.standard.string(forKey: "defaultAppMode") != "catalogs" else { return }

        let folder: URL?
        if let lastPath = UserDefaults.standard.string(forKey: "lastOpenedFolder"),
            FileManager.default.fileExists(atPath: lastPath) {
            folder = URL(fileURLWithPath: lastPath)
        } else {
            folder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        }
        if let folder {
            openFolder(FileItem(url: folder, isDirectory: true))
        }
    }

    public func loadMetadataForCurrentFolder(items: [URL]? = nil, localRatings: [URL: Int16]? = nil) async {
        guard items != nil || currentFolder != nil || selectedPhotosGroupID != nil else { return }
        let files = items?.map { FileItem(url: $0, isDirectory: false) } ?? allFiles
        let task = startMetadataLoad(
            for: files, needsCatalogOverlay: items != nil || selectedPhotosGroupID != nil,
            localRatings: localRatings ?? [:])
        await task?.value
    }

    @discardableResult
    private func startMetadataLoad(
        for files: [FileItem], needsCatalogOverlay: Bool = false, localRatings: [URL: Int16] = [:]
    ) -> Task<Void, Never>? {
        cancelMetadataLoad()
        guard !files.isEmpty else { return nil }
        isLoadingMetadata = true
        let initialFiles = Dictionary(allFiles.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let task = Task { [weak self] in
            guard let self else { return }
            let items: [FileItem]
            if needsCatalogOverlay {
                let lookup = Task.detached(priority: .userInitiated) {
                    self.enrichItemsWithCatalogData(files, persistenceController: self.persistenceController)
                }
                items = await withTaskCancellationHandler {
                    await lookup.value
                } onCancel: {
                    lookup.cancel()
                }
            } else {
                items = files
            }

            var batch: [URL: ExifMetadata] = [:]
            var lastPublish = ContinuousClock.now
            for chunk in items.chunked(into: 200) {
                guard !Task.isCancelled else { return }
                let metadata = await ExifReader.shared.readExifBatch(from: chunk.map(\.url))
                guard !Task.isCancelled else { return }
                for item in chunk {
                    let url = item.url
                    var data = metadata[url] ?? ExifMetadata()
                    let catalogRating = item.isFavorite == nil ? nil : item.rating
                    data.rating = catalogRating ?? localRatings[url].map(Int.init) ?? data.rating
                    data.isFavorite = item.isFavorite ?? data.isFavorite
                    data.flagStatus = item.flagStatus.map(Int.init) ?? data.flagStatus
                    if item.isFavorite != nil { data.colorLabel = item.colorLabel }
                    batch[url] = data
                }
                if lastPublish.duration(to: .now) >= .milliseconds(350) {
                    self.metadataCache.merge(batch) { _, new in new }
                    batch.removeAll(keepingCapacity: true)
                    lastPublish = .now
                }
            }

            guard !Task.isCancelled else { return }
            if !batch.isEmpty { self.metadataCache.merge(batch) { _, new in new } }
            if self.currentFolder != nil {
                var edits: [URL: ExifMetadata] = [:]
                self.allFiles = self.allFiles.map { file in
                    guard let original = initialFiles[file.url], var metadata = self.metadataCache[file.url]
                    else { return file }
                    var updated = file
                    if file.rating != original.rating {
                        metadata.rating = file.rating
                    } else {
                        updated.rating = metadata.rating
                    }
                    if file.colorLabel != original.colorLabel { metadata.colorLabel = file.colorLabel }
                    if file.isFavorite != original.isFavorite { metadata.isFavorite = file.isFavorite }
                    if file.flagStatus != original.flagStatus { metadata.flagStatus = file.flagStatus.map(Int.init) }
                    if file.rating != original.rating || file.colorLabel != original.colorLabel
                        || file.isFavorite != original.isFavorite || file.flagStatus != original.flagStatus {
                        edits[file.url] = metadata
                    }
                    return updated
                }
                if !edits.isEmpty { self.metadataCache.merge(edits) { _, new in new } }
            }
            self.isLoadingMetadata = false
            self.metadataTask = nil
            self.applyFilter()
        }
        metadataTask = task
        return task
    }

    // MARK: - Thumbnail Resume
    func checkForMetadataMismatches() {
        guard let catalogID = currentCatalog?.objectID else { return }
        let context = persistenceController.newBackgroundContext()
        let cache = ThumbnailCacheService.shared
        let directory = cache.directory
        let offlinePreviews = cache.offlinePreviews(in: directory)
        Task {
            let (missingIDs, unavailable) = await context.perform {
                let request = MediaItem.fetchRequest()
                request.predicate = NSPredicate(format: "catalog == %@", catalogID)
                request.fetchBatchSize = 500
                guard let items = try? context.fetch(request) else { return ([NSManagedObjectID](), 0) }
                var missing: [NSManagedObjectID] = []
                var unavailable = 0
                let fs = FileManager.default
                for item in items {
                    guard let uuid = item.id, let path = item.originalPath,
                          FileConstants.allowedImageExtensions.contains((path as NSString).pathExtension.lowercased())
                    else { continue }
                    if offlinePreviews?.contains(uuid) == true { continue }
                    if fs.isReadableFile(atPath: path) {
                        missing.append(item.objectID)
                    } else {
                        unavailable += 1
                    }
                }
                return (missing, unavailable)
            }
            guard currentCatalog?.objectID == catalogID, cache.directory == directory else { return }
            ThumbnailGenerationService.shared.updateUnavailablePreviewCount(unavailable)
            ThumbnailGenerationService.shared.enqueue(items: missingIDs)
        }
    }

    func applySort() {
        allFiles = FileSortService.sortFiles(
            allFiles, by: sortOption, ascending: isSortAscending, metadataCache: metadataCache)
        applyFilter()
    }

    private func sortItems(_ items: [FileItem]) -> [FileItem] {
        return FileSortService.sortFiles(
            items, by: sortOption, ascending: isSortAscending, metadataCache: metadataCache)
    }

    // Blocking Operation State
    @Published var isBlockingOperation = false
    @Published var blockingOperationProgress: Double = 0
    @Published var blockingOperationMessage: String = ""

    // Async helper for Copy
    private func performCopyFile(
        _ item: FileItem, to folderURL: URL, progressHandler: ((Double) -> Void)? = nil
    ) async {
        let srcPath = item.url.standardizedFileURL.path
        let destPath = folderURL.standardizedFileURL.path
        if destPath.hasPrefix(srcPath) {
            Logger.shared.log("Error: Cannot copy folder into itself")
            return
        }

        do {
            let destURL = folderURL.appendingPathComponent(item.url.lastPathComponent)
            // Run I/O on background thread
            // Run I/O on background thread
            try await Task.detached(priority: .userInitiated) {
                if item.isDirectory {
                    // For directories, use recursive copy with progress
                    var currentCount = 0
                    let totalFiles = self.countFiles(at: item.url)
                    try await self.copyWithProgress(
                        from: item.url, to: destURL, totalItems: totalFiles,
                        currentCount: &currentCount)
                } else {
                    // Use chunked copy for progress
                    try await self.copyFileWithProgress(
                        from: item.url, to: destURL, fileSize: item.fileSize ?? 0,
                        progressHandler: progressHandler)
                }
            }.value
            Logger.shared.log("Copied \(item.name) to \(destURL.path)")
        } catch {
            Logger.shared.log("Failed to copy file: \(error)")
        }
    }

    func copyFile(_ item: FileItem, to folderURL: URL) {
        Task {
            await performCopyFile(item, to: folderURL)
        }
    }

    // Copy Confirmation Logic
    @Published var showCopyConfirmation = false
    @Published var copySourceURL: URL?
    @Published var copyDestinationURL: URL?

    func requestCopyFolder(from source: URL, to destination: URL) {
        copySourceURL = source
        copyDestinationURL = destination
        showCopyConfirmation = true
    }

    func confirmCopyFolder() {
        guard let source = copySourceURL, let dest = copyDestinationURL else { return }
        let item = FileItem(url: source, isDirectory: true)

        // Check for recursive copy
        let srcPath = source.standardizedFileURL.path
        let destPath = dest.standardizedFileURL.path
        if destPath.hasPrefix(srcPath) {
            Logger.shared.log("Error: Cannot copy folder into itself")
            return
        }

        isBlockingOperation = true
        blockingOperationMessage = "Preparing to copy \(item.name)..."
        blockingOperationProgress = -1

        Task {
            let totalFiles = await Task.detached { self.countFiles(at: source) }.value
            blockingOperationMessage = "Copying \(item.name) (\(totalFiles) items)..."
            blockingOperationProgress = 0

            let destURL = dest.appendingPathComponent(source.lastPathComponent)

            do {
                var currentCount = 0
                try await Task.detached(priority: .userInitiated) {
                    try await self.copyWithProgress(
                        from: source, to: destURL, totalItems: totalFiles,
                        currentCount: &currentCount)
                }.value

                Logger.shared.log("Copied \(item.name) to \(destURL.path)")

            } catch {
                await MainActor.run {
                    self.errorMessage = "Failed to copy folder: \(error.localizedDescription)"
                    self.showError = true
                }
            }

            await MainActor.run {
                self.isBlockingOperation = false
                self.copySourceURL = nil
                self.copyDestinationURL = nil
                self.showCopyConfirmation = false
                self.fileSystemRefreshID = UUID()  // Force refresh
                NotificationCenter.default.post(name: .refreshFileSystem, object: nil)
            }
        }
    }

    // Helper to hold multiple files for copy/move
    var filesToCopy: [FileItem] = []
    var filesToMove: [FileItem] = []
    var fileOpDestination: URL?

    func requestCopyFiles(_ items: [FileItem], to destination: URL) {
        filesToCopy = items
        fileOpDestination = destination
        showCopyFilesConfirmation = true
    }

    @Published var showCopyFilesConfirmation = false

    func confirmCopyFiles() {
        guard let dest = fileOpDestination, !filesToCopy.isEmpty else { return }
        let items = filesToCopy

        isBlockingOperation = true
        blockingOperationMessage = "Copying \(items.count) items..."
        blockingOperationProgress = 0

        Task { @MainActor in
            var count = 0
            let total = Double(items.count)

            for (index, item) in items.enumerated() {
                self.blockingOperationMessage = "Copying \(item.name)..."

                await performCopyFile(item, to: dest) { fileProgress in
                    let totalProgress = (Double(index) + fileProgress) / total
                    Task { @MainActor in
                        self.blockingOperationProgress = totalProgress
                    }
                }

                count += 1
                self.blockingOperationProgress = Double(count) / total
            }

            self.isBlockingOperation = false
            self.filesToCopy = []
            self.fileOpDestination = nil
            self.showCopyFilesConfirmation = false
            NotificationCenter.default.post(name: .refreshFileSystem, object: nil)
        }
    }

    // Async helper for Move
    private func performMoveFile(
        _ item: FileItem, to folderURL: URL, progressHandler: ((Double) -> Void)? = nil
    ) async {
        let srcPath = item.url.standardizedFileURL.path
        let destPath = folderURL.standardizedFileURL.path
        if destPath.hasPrefix(srcPath) {
            Logger.shared.log("Error: Cannot move folder into itself")
            return
        }

        let destURL = folderURL.appendingPathComponent(item.url.lastPathComponent)

        // 1. Update Catalog paths BEFORE move
        await updateCatalogPaths(from: item.url, to: destURL)

        do {
            // Check volumes
            let srcValues = try? item.url.resourceValues(forKeys: [.volumeIdentifierKey])
            let destValues = try? folderURL.resourceValues(forKeys: [.volumeIdentifierKey])

            let sameVolume =
                (srcValues?.volumeIdentifier as? NSObject) != nil
                && (destValues?.volumeIdentifier as? NSObject) != nil
                && (srcValues?.volumeIdentifier as? NSObject)
                    == (destValues?.volumeIdentifier as? NSObject)

            if sameVolume {
                // Fast Move (Rename)
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.moveItem(at: item.url, to: destURL)
                }.value
                progressHandler?(1.0)
            } else {
                // Cross-Volume Move (Copy + Delete) with Progress
                // Cross-Volume Move (Copy + Delete) with Progress
                try await Task.detached(priority: .userInitiated) {
                    if item.isDirectory {
                        var currentCount = 0
                        let totalFiles = self.countFiles(at: item.url)
                        try await self.copyWithProgress(
                            from: item.url, to: destURL, totalItems: totalFiles,
                            currentCount: &currentCount)
                    } else {
                        try await self.copyFileWithProgress(
                            from: item.url, to: destURL, fileSize: item.fileSize ?? 0,
                            progressHandler: progressHandler)
                    }
                    try FileManager.default.removeItem(at: item.url)
                }.value
            }

            Logger.shared.log("Moved \(item.name) to \(destURL.path)")

            // 3. Refresh list if we moved out of current folder
            if let current = self.currentFolder,
                current.url == item.url.deletingLastPathComponent()
            {
                self.loadFiles(in: current)
            }
        } catch {
            Logger.shared.log("Failed to move file: \(error)")
        }
    }

    func moveFile(_ item: FileItem, to folderURL: URL) {
        Task {
            await performMoveFile(item, to: folderURL)
        }
    }

    func requestMoveFiles(_ items: [FileItem], to destination: URL) {
        filesToMove = items
        fileOpDestination = destination
        showMoveFilesConfirmation = true
    }

    @Published var showMoveFilesConfirmation = false

    func confirmMoveFiles() {
        guard let dest = fileOpDestination, !filesToMove.isEmpty else { return }
        let items = filesToMove

        isBlockingOperation = true
        blockingOperationMessage = "Moving \(items.count) items..."
        blockingOperationProgress = 0

        Task { @MainActor in
            var count = 0
            let total = Double(items.count)

            for (index, item) in items.enumerated() {
                self.blockingOperationMessage = "Moving \(item.name)..."

                await performMoveFile(item, to: dest) { fileProgress in
                    let totalProgress = (Double(index) + fileProgress) / total
                    Task { @MainActor in
                        self.blockingOperationProgress = totalProgress
                    }
                }

                count += 1
                self.blockingOperationProgress = Double(count) / total
            }

            self.isBlockingOperation = false
            self.filesToMove = []
            self.fileOpDestination = nil
            self.showMoveFilesConfirmation = false
            self.fileSystemRefreshID = UUID()  // Force refresh
            NotificationCenter.default.post(name: .refreshFileSystem, object: nil)
        }
    }

    func requestMoveFolder(from source: URL, to destination: URL) {
        moveSourceURL = source
        moveDestinationURL = destination
        showMoveConfirmation = true
    }

    func confirmMoveFolder() {
        guard let source = moveSourceURL, let dest = moveDestinationURL else { return }
        let item = FileItem(url: source, isDirectory: true)

        isBlockingOperation = true
        blockingOperationMessage = "Preparing to move \(item.name)..."
        blockingOperationProgress = -1

        Task {
            // Check volumes
            let srcValues = try? source.resourceValues(forKeys: [.volumeIdentifierKey])
            let destValues = try? dest.resourceValues(forKeys: [.volumeIdentifierKey])

            let sameVolume =
                (srcValues?.volumeIdentifier as? NSObject) != nil
                && (destValues?.volumeIdentifier as? NSObject) != nil
                && (srcValues?.volumeIdentifier as? NSObject)
                    == (destValues?.volumeIdentifier as? NSObject)

            if sameVolume {
                // Fast Move (Rename)
                blockingOperationMessage = "Moving \(item.name)..."
                await performMoveFile(item, to: dest)
            } else {
                // Cross-Volume Move (Copy + Delete) with Progress
                let totalFiles = await Task.detached { self.countFiles(at: source) }.value
                blockingOperationMessage = "Moving \(item.name) (\(totalFiles) items)..."
                blockingOperationProgress = 0

                let destURL = dest.appendingPathComponent(source.lastPathComponent)

                do {
                    var currentCount = 0
                    try await Task.detached(priority: .userInitiated) {
                        try await self.copyWithProgress(
                            from: source, to: destURL, totalItems: totalFiles,
                            currentCount: &currentCount)
                    }.value

                    // Delete source after successful copy
                    try FileManager.default.removeItem(at: source)

                    Logger.shared.log("Moved (Copy+Delete) \(item.name) to \(destURL.path)")

                    // Update Catalog if needed (performMoveFile logic handles this, but we did manual copy)
                    // We should replicate the catalog update logic here or extract it.
                    // For now, let's just call the catalog update part?
                    // Or better, let's assume FileSystemMonitor handles the "Delete" and "Create".
                    // But we want to preserve metadata/catalog links.
                    // The `performMoveFile` logic for catalog update is complex.
                    // We should probably extract it.
                    // However, for now, let's just rely on the fact that cross-volume move is rare and maybe losing catalog link is acceptable?
                    // NO, user complained about catalog data loss.
                    // So we MUST update catalog.

                    // Let's call the catalog update logic manually.
                    await self.updateCatalogPaths(from: source, to: destURL)

                } catch {
                    await MainActor.run {
                        self.errorMessage = "Failed to move folder: \(error.localizedDescription)"
                        self.showError = true
                    }
                }
            }

            await MainActor.run {
                self.isBlockingOperation = false
                self.moveSourceURL = nil
                self.moveDestinationURL = nil
                self.showMoveConfirmation = false
                self.fileSystemRefreshID = UUID()  // Force refresh
                NotificationCenter.default.post(name: .refreshFileSystem, object: nil)
            }
        }
    }

    func removeFolderFromCatalog(_ folderURL: URL) {
        Task {
            do {
                try await removeCatalogFolder(folderURL)
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    func removeCatalogFolder(_ folderURL: URL) async throws {
        guard let catalogID = currentCatalog?.objectID else { return }
        let path = folderURL.standardizedFileURL.path
        let prefix = path == "/" ? path : path + "/"
        let context = persistenceController.newBackgroundContext()
        let removed = try await context.perform {
            let request = MediaItem.fetchRequest()
            request.predicate = NSPredicate(format: "catalog == %@ AND originalPath BEGINSWITH %@", catalogID, prefix)
            let items = try context.fetch(request)
            let removed = items.map { ($0.objectID, $0.id) }
            items.forEach(context.delete)
            if context.hasChanges { try context.save() }
            return removed
        }
        ThumbnailGenerationService.shared.cancelGeneration(for: removed.map(\.0))
        guard currentCatalog?.objectID == catalogID else { return }
        for (_, uuid) in removed {
            if let uuid { ThumbnailCacheService.shared.deleteThumbnail(for: uuid) }
        }
        if let selected = selectedCatalogFolder?.url.path, selected == path || selected.hasPrefix(prefix) {
            selectedCatalogFolder = nil
        }
        await refreshCatalogAfterImport(catalogID)
    }

    @Published var thumbnailSize: CGFloat = 150

    /// 上下キーで移動する列数。表示には使わないため、変更を通知しない（幅の変化で全ビューを再評価しない）。
    var gridColumnsCount: Int = 1

    func moveSelection(offset: Int, modifier: SelectionModifier = .none) {
        isAutoScrollEnabled = true
        guard !fileItems.isEmpty else { return }

        var newIndex = 0
        if let current = currentFile, let index = fileItems.firstIndex(of: current) {
            newIndex = index + offset
        } else {
            // If no selection, select first (or last if moving up?)
            if offset > 0 { newIndex = 0 } else { newIndex = fileItems.count - 1 }
        }

        // Clamp
        newIndex = max(0, min(newIndex, fileItems.count - 1))

        let newItem = fileItems[newIndex]
        // ⇧・⌘付きの矢印キーは、移動先を⇧クリック・⌘クリックしたのと同じ。
        select(newItem, modifier: modifier)
    }

    func moveUp(_ modifier: SelectionModifier = .none) {
        moveSelection(offset: -gridColumnsCount, modifier: modifier)
    }

    func moveDown(_ modifier: SelectionModifier = .none) {
        moveSelection(offset: gridColumnsCount, modifier: modifier)
    }

    func moveLeft(_ modifier: SelectionModifier = .none) {
        moveSelection(offset: -1, modifier: modifier)
    }

    func moveRight(_ modifier: SelectionModifier = .none) {
        moveSelection(offset: 1, modifier: modifier)
    }

    func selectFile(
        _ item: FileItem, toggle: Bool = false, extend: Bool = false, autoScroll: Bool = true
    ) {
        select(item, modifier: extend ? .extend : (toggle ? .toggle : .none), autoScroll: autoScroll)
    }

    /// 選択の規則（クリック・矢印キー共通）。
    /// - 修飾なし：その1枚だけを選び、起点もそこにする。
    /// - ⌘：今の選択を確定し、対象を足す（選択済みなら外す）。起点は対象、モードは足した／外したで決まる。
    /// - ⇧：起点から対象までの範囲を、確定済みの選択に足す（解除モードなら外す）。範囲は毎回置き換えるので、
    ///   戻れば縮む。確定済みの選択と起点は変えない。
    /// いずれもカレントは対象になる（⌘で外した画像でも、詳細ペインはその画像のまま）。
    func select(_ item: FileItem, modifier: SelectionModifier, autoScroll: Bool = true) {
        isAutoScrollEnabled = autoScroll
        isApplyingSelection = true
        defer { isApplyingSelection = false }
        switch modifier {
        case .none:
            selectionBase = [item]
            selectionAnchor = item
            selectionMode = .add
            selectedFiles = [item]
        case .toggle:
            var base = selectedFiles
            if base.contains(item) {
                base.remove(item)
                selectionMode = .remove
            } else {
                base.insert(item)
                selectionMode = .add
            }
            selectionBase = base
            selectionAnchor = item
            selectedFiles = base
        case .extend:
            let anchor = selectionAnchor.flatMap { anchor in fileItems.contains(anchor) ? anchor : nil }
                ?? currentFile ?? item
            if selectionAnchor != anchor {
                selectionAnchor = anchor
                selectionBase = selectedFiles
                selectionMode = .add
            }
            guard let from = fileItems.firstIndex(of: anchor), let to = fileItems.firstIndex(of: item) else {
                selectedFiles = selectionBase.union([item])
                break
            }
            let range = Set(fileItems[min(from, to)...max(from, to)])
            selectedFiles = selectionMode == .add
                ? selectionBase.union(range) : selectionBase.subtracting(range)
        }
        currentFile = item
    }

    func toggleSelection(_ item: FileItem) {
        selectFile(item, toggle: true)
    }

    func selectRange(to item: FileItem) {
        selectFile(item, extend: true)
    }

    // MARK: - Metadata Editing Overloads

    // MARK: - Metadata Editing Overloads

    func updateRating(for item: FileItem, rating: Int) {
        // RAW Restriction: Only allow if in Catalog mode
        if appMode == .folders
            && FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
        {
            Logger.shared.log(
                "MainViewModel: Skipped rating update for RAW file in Folders mode: \(item.name)")
            return
        }

        // Update Metadata Cache
        if var meta = metadataCache[item.url.standardizedFileURL] {
            meta.rating = rating
            metadataCache[item.url.standardizedFileURL] = meta
        } else {
            var meta = ExifMetadata()
            meta.rating = rating
            metadataCache[item.url.standardizedFileURL] = meta
        }

        // Update allFiles and fileItems (optimistic in-place update)
        // allFiles is the source for applyFilter in folder mode, so rating must be updated immediately.
        if let idx = allFiles.firstIndex(where: { $0.id == item.id }) {
            allFiles[idx].rating = rating
        }
        if let idx = fileItems.firstIndex(where: { $0.id == item.id }) {
            fileItems[idx].rating = rating
        }
        // Wait, GridView uses FileItem. If FileItem doesn't have rating, how is it shown?
        // GridView uses AsyncThumbnailView. Does it show rating?
        // DetailView shows rating.
        // If FileItem doesn't have rating property, we can't update it in FileItem.
        // But we should check if FileItem has rating.
        // FileItem definition:
        // public struct FileItem: Identifiable, Hashable, Sendable { ... var rating: Int? ... }
        // Let's assume it has it or we need to add it?
        // Checking FileItem definition...
        // If it doesn't, we can't update it. But the user issue was about LABELS.
        // Labels ARE in FileItem.

        // For Rating, we just persist.

        Task {
            // Update Core Data
            let context = persistenceController.newBackgroundContext()
            await context.perform {
                let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()

                if let uuid = item.uuid {
                    request.predicate = NSPredicate(format: "id == %@", uuid as CVarArg)
                } else {
                    // Fallback: Search by Path (for Folder Mode items not yet linked)
                    request.predicate = NSPredicate(format: "originalPath == %@", item.url.path)
                }

                if let mediaItems = try? context.fetch(request), !mediaItems.isEmpty {
                    for mediaItem in mediaItems {
                        mediaItem.rating = Int16(rating)
                    }
                    try? context.save()
                    Logger.shared.log(
                        "MainViewModel: Saved rating \(rating) for item \(item.url.lastPathComponent)"
                    )
                } else {
                    Logger.shared.log(
                        "MainViewModel: No MediaItem found for rating update: \(item.url.lastPathComponent)"
                    )
                }
            }

            // Write to file (XMP/Exif)
            await self.writeMetadataBatch(to: [item.url], rating: rating, label: nil)

            await MainActor.run {
                self.applyFilter()
            }
        }
    }

    func updateColorLabel(for item: FileItem, label: String?) {
        updateColorLabel(for: [item], label: label)
    }

    public func setRating(_ rating: Int, for items: [FileItem]) {
        updateRating(for: items, rating: rating)
    }

    func updateRating(for items: [FileItem], rating: Int) {
        // 1. Update Metadata Cache + allFiles/fileItems (Optimistic) - Skip RAW in Folders mode
        for item in items {
            // In Folders mode, skip RAW files
            if appMode == .folders
                && FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
            {
                continue
            }

            if var meta = metadataCache[item.url.standardizedFileURL] {
                meta.rating = rating
                metadataCache[item.url.standardizedFileURL] = meta
            } else {
                var meta = ExifMetadata()
                meta.rating = rating
                metadataCache[item.url.standardizedFileURL] = meta
            }

            // Also update allFiles and fileItems in-place so applyFilter reflects immediately
            if let idx = allFiles.firstIndex(where: { $0.id == item.id }) {
                allFiles[idx].rating = rating
            }
            if let idx = fileItems.firstIndex(where: { $0.id == item.id }) {
                fileItems[idx].rating = rating
            }
        }

        // 2. Persist (Async)
        Task {
            // Update Core Data
            let context = persistenceController.newBackgroundContext()
            await context.perform {
                for item in items {
                    let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                    if let uuid = item.uuid {
                        request.predicate = NSPredicate(format: "id == %@", uuid as CVarArg)
                    } else {
                        request.predicate = NSPredicate(format: "originalPath == %@", item.url.path)
                    }

                    if let mediaItems = try? context.fetch(request),
                        let mediaItem = mediaItems.first
                    {
                        mediaItem.rating = Int16(rating)
                    }
                }
                try? context.save()
            }

            // Write to File (Batch) - Filter RAW files in Folders mode
            let editableItems: [FileItem]
            if self.appMode == .folders {
                editableItems = items.filter {
                    !FileConstants.rawExtensions.contains($0.url.pathExtension.lowercased())
                }
            } else {
                editableItems = items
            }
            let urls = editableItems.map { $0.url }
            await self.writeMetadataBatch(to: urls, rating: rating, label: nil)

            await MainActor.run {
                self.applyFilter()
            }
        }
    }

    func updateColorLabel(for items: [FileItem], label: String?) {
        // Batch update to prevent UI thrashing

        // Update Metadata Cache (Optimistic)
        for item in items {
            // In Folders mode, skip RAW files
            if appMode == .folders
                && FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
            {
                continue
            }

            if var meta = metadataCache[item.url.standardizedFileURL] {
                meta.colorLabel = label
                metadataCache[item.url.standardizedFileURL] = meta
            } else {
                var meta = ExifMetadata()
                meta.colorLabel = label
                metadataCache[item.url.standardizedFileURL] = meta
            }
        }

        var updatedItems: [FileItem] = []

        // 1. Update allFiles and fileItems
        for item in items {
            // In Folders mode, skip RAW files for in-memory update (they are read-only)
            if appMode == .folders
                && FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
            {
                continue
            }

            var updatedItem: FileItem?

            // Update allFiles
            if let index = allFiles.firstIndex(where: { $0.id == item.id }) {
                var newItem = allFiles[index]
                newItem.colorLabel = label
                allFiles[index] = newItem
                updatedItems.append(newItem)
                updatedItem = newItem
            }

            // Update fileItems
            if let index = fileItems.firstIndex(where: { $0.id == item.id }) {
                var newItem = fileItems[index]
                newItem.colorLabel = label
                fileItems[index] = newItem
                if updatedItem == nil { updatedItem = newItem }
            }

            // Update selectedFiles
            if let oldItem = selectedFiles.first(where: { $0.id == item.id }) {
                selectedFiles.remove(oldItem)
                var newItem = oldItem
                newItem.colorLabel = label
                selectedFiles.insert(newItem)
                if updatedItem == nil { updatedItem = newItem }
            }

            // Update currentFile
            if currentFile?.id == item.id {
                if let updated = updatedItem {
                    currentFile = updated
                } else {
                    var newItem = currentFile!
                    newItem.colorLabel = label
                    currentFile = newItem
                }
            }

            // Update Metadata Cache
            if var meta = metadataCache[item.url.standardizedFileURL] {
                meta.colorLabel = label
                metadataCache[item.url.standardizedFileURL] = meta
            } else {
                var meta = ExifMetadata()
                meta.colorLabel = label
                metadataCache[item.url.standardizedFileURL] = meta
            }
        }

        // 2. Update selectedFiles (Batch)
        for newItem in updatedItems {
            if let oldSelected = selectedFiles.first(where: { $0.id == newItem.id }) {
                selectedFiles.remove(oldSelected)
                selectedFiles.insert(newItem)
            }
        }

        // 3. Persist (Async)
        Task {
            // Update Core Data
            let context = persistenceController.newBackgroundContext()
            await context.perform {
                for item in items {
                    let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                    if let uuid = item.uuid {
                        request.predicate = NSPredicate(format: "id == %@", uuid as CVarArg)
                    } else {
                        request.predicate = NSPredicate(format: "originalPath == %@", item.url.path)
                    }

                    if let mediaItems = try? context.fetch(request),
                        let mediaItem = mediaItems.first
                    {
                        mediaItem.colorLabel = label
                    }
                }
                try? context.save()
            }

            // Write to File (Batch)
            let urls = items.map { $0.url }
            // For label update, we pass rating: nil (preserve rating)
            await self.writeMetadataBatch(to: urls, rating: nil, label: label ?? "")

            await MainActor.run {
                self.applyFilter()
            }
        }
    }

    // MARK: - Lens metadata (Exif LensMake / LensModel)

    public enum LensMetadataField: Sendable {
        case lensMake(String)
        case lensModel(String)
    }

    /// Apply lens maker or lens name. Updates `metadataCache`, Core Data when a `MediaItem` exists, and embedded metadata on non-RAW files via ExifTool (same RAW/file split as rating).
    public func applyLensMetadata(for items: [FileItem], field: LensMetadataField) {
        let updateMake: Bool
        let makeRaw: String?
        let updateModel: Bool
        let modelRaw: String?
        switch field {
        case .lensMake(let s):
            updateMake = true
            makeRaw = s
            updateModel = false
            modelRaw = nil
        case .lensModel(let s):
            updateMake = false
            makeRaw = nil
            updateModel = true
            modelRaw = s
        }

        for item in items {
            // Match rating batch: skip in-memory EXIF cache updates for RAW in folder mode
            if appMode == .folders,
                FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
            {
                continue
            }

            let urlKey = item.url.standardizedFileURL
            if var meta = metadataCache[urlKey] {
                if updateMake, let s = makeRaw {
                    let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    meta.lensMake = v.isEmpty ? nil : v
                }
                if updateModel, let s = modelRaw {
                    let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    meta.lensModel = v.isEmpty ? nil : v
                }
                metadataCache[urlKey] = meta
            } else {
                var meta = ExifMetadata()
                if updateMake, let s = makeRaw {
                    let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    meta.lensMake = v.isEmpty ? nil : v
                }
                if updateModel, let s = modelRaw {
                    let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    meta.lensModel = v.isEmpty ? nil : v
                }
                metadataCache[urlKey] = meta
            }
        }

        Task {
            let context = persistenceController.newBackgroundContext()
            await context.perform {
                for item in items {
                    let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                    if let uuid = item.uuid {
                        request.predicate = NSPredicate(format: "id == %@", uuid as CVarArg)
                    } else {
                        request.predicate = NSPredicate(format: "originalPath == %@", item.url.path)
                    }
                    guard let mediaItem = try? context.fetch(request).first else { continue }

                    let exif = mediaItem.exifData ?? ExifData(context: context)
                    if mediaItem.exifData == nil {
                        exif.id = UUID()
                        mediaItem.exifData = exif
                    }
                    if updateMake, let s = makeRaw {
                        let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        exif.lensMake = v.isEmpty ? nil : v
                    }
                    if updateModel, let s = modelRaw {
                        let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        exif.lensModel = v.isEmpty ? nil : v
                    }
                }
                try? context.save()
            }

            let urlsForExif = items.compactMap { item -> URL? in
                let ext = item.url.pathExtension.lowercased()
                if FileConstants.rawExtensions.contains(ext) { return nil }
                return item.url
            }

            if !urlsForExif.isEmpty {
                await self.writeLensMetadataBatch(
                    to: urlsForExif,
                    updateLensMake: updateMake,
                    lensMake: makeRaw,
                    updateLensModel: updateModel,
                    lensModel: modelRaw)
            }

            await MainActor.run {
                self.applyFilter()
            }
        }
    }

    nonisolated private func writeLensMetadataBatch(
        to urls: [URL],
        updateLensMake: Bool,
        lensMake: String?,
        updateLensModel: Bool,
        lensModel: String?
    ) async {
        guard !urls.isEmpty, updateLensMake || updateLensModel else { return }

        await MainActor.run {
            self.isUpdatingMetadata = true
        }
        FileSystemMonitor.shared.suspend()

        defer {
            Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                FileSystemMonitor.shared.resume()

                await MainActor.run {
                    self.isUpdatingMetadata = false
                }
            }
        }

        let paths = ["/usr/local/bin/exiftool", "/opt/homebrew/bin/exiftool", "/usr/bin/exiftool"]
        var exifToolPath = "/usr/local/bin/exiftool"
        for path in paths where FileManager.default.fileExists(atPath: path) {
            exifToolPath = path
            break
        }
        guard FileManager.default.fileExists(atPath: exifToolPath) else {
            Logger.shared.log("ExifTool not found; skipping lens metadata file write.")
            return
        }

        var args = ["-overwrite_original"]
        if updateLensMake, let s = lensMake {
            let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
            args.append(v.isEmpty ? "-LensMake=" : "-LensMake=\(v)")
        }
        if updateLensModel, let s = lensModel {
            let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
            args.append(v.isEmpty ? "-LensModel=" : "-LensModel=\(v)")
        }
        args.append(contentsOf: urls.map { $0.path })

        Logger.shared.log("ExifTool Lens metadata batch (\(urls.count) files): \(args)")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: exifToolPath)
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            process.waitUntilExit()
            for url in urls {
                ExifReader.shared.invalidateCache(for: url)
            }
        } catch {
            Logger.shared.log("ExifTool lens batch failed: \(error)")
        }
    }

    // MARK: - Favorite and Flag Status

    func toggleFavorite(for items: [FileItem]) {
        // guard appMode == .catalog else { return } // Allow for non-catalog too (RGB only)

        // Determine target state
        // If ALL are favorites -> Turn OFF
        // Otherwise (mixed or all off) -> Turn ON
        // In Folders mode, only consider editable files (non-RAW)
        let editableItems: [FileItem]
        if appMode == .folders {
            editableItems = items.filter {
                !FileConstants.rawExtensions.contains($0.url.pathExtension.lowercased())
            }
        } else {
            editableItems = items
        }

        // If no editable items, do nothing (or default to false)
        guard !editableItems.isEmpty else { return }

        let allFavorites = editableItems.allSatisfy { $0.isFavorite == true }
        let newStatus = !allFavorites

        // Batch update allFiles and fileItems
        var updatedItems: [FileItem] = []

        for item in items {
            // In Folders mode, skip RAW files for in-memory update (they are read-only)
            if appMode == .folders
                && FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
            {
                continue
            }

            var updatedItem: FileItem?

            // Update allFiles
            if let index = allFiles.firstIndex(where: { $0.id == item.id }) {
                var newItem = allFiles[index]
                newItem.isFavorite = newStatus
                allFiles[index] = newItem
                updatedItems.append(newItem)
                updatedItem = newItem
            }

            // Update fileItems
            if let index = fileItems.firstIndex(where: { $0.id == item.id }) {
                var newItem = fileItems[index]
                newItem.isFavorite = newStatus
                fileItems[index] = newItem
                if updatedItem == nil { updatedItem = newItem }
            }

            // Update selectedFiles
            if let oldItem = selectedFiles.first(where: { $0.id == item.id }) {
                selectedFiles.remove(oldItem)
                var newItem = oldItem
                newItem.isFavorite = newStatus
                selectedFiles.insert(newItem)
                if updatedItem == nil { updatedItem = newItem }
            }

            // Update currentFile
            if currentFile?.id == item.id {
                if let updated = updatedItem {
                    currentFile = updated
                } else {
                    var newItem = currentFile!
                    newItem.isFavorite = newStatus
                    currentFile = newItem
                }
            }

            // Update Metadata Cache
            if var meta = metadataCache[item.url.standardizedFileURL] {
                meta.isFavorite = newStatus
                metadataCache[item.url.standardizedFileURL] = meta
            } else {
                var meta = ExifMetadata()
                meta.isFavorite = newStatus
                metadataCache[item.url.standardizedFileURL] = meta
            }
        }

        // Update Core Data
        let controller = self.persistenceController
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            let context = controller.container.viewContext
            await context.perform {
                let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                for item in items {
                    if let uuid = item.uuid {
                        request.predicate = NSPredicate(format: "id == %@", uuid as CVarArg)
                    } else {
                        request.predicate = NSPredicate(format: "originalPath == %@", item.url.path)
                    }

                    if let mediaItems = try? context.fetch(request),
                        let mediaItem = mediaItems.first
                    {
                        // Toggle logic inside loop to match memory update
                        // But we need to know the NEW status.
                        // Since we iterate, we can't easily batch this if status differs per item.
                        // But toggleFavorite is usually called on selection.
                        // If selection has mixed state, toggle might be weird.
                        // Usually "Toggle" means "Flip".
                        // But here we rely on memory state.
                        // Let's use the memory state we just updated?
                        // But we are in detached task.
                        // We should pass the new status map or just re-fetch and toggle?
                        // Use the newStatus calculated from the selection state
                        mediaItem.isFavorite = newStatus
                    }
                }
                try? context.save()
            }

            await MainActor.run {
                self.applyFilter()
            }
        }

        // Persist to File Metadata (XMP/Exif)
        // This handles non-catalog files (RGB) and updates catalog files too.
        // writeMetadataBatch filters out RAWs internally, but we filter here too to be safe and avoid any side effects.
        let urls = editableItems.map { $0.url }
        Task {
            await writeMetadataBatch(to: urls, rating: nil, label: nil, isFavorite: newStatus)
        }
    }

    func setFlagStatus(for items: [FileItem], status: Int16) {
        // guard appMode == .catalog else { return } // Allow for non-catalog too (RGB only)

        // Batch update allFiles and fileItems
        var updatedItems: [FileItem] = []

        for item in items {
            // In Folders mode, skip RAW files for in-memory update (they are read-only)
            if appMode == .folders
                && FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased())
            {
                continue
            }

            var updatedItem: FileItem?

            // Update allFiles
            if let index = allFiles.firstIndex(where: { $0.id == item.id }) {
                var newItem = allFiles[index]
                newItem.flagStatus = status
                allFiles[index] = newItem
                updatedItems.append(newItem)
                updatedItem = newItem
            }

            // Update fileItems
            if let index = fileItems.firstIndex(where: { $0.id == item.id }) {
                var newItem = fileItems[index]
                newItem.flagStatus = status
                fileItems[index] = newItem
                if updatedItem == nil { updatedItem = newItem }
            }

            // Update selectedFiles
            if let oldItem = selectedFiles.first(where: { $0.id == item.id }) {
                selectedFiles.remove(oldItem)
                var newItem = oldItem
                newItem.flagStatus = status
                selectedFiles.insert(newItem)
                if updatedItem == nil { updatedItem = newItem }
            }

            // Update currentFile
            if currentFile?.id == item.id {
                if let updated = updatedItem {
                    currentFile = updated
                } else {
                    var newItem = currentFile!
                    newItem.flagStatus = status
                    currentFile = newItem
                }
            }

            // Update Metadata Cache
            if var meta = metadataCache[item.url.standardizedFileURL] {
                meta.flagStatus = Int(status)
                metadataCache[item.url.standardizedFileURL] = meta
            } else {
                var meta = ExifMetadata()
                meta.flagStatus = Int(status)
                metadataCache[item.url.standardizedFileURL] = meta
            }
        }

        // Update Core Data
        let controller = self.persistenceController
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            let context = controller.container.viewContext
            await context.perform {
                let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                for item in items {
                    if let uuid = item.uuid {
                        request.predicate = NSPredicate(format: "id == %@", uuid as CVarArg)
                    } else {
                        request.predicate = NSPredicate(format: "originalPath == %@", item.url.path)
                    }

                    if let mediaItems = try? context.fetch(request),
                        let mediaItem = mediaItems.first
                    {
                        mediaItem.flagStatus = status
                        mediaItem.isFlagged = (status != 0)  // Update legacy field
                    }
                }
                try? context.save()
            }

            await MainActor.run {
                self.applyFilter()
            }
        }

        // Persist to File Metadata (XMP/Exif)
        let urls = items.map { $0.url }
        Task {
            await writeMetadataBatch(to: urls, rating: nil, label: nil, flagStatus: Int(status))
        }
    }

    // MARK: - File System Operations

    public func setColorLabel(_ label: String?, for items: [FileItem]) {
        updateColorLabel(for: items, label: label)
    }

    public func setColorLabel(_ label: String?, for item: FileItem) {
        updateColorLabel(for: [item], label: label)
    }

    // moveUp/moveDown are already defined around line 2393
    // Removing duplicate definitions here

    func selectNext() {
        guard let current = currentFile, let index = fileItems.firstIndex(of: current) else {
            if let first = fileItems.first {
                selectFile(first)
            }
            return
        }
        if index < fileItems.count - 1 {
            selectFile(fileItems[index + 1])
        }
    }

    func selectPrevious() {
        guard let current = currentFile, let index = fileItems.firstIndex(of: current) else {
            return
        }
        if index > 0 {
            selectFile(fileItems[index - 1])
        }
    }

    func selectAll() {
        selectedFiles = Set(fileItems)
        currentFile = fileItems.last
    }

    func deselectAll() {
        selectedFiles.removeAll()
        currentFile = nil
    }

    func regenerateThumbnails(for items: [FileItem]) {
        let uuids = items.compactMap(\.uuid)
        guard !uuids.isEmpty else { return }

        // Fetch ObjectIDs for UUIDs
        let context = persistenceController.newBackgroundContext()
        context.perform {
            let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
            request.predicate = NSPredicate(format: "id IN %@", uuids)

            if let mediaItems = try? context.fetch(request) {
                let objectIDs = mediaItems.map { $0.objectID }

                Task { @MainActor in
                    ThumbnailGenerationService.shared.enqueue(items: objectIDs, regenerate: true)
                    Logger.shared.log(
                        "MainViewModel: Enqueued \(objectIDs.count) items for thumbnail regeneration."
                    )
                }
            }
        }
    }

    // MARK: - Catalog Update

    struct CatalogUpdateStats {
        var added: [URL] = []
        var removed: [URL] = []
        var updated: [URL] = []
        var metadataMismatches: [URL] = []

        var totalChanges: Int {
            added.count + removed.count + updated.count + metadataMismatches.count
        }
    }

    @Published var isScanningCatalog: Bool = false

    func triggerFolderUpdateCheck(folder: URL) {
        guard let catalog = currentCatalog else { return }
        isScanningCatalog = true
        Task {
            let stats = await checkForUpdates(catalog: catalog, scope: folder)
            await MainActor.run {
                self.updateStats = stats
                self.catalogToUpdate = catalog
                self.showUpdateConfirmation = true
                self.isScanningCatalog = false
            }
        }
    }

    func checkForUpdates(catalog: Catalog, scope: URL? = nil) async -> CatalogUpdateStats {
        let catalogID = catalog.objectID
        let context = persistenceController.newBackgroundContext()
        let root = scope?.standardizedFileURL

        return await Task.detached(priority: .utility) {
            let known = await context.perform {
                let request = MediaItem.fetchRequest()
                if let root {
                    let prefix = root.path == "/" ? "/" : root.path + "/"
                    request.predicate = NSPredicate(
                        format: "catalog == %@ AND originalPath BEGINSWITH %@", catalogID, prefix)
                } else {
                    request.predicate = NSPredicate(format: "catalog == %@", catalogID)
                }
                request.relationshipKeyPathsForPrefetching = ["exifData"]
                let items = (try? context.fetch(request)) ?? []
                return Dictionary(items.compactMap { item in
                    item.originalPath.map {
                        (URL(fileURLWithPath: $0).standardizedFileURL,
                         (item.modifiedDate, Int(item.rating), item.colorLabel, item.exifData != nil))
                    }
                }, uniquingKeysWith: { first, _ in first })
            }

            var stats = CatalogUpdateStats()
            var comparable: [URL] = []
            for (url, info) in known {
                guard !Task.isCancelled else { return CatalogUpdateStats() }
                if let attributes = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                   attributes.isDirectory == false, let date = attributes.contentModificationDate {
                    let ext = url.pathExtension.lowercased()
                    let isImage = FileConstants.allowedImageExtensions.contains(ext)
                    if info.0.map({ date.timeIntervalSince($0) > 1 }) == true || (isImage && !info.3) {
                        stats.updated.append(url)
                        ExifReader.shared.invalidateCache(for: url)
                    }
                    if isImage && !FileConstants.rawExtensions.contains(ext) { comparable.append(url) }
                } else if self.isVolumeMounted(for: url) {
                    stats.removed.append(url)
                }
            }

            let cached = await ExifReader.shared.readExifBatch(from: comparable)
            for (url, metadata) in cached {
                if let item = known[url], metadata.rating ?? 0 != item.1 || metadata.colorLabel != item.2 {
                    stats.metadataMismatches.append(url)
                }
            }

            if let root {
                let discovered = (try? FileSystemService.shared.getFiles(in: root, recursive: true, fetchMetadata: false)) ?? []
                stats.added = discovered.map(\.url).filter { known[$0] == nil }
            } else {
                let folders = Set(known.keys.map { $0.deletingLastPathComponent().standardizedFileURL })
                for folder in folders {
                    let discovered = (try? FileSystemService.shared.getFiles(in: folder, fetchMetadata: false)) ?? []
                    stats.added.append(contentsOf: discovered.map(\.url).filter { known[$0] == nil })
                }
            }
            return stats
        }.value
    }

    func cleanup() {
        cancelFolderWork()
    }

    func refreshFileAttributes(for url: URL? = nil) async {
        // If url is provided, we could optimize to only refresh that file,
        // but for now we refresh all current items to be safe and simple,
        // or filter if needed.
        // The Sidebar calls this with a folder URL.
        // If the folder URL matches currentFolder, we refresh.

        if let url = url, let current = currentFolder?.url, url != current {
            // Refreshing a different folder? Maybe just ignore or reload if it's the one being viewed.
            return
        }

        // Refresh attributes (Color Label, Size, Date) from disk for current fileItems
        // This is crucial for Catalog Mode sync where we don't reload from disk fully
        let items = fileItems
        Task {
            var updates: [UUID: (String?, Int64?, Date?)] = [:]

            for item in items {
                let url = item.url
                // Use fresh URL to ensure no caching issues
                let freshURL = URL(fileURLWithPath: url.path)

                // Read attributes
                if let resourceValues = try? freshURL.resourceValues(forKeys: [
                    .labelNumberKey, .tagNamesKey, .fileSizeKey, .creationDateKey,
                    .contentModificationDateKey,
                ]) {
                    let label = FileSystemService.shared.getColorLabel(from: freshURL)
                    let size = resourceValues.fileSize.map { Int64($0) }
                    let date = resourceValues.creationDate

                    if let uuid = item.uuid {
                        updates[uuid] = (label, size, date)
                    }
                }
            }

            await MainActor.run {
                // Update fileItems
                var newItems = self.fileItems
                for i in 0..<newItems.count {
                    if let uuid = newItems[i].uuid, let update = updates[uuid] {
                        var newItem = newItems[i]
                        newItem.colorLabel = update.0
                        // newItem.fileSize = update.1 // FileItem properties are let? No, I made colorLabel var.
                        // I should make others var too if needed, or create new FileItem.
                        // Let's create new FileItem to be safe and immutable-ish
                        newItems[i] = FileItem(
                            url: newItem.url, isDirectory: newItem.isDirectory,
                            isAvailable: newItem.isAvailable, uuid: newItem.uuid,
                            colorLabel: update.0, isFavorite: newItem.isFavorite,
                            flagStatus: newItem.flagStatus, fileCount: newItem.fileCount,
                            creationDate: update.2, modificationDate: newItem.modificationDate,
                            fileSize: update.1, orientation: newItem.orientation)
                    }
                }
                self.fileItems = newItems

                // Update selectedFiles to reflect changes (crucial for Inspector sync)
                if !self.selectedFiles.isEmpty {
                    var newSelection = Set<FileItem>()
                    for item in self.selectedFiles {
                        if let newItem = newItems.first(where: { $0.url == item.url }) {
                            newSelection.insert(newItem)
                        } else {
                            newSelection.insert(item)
                        }
                    }
                    self.selectedFiles = newSelection
                }

                // Update MetadataCache for label (if we store it there)
                for (uuid, update) in updates {
                    if let item = newItems.first(where: { $0.uuid == uuid }) {
                        if var meta = self.metadataCache[item.url.standardizedFileURL] {
                            meta.colorLabel = update.0
                            self.metadataCache[item.url.standardizedFileURL] = meta
                        }
                    }
                }

                Logger.shared.log("MainViewModel: Refreshed attributes for \(updates.count) items.")
            }

            // Optional: Update Core Data in background?
            // This ensures persistence.
            if !updates.isEmpty {
                let context = self.persistenceController.newBackgroundContext()
                await context.perform {
                    for (uuid, update) in updates {
                        // Fetch MediaItem by UUID
                        let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
                        request.predicate = NSPredicate(format: "id == %@", uuid as CVarArg)
                        if let mediaItem = try? context.fetch(request).first {
                            mediaItem.colorLabel = update.0
                            if let size = update.1 { mediaItem.fileSize = size }
                            // mediaItem.creationDate = update.2 // If we want to sync date
                        }
                    }
                    try? context.save()
                }
            }
        }
    }

    // MARK: - Delete Confirmation
    @Published var showDeleteConfirmation = false
    @Published var itemsToDelete: [FileItem] = []

    func confirmDelete(_ items: [FileItem]) {
        self.itemsToDelete = items
        self.showDeleteConfirmation = true
    }

    func performDelete() {
        for item in itemsToDelete {
            deleteFile(item)
        }
        itemsToDelete = []
        showDeleteConfirmation = false

        // Refresh to update counts
        refreshFolders()
    }

    // MARK: - Layout

    @Published var isPreviewVisible = true

    func togglePreviewLayout() {
        isPreviewVisible.toggle()
    }

    // MARK: - Folder Operations

    @Published var showMoveConfirmation = false
    @Published var moveSourceURL: URL?
    @Published var moveDestinationURL: URL?
    @Published var showError = false
    @Published var errorMessage = ""

    func moveFolderToTrash(_ url: URL) {
        print("DEBUG moveFolderToTrash called: \(url.path)")
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            Logger.shared.log("MainViewModel: Moved folder to trash \(url.path)")
            if let current = currentFolder {
                let deletedPath = url.standardizedFileURL.path
                let currentPath = current.url.standardizedFileURL.path
                if currentPath == deletedPath || currentPath.hasPrefix(deletedPath + "/") {
                    closeFolder()
                }
            }
            fileSystemRefreshID = UUID()
        } catch {
            print("DEBUG moveFolderToTrash error: \(error)")
            Logger.shared.log("MainViewModel: Failed to move folder to trash: \(error.localizedDescription)")
            let alert = NSAlert()
            alert.messageText = "Failed to Move to Trash"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    func createFolder(at parentURL: URL, name: String) {
        let newURL = parentURL.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: newURL, withIntermediateDirectories: false)
            Logger.shared.log("MainViewModel: Created folder \(newURL.path)")
            // FileSystemMonitor should handle refresh

            // Trigger Sidebar Refresh
            Task { @MainActor in
                self.fileSystemRefreshID = UUID()
            }
        } catch {
            Logger.shared.log(
                "MainViewModel: Failed to create folder: \(error.localizedDescription)")
            self.errorMessage = "Failed to create folder: \(error.localizedDescription)"
            self.showError = true
        }
    }
    // MARK: - Catalog Sync Feature

    @Published var showUpdateConfirmation = false
    @Published var updateStats: CatalogUpdateStats?
    @Published var catalogToUpdate: Catalog?
    @Published var isSyncingCatalog = false

    // Unified check method (called by both Context Menu and Tools Menu)
    func triggerCatalogUpdateCheck(for catalog: Catalog? = nil) {
        let target = catalog ?? currentCatalog
        guard let target = target else { return }
        catalogToUpdate = target

        Task {
            let stats = await checkForUpdates(catalog: target)
            await MainActor.run {
                self.updateStats = stats
                self.showUpdateConfirmation = true
            }
        }
    }

    func optimizeCatalog() {
        Task { await removeOrphanedCatalogThumbnails() }
    }

    func removeOrphanedCatalogThumbnails() async {
        guard currentCatalog != nil, let store = ThumbnailCacheService.shared.offlinePreviews() else { return }
        let context = persistenceController.newBackgroundContext()
        await context.perform {
            let request = NSFetchRequest<NSDictionary>(entityName: "MediaItem")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["id"]
            do {
                try store.removeOrphans {
                    let entries = try context.fetch(request)
                    return Set(entries.compactMap { $0["id"] as? UUID })
                }
            } catch {
                Logger.shared.log("未参照のプレビューを整理できませんでした: \(error)")
            }
        }
    }

    // Legacy method removed or redirected
    // checkForMetadataMismatches is implemented above

    // ... (checkForUpdates implementation is fine, but we need to ensure it returns stats)

    enum MetadataResolutionStrategy {
        case preferCatalog
        case preferFile
    }

    func performCatalogUpdate(
        catalog: Catalog, stats: CatalogUpdateStats, strategy: MetadataResolutionStrategy? = nil
    ) {
        guard !isSyncingCatalog, !isImporting, catalog.managedObjectContext != nil else { return }
        let catalogID = catalog.objectID
        let context = persistenceController.newBackgroundContext()
        let repository = mediaRepository
        isSyncingCatalog = true

        Task {
            defer {
                isSyncingCatalog = false
                showUpdateConfirmation = false
            }
            do {
                let imported = try await repository.importMediaItems(
                    from: stats.added, to: catalogID, progress: nil)
                let metadataURLs = Set(stats.updated + (strategy == .preferFile ? stats.metadataMismatches : []))
                metadataURLs.forEach { ExifReader.shared.invalidateCache(for: $0) }
                let metadata = await ExifReader.shared.readExifBatch(from: Array(metadataURLs))
                let deleted = try await context.perform {
                    let removed = Set(stats.removed.filter { self.isVolumeMounted(for: $0) }.map(\.path))
                    let updated = Set(stats.updated.map(\.path))
                    let mismatches = Set(stats.metadataMismatches.map(\.path))
                    let paths = Array(removed.union(updated).union(mismatches))

                    var deleted: [(NSManagedObjectID, UUID?)] = []
                    for chunk in paths.chunked(into: 400) {
                        let request = MediaItem.fetchRequest()
                        request.predicate = NSPredicate(
                            format: "catalog == %@ AND originalPath IN %@", catalogID, chunk)
                        for item in try context.fetch(request) {
                            guard let path = item.originalPath else { continue }
                            let url = URL(fileURLWithPath: path)
                            if removed.contains(path) {
                                deleted.append((item.objectID, item.id))
                                context.delete(item)
                                continue
                            }
                            if updated.contains(path), let exif = metadata[url] {
                                MediaRepository.applyExifMetadata(exif, to: item, in: context)
                            }
                            if mismatches.contains(path) {
                                switch strategy {
                                case .preferFile:
                                    if let exif = metadata[url] {
                                        item.rating = Int16(min(max(exif.rating ?? 0, 0), 5))
                                        item.colorLabel = exif.colorLabel
                                    }
                                case .preferCatalog:
                                    self.writeMetadata(to: url, rating: Int(item.rating), label: item.colorLabel,
                                                       isFavorite: item.isFavorite, flagStatus: Int(item.flagStatus))
                                case nil:
                                    break
                                }
                            }
                            if let attributes = try? FileManager.default.attributesOfItem(atPath: path) {
                                item.fileSize = (attributes[.size] as? Int64) ?? item.fileSize
                                item.modifiedDate = attributes[.modificationDate] as? Date
                                item.fileExists = true
                            }
                        }
                    }
                    if context.hasChanges { try context.save() }
                    return deleted
                }
                ThumbnailGenerationService.shared.cancelGeneration(for: deleted.map(\.0))
                if currentCatalog?.objectID == catalogID {
                    for (_, uuid) in deleted {
                        if let uuid { ThumbnailCacheService.shared.deleteThumbnail(for: uuid) }
                    }
                    await refreshCatalogAfterImport(catalogID)
                    ThumbnailGenerationService.shared.enqueue(items: imported)
                }
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    nonisolated private func isVolumeMounted(for url: URL) -> Bool {
        let components = url.pathComponents
        if components.count > 2 && components[1] == "Volumes" {
            let volumePath = "/" + components[1] + "/" + components[2]
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: volumePath, isDirectory: &isDir)
                && isDir.boolValue
        }
        return true  // Internal drive (always mounted)
    }

    nonisolated private func writeMetadata(
        to url: URL, rating: Int, label: String?, isFavorite: Bool? = nil, flagStatus: Int? = nil
    ) {
        // Enforce Read-Only for RAW files
        let ext = url.pathExtension.lowercased()
        if FileConstants.rawExtensions.contains(ext) {
            Logger.shared.log("Skipping ExifTool write for RAW file: \(url.lastPathComponent)")
            return
        }

        // Find ExifTool
        let paths = ["/usr/local/bin/exiftool", "/opt/homebrew/bin/exiftool", "/usr/bin/exiftool"]
        var exifToolPath = "/usr/local/bin/exiftool"
        for path in paths {
            if FileManager.default.fileExists(atPath: path) {
                exifToolPath = path
                break
            }
        }

        var args = ["-overwrite_original"]

        // Handle Rating
        if rating > 0 {
            args.append("-Rating=\(rating)")
            args.append("-XMP:Rating=\(rating)")
        } else {
            // Clear rating if 0
            args.append("-Rating=")
            args.append("-XMP:Rating=")
        }

        // Handle Label
        if let label = label, !label.isEmpty {
            args.append("-Label=\(label)")
            args.append("-XMP:Label=\(label)")
            args.append("-XMP-xmp:Label=\(label)")

            // Map to Urgency for backward compatibility
            var urgency: Int?
            switch label.lowercased() {
            case "red": urgency = 1
            case "orange": urgency = 2
            case "yellow": urgency = 3
            case "green": urgency = 4
            case "blue": urgency = 5
            case "purple": urgency = 6
            case "gray": urgency = 7
            default: urgency = nil
            }

            if let u = urgency {
                args.append("-Photoshop:Urgency=\(u)")
            }
        } else {
            // Clear label if nil or empty
            args.append("-Label=")
            args.append("-XMP:Label=")
            args.append("-XMP-xmp:Label=")
            args.append("-XMP-xmp:Label=")
            args.append("-Photoshop:Urgency=")
        }

        // Handle Favorite
        if let isFavorite = isFavorite {
            if isFavorite {
                args.append("-Subject+=Favorite")
                args.append("-Keywords+=Favorite")
            } else {
                args.append("-Subject-=Favorite")
                args.append("-Keywords-=Favorite")
            }
        }

        // Handle Flag
        if let flagStatus = flagStatus {
            // Remove old flags
            args.append("-Subject-=Pick")
            args.append("-Keywords-=Pick")
            args.append("-Subject-=Reject")
            args.append("-Keywords-=Reject")

            if flagStatus == 1 {
                args.append("-Subject+=Pick")
                args.append("-Keywords+=Pick")
            } else if flagStatus == -1 {
                args.append("-Subject+=Reject")
                args.append("-Keywords+=Reject")
            }
        }

        Logger.shared.log("ExifTool Writing to \(url.lastPathComponent): \(args)")

        args.append(url.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: exifToolPath)
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe  // Capture stderr too

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if let output = String(data: data, encoding: .utf8), !output.isEmpty {
                Logger.shared.log("ExifTool Output: \(output)")
            }

            // Sync with Finder Tags (Modern replacement for Label)
            if let label = label {
                var tags: [String] = []
                switch label.lowercased() {
                case "red": tags = ["Red"]
                case "orange": tags = ["Orange"]
                case "yellow": tags = ["Yellow"]
                case "green": tags = ["Green"]
                case "blue": tags = ["Blue"]
                case "purple": tags = ["Purple"]
                case "gray": tags = ["Gray"]
                case "none", "": tags = []
                default: tags = []
                }

                var url = url
                try? (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
            }

            // Invalidate Cache
            ExifReader.shared.invalidateCache(for: url)

        } catch {
            Logger.shared.log("ExifTool Failed: \(error)")
        }
    }

    nonisolated func writeMetadataBatch(
        to urls: [URL], rating: Int?, label: String?, isFavorite: Bool? = nil,
        flagStatus: Int? = nil
    ) async {
        guard !urls.isEmpty else { return }

        // Set flag to prevent reload
        await MainActor.run {
            self.isUpdatingMetadata = true
        }

        // Suspend FileSystemMonitor
        FileSystemMonitor.shared.suspend()

        defer {
            Task {
                // Resume after delay to ensure we catch the event
                try? await Task.sleep(nanoseconds: 1_000_000_000)  // 1.0s
                FileSystemMonitor.shared.resume()

                await MainActor.run {
                    self.isUpdatingMetadata = false
                }
            }
        }

        // Filter out RAW files
        let safeUrls = urls.filter { url in
            let ext = url.pathExtension.lowercased()
            if FileConstants.rawExtensions.contains(ext) {
                Logger.shared.log(
                    "Skipping ExifTool batch write for RAW file: \(url.lastPathComponent)")
                return false
            }
            return true
        }

        guard !safeUrls.isEmpty else {
            Logger.shared.log("No safe files to write to in batch.")
            return
        }

        // Find ExifTool
        let paths = ["/usr/local/bin/exiftool", "/opt/homebrew/bin/exiftool", "/usr/bin/exiftool"]
        var exifToolPath = "/usr/local/bin/exiftool"
        for path in paths {
            if FileManager.default.fileExists(atPath: path) {
                exifToolPath = path
                break
            }
        }

        var args = ["-overwrite_original"]

        // Handle Rating
        if let rating = rating {
            if rating > 0 {
                args.append("-Rating=\(rating)")
                args.append("-XMP:Rating=\(rating)")
            } else {
                args.append("-Rating=")
                args.append("-XMP:Rating=")
            }
        }

        // Handle Label
        if let label = label {
            if !label.isEmpty {
                args.append("-Label=\(label)")
                args.append("-XMP:Label=\(label)")
                args.append("-XMP-xmp:Label=\(label)")

                // Map to Urgency
                var urgency: Int?
                switch label.lowercased() {
                case "red": urgency = 1
                case "orange": urgency = 2
                case "yellow": urgency = 3
                case "green": urgency = 4
                case "blue": urgency = 5
                case "purple": urgency = 6
                case "gray": urgency = 7
                default: urgency = nil
                }

                if let u = urgency {
                    args.append("-Photoshop:Urgency=\(u)")
                }
            } else {
                args.append("-Label=")
                args.append("-XMP:Label=")
                args.append("-XMP-xmp:Label=")
                args.append("-Photoshop:Urgency=")
            }
        }

        // Handle Favorite
        if let isFavorite = isFavorite {
            if isFavorite {
                args.append("-Subject+=Favorite")
                args.append("-Keywords+=Favorite")
            } else {
                args.append("-Subject-=Favorite")
                args.append("-Keywords-=Favorite")
            }
        }

        // Handle Flag
        if let flagStatus = flagStatus {
            // Remove old flags
            args.append("-Subject-=Pick")
            args.append("-Keywords-=Pick")
            args.append("-Subject-=Reject")
            args.append("-Keywords-=Reject")

            if flagStatus == 1 {
                args.append("-Subject+=Pick")
                args.append("-Keywords+=Pick")
            } else if flagStatus == -1 {
                args.append("-Subject+=Reject")
                args.append("-Keywords+=Reject")
            }
        }

        // Append all file paths
        args.append(contentsOf: safeUrls.map { $0.path })

        Logger.shared.log("ExifTool Batch Writing to \(safeUrls.count) files: \(args)")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: exifToolPath)
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment

        do {
            try process.run()
            process.waitUntilExit()

            // Sync Finder Labels
            // Sync Finder Tags (Only for safeUrls i.e. non-RAW)
            if let label = label {
                var tags: [String] = []
                switch label.lowercased() {
                case "red": tags = ["Red"]
                case "orange": tags = ["Orange"]
                case "yellow": tags = ["Yellow"]
                case "green": tags = ["Green"]
                case "blue": tags = ["Blue"]
                case "purple": tags = ["Purple"]
                case "gray": tags = ["Gray"]
                case "none", "": tags = []
                default: tags = []
                }
                
                let tagColors = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]
                for url in safeUrls {
                    do {
                        var mutableURL = url
                        var values = try mutableURL.resourceValues(forKeys: [.tagNamesKey])
                        var currentTags = values.tagNames ?? []
                        // Remove existing color tags
                        currentTags.removeAll { tagColors.contains($0) }
                        // Add new
                        if !tags.isEmpty {
                            currentTags.append(contentsOf: tags)
                        }
                        
                        try (mutableURL as NSURL).setResourceValue(currentTags.isEmpty ? nil : currentTags, forKey: .tagNamesKey)
                    } catch {
                        Logger.shared.log("Failed to sync Finder tags for \(url.path): \(error)")
                    }
                }
            }

            // Invalidate Cache for ALL safe files, not just if label changed
            for url in safeUrls {
                ExifReader.shared.invalidateCache(for: url)
            }

        } catch {
            Logger.shared.log("ExifTool Batch failed to run: \(error)")
        }
    }

    // MARK: - File Operations Helpers

    nonisolated private func countFiles(at url: URL) -> Int {
        var count = 0
        // Count both files and directories to ensure progress bar moves for folder structures
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        {
            for _ in enumerator {
                count += 1
            }
        }
        return count
    }

    nonisolated private func copyWithProgress(
        from source: URL, to destination: URL, totalItems: Int, currentCount: inout Int
    ) async throws {
        let fileManager = FileManager.default
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            currentCount += 1

            let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
            let contents = try fileManager.contentsOfDirectory(
                at: source, includingPropertiesForKeys: nil, options: options)

            for item in contents {
                let destItem = destination.appendingPathComponent(item.lastPathComponent)
                try await copyWithProgress(
                    from: item, to: destItem, totalItems: totalItems, currentCount: &currentCount)
            }
        } else {
            // Use chunked copy
            let count = currentCount  // Capture value to avoid inout capture in escaping closure
            try await copyFileWithProgress(from: source, to: destination, fileSize: 0) {
                fileProgress in
                if totalItems > 0 {
                    let globalProgress = (Double(count) + fileProgress) / Double(totalItems)
                    Task { @MainActor in
                        self.blockingOperationProgress = globalProgress
                        self.blockingOperationMessage =
                            "Processing \(count) of \(totalItems) items..."
                    }
                }
            }
            currentCount += 1
        }
    }

    nonisolated private func copyFileWithProgress(
        from source: URL, to destination: URL, fileSize: Int64,
        progressHandler: ((Double) -> Void)? = nil
    ) async throws {
        let bufferSize = 1024 * 1024  // 1MB
        let fileManager = FileManager.default

        // Create destination directory if needed (shouldn't be needed for file copy, but safety)
        let destDir = destination.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: destDir.path) {
            try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        }

        // Use FileHandle for reading and writing
        let readHandle = try FileHandle(forReadingFrom: source)
        defer { try? readHandle.close() }

        // Create empty file
        fileManager.createFile(atPath: destination.path, contents: nil)
        let writeHandle = try FileHandle(forWritingTo: destination)
        defer { try? writeHandle.close() }

        var bytesWritten: Int64 = 0
        let totalBytes =
            fileSize > 0
            ? fileSize
            : (try? fileManager.attributesOfItem(atPath: source.path)[.size] as? Int64) ?? 0

        // Loop
        while true {
            if Task.isCancelled { throw CancellationError() }

            let data = try readHandle.read(upToCount: bufferSize)
            guard let data = data, !data.isEmpty else { break }

            try writeHandle.write(contentsOf: data)
            bytesWritten += Int64(data.count)

            // Update Progress
            if totalBytes > 0 {
                let progress = Double(bytesWritten) / Double(totalBytes)
                progressHandler?(progress)
            }
        }

        // Copy attributes (creation date, modification date, permissions)
        do {
            let attributes = try fileManager.attributesOfItem(atPath: source.path)
            try fileManager.setAttributes(attributes, ofItemAtPath: destination.path)
        } catch {
            Logger.shared.log(
                "Warning: Failed to copy attributes for \(source.lastPathComponent): \(error)")
        }
    }

    // MARK: - Catalog Helpers

    private func updateCatalogPaths(from srcURL: URL, to destURL: URL) async {
        let srcPath = srcURL.standardizedFileURL.path
        let controller = self.persistenceController
        let context = controller.newBackgroundContext()

        await context.perform {
            let request: NSFetchRequest<MediaItem> = MediaItem.fetchRequest()
            let predicate = NSPredicate(
                format: "originalPath == %@ OR originalPath BEGINSWITH %@", srcPath, srcPath + "/")
            request.predicate = predicate

            if let items = try? context.fetch(request), !items.isEmpty {
                Logger.shared.log("Catalog Update: Found \(items.count) items for path: \(srcPath)")

                for mediaItem in items {
                    if let oldPath = mediaItem.originalPath {
                        if oldPath == srcPath {
                            mediaItem.originalPath = destURL.path
                        } else if oldPath.hasPrefix(srcPath) {
                            let suffix = oldPath.dropFirst(srcPath.count)
                            let newPath = destURL.path + suffix
                            mediaItem.originalPath = newPath
                        }
                    }
                }

                do {
                    try context.save()
                    Logger.shared.log("Catalog Update: Successfully saved new paths.")
                } catch {
                    Logger.shared.log("Catalog Update: Failed to save context: \(error)")
                }
            }
        }

        // Trigger Catalog Refresh if active
        await MainActor.run { [weak self] in
            guard let self = self else { return }
            if self.appMode == .catalog, let catalog = self.currentCatalog {
                // Force reload of media items to reflect new paths
                self.loadMediaItems(from: catalog)
                // Also refresh the folder tree
                self.fileSystemRefreshID = UUID()
            }
        }
    }

}

/// 分割の表示状態（サイドバーの開閉）。観測するのは分割の配置とツールバーだけ。
@MainActor
final class PaneLayoutState: ObservableObject {
    @Published var columnVisibility: NavigationSplitViewVisibility = .all {
        didSet {
            if let data = try? JSONEncoder().encode(columnVisibility) {
                UserDefaults.standard.set(data, forKey: "columnVisibility")
            }
        }
    }
}
