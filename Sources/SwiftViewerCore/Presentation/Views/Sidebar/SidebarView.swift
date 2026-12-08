import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @ObservedObject var viewModel: MainViewModel

    @State private var showCatalogManager = false
    @State private var showPhotosImporter = false
    @StateObject private var paneState = SidebarPaneState()

    private func pane(_ id: String, defaultHeight: CGFloat, isFlexible: Bool = false) -> SidebarPaneLayout.Pane {
        SidebarPaneLayout.Pane(
            id: id, minHeight: 72, preferredHeight: SidebarPaneStack.Coordinator.savedHeight(id),
            defaultHeight: defaultHeight, isCollapsed: paneState.isCollapsed(id), isFlexible: isFlexible)
    }

    private func listPane<Accessory: View, Rows: View>(
        _ id: String, title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder rows: () -> Rows
    ) -> AnyView {
        AnyView(SidebarListPane(
            title: title, isExpanded: !paneState.isCollapsed(id), toggle: { paneState.toggle(id) },
            selection: selectionBinding, accessory: accessory, rows: rows))
    }

    private var paneItems: [SidebarPaneStack.Item] {
        var items: [SidebarPaneStack.Item] = []
        // Photos Library モードでは、カタログ未登録アイテムが混ざるため Collections を表示しない
        if viewModel.appMode == .catalog && !viewModel.isPhotosMode {
            items.append(.init(pane: pane("collections", defaultHeight: 120), content: listPane(
                "collections", title: "Collections", accessory: { EmptyView() }) {
                CollectionsSectionView(
                    viewModel: viewModel, showCollectionRenameAlert: $showCollectionRenameAlert,
                    collectionToRename: $collectionToRename, newCollectionName: $newCollectionName)
            }))
        }
        items.append(.init(pane: pane("catalogs", defaultHeight: 200), content: AnyView(
            listPane("catalogs", title: "Catalogs", accessory: { EmptyView() }) {
                CatalogSection(
                    viewModel: viewModel, showCatalogManager: $showCatalogManager,
                    folderToRename: $folderToRename, newFolderName: $newFolderName,
                    showRenameAlert: $showRenameAlert, showCatalogRenameAlert: $showCatalogRenameAlert,
                    catalogToRename: $catalogToRename, newCatalogName: $newCatalogName)
            }
            .onDrop(of: [.folder], delegate: CatalogDropDelegate(viewModel: viewModel)))))
        items.append(.init(pane: pane("photos", defaultHeight: 120), content: AnyView(
            listPane("photos", title: "Photos Libraries", accessory: {
                Button { showPhotosImporter = true } label: { Image(systemName: "plus") }
                    .help("Add Photos Library")
            }) {
                ForEach(viewModel.photosLibraries) { library in
                    PhotosLibraryNodeView(library: library, viewModel: viewModel)
                }
            }
            .fileImporter(
                isPresented: $showPhotosImporter, allowedContentTypes: [.package],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    // 長く使う参照なので、アクセスは開いたままにする（ブックマークの保存は未対応）。
                    if let url = urls.first, url.startAccessingSecurityScopedResource() {
                        viewModel.addPhotosLibrary(url: url)
                    }
                case .failure(let error):
                    print("Failed to select Photos Library: \(error)")
                }
            })))
        for kind in FolderTreePane.Kind.allCases {
            let id = kind.rawValue
            items.append(.init(
                pane: pane(id, defaultHeight: kind == .locations ? 200 : 120, isFlexible: kind == .locations),
                content: AnyView(FolderTreePane(
                    kind: kind, viewModel: viewModel, appMode: viewModel.appMode,
                    hasCurrentFolder: viewModel.currentFolder != nil,
                    refreshID: viewModel.fileSystemRefreshID,
                    isExpanded: !paneState.isCollapsed(id), toggle: { paneState.toggle(id) },
                    isEmpty: kind == .favorites ? !viewModel.hasFavorites
                        : kind == .history ? !viewModel.hasHistory : false))))
        }
        return items
    }

    private var selectionBinding: Binding<FileItem?> {
        Binding<FileItem?>(
            get: { viewModel.currentFolder },
            set: { folder in
                if let folder = folder {
                    viewModel.openFolder(folder)
                } else {
                    viewModel.closeFolder()
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // 上から：コレクション・カタログ・Photos（それぞれ List）、よく使う項目、Locations のフォルダツリー、
            // 履歴（NSOutlineView）。どの枠も同じ見出しで開閉し、開いている枠どうしの境目で高さを変えられる
            // （docs/sidebar-favorites-history.md）。
            SidebarPaneStack(items: paneItems)
            thumbnailStatusView
        }
        .sheet(isPresented: $showCatalogManager) {
            CatalogManagerView(
                selectedCatalog: Binding(
                    get: { viewModel.currentCatalog },
                    set: { catalog in
                        if let catalog {
                            if viewModel.currentCatalog != catalog {
                                viewModel.selectCatalog(catalog)
                            }
                        } else {
                            viewModel.currentCatalog = nil
                        }
                    }),
                isImporting: viewModel.isImporting
            )
            .interactiveDismissDisabled(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestPresentCatalogManager)) { _ in
            showCatalogManager = true
        }
        .alert("Rename Folder", isPresented: $showRenameAlert) {
            TextField("New Name", text: $newFolderName)
            Button("Rename") {
                if let url = folderToRename, !newFolderName.isEmpty {
                    viewModel.renameFolder(url: url, newName: newFolderName)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Collection", isPresented: $showCollectionRenameAlert) {
            TextField("New Name", text: $newCollectionName)
            Button("Rename") {
                if let collection = collectionToRename, !newCollectionName.isEmpty {
                    viewModel.renameCollection(collection, newName: newCollectionName)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Catalog", isPresented: $showCatalogRenameAlert) {
            TextField("New Name", text: $newCatalogName)
            Button("Rename") {
                if let catalog = catalogToRename, !newCatalogName.isEmpty {
                    viewModel.renameCatalog(catalog, newName: newCatalogName)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Move Folder", isPresented: $viewModel.showMoveConfirmation) {
            Button("Move", role: .destructive) {
                viewModel.confirmMoveFolder()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let source = viewModel.moveSourceURL, let dest = viewModel.moveDestinationURL {
                Text(
                    "Are you sure you want to move '\(source.lastPathComponent)' to '\(dest.lastPathComponent)'?"
                )
            } else {
                Text("Are you sure you want to move this folder?")
            }
        }
        .alert("Copy Folder", isPresented: $viewModel.showCopyConfirmation) {
            Button("Copy") {
                viewModel.confirmCopyFolder()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let source = viewModel.copySourceURL, let dest = viewModel.copyDestinationURL {
                Text(
                    "Are you sure you want to copy '\(source.lastPathComponent)' to '\(dest.lastPathComponent)'?"
                )
            } else {
                Text("Are you sure you want to copy this folder?")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshFileSystem)) { _ in
            Task {
                await viewModel.loadRootFolders()
                await MainActor.run {
                    viewModel.fileSystemRefreshID = UUID()
                }

            }
        }
    }

    @ObservedObject private var thumbnailService = ThumbnailGenerationService.shared

    @ViewBuilder
    private var thumbnailStatusView: some View {
        if thumbnailService.isGenerating || thumbnailService.incompleteCount > 0
            || thumbnailService.unavailablePreviewCount > 0 {
            VStack(alignment: .leading, spacing: 4) {
                if thumbnailService.isGenerating {
                    Text("オフラインプレビューを作成中 · 残り \(thumbnailService.remainingCount) 件")
                    ProgressView(value: thumbnailService.progress)
                        .progressViewStyle(.linear)
                }
                if thumbnailService.incompleteCount > 0 {
                    Text("作成できなかったプレビュー \(thumbnailService.incompleteCount) 件")
                }
                if thumbnailService.unavailablePreviewCount > 0 {
                    Text("元画像の接続待ち \(thumbnailService.unavailablePreviewCount) 件")
                }
                if !thumbnailService.isGenerating, thumbnailService.incompleteCount > 0 {
                    Button("未作成分を再試行") { viewModel.checkForMetadataMismatches() }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial)
        } else if viewModel.currentCatalog != nil, thumbnailService.statusMessage == "Finished" {
            Label("オフラインプレビューの作成完了", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
        }
    }

    @State private var showRenameAlert = false
    @State private var folderToRename: URL?
    @State private var newFolderName = ""

    @State private var showCollectionRenameAlert = false
    @State private var collectionToRename: Collection?
    @State private var newCollectionName = ""

    @State private var showCatalogRenameAlert = false
    @State private var catalogToRename: Catalog?
    @State private var newCatalogName = ""

    private func refresh() {
        Task {
            if let folder = viewModel.currentFolder {
                // refreshFileAttributes is internal/public but takes a URL
                await viewModel.refreshFileAttributes(for: folder.url)
            }
        }
    }
}

// Helper to add keyboard shortcut

struct CatalogSection: View {
    @ObservedObject var viewModel: MainViewModel
    @Binding var showCatalogManager: Bool
    @Binding var folderToRename: URL?
    @Binding var newFolderName: String
    @Binding var showRenameAlert: Bool
    @Binding var showCatalogRenameAlert: Bool
    @Binding var catalogToRename: Catalog?
    @Binding var newCatalogName: String

    /// 枠（`SidebarListPane`）の List の行。
    var body: some View {
        Group {
            Button("Manage Catalogs") {
                showCatalogManager = true
            }

            if let catalog = viewModel.currentCatalog {
                HStack {
                    Button {
                        viewModel.openCatalog(catalog)
                    } label: {
                        Label(catalog.name ?? "Untitled", systemImage: "book.closed.fill")
                    }
                    .buttonStyle(.plain)

                    if viewModel.isScanningCatalog || viewModel.isSyncingCatalog {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    }
                }
                .contextMenu {
                    Button("Update Catalog") {
                        viewModel.triggerCatalogUpdateCheck(for: catalog)
                    }
                    Button("Optimize Catalog") {
                        viewModel.optimizeCatalog()
                    }
                }

                Section("Folders") {
                    // Pending Imports
                    if !viewModel.pendingImports.isEmpty {
                        ForEach(viewModel.pendingImports, id: \.self) { url in
                            HStack {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.7)
                                Text(url.lastPathComponent)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.vertical, 2)
                            .padding(.leading, 4)
                        }
                    }

                    if viewModel.catalogRootNodes.isEmpty {
                        Text("No folders")
                            .foregroundStyle(.secondary)
                    } else {
                        CatalogFolderTreeView(
                            nodes: viewModel.catalogRootNodes, viewModel: viewModel,
                            folderToRename: $folderToRename, newFolderName: $newFolderName,
                            showRenameAlert: $showRenameAlert)
                    }
                }

            }

            if viewModel.isImporting {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: viewModel.importProgress) {
                        Text(viewModel.importStatusMessage)
                    }
                    Button("取り込みを中止") { viewModel.cancelCatalogImport() }
                        .disabled(!viewModel.canCancelCatalogImport)
                }
                .padding(.horizontal, 8)
            } else if !viewModel.importStatusMessage.isEmpty {
                Text(viewModel.importStatusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
            }

            Button(action: { viewModel.presentImportDialog() }) {
                Label("Import...", systemImage: "square.and.arrow.down")
            }
            .padding(.leading)
            .disabled(viewModel.currentCatalog == nil || viewModel.isImporting)
            Button {
                viewModel.presentLightroomImportDialog()
            } label: {
                Label("Lightroom Classic から取り込む…", systemImage: "square.and.arrow.down.on.square")
            }
            .padding(.leading)
            .disabled(viewModel.currentCatalog == nil || viewModel.isImporting)
        }
    }
}

struct PhotosLibraryNodeView: View {
    let library: PhotosLibrary
    @ObservedObject var viewModel: MainViewModel

    var body: some View {
        DisclosureGroup(
            content: {
                if let groups = viewModel.photosLibraryGroups[library.id] {
                    ForEach(groups) { group in
                        PhotosDateGroupNodeView(
                            library: library, group: group, viewModel: viewModel)
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.leading)
                }
            },
            label: {
                HStack {
                    Image(systemName: "photo.on.rectangle")
                    Text(library.name)
                }
                .contextMenu {
                    Button("Remove Library") {
                        viewModel.removePhotosLibrary(library)
                    }
                }
            }
        )
        .disclosureGroupStyle(CustomSidebarDisclosureStyle())
    }
}

struct PhotosDateGroupNodeView: View {
    let library: PhotosLibrary
    let group: PhotosDateGroup
    @ObservedObject var viewModel: MainViewModel

    var isSelected: Bool {
        viewModel.selectedPhotosGroupID == "\(library.id.uuidString)/\(group.id)"
            && viewModel.currentCollection == nil
    }

    var body: some View {
        HStack {
            Image(systemName: "folder")
            Text(group.id)  // YYYY-MM-DD
            Spacer()
            Text("\(group.assets.count)")
                .foregroundStyle(.secondary)
                .font(.caption)
        }
        .padding(.leading, 12)
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(isSelected ? Color.accentColor : Color.clear)
        .foregroundStyle(isSelected ? .white : .primary)
        .cornerRadius(6)
        .contentShape(Rectangle())
        .onTapGesture {
            Task {
                await viewModel.selectPhotosGroup(group, libraryID: library.id)
            }
        }
    }
}

struct CatalogFolderTreeView: View {
    let nodes: [MainViewModel.CatalogFolderNode]
    @ObservedObject var viewModel: MainViewModel
    @Binding var folderToRename: URL?
    @Binding var newFolderName: String
    @Binding var showRenameAlert: Bool

    var body: some View {
        ForEach(nodes) { node in
            CatalogFolderNodeView(
                node: node, viewModel: viewModel, folderToRename: $folderToRename,
                newFolderName: $newFolderName, showRenameAlert: $showRenameAlert)
        }
    }
}

struct CatalogFolderNodeView: View {
    let node: MainViewModel.CatalogFolderNode
    @ObservedObject var viewModel: MainViewModel
    @Binding var folderToRename: URL?
    @Binding var newFolderName: String
    @Binding var showRenameAlert: Bool
    @State private var showRemoveConfirmation = false

    @State private var isExpanded: Bool = false

    var isSelected: Bool {
        viewModel.selectedCatalogFolder?.url == node.url && viewModel.currentCollection == nil
    }

    var body: some View {
        if let children = node.children, !children.isEmpty {
            DisclosureGroup(isExpanded: $isExpanded) {
                CatalogFolderTreeView(
                    nodes: children, viewModel: viewModel, folderToRename: $folderToRename,
                    newFolderName: $newFolderName, showRenameAlert: $showRenameAlert)
            } label: {
                folderContent
            }
            .disclosureGroupStyle(CustomSidebarDisclosureStyle())
            .onChange(of: isExpanded) { _, expanded in
                if expanded {
                    viewModel.expandedCatalogFolders.insert(node.url.path)
                } else {
                    viewModel.expandedCatalogFolders.remove(node.url.path)
                }
            }
            .onAppear {
                isExpanded = viewModel.expandedCatalogFolders.contains(node.url.path)
            }
        } else {
            folderContent
                .padding(.leading, 12)
        }
    }

    var folderContent: some View {
        HStack {
            Label(node.name, systemImage: "folder")
                .foregroundStyle(node.isAvailable ? .primary : .secondary)
            if node.fileCount > 0 {
                Text("(\(node.fileCount))")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectCatalogFolder(node.url)
        }
        .onDrag {
            DragState.shared.startDrag(url: node.url)
            return NSItemProvider(object: node.url as NSURL)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(isSelected ? Color.accentColor : Color.clear)
        .foregroundStyle(isSelected ? .white : .primary)
        .cornerRadius(6)
        .onDrop(
            of: [.fileURL],
            delegate: FolderDropDelegate(
                targetFolder: FileItem(url: node.url, isDirectory: true), viewModel: viewModel)
        )
        .contextMenu {
            Button("Update Folder") {
                viewModel.triggerFolderUpdateCheck(folder: node.url)
            }

            Button("Rename") {
                folderToRename = node.url
                newFolderName = node.name
                showRenameAlert = true
            }

            Divider()

            Button("Remove from Catalog", role: .destructive) {
                showRemoveConfirmation = true
            }
        }
        .alert("Remove Folder", isPresented: $showRemoveConfirmation) {
            Button("Remove", role: .destructive) {
                viewModel.removeFolderFromCatalog(node.url)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Are you sure you want to remove '\(node.name)' from the catalog?")
        }
    }
}

struct CollectionsSectionView: View {
    @ObservedObject var viewModel: MainViewModel
    @Binding var showCollectionRenameAlert: Bool
    @Binding var collectionToRename: Collection?
    @Binding var newCollectionName: String

    /// 枠（`SidebarListPane`）の List の行。
    var body: some View {
        Group {
            ForEach(viewModel.collections) { collection in
                let isSelected = viewModel.currentCollection?.id == collection.id
                Button {
                    viewModel.openCollection(collection)
                } label: {
                    Label(collection.name ?? "Untitled", systemImage: "rectangle.stack")
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(isSelected ? Color.accentColor : Color.clear)
                        .foregroundStyle(isSelected ? .white : .primary)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                // グリッドからコレクションへドラッグ&ドロップで追加（Catalogモードのみ）
                .onDrop(
                    of: [.fileURL],
                    delegate: CollectionDropDelegate(collection: collection, viewModel: viewModel)
                )
                .contextMenu {
                    Button("Rename") {
                        collectionToRename = collection
                        newCollectionName = collection.name ?? ""
                        showCollectionRenameAlert = true
                    }
                    Button("Delete Collection", role: .destructive) {
                        viewModel.deleteCollection(collection)
                    }
                }
            }

            Button {
                viewModel.createCollection(
                    name: "New Collection \(Int(Date().timeIntervalSince1970))")
            } label: {
                Label("New Collection", systemImage: "plus")
            }
        }
    }
}

// MARK: - Collection Drop
struct CollectionDropDelegate: DropDelegate {
    let collection: Collection
    let viewModel: MainViewModel
    
    func validateDrop(info: DropInfo) -> Bool {
        // Collections は Catalog モード前提
        // Photos Library モードでは追加不可（カタログ未登録のため）
        guard !viewModel.isPhotosMode else { return false }
        guard viewModel.appMode == .catalog, viewModel.currentCatalog != nil else { return false }
        return info.hasItemsConforming(to: [.fileURL])
    }
    
    func performDrop(info: DropInfo) -> Bool {
        guard !viewModel.isPhotosMode else { return false }
        guard viewModel.appMode == .catalog, viewModel.currentCatalog != nil else { return false }
        
        // 1) 内部ドラッグ（グリッド等）: DragState のURLを起点に、複数選択ならまとめて追加
        if DragState.shared.isValid, let draggedURL = DragState.shared.currentDragSource {
            let isDraggedIncludedInSelection = viewModel.selectedFiles.contains(where: { $0.url == draggedURL })
            let itemsToAdd: [FileItem]
            
            if isDraggedIncludedInSelection, !viewModel.selectedFiles.isEmpty {
                itemsToAdd = Array(viewModel.selectedFiles)
            } else if let single = viewModel.fileItems.first(where: { $0.url == draggedURL }) {
                itemsToAdd = [single]
            } else {
                itemsToAdd = [FileItem(url: draggedURL, isDirectory: false)]
            }
            
            viewModel.addToCollection(itemsToAdd, collection: collection)
            DragState.shared.clear()
            return true
        }
        
        // 2) 外部ドラッグ（Finder等）: fileURLを取り出して追加を試みる（Catalog未登録のファイルは結果的に無視される）
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let u = item as? URL {
                    url = u
                } else if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                }
                
                guard let fileURL = url else { return }
                
                Task { @MainActor in
                    self.viewModel.addToCollection([FileItem(url: fileURL, isDirectory: false)], collection: self.collection)
                }
            }
        }
        
        return true
    }
}

/// サイドバーの List の枠（コレクション・カタログ・Photos）。フォルダツリーの枠と同じ見出しで開閉する。
struct SidebarListPane<Accessory: View, Rows: View>: View {
    let title: String
    let isExpanded: Bool
    let toggle: () -> Void
    @Binding var selection: FileItem?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(spacing: 0) {
            SidebarPaneHeader(title: title, isExpanded: isExpanded, toggle: toggle) { accessory }
            if isExpanded {
                List(selection: $selection) { rows }
                    .listStyle(.sidebar)
            }
        }
        .frame(minWidth: 200, maxHeight: .infinity, alignment: .top)
    }
}

struct CustomSidebarDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    withAnimation {
                        configuration.isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right.square")
                        .foregroundColor(.secondary)
                        .imageScale(.small)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                
                configuration.label
            }
            .padding(.vertical, 2)
            
            if configuration.isExpanded {
                configuration.content
                    .padding(.leading, 12)
            }
        }
    }
}
