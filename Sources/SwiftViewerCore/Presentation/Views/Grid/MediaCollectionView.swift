import AppKit
import SwiftUI

/// ファイル一覧（グリッドとリスト）を `NSCollectionView` で表示する。
///
/// 幅が変わったときは AppKit のフローレイアウトが項目の枠だけを計算し直し、表示中のセルを
/// 再利用する。サイドバーの開閉中も毎フレーム列と配置を現在の幅に合わせられるよう、
/// 1フレームの組み直しを SwiftUI の一覧全体の再評価なしで済ませる。
/// セルの中身（サムネイル、ファイル名、星・ラベル、選択、右クリックメニュー、ドラッグ）は
/// 既存の SwiftUI ビューをそのまま使う。
struct MediaCollectionView: NSViewRepresentable {
    enum Mode: Equatable { case grid, list }

    @ObservedObject var viewModel: MainViewModel
    let mode: Mode

    func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel, mode: mode) }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let layout = MediaCollectionLayout()
        layout.metrics = coordinator
        let collectionView = MediaCollectionNSView()
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
        collectionView.register(MediaCollectionItem.self, forItemWithIdentifier: MediaCollectionItem.identifier)
        collectionView.register(MediaGridItem.self, forItemWithIdentifier: MediaGridItem.identifier)
        collectionView.interaction = coordinator
        coordinator.collectionView = collectionView

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        // スクロールで表示範囲が変わったら、先行作成の順番を入れ替える。
        scrollView.contentView.postsBoundsChangedNotifications = true
        coordinator.boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.visibleRangeDidChange() }
        }
        coordinator.apply(items: viewModel.fileItems, mode: mode, thumbnailSize: viewModel.thumbnailSize, force: true)
        coordinator.scrollToCurrentFile(animated: false)
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.prefetcher.cancel()
        if let observer = coordinator.boundsObserver { NotificationCenter.default.removeObserver(observer) }
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.viewModel = viewModel
        let modeChanged = coordinator.mode != mode
        coordinator.apply(items: viewModel.fileItems, mode: mode, thumbnailSize: viewModel.thumbnailSize,
                          force: false)
        coordinator.refreshVisibleCells()
        if modeChanged || coordinator.lastScrolledFile != viewModel.currentFile?.id {
            if modeChanged {
                coordinator.scrollToCurrentFile(animated: false)
            } else if viewModel.isAutoScrollEnabled {
                // キー操作で選択が動いたときは、見えていなければ最小限だけスクロールする。
                coordinator.revealCurrentFile()
            }
            coordinator.lastScrolledFile = viewModel.currentFile?.id
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout,
        MediaCollectionMetrics, MediaCollectionInteraction {
        var viewModel: MainViewModel
        var mode: Mode
        weak var collectionView: NSCollectionView?
        private(set) var items: [FileItem] = []
        private var itemIDs: [String] = []
        private var thumbnailSize: CGFloat = 0
        var lastScrolledFile: String?
        /// 見えていない項目のサムネイルを先に作る。
        let prefetcher = ThumbnailPrefetcher()
        var boundsObserver: NSObjectProtocol?

        init(viewModel: MainViewModel, mode: Mode) {
            self.viewModel = viewModel
            self.mode = mode
        }

        func apply(items newItems: [FileItem], mode newMode: Mode, thumbnailSize newSize: CGFloat, force: Bool) {
            let ids = newItems.map(\.id)
            let itemsChanged = force || ids != itemIDs
            let layoutChanged = force || newMode != mode || newSize != thumbnailSize
            let oldMode = mode
            let oldPrefetchSize = prefetchSize
            items = newItems
            mode = newMode
            thumbnailSize = newSize
            // スライダーを動かしても、作るサムネイルの大きさ（64 単位に丸めた値）が同じなら作り直さない。
            if itemsChanged || prefetchSize != oldPrefetchSize {
                restartPrefetch()
            }
            if itemsChanged || newMode != oldMode {
                itemIDs = ids
                collectionView?.reloadData()
                DispatchQueue.main.async { [weak self] in self?.visibleRangeDidChange() }
            } else if layoutChanged {
                collectionView?.collectionViewLayout?.invalidateLayout()
                refreshVisibleCells()
            }
        }

        /// セルが読み込むのと同じ大きさで、全項目のサムネイルを先に作り始める。
        private var prefetchSize: CGSize {
            ThumbnailGenerator.visibleThumbnailSize(for: mode == .grid ? thumbnailSize : 28)
        }

        private func restartPrefetch() {
            prefetcher.start(items: items, size: prefetchSize, visible: visibleRange())
        }

        func visibleRange() -> Range<Int> {
            guard let collectionView else { return 0..<0 }
            let indexes = collectionView.indexPathsForVisibleItems().map(\.item)
            guard let low = indexes.min(), let high = indexes.max() else { return 0..<0 }
            return low..<(high + 1)
        }

        func visibleRangeDidChange() {
            prefetcher.updateVisible(visibleRange())
        }

        /// 表示中のセルの中身（ファイル情報・大きさ）を更新する。
        func refreshVisibleCells() {
            guard let collectionView else { return }
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard let cell = collectionView.item(at: indexPath), indexPath.item < items.count else { continue }
                configure(cell, item: items[indexPath.item])
            }
        }

        func scrollToCurrentFile(animated: Bool) {
            guard let collectionView, let file = viewModel.currentFile,
                  let index = items.firstIndex(where: { $0.id == file.id }) else { return }
            let indexPath = IndexPath(item: index, section: 0)
            DispatchQueue.main.async {
                collectionView.layoutSubtreeIfNeeded()
                if animated {
                    collectionView.animator().scrollToItems(at: [indexPath], scrollPosition: .centeredVertically)
                } else {
                    collectionView.scrollToItems(at: [indexPath], scrollPosition: .centeredVertically)
                }
            }
        }

        /// 選択中の項目が全部見えていなければ、近い方の端に合わせて最小限スクロールする。
        func revealCurrentFile() {
            guard let collectionView, let file = viewModel.currentFile,
                  let index = items.firstIndex(where: { $0.id == file.id }) else { return }
            let indexPath = IndexPath(item: index, section: 0)
            collectionView.layoutSubtreeIfNeeded()
            guard let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame else { return }
            let visible = collectionView.visibleRect
            guard frame.minY < visible.minY || frame.maxY > visible.maxY else { return }
            collectionView.scrollToItems(at: [indexPath], scrollPosition: .nearestHorizontalEdge)
        }

        private func configure(_ cell: NSCollectionViewItem, item: FileItem) {
            let metadata = viewModel.metadataCache[item.url.standardizedFileURL]
            if let cell = cell as? MediaGridItem {
                cell.configure(item: item, state: gridState(for: item, metadata: metadata))
            } else if let cell = cell as? MediaCollectionItem {
                cell.show(MediaCollectionCell(item: item, viewModel: viewModel, metadata: metadata))
            }
        }

        /// 従来の GridItemOverlay と同じ規則で、セルに描く情報をまとめる。
        private func gridState(for item: FileItem, metadata: ExifMetadata?) -> MediaGridCellState {
            let ext = item.url.pathExtension.lowercased()
            let isRaw = !["jpg", "jpeg", "png", "heic", "tiff", "gif", "webp"].contains(ext)
            let colorName = metadata?.colorLabel ?? item.colorLabel
            return MediaGridCellState(
                name: item.name,
                thumbnailSize: thumbnailSize,
                isSelected: viewModel.selectedFiles.contains(item),
                isCurrent: viewModel.currentFile?.id == item.id,
                showsOverlay: !(viewModel.isPhotosMode && isRaw),
                colorLabel: colorName.flatMap(Self.labelColor),
                flagStatus: metadata?.flagStatus ?? Int(item.flagStatus ?? 0),
                rating: metadata?.rating ?? item.rating ?? 0,
                isFavorite: metadata?.isFavorite ?? item.isFavorite ?? false)
        }

        private static func labelColor(_ name: String) -> NSColor? {
            switch name.lowercased() {
            case "red": return .systemRed
            case "orange": return .systemOrange
            case "yellow": return .systemYellow
            case "green": return .systemGreen
            case "blue": return .systemBlue
            case "purple": return .systemPurple
            case "gray": return .systemGray
            default: return nil
            }
        }

        // MARK: グリッドの操作（選択・右クリックメニュー・ドラッグ）

        func item(at index: Int) -> FileItem? { index < items.count ? items[index] : nil }

        func select(index: Int, modifiers: NSEvent.ModifierFlags) {
            guard let item = item(at: index) else { return }
            // マウスでの選択では表示位置を動かさない（自動スクロールはキー操作のときだけ）。
            viewModel.select(item, modifier: .init(modifiers), autoScroll: false)
        }

        func dragURLs(startingAt index: Int) -> [URL] {
            guard let item = item(at: index) else { return [] }
            DragState.shared.startDrag(url: item.url)
            return [item.url]
        }

        func dragImage(at index: Int) -> NSImage? {
            guard let collectionView, let cell = collectionView.item(at: IndexPath(item: index, section: 0))
                as? MediaGridItem, let image = cell.cellView.thumbnail else { return nil }
            return NSImage(cgImage: image, size: NSSize(width: 64, height: 64 * CGFloat(image.height) / CGFloat(max(1, image.width))))
        }

        func menu(at index: Int) -> NSMenu? {
            guard let item = item(at: index) else { return nil }
            let targets = viewModel.selectedFiles.contains(item) ? Array(viewModel.selectedFiles) : [item]
            let menu = NSMenu()
            if viewModel.appMode == .catalog && !viewModel.isPhotosMode && !viewModel.collections.isEmpty {
                let submenu = NSMenu()
                for collection in viewModel.collections {
                    submenu.addItem(ActionMenuItem(title: collection.name ?? "Untitled") { [weak self] in
                        self?.viewModel.addToCollection(targets, collection: collection)
                    })
                }
                let parent = NSMenuItem(title: String(localized: "Add to Collection"), action: nil, keyEquivalent: "")
                parent.submenu = submenu
                menu.addItem(parent)
            }
            menu.addItem(ActionMenuItem(title: String(localized: "Regenerate Thumbnails")) { [weak self] in
                self?.viewModel.regenerateThumbnails(for: targets)
            })
            menu.addItem(ActionMenuItem(title: "パスをコピー") { FilePathMenuItems.copyPath(item.url) })
            menu.addItem(ActionMenuItem(title: "Finderで表示") {
                NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.url))
            })
            menu.addItem(.separator())
            if let collection = viewModel.currentCollection {
                menu.addItem(ActionMenuItem(title: String(localized: "Remove from Collection")) { [weak self] in
                    self?.viewModel.removeFromCollection(targets, collection: collection)
                })
            } else if viewModel.appMode == .catalog {
                menu.addItem(ActionMenuItem(title: String(localized: "Remove from Catalog")) { [weak self] in
                    self?.viewModel.confirmDelete(targets)
                })
            } else {
                menu.addItem(ActionMenuItem(title: String(localized: "Move to Trash")) { [weak self] in
                    self?.viewModel.confirmDelete(targets)
                })
            }
            return menu
        }

        // MARK: 寸法

        var gridCellHeight: CGFloat { thumbnailSize + 10 + GridCellMetrics.labelHeight }

        func layoutAttributes(for width: CGFloat, contentWidth: CGFloat) -> MediaCollectionLayout.Attributes {
            switch mode {
            case .grid:
                // セルの大きさは幅に関係なく一定にし、余りは列の間隔に回す（フローレイアウトが行を均等に配る）。
                // 幅が変わってもセルは位置が動くだけで、中身の SwiftUI を組み直さない。
                return .init(itemSize: NSSize(width: ceil(thumbnailSize + 10), height: gridCellHeight),
                             spacing: GridViewContent.columnSpacing,
                             insets: NSEdgeInsets(top: 16, left: GridViewContent.horizontalPadding,
                                                  bottom: 16, right: GridViewContent.horizontalPadding))
            case .list:
                return .init(itemSize: NSSize(width: max(1, contentWidth), height: MediaListMetrics.rowHeight),
                             spacing: 0, insets: NSEdgeInsetsZero)
            }
        }

        /// 実際に並んだ列数を、上下キーで移動する列数として使う（レイアウトが唯一の情報源）。
        func layoutDidPrepare(columns: Int) {
            let count = mode == .list ? 1 : max(1, columns)
            if viewModel.gridColumnsCount != count { viewModel.gridColumnsCount = count }
        }

        // MARK: NSCollectionViewDataSource

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            items.count
        }

        func collectionView(_ collectionView: NSCollectionView,
                            itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let identifier = mode == .grid ? MediaGridItem.identifier : MediaCollectionItem.identifier
            let cell = collectionView.makeItem(withIdentifier: identifier, for: indexPath)
            if indexPath.item < items.count {
                configure(cell, item: items[indexPath.item])
            }
            return cell
        }
    }
}

/// リストのセルの中身（従来の1行）。グリッドのセルは AppKit で描く（MediaGridCell.swift）。
private struct MediaCollectionCell: View {
    let item: FileItem
    @ObservedObject var viewModel: MainViewModel
    let metadata: ExifMetadata?

    var body: some View {
        GridItemWrapper(item: item, viewModel: viewModel) {
            MediaListRow(item: item, metadata: metadata)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 再利用したセルで前の項目の状態（読み込んだサムネイルなど）を引き継がない。
        .id(item.id)
    }
}

final class MediaCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("MediaCollectionItem")
    private var host: NSHostingView<AnyView>?

    override func loadView() {
        view = NSView()
    }

    fileprivate func show<Content: View>(_ content: Content) {
        if let host {
            host.rootView = AnyView(content)
        } else {
            let host = NSHostingView(rootView: AnyView(content))
            host.sizingOptions = []
            host.frame = view.bounds
            host.autoresizingMask = [.width, .height]
            view.addSubview(host)
            self.host = host
        }
    }
}

@MainActor
protocol MediaCollectionInteraction: AnyObject {
    var mode: MediaCollectionView.Mode { get }
    func select(index: Int, modifiers: NSEvent.ModifierFlags)
    func dragURLs(startingAt index: Int) -> [URL]
    func dragImage(at index: Int) -> NSImage?
    func menu(at index: Int) -> NSMenu?
}

/// キー操作は SwiftUI 側（GridView のショートカット）で扱うため、一覧自体はフォーカスを取らない。
/// グリッドのセルは AppKit で描くので、クリック・ドラッグ・右クリックメニューをここで扱う。
/// リストのセルは SwiftUI のままなので、その操作は SwiftUI 側に任せる。
final class MediaCollectionNSView: NSCollectionView {
    weak var interaction: MediaCollectionInteraction?
    private var pressedIndex: Int?
    private var pressLocation: NSPoint = .zero
    private var didDrag = false

    override var acceptsFirstResponder: Bool { false }

    private var isGrid: Bool { MainActor.assumeIsolated { interaction?.mode == .grid } }

    /// クリック位置の項目。セルのビューはクリックを受けない（hitTest が nil）ため、
    /// `indexPathForItem(at:)` は使えない。表示中のセルの枠から求める。
    func itemIndex(at point: NSPoint) -> Int? {
        for indexPath in indexPathsForVisibleItems() {
            if let item = item(at: indexPath), item.view.frame.contains(point) { return indexPath.item }
        }
        return nil
    }

    private func index(for event: NSEvent) -> Int? {
        itemIndex(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        // 一覧をクリックしたら、検索欄などの入力を終えて、矢印キーを一覧の操作に使う。
        if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
        guard isGrid else { return super.mouseDown(with: event) }
        pressedIndex = index(for: event)
        pressLocation = event.locationInWindow
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard isGrid else { return super.mouseDragged(with: event) }
        guard !didDrag, let index = pressedIndex,
              hypot(event.locationInWindow.x - pressLocation.x, event.locationInWindow.y - pressLocation.y) > 3
        else { return }
        didDrag = true
        let urls = MainActor.assumeIsolated { interaction?.dragURLs(startingAt: index) ?? [] }
        let image = MainActor.assumeIsolated { interaction?.dragImage(at: index) }
        let start = convert(event.locationInWindow, from: nil)
        let items = urls.map { url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let size = image?.size ?? NSSize(width: 32, height: 32)
            item.setDraggingFrame(NSRect(x: start.x - size.width / 2, y: start.y - size.height / 2,
                                         width: size.width, height: size.height),
                                  contents: image ?? NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        guard !items.isEmpty else { return }
        beginDraggingSession(with: items, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard isGrid else { return super.mouseUp(with: event) }
        defer { pressedIndex = nil }
        guard !didDrag, let index = pressedIndex, index == self.index(for: event) else { return }
        let modifiers = event.modifierFlags
        MainActor.assumeIsolated { interaction?.select(index: index, modifiers: modifiers) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isGrid else { return super.menu(for: event) }
        guard let index = index(for: event) else { return nil }
        return MainActor.assumeIsolated { interaction?.menu(at: index) }
    }

    override func draggingSession(_ session: NSDraggingSession,
                                  sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : [.copy, .move, .generic]
    }
}

/// 押されたときに処理を呼ぶメニュー項目。
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(runHandler), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func runHandler() { handler() }
}

@MainActor
protocol MediaCollectionMetrics: AnyObject {
    func layoutAttributes(for width: CGFloat, contentWidth: CGFloat) -> MediaCollectionLayout.Attributes
    func layoutDidPrepare(columns: Int)
}

/// 幅が変わるたびに項目の大きさを計算し直すフローレイアウト。
final class MediaCollectionLayout: NSCollectionViewFlowLayout {
    struct Attributes {
        let itemSize: NSSize
        let spacing: CGFloat
        let insets: NSEdgeInsets
    }

    weak var metrics: MediaCollectionMetrics?
    private var preparedWidth: CGFloat = -1

    override func prepare() {
        if let collectionView, let metrics {
            // 列数の式はスクロールバーの幅を自分で差し引くので、スクロールビュー全体の幅を使う。
            let width = collectionView.enclosingScrollView?.frame.width ?? collectionView.bounds.width
            let contentWidth = collectionView.enclosingScrollView?.contentView.bounds.width ?? width
            let attributes = MainActor.assumeIsolated {
                metrics.layoutAttributes(for: width, contentWidth: contentWidth)
            }
            itemSize = attributes.itemSize
            minimumInteritemSpacing = attributes.spacing
            minimumLineSpacing = attributes.spacing
            sectionInset = attributes.insets
            preparedWidth = width
        }
        super.prepare()
        // 1行目に並んだ項目の数＝実際の列数。
        if let metrics, let collectionView, collectionView.numberOfSections > 0,
           collectionView.numberOfItems(inSection: 0) > 0,
           let first = layoutAttributesForItem(at: IndexPath(item: 0, section: 0)) {
            let row = NSRect(x: 0, y: first.frame.minY, width: collectionViewContentSize.width, height: 1)
            let columns = layoutAttributesForElements(in: row).filter { $0.representedElementCategory == .item }.count
            MainActor.assumeIsolated { metrics.layoutDidPrepare(columns: columns) }
        }
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        let width = collectionView?.enclosingScrollView?.frame.width ?? newBounds.width
        return width != preparedWidth || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }
}
