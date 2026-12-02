import SwiftUI
import AppKit

struct GridView: View {
    @ObservedObject var viewModel: MainViewModel
    @AppStorage("showMediaAsList") private var showMediaAsList = false

    private struct SortState: Equatable {
        let option: MainViewModel.SortOption
        let ascending: Bool
    }

    var body: some View {
        GridViewContent(viewModel: viewModel, showsList: showMediaAsList)
        .frame(minWidth: 400)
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
        .onChange(of: SortState(option: viewModel.sortOption, ascending: viewModel.isSortAscending)) { _, _ in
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
    let showsList: Bool

    static let columnSpacing: CGFloat = 10
    static let horizontalPadding: CGFloat = 16

    /// 幅とサムネイルサイズから列数を求める。左右の余白とスクロールバーの幅を確保する。
    static func columnsCount(width: CGFloat, thumbnailSize: CGFloat) -> Int {
        let available = max(0, width - 2 * horizontalPadding - 16)
        return max(1, Int((available + columnSpacing) / (thumbnailSize + columnSpacing)))
    }

    /// 列の幅。余白を除いた幅を列で等分する。
    static func columnWidth(width: CGFloat, thumbnailSize: CGFloat, count: Int) -> CGFloat {
        let available = width - 2 * horizontalPadding - columnSpacing * CGFloat(count - 1)
        return max(thumbnailSize, available / CGFloat(count))
    }

    var body: some View {
        VStack(spacing: 0) {
            FilterBarView(viewModel: viewModel)
            if showsList {
                MediaListHeader(viewModel: viewModel)
                Divider()
            }

            if viewModel.fileItems.isEmpty {
                ScrollView {
                    if viewModel.isLoading {
                        ProgressView("ファイル一覧を読み込み中")
                            .frame(maxWidth: .infinity)
                            .padding()
                    } else {
                        emptyStateView(viewModel: viewModel)
                    }
                }
            } else {
                // 一覧は AppKit のコレクションビューで並べ、幅が変わっても毎フレーム安く並べ直す。
                MediaCollectionView(viewModel: viewModel, mode: showsList ? .list : .grid)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: 400, idealWidth: 600)
        .background(Color(nsColor: .windowBackgroundColor))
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

/// グリッドのセルの寸法。
@MainActor
enum GridCellMetrics {
    /// サムネイルの下に付くファイル名（caption 1行）と、その上の間隔を合わせた高さ。
    /// 文字の大きさはシステム設定で変わるため、起動後に一度だけ実測する。
    static let labelHeight: CGFloat = {
        let probe = VStack {
            Color.clear.frame(width: 1, height: 1)
            Text("Ag").font(.caption).lineLimit(1)
        }
        return max(0, NSHostingView(rootView: probe).fittingSize.height - 1)
    }()
}

struct GridItemWrapper<Content: View>: View {
    let item: FileItem
    @ObservedObject var viewModel: MainViewModel
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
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

func mediaLabelColor(_ name: String) -> Color? {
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
