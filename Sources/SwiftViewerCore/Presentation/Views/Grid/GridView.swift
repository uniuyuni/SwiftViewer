import SwiftUI
import AppKit

struct GridView: View {
    @ObservedObject var viewModel: MainViewModel
    @AppStorage("showMediaAsList") private var showMediaAsList = false

    var body: some View {
        GeometryReader { geo in
            GridViewContent(viewModel: viewModel, size: geo.size, showsList: showMediaAsList)
        }
        .frame(minWidth: 400) // Applied to GeometryReader to ensure minimum size
        // Keyboard handling at root level
        .background(
            Button("") {
                viewModel.moveUp()
            }
            .keyboardShortcut(.upArrow, modifiers: [])
            .hidden()
        )
        .background(
            Button("") {
                viewModel.moveDown()
            }
            .keyboardShortcut(.downArrow, modifiers: [])
            .hidden()
        )
        .background(
            Button("") {
                viewModel.moveLeft()
            }
            .keyboardShortcut(.leftArrow, modifiers: [])
            .hidden()
        )
        .background(
            Button("") {
                viewModel.moveRight()
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .hidden()
        )
        .toolbar {
            toolbarContent
        }
        .onChange(of: viewModel.sortOption) { _, _ in
            viewModel.applyFilter()
        }
        .onChange(of: viewModel.isSortAscending) { _, _ in
            viewModel.applyFilter()
        }
        .alert("Delete Items", isPresented: $viewModel.showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                viewModel.performDelete()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if viewModel.appMode == .catalog {
                Text("Are you sure you want to remove \(viewModel.itemsToDelete.count) items from the Catalog?")
            } else {
                Text("Are you sure you want to move \(viewModel.itemsToDelete.count) items to the Trash?")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            ToolbarControl { mode in
                Button {
                    showMediaAsList.toggle()
                } label: {
                    ToolbarActionLabel(showMediaAsList ? "グリッド表示" : "リスト表示",
                                       systemImage: showMediaAsList ? "square.grid.2x2" : "list.bullet", mode: mode)
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            ToolbarControl { mode in
                Menu {
                    Picker("Sort By", selection: $viewModel.sortOption) {
                        ForEach(MainViewModel.SortOption.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.inline)

                    Divider()

                    Button(action: { viewModel.isSortAscending.toggle() }) {
                        Label(viewModel.isSortAscending ? "Ascending" : "Descending", systemImage: viewModel.isSortAscending ? "arrow.up" : "arrow.down")
                    }
                } label: {
                    ToolbarActionLabel("Sort", systemImage: "arrow.up.arrow.down", mode: mode)
                }
            }
        }
        
        ToolbarItem(placement: .automatic) {
            PreviewZoomLabel(readout: viewModel.previewZoom)
        }
    }

}

private struct PreviewZoomLabel: View {
    @ObservedObject var readout: PreviewZoomReadout

    var body: some View {
        if let percent = readout.percent {
            Text("\(percent)%")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
        }
    }
}

struct GridViewContent: View {
    @ObservedObject var viewModel: MainViewModel
    let size: CGSize
    let showsList: Bool
    @State private var folderFilenameWidth: CGFloat = 0

    private let columnSpacing: CGFloat = 10
    private let horizontalPadding: CGFloat = 16
    private var listThumbnailSize: CGFloat { viewModel.thumbnailSize / 2 }

    private var columnsCount: Int {
        // 左右の余白とスクロールバーの幅を確保する。
        let width = max(0, size.width - 2 * horizontalPadding - 16)
        let filenameWidth = viewModel.appMode == .catalog && !viewModel.isPhotosMode
            ? viewModel.catalogListFilenameWidth : folderFilenameWidth
        let minimum = showsList
            ? listThumbnailSize + max(48, filenameWidth) + 20
            : viewModel.thumbnailSize
        return max(1, Int((width + columnSpacing) / (minimum + columnSpacing)))
    }

    var body: some View {
        VStack(spacing: 0) {
            FilterBarView(viewModel: viewModel)
            
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        if viewModel.fileItems.isEmpty {
                            if viewModel.isLoading {
                                ProgressView("ファイル一覧を読み込み中")
                                    .frame(maxWidth: .infinity)
                                    .padding()
                            } else {
                                emptyStateView(viewModel: viewModel)
                            }
                        } else {
                            itemsContent(viewport: viewport.size)
                                .onChange(of: viewModel.currentFile) { _, file in
                                    if let file, viewModel.isAutoScrollEnabled {
                                        scroll(to: file, with: proxy)
                                    }
                                }
                                .onChange(of: showsList) { _, _ in
                                    if let file = viewModel.currentFile { scroll(to: file, with: proxy) }
                                }
                                .onAppear {
                                    if let file = viewModel.currentFile { scroll(to: file, with: proxy) }
                                }
                        }
                    }
                    .coordinateSpace(name: AsyncThumbnailView.viewportName)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: 400, idealWidth: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: columnsCount, initial: true) { _, count in
            if viewModel.gridColumnsCount != count { viewModel.gridColumnsCount = count }
        }
        .task(id: showsList) {
            guard showsList else { return }
            for await files in viewModel.$allFiles.values {
                folderFilenameWidth = MainViewModel.medianFilenameWidth(in: files)
            }
        }
    }

    private func itemsContent(viewport: CGSize) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(minimum: showsList ? 0 : viewModel.thumbnailSize), spacing: columnSpacing),
            count: columnsCount)
        return LazyVGrid(columns: columns, spacing: showsList ? 2 : columnSpacing) {
            ForEach(viewModel.fileItems) { item in
                GridItemWrapper(item: item, viewModel: viewModel, showsList: showsList, viewport: viewport)
                    .id(item.id)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical)
    }

    private func scroll(to file: FileItem, with proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation {
                proxy.scrollTo(file.id, anchor: .center)
            }
        }
    }

    @ViewBuilder
    @MainActor
    private func emptyStateView(viewModel: MainViewModel) -> some View {
        if #available(macOS 14.0, *) {
            ContentUnavailableView {
                Label("No Items", systemImage: "photo.on.rectangle.angled")
            } description: {
                if viewModel.appMode == .catalog {
                    Text("Import photos or videos to get started.")
                } else {
                    Text("Select a folder with images to view them here.")
                }
            }
        } else {
            VStack {
                Image(systemName: "photo.on.rectangle.angled")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                if viewModel.appMode == .catalog {
                    Text("Import photos or videos to get started.")
                } else {
                    Text("Select a folder with images to view them here.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct GridItemWrapper: View {
    let item: FileItem
    @ObservedObject var viewModel: MainViewModel
    
    let showsList: Bool
    let viewport: CGSize

    var body: some View {
        Group {
            if showsList {
                let size = viewModel.thumbnailSize / 2
                HStack(spacing: 10) {
                    AsyncThumbnailView(url: item.url, size: CGSize(width: size, height: size),
                                       id: item.uuid, orientation: item.orientation,
                                       revision: item.modificationDate, viewport: viewport)
                        .accessibilityHidden(true)
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .help(item.name)
            } else {
                VStack {
                    GridItemView(item: item, viewModel: viewModel, viewport: viewport)
                    Text(item.name)
                        .font(.caption)
                        .lineLimit(1)
                }
            }
        }
        .padding(5)
        .contentShape(Rectangle())
        .onTapGesture {
            let modifiers = NSEvent.modifierFlags
            if modifiers.contains(.command) {
                viewModel.toggleSelection(item)
            } else if modifiers.contains(.shift) {
                viewModel.selectRange(to: item)
            } else {
                viewModel.selectFile(item, autoScroll: false)
            }
        }
        .background(viewModel.selectedFiles.contains(item) ? Color.accentColor.opacity(0.2) : Color.clear)
        .cornerRadius(8)
        .contextMenu {
            let targetItems = viewModel.selectedFiles.contains(item) ? Array(viewModel.selectedFiles) : [item]
            
            // Photos Library のアイテムはカタログ未登録のためコレクション追加は不可
            if viewModel.appMode == .catalog && !viewModel.isPhotosMode && !viewModel.collections.isEmpty {
                Menu("Add to Collection") {
                    ForEach(viewModel.collections) { collection in
                        Button(collection.name ?? "Untitled") {
                            viewModel.addToCollection(targetItems, collection: collection)
                        }
                    }
                }
            }
            
            Button("Regenerate Thumbnails") {
                viewModel.regenerateThumbnails(for: targetItems)
            }
            
            FilePathMenuItems(url: item.url, revealURLs: targetItems.map(\.url))
            
            Divider()
            
            if let collection = viewModel.currentCollection {
                Button("Remove from Collection", role: .destructive) {
                    viewModel.removeFromCollection(targetItems, collection: collection)
                }
            } else if viewModel.appMode == .catalog {
                Button("Remove from Catalog", role: .destructive) {
                    viewModel.confirmDelete(targetItems)
                }
            } else {
                Button("Move to Trash", role: .destructive) {
                    viewModel.confirmDelete(targetItems)
                }
            }
        }
        .onDrag {
            // Set DragState for internal drag tracking
            DragState.shared.startDrag(url: item.url)
            return NSItemProvider(object: item.url as NSURL)
        }
    }
}

struct GridItemView: View {
    let item: FileItem
    @ObservedObject var viewModel: MainViewModel
    let viewport: CGSize
    
    var body: some View {
        AsyncThumbnailView(url: item.url, size: CGSize(width: viewModel.thumbnailSize, height: viewModel.thumbnailSize), id: item.uuid, orientation: item.orientation, revision: item.modificationDate, viewport: viewport)
            .frame(width: viewModel.thumbnailSize, height: viewModel.thumbnailSize)
            .clipped()
            .overlay {
                GridItemOverlay(item: item, viewModel: viewModel)
            }
    }
}

struct FilePathMenuItems: View {
    let url: URL
    var revealURLs: [URL]? = nil

    var body: some View {
        Button("パスをコピー") {
            Self.copyPath(url)
        }
        Button("Finderで表示") {
            NSWorkspace.shared.activateFileViewerSelecting(revealURLs ?? [url])
        }
    }

    static func copyPath(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }
}

struct GridItemOverlay: View {
    let item: FileItem
    @ObservedObject var viewModel: MainViewModel
    
    var body: some View {
        // Check if we should hide metadata overlay (except selection)
        // Hide if in Photos Mode AND item is RAW
        // We assume RAW if not in common compressed formats
        let ext = item.url.pathExtension.lowercased()
        let isRaw = !["jpg", "jpeg", "png", "heic", "tiff", "gif", "webp"].contains(ext)
        
        if viewModel.isPhotosMode && isRaw {
            ZStack(alignment: .bottomTrailing) {
                // Selection Indicator ONLY
                if viewModel.selectedFiles.contains(item) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, .blue)
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack(alignment: .bottomTrailing) {
                // Selection Indicator
                if viewModel.selectedFiles.contains(item) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, .blue)
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
                
                // Color Label & Flag Indicator
                if let colorName = viewModel.metadataCache[item.url.standardizedFileURL]?.colorLabel ?? item.colorLabel, let color = colorFromName(colorName) {
                    HStack(spacing: 2) {
                        Circle()
                            .fill(color)
                            .frame(width: 8, height: 8)
                            .background(Circle().fill(.white).frame(width: 10, height: 10))
                        
                        // Flag Indicator (next to color label)
                        if let flagStatus = Optional(viewModel.metadataCache[item.url.standardizedFileURL]?.flagStatus ?? Int(item.flagStatus ?? 0)), flagStatus != 0 {
                            Image(systemName: flagStatus == 1 ? "flag.fill" : "flag.slash.fill")
                                .font(.system(size: 7))
                                .foregroundStyle(flagStatus == 1 ? .green : .red)
                        }
                    }
                    .padding(3)
                    .offset(x: -3, y: -3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if let flagStatus = Optional(viewModel.metadataCache[item.url.standardizedFileURL]?.flagStatus ?? Int(item.flagStatus ?? 0)), flagStatus != 0 {
                    // Flag Indicator only (no color label)
                    Image(systemName: flagStatus == 1 ? "flag.fill" : "flag.slash.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(flagStatus == 1 ? .green : .red)
                        .padding(3)
                        .offset(x: -3, y: -3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                
                // Rating and Favorite Indicator
                if let rating = viewModel.metadataCache[item.url.standardizedFileURL]?.rating ?? item.rating, rating > 0 {
                    HStack(spacing: 2) {
                        ForEach(0..<rating, id: \.self) { _ in
                            Image(systemName: "star.fill")
                                .font(.system(size: 7))
                                .foregroundStyle(.yellow)
                        }
                        
                        // Favorite Indicator (next to rating)
                        if let isFavorite = viewModel.metadataCache[item.url.standardizedFileURL]?.isFavorite ?? item.isFavorite, isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 7))
                                .foregroundStyle(.pink)
                        }
                    }
                    .padding(3)
                    .offset(x: -3, y: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                } else if let isFavorite = viewModel.metadataCache[item.url.standardizedFileURL]?.isFavorite ?? item.isFavorite, isFavorite {
                    // Favorite Indicator only (no rating)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(.pink)
                        .padding(3)
                        .offset(x: -3, y: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    
    private func colorFromName(_ name: String) -> Color? {
        switch name.lowercased() {
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "blue": return .blue
        case "purple": return .purple
        case "gray": return .gray
        default: return nil
        }
    }
}
