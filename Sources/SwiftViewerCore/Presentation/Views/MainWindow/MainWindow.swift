import Quartz
import SwiftUI

public struct MainWindow: View {
    @StateObject private var viewModel = MainViewModel()
    @AppStorage("filesOnlyWithSidebar") private var filesOnlyWithSidebar = false

    /// ⌘D（今のフォルダをよく使う項目に足す）を使えるか。既に入っていれば押しても何もしない。
    private var canAddCurrentFolderToFavorites: Bool {
        viewModel.appMode == .folders && viewModel.currentFolder != nil
    }


    
    /// このビューを表示しているウインドウ（キー監視で、他のウインドウの入力を扱わないため）。
    private final class WindowRef {
        weak var window: NSWindow?
        /// このウインドウのキー監視（閉じたら外す）。
        var keyMonitor: Any?
    }
    @State private var windowRef = WindowRef()

    public init() {}

    /// 矢印キーで一覧のカーソルを動かす。⇧・⌘付きは移動先を⇧クリック・⌘クリックしたのと同じ
    /// （⇧と⌘が同時なら⇧）。⌥・⌃付きは扱わない。扱ったら true。
    /// 検索欄などに文字を入力中は、左右キーを文字の移動に残す（上下キーと、空の欄での左右キーは一覧で扱う）。
    static func handleArrowKey(_ event: NSEvent, viewModel: MainViewModel) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.option, .control]).isEmpty else { return false }
        if let text = event.window?.firstResponder as? NSText, !text.string.isEmpty,
           event.keyCode == 123 || event.keyCode == 124 {
            return false
        }
        let modifier = MainViewModel.SelectionModifier(event.modifierFlags)
        switch event.keyCode {
        case 123: viewModel.moveLeft(modifier)
        case 124: viewModel.moveRight(modifier)
        case 125: viewModel.moveDown(modifier)
        case 126: viewModel.moveUp(modifier)
        default: return false
        }
        return true
    }
    
    /// フルスクリーンの矢印キー。メインウインドウの修飾なしの入力だけを扱う。扱ったら true。
    static func handleFullScreenArrowKey(_ event: NSEvent, window: NSWindow?, viewModel: MainViewModel) -> Bool {
        guard event.type == .keyDown, event.window === window,
              event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              !(event.window?.firstResponder is NSText) else { return false }
        switch event.keyCode {
        case 123: viewModel.selectPrevious()
        case 124: viewModel.selectNext()
        case 126: viewModel.moveUp()
        case 125: viewModel.moveDown()
        default: return false
        }
        return true
    }

    public var body: some View {
        mainContent
            .task {
                await viewModel.loadRootFolders(restoreSelection: true)
            }
            // 別の表示プロファイルの画面へ移ったときに、移動先の色で再描画する。
            .background(WindowAccessor { window in
                window?.displaysWhenScreenProfileChanges = true
                windowRef.window = window
                if let window { MainWindowFrame.attach(window) }
            })
            // Global Quick Look Shortcut
            .background(
                Button("Quick Look") {
                    let urls: [URL]
                    if !viewModel.selectedFiles.isEmpty {
                        urls = viewModel.selectedFiles.map { $0.url }
                    } else if let item = viewModel.currentFile {
                        urls = [item.url]
                    } else {
                        urls = []
                    }
                    
                    if !urls.isEmpty {
                        QuickLookService.shared.toggleQuickLook(for: urls)
                    }
                }
                .keyboardShortcut(.space, modifiers: [])
                .hidden()
            )
            .onAppear {
                guard windowRef.keyMonitor == nil else { return }
                // 監視はアプリに残るので、ViewModel は弱く持ち、ウインドウを閉じたら外す。
                windowRef.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
                    [weak viewModel, weak windowRef] event in
                    guard let viewModel, let windowRef else { return event }
                    // Full Screen Navigation
                    if viewModel.isFullScreen,
                       Self.handleFullScreenArrowKey(event, window: windowRef.window, viewModel: viewModel) {
                        return nil
                    }
                    
                    // 一覧の矢印キー（修飾なし・⇧・⌘）。このウインドウのキー入力だけを扱う。
                    if !viewModel.isFullScreen, event.window === windowRef.window,
                       Self.handleArrowKey(event, viewModel: viewModel) {
                        return nil
                    }

                    // スペースはこのウインドウ（と開いたクイックルック）のときだけ扱う。
                    // 詳細コピーなど別ウインドウのスペースは取らない。
                    if event.keyCode == 49, event.window === windowRef.window || event.window is QLPreviewPanel { // Space
                        // Avoid interfering with text editing
                        if let _ = NSApp.keyWindow?.firstResponder as? NSTextView {
                            return event
                        }
                        
                        // Trigger Quick Look
                        Task { @MainActor in
                            let urls: [URL]
                            if !viewModel.selectedFiles.isEmpty {
                                urls = viewModel.selectedFiles.map { $0.url }
                            } else if let item = viewModel.currentFile {
                                urls = [item.url]
                            } else {
                                urls = []
                            }
                            
                            if !urls.isEmpty {
                                QuickLookService.shared.toggleQuickLook(for: urls)
                            }
                        }
                        return nil // Consume event
                    }
                    return event
                }
            }
            .onDisappear {
                if let monitor = windowRef.keyMonitor { NSEvent.removeMonitor(monitor) }
                windowRef.keyMonitor = nil
            }
    }

    @ViewBuilder
    private var mainContent: some View {
        ZStack {
            contentView
            
            if viewModel.isBlockingOperation {
                BlockingOperationView(
                    message: viewModel.blockingOperationMessage,
                    progress: viewModel.blockingOperationProgress
                )
                .zIndex(100) // Ensure it's on top
            }
        }
    }

    private var contentView: some View {
        VStack(spacing: 0) {
            let url = viewModel.selectedFiles.count == 1 ? viewModel.selectedFiles.first?.url : nil
            FilePathBar(title: url?.path ?? viewModel.headerTitle, url: url)
            splitView
        }
            .modifier(HideWindowToolbarTitle())
            .frame(minWidth: 900, minHeight: 600)
            .background {
                hiddenControls
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ToolbarControl { mode in
                        // 以前は NavigationSplitView が自動で置いていたサイドバーの切り替えボタン。
                        Button(action: { viewModel.toggleSidebar() }) {
                            ToolbarActionLabel("Sidebar", systemImage: "sidebar.left", mode: mode)
                        }
                        .disabled(viewModel.isFullScreen)
                    }
                }
                // 並びは Sidebar → Preview → Inspector（2.119 でユーザーの指示により入れ替え）。
                ToolbarItem(placement: .navigation) {
                    ToolbarControl { mode in
                        Button(action: { viewModel.isPreviewVisible.toggle() }) {
                            ToolbarActionLabel("Preview", systemImage: "eye", mode: mode)
                        }
                        .modifier(DisabledWhileFilesOnly(viewModel: viewModel, pane: viewModel.paneState))
                    }
                }
                ToolbarItem(placement: .navigation) {
                    ToolbarControl { mode in
                        Button(action: { viewModel.toggleInspector() }) {
                            ToolbarActionLabel("Inspector", systemImage: "info.circle", mode: mode)
                        }
                        .modifier(DisabledWhileFilesOnly(viewModel: viewModel, pane: viewModel.paneState))
                    }
                }
            }
            .toolbar {
                ToolbarItemGroup {
                    Slider(value: $viewModel.thumbnailSize, in: 50...300)
                        .frame(width: 100)
                }
            }
            .focusedSceneValue(\.toggleInspector) {
                withAnimation {
                    viewModel.toggleInspector()
                }
            }
            .focusedSceneValue(\.updateCatalog) {
                viewModel.triggerCatalogUpdateCheck()
            }
            .focusedSceneValue(\.isFullScreen, viewModel.isFullScreen)
            .focusedSceneValue(\.toggleSubView) {
                viewModel.toggleSubView()
            }
            .focusedSceneValue(\.addToFavorites, canAddCurrentFolderToFavorites ? {
                viewModel.addCurrentFolderToFavorites()
            } : nil)
            .modifier(MainWindowAlerts(viewModel: viewModel))
    }


    

    private var splitView: some View {
        MainSplitContent(viewModel: viewModel, pane: viewModel.paneState)
    }

    @ViewBuilder
    private var blockingOverlay: some View {
        if viewModel.isBlockingOperation {
            BlockingOperationView(
                message: viewModel.blockingOperationMessage,
                progress: viewModel.blockingOperationProgress
            )
        }
    }
    
    @ViewBuilder
    private var hiddenControls: some View {
        // Inspector toggle moved to FocusedValue
        
        // Refresh button removed to avoid conflict with App-level command.
        // App-level command handles refresh via NotificationCenter.
        
        Button("Reveal in Finder") {
            if let url = viewModel.currentFile?.url {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .hidden()
        
        Button("Refresh All") {
            viewModel.refreshAll()
        }
        .keyboardShortcut("r", modifiers: .command)
        
        // 左右キーは一覧（GridView の ArrowKeyCommands）で扱う。
            
        Button("Select All") { viewModel.selectAll() }
            .keyboardShortcut("a", modifiers: .command)
            .hidden()

        Button("Toggle Layout") { viewModel.togglePreviewLayout() }
            .keyboardShortcut(.tab, modifiers: .shift)
            .hidden()
        
        // 写真ライブラリのオリジナルは書き換えないので、評価などのキーは無効にする。
        Group {
        // Favorite and Flag shortcuts (Catalog only)
        Button("Toggle Favorite") {
            let items = viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)
            if !items.isEmpty {
                viewModel.toggleFavorite(for: items)
            }
        }
        .keyboardShortcut("l", modifiers: [])
        .hidden()
        
        Button("Set Pick Flag") {
            let items = viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)
            if !items.isEmpty {
                viewModel.setFlagStatus(for: items, status: 1)
            }
        }
        .keyboardShortcut("a", modifiers: [])
        .hidden()
        
        Button("Set Reject Flag") {
            let items = viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)
            if !items.isEmpty {
                viewModel.setFlagStatus(for: items, status: -1)
            }
        }
        .keyboardShortcut("x", modifiers: [])
        .hidden()
        
        Button("Unflag") {
            let items = viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)
            if !items.isEmpty {
                viewModel.setFlagStatus(for: items, status: 0)
            }
        }
        
        Button("Unflag") {
            let items = viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)
            if !items.isEmpty {
                viewModel.setFlagStatus(for: items, status: 0)
            }
        }
        .keyboardShortcut("u", modifiers: [])
        .hidden()
        
        // Rating Shortcuts
        Button("Set Rating 0") { viewModel.setRating(0, for: viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)) }
            .keyboardShortcut("0", modifiers: [])
            .hidden()
        
        Button("Set Rating 1") { viewModel.setRating(1, for: viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)) }
            .keyboardShortcut("1", modifiers: [])
            .hidden()
            
        Button("Set Rating 2") { viewModel.setRating(2, for: viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)) }
            .keyboardShortcut("2", modifiers: [])
            .hidden()
            
        Button("Set Rating 3") { viewModel.setRating(3, for: viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)) }
            .keyboardShortcut("3", modifiers: [])
            .hidden()
            
        Button("Set Rating 4") { viewModel.setRating(4, for: viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)) }
            .keyboardShortcut("4", modifiers: [])
            .hidden()
            
        Button("Set Rating 5") { viewModel.setRating(5, for: viewModel.selectedFiles.isEmpty ? (viewModel.currentFile.map { [$0] } ?? []) : Array(viewModel.selectedFiles)) }
            .keyboardShortcut("5", modifiers: [])
            .hidden()
            
        }
        .disabled(viewModel.isPhotosMode)

        // Full Screen Shortcuts
        Button("Toggle Full Screen") { viewModel.toggleFullScreen() }
            .keyboardShortcut("f", modifiers: [])
            .hidden()
            
        Button("Exit Full Screen") { viewModel.exitFullScreen() }
            .keyboardShortcut(.escape, modifiers: [])
            .hidden()
            
        // Inspector (Local override for Full Screen or consistency)
        Button("Toggle Inspector Local") { viewModel.toggleInspector() }
            .keyboardShortcut("i", modifiers: [])
            .hidden()
    }
}

/// メインウインドウの位置と大きさを自分で保存・復元する。
///
/// SwiftUI の WindowGroup に任せた保存（"NSWindow Frame main-AppWindow-1"）では、起動時に
/// 前回の大きさに戻らないことがあったため、名前を決めて AppKit の autosave で保存し、最初に一度だけ戻す。
/// 同じ名前は1枚のウインドウしか使えないので、2枚目以降のウインドウは保存しない。
enum MainWindowFrame {
    static let autosaveName = "SwiftViewerMainWindow"
    static var defaultsKey: String { "NSWindow Frame \(autosaveName)" }

    @discardableResult
    static func attach(_ window: NSWindow, defaults: UserDefaults = .standard) -> Bool {
        guard window.frameAutosaveName != autosaveName else { return true }
        // 名前を付けた時点で今の大きさが保存されるので、先に前回の値を読んでおく。
        let saved = defaults.string(forKey: defaultsKey)
        guard window.setFrameAutosaveName(autosaveName) else { return false }
        if let saved {
            window.setFrame(from: saved)
            window.saveFrame(usingName: autosaveName)
        }
        return true
    }
}

private struct HideWindowToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content.navigationTitle("")
        }
    }
}

private struct FilePathBar: View {
    let title: String
    let url: URL?

    var body: some View {
        GeometryReader { geometry in
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(title)
                .contentShape(Rectangle())
                .contextMenu {
                    if let url { FilePathMenuItems(url: url) }
                }
                .frame(maxWidth: geometry.size.width * 0.8, alignment: .leading)
                .frame(maxHeight: .infinity)
                .padding(.leading, 14)
        }
        .frame(height: 26)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct MainWindowAlerts: ViewModifier {
    @ObservedObject var viewModel: MainViewModel
    
    func body(content: Content) -> some View {
        content
            .alert("エラー", isPresented: $viewModel.showError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage)
            }
            .alert("Move Files", isPresented: $viewModel.showMoveFilesConfirmation) {
                Button("Move", role: .destructive) {
                    viewModel.confirmMoveFiles()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let dest = viewModel.fileOpDestination {
                    Text("Are you sure you want to move \(viewModel.filesToMove.count) files to \"\(dest.lastPathComponent)\"?")
                } else {
                    Text("Are you sure you want to move these files?")
                }
            }
            .alert("Copy Files", isPresented: $viewModel.showCopyFilesConfirmation) {
                Button("Copy") {
                    viewModel.confirmCopyFiles()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let dest = viewModel.fileOpDestination {
                    Text("Are you sure you want to copy \(viewModel.filesToCopy.count) files to \"\(dest.lastPathComponent)\"?")
                } else {
                    Text("Are you sure you want to copy these files?")
                }
            }
            .alert("Update Catalog", isPresented: $viewModel.showUpdateConfirmation) {
                if let stats = viewModel.updateStats, !stats.metadataMismatches.isEmpty {
                    Button("Update (Use Catalog Settings)", role: .destructive) {
                        if let catalog = viewModel.catalogToUpdate {
                            viewModel.performCatalogUpdate(catalog: catalog, stats: stats, strategy: .preferCatalog)
                        }
                    }
                    Button("Update (Use File Settings)") {
                        if let catalog = viewModel.catalogToUpdate {
                            viewModel.performCatalogUpdate(catalog: catalog, stats: stats, strategy: .preferFile)
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("Update", role: .destructive) {
                        if let catalog = viewModel.catalogToUpdate, let stats = viewModel.updateStats {
                            viewModel.performCatalogUpdate(catalog: catalog, stats: stats)
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
            } message: {
                if let stats = viewModel.updateStats {
                    if !stats.metadataMismatches.isEmpty {
                        Text("Found changes:\nAdded: \(stats.added.count)\nDeleted: \(stats.removed.count)\nUpdated: \(stats.updated.count)\n\nMetadata Mismatches: \(stats.metadataMismatches.count)\n\nThere are metadata conflicts. Choose 'Use Catalog Settings' to overwrite files with catalog data, or 'Use File Settings' to update catalog from files.")
                    } else {
                        Text("Found changes:\nAdded: \(stats.added.count)\nDeleted: \(stats.removed.count)\nUpdated: \(stats.updated.count)")
                    }
                } else {
                    Text("Scanning...")
                }
            }
    }
}

/// サイドバーとファイル一覧・詳細・インスペクターの配置。
struct MainSplitContent: View {
    @ObservedObject var viewModel: MainViewModel
    @ObservedObject var pane: PaneLayoutState
    @AppStorage("filesOnlyWithSidebar") private var filesOnlyWithSidebar = false

    private var showsOnlyFiles: Bool {
        Self.showsOnlyFiles(filesOnlyWithSidebar: filesOnlyWithSidebar, viewModel: viewModel)
    }

    /// 「左ペイン表示中はファイル一覧のみ」で、詳細やインスペクターを隠すかどうか。
    static func showsOnlyFiles(filesOnlyWithSidebar: Bool, viewModel: MainViewModel) -> Bool {
        filesOnlyWithSidebar && !viewModel.isFullScreen && viewModel.columnVisibility != .detailOnly
    }
    @AppStorage("animatesSidebarToggle") private var animatesSidebarToggle = true
    // ツールバーの表示設定。サイドバーの上のスイッチも合わせる（変わったら置き直すため、ここで読む）。
    @AppStorage("toolbarDisplayMode") private var toolbarDisplayMode = ToolbarDisplayMode.systemDefault

    var body: some View {
        Group {
            if viewModel.isFullScreen {
                detailContent
            } else {
                // サイドバーの開閉は AppKit の分割ビューで行い、SwiftUI のアニメーションで
                // 一覧や詳細を毎フレーム組み直さない。
                SidebarSplitView(isSidebarVisible: sidebarVisibility, animatesToggle: animatesSidebarToggle,
                                 sidebarTitlebar: AnyView(IncludeSubfoldersToggle(viewModel: viewModel, mode: toolbarDisplayMode))) {
                    SidebarView(viewModel: viewModel)
                } detail: {
                    detailContent
                }
            }
        }
    }

    private var sidebarVisibility: Binding<Bool> {
        Binding {
            viewModel.columnVisibility != .detailOnly
        } set: { visible in
            let target: NavigationSplitViewVisibility = visible ? .all : .detailOnly
            if (viewModel.columnVisibility != .detailOnly) != visible { viewModel.columnVisibility = target }
        }
    }
    
    @ViewBuilder
    private var detailContent: some View {
        HStack(spacing: 0) {
            if viewModel.isFullScreen {
                // Full Screen Mode: Only Detail View (and Inspector if toggled)
                DetailView(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 「左ペイン表示中はファイル一覧のみ」でも構成は変えず、詳細ペインを隠すだけにする。
                // 構成を切り替えると、サイドバーの開閉のたびに一覧と詳細を作り直して数百 ms 止まるため。
                PersistentSplitView(
                    autosaveName: "MainSplitView",
                    hideSecondPane: showsOnlyFiles || !viewModel.isPreviewVisible
                ) {
                    GridView(viewModel: viewModel)
                } content2: {
                    DetailView(viewModel: viewModel)
                        .environment(\.isPreviewPaneHidden, showsOnlyFiles || !viewModel.isPreviewVisible)
                }
            }
            
            if viewModel.isInspectorVisible && !showsOnlyFiles {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                
                InspectorView(viewModel: viewModel)
                    .frame(width: 280)
                    .transition(.move(edge: .trailing))
            }
        }
    }
    
}

/// 開いたフォルダの下位フォルダの画像も一覧に含めるスイッチ。サイドバーの上のタイトルバーに置く。
/// ツールバーではないので、ツールバーの表示設定（アイコンのみ／アイコンと文字）は自分で反映する。
struct IncludeSubfoldersToggle: View {
    @ObservedObject var viewModel: MainViewModel
    let mode: ToolbarDisplayMode

    var body: some View {
        Toggle(isOn: $viewModel.includeSubfolders) {
            // 「システムの既定」はツールバーと同じく、アイコンの横に文字を出す。
            ToolbarActionLabel("Include Subfolders", systemImage: "square.stack.3d.down.right",
                               mode: mode == .iconOnly ? .iconOnly : .iconAndText)
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .help("Include Subfolders")
        .fixedSize()
    }
}

/// 「ファイル一覧のみ」の間は無効にするツールバー項目用。分割の表示状態の変化だけを観測する。
struct DisabledWhileFilesOnly: ViewModifier {
    @ObservedObject var viewModel: MainViewModel
    @ObservedObject var pane: PaneLayoutState
    @AppStorage("filesOnlyWithSidebar") private var filesOnlyWithSidebar = false

    func body(content: Content) -> some View {
        content.disabled(MainSplitContent.showsOnlyFiles(filesOnlyWithSidebar: filesOnlyWithSidebar,
                                                         viewModel: viewModel))
    }
}
