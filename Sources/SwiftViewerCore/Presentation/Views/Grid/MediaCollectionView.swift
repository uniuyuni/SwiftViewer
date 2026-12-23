import AppKit
import Combine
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
        let collectionView = MediaCollectionNSView()
        collectionView.collectionViewLayout = coordinator.layout(for: mode)
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
        collectionView.register(MediaCollectionItem.self, forItemWithIdentifier: MediaCollectionItem.identifier)
        collectionView.register(MediaGridItem.self, forItemWithIdentifier: MediaGridItem.identifier)
        collectionView.register(MediaListHeaderView.self,
                                forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                                withIdentifier: MediaListHeaderView.identifier)
        collectionView.interaction = coordinator
        coordinator.collectionView = collectionView

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        // リストの列の合計がペインより広いときは横にスクロールする（グリッドは幅に収まるので出ない）。
        scrollView.hasHorizontalScroller = true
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
        // サムネイルのキャッシュが捨てられたら、表示中のセルも作り直す。
        let cacheCleared = coordinator.thumbnailCacheGeneration != viewModel.thumbnailCacheGeneration
        coordinator.thumbnailCacheGeneration = viewModel.thumbnailCacheGeneration
        coordinator.apply(items: viewModel.fileItems, mode: mode, thumbnailSize: viewModel.thumbnailSize,
                          force: cacheCleared)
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
        var thumbnailCacheGeneration = 0
        /// 見えていない項目のサムネイルを先に作る。
        let prefetcher = ThumbnailPrefetcher()
        var boundsObserver: NSObjectProtocol?
        private let gridLayout = MediaCollectionLayout()
        private let listLayout = MediaListLayout()
        private var columnWidthsObserver: AnyCancellable?

        init(viewModel: MainViewModel, mode: Mode) {
            self.viewModel = viewModel
            self.mode = mode
            super.init()
            gridLayout.metrics = self
            listLayout.metrics = self
            // 見出しで列の幅を変えたら、行の幅（横スクロールの範囲）を計算し直す。
            columnWidthsObserver = MediaListColumnLayout.shared.$widths.dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateMinimumWidth()
                    self?.listLayout.invalidateLayout()
                }
            }
        }

        func layout(for mode: Mode) -> NSCollectionViewLayout {
            mode == .grid ? gridLayout : listLayout
        }

        func updateMinimumWidth() {
            (collectionView as? MediaCollectionNSView)?.minimumWidth =
                mode == .list ? MediaListColumnLayout.shared.contentWidth : 0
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
                if newMode != oldMode, let collectionView {
                    collectionView.collectionViewLayout = layout(for: newMode)
                }
                updateMinimumWidth()
                collectionView?.reloadData()
                DispatchQueue.main.async { [weak self] in self?.visibleRangeDidChange() }
            } else if layoutChanged {
                // サムネイルの大きさを変えても、カレント（または先頭に見えている項目）の位置を保つ。
                (collectionView as? MediaCollectionNSView)?.rememberScrollAnchor()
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
            guard let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame,
                  let clip = collectionView.enclosingScrollView?.contentView else { return }
            // リストの見出しは上に重なって見えるので、その下からを見えている範囲とする。
            let top = clip.bounds.minY + topInset
            let bottom = clip.bounds.maxY
            let y: CGFloat
            if frame.minY < top {
                y = frame.minY - topInset
            } else if frame.maxY > bottom {
                y = frame.maxY - clip.bounds.height
            } else {
                return
            }
            scroll(clip, toY: y)
        }

        /// リストでは見出しの高さ分、上が隠れる。
        private var topInset: CGFloat { mode == .list ? MediaListMetrics.headerHeight : 0 }

        private func scroll(_ clip: NSClipView, toY y: CGFloat) {
            guard let collectionView else { return }
            let maxY = max(0, collectionView.frame.height - clip.bounds.height)
            let target = min(maxY, max(0, y))
            guard abs(target - clip.bounds.minY) >= 0.5 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
            collectionView.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        // MARK: 幅や大きさが変わっても表示位置を保つ

        /// 並べ直しの前に、カレント（見えていなければ先頭に見えている項目）の画面上の位置を覚える。
        struct ScrollAnchor {
            let index: Int
            let offset: CGFloat
            let isCurrent: Bool
        }

        func captureAnchor() -> ScrollAnchor? {
            guard let collectionView, collectionView.window != nil, !items.isEmpty,
                  let clip = collectionView.enclosingScrollView?.contentView else { return nil }
            // セルの今の枠は、まだ前の配置のまま。
            let visible = clip.bounds
            var cells: [(index: Int, frame: NSRect)] = []
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard let view = collectionView.item(at: indexPath)?.view else { continue }
                cells.append((indexPath.item, view.frame))
            }
            if let file = viewModel.currentFile, let index = items.firstIndex(where: { $0.id == file.id }),
               let cell = cells.first(where: { $0.index == index }),
               // 縦の位置だけで見る（幅が変わる途中は、見える範囲の幅が先に変わっている）。
               cell.frame.maxY > visible.minY + topInset, cell.frame.minY < visible.maxY {
                return ScrollAnchor(index: index, offset: cell.frame.minY - visible.minY, isCurrent: true)
            }
            guard let first = cells.filter({ $0.frame.maxY > visible.minY + topInset })
                .min(by: { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }) else { return nil }
            return ScrollAnchor(index: first.index, offset: first.frame.minY - visible.minY, isCurrent: false)
        }

        /// 並べ直した後、覚えた項目が同じ高さに来るようにスクロールする。カレントは必ず全部見えるようにする。
        func restore(_ anchor: ScrollAnchor) {
            guard let collectionView, let clip = collectionView.enclosingScrollView?.contentView,
                  anchor.index < items.count,
                  let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: anchor.index, section: 0))?.frame
            else { return }
            var y = frame.minY - anchor.offset
            if anchor.isCurrent {
                let height = clip.bounds.height
                if frame.maxY > y + height { y = frame.maxY - height }
                if frame.minY < y + topInset { y = frame.minY - topInset }
            }
            scroll(clip, toY: y)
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
                isSelected: viewModel.isSelected(item),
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
            let targets = viewModel.isSelected(item) ? Array(viewModel.selectedFiles) : [item]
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

        /// グリッドの寸法（リストは `MediaListLayout` が並べる）。
        func layoutAttributes(for width: CGFloat, contentWidth: CGFloat) -> MediaCollectionLayout.Attributes {
            // セルの大きさは幅に関係なく一定にし、余りは列の間隔に回す（フローレイアウトが行を均等に配る）。
            // 幅が変わってもセルは位置が動くだけで、中身の SwiftUI を組み直さない。
            .init(itemSize: NSSize(width: ceil(thumbnailSize + 10), height: gridCellHeight),
                  spacing: GridViewContent.columnSpacing,
                  insets: NSEdgeInsets(top: 16, left: GridViewContent.horizontalPadding,
                                       bottom: 16, right: GridViewContent.horizontalPadding))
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

        func collectionView(_ collectionView: NSCollectionView,
                            viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                            at indexPath: IndexPath) -> NSView {
            let view = collectionView.makeSupplementaryView(
                ofKind: kind, withIdentifier: MediaListHeaderView.identifier, for: indexPath)
            (view as? MediaListHeaderView)?.show(viewModel: viewModel)
            return view
        }

        func activate(index: Int) {
            guard let item = item(at: index) else { return }
            viewModel.activateItem(item)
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
    func activate(index: Int)
    func captureAnchor() -> MediaCollectionView.Coordinator.ScrollAnchor?
    func restore(_ anchor: MediaCollectionView.Coordinator.ScrollAnchor)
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

    /// この幅より狭くしない（リストの列の合計がペインより広いとき、横にスクロールできるように）。
    /// コレクションビューは自分の幅をスクロールビューの見える幅に合わせるので、ここで下限を付ける。
    var minimumWidth: CGFloat = 0 {
        didSet { if minimumWidth != oldValue { setFrameSize(frame.size) } }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { rememberScrollAnchor() }
        var size = newSize
        if let clip = enclosingScrollView?.contentView {
            // 見える幅か下限の広い方（ペインを広げたら見える幅に合わせ、狭めたら下限で止めて横にスクロール）。
            // 下限が 0（グリッド）に戻ったときは、リストで広げた幅も見える幅に戻す。
            size.width = max(clip.bounds.width, minimumWidth)
        }
        super.setFrameSize(size)
    }

    /// 幅が変わって並べ直す前に覚えた位置。並べ直した後（`layout()`）で戻す。
    private var pendingAnchor: MediaCollectionView.Coordinator.ScrollAnchor?

    /// 並べ直しの前に呼ぶ（セルの枠がまだ前の配置のうちに位置を覚える）。
    func rememberScrollAnchor() {
        guard pendingAnchor == nil else { return }
        pendingAnchor = MainActor.assumeIsolated { interaction?.captureAnchor() }
        if pendingAnchor != nil { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard let anchor = pendingAnchor else { return }
        pendingAnchor = nil
        MainActor.assumeIsolated { interaction?.restore(anchor) }
    }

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
        let isDoubleClick = event.clickCount == 2
        MainActor.assumeIsolated {
            interaction?.select(index: index, modifiers: modifiers)
            if isDoubleClick { interaction?.activate(index: index) }
        }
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

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                  operation: NSDragOperation) {
        super.draggingSession(session, endedAt: screenPoint, operation: operation)
        // 残すと、後の Finder からのドロップが、この写真の移動になってしまう。
        DragState.shared.clear()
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

/// リストの行を縦に並べ、見出しを上に固定する。列の合計がペインより広ければ、その幅で横にスクロールする。
final class MediaListLayout: NSCollectionViewLayout {
    weak var metrics: MediaCollectionMetrics?
    private var count = 0
    private var width: CGFloat = 0

    private var rowHeight: CGFloat { MediaListMetrics.rowHeight }
    private var headerHeight: CGFloat { MediaListMetrics.headerHeight }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        let visibleWidth = collectionView.enclosingScrollView?.contentView.bounds.width ?? collectionView.bounds.width
        let contentWidth = MainActor.assumeIsolated { MediaListColumnLayout.shared.contentWidth }
        width = max(visibleWidth, contentWidth)
        MainActor.assumeIsolated { metrics?.layoutDidPrepare(columns: 1) }
    }

    override var collectionViewContentSize: NSSize {
        NSSize(width: width, height: headerHeight + CGFloat(count) * rowHeight)
    }

    private func itemAttributes(_ index: Int) -> NSCollectionViewLayoutAttributes {
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
        attributes.frame = NSRect(x: 0, y: headerHeight + CGFloat(index) * rowHeight, width: width, height: rowHeight)
        return attributes
    }

    private func headerAttributes() -> NSCollectionViewLayoutAttributes {
        let attributes = NSCollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, with: IndexPath(item: 0, section: 0))
        // 縦にスクロールしても見えている範囲の上端に留まる（横には行と一緒に動く）。
        let top = max(0, collectionView?.enclosingScrollView?.contentView.bounds.minY ?? 0)
        attributes.frame = NSRect(x: 0, y: top, width: width, height: headerHeight)
        attributes.zIndex = 1
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard collectionView?.numberOfSections ?? 0 > 0 else { return [] }
        var result = [headerAttributes()]
        guard count > 0 else { return result }
        let first = max(0, Int(floor((rect.minY - headerHeight) / rowHeight)))
        let last = min(count - 1, Int(floor((rect.maxY - headerHeight) / rowHeight)))
        if first <= last { result += (first...last).map(itemAttributes) }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        indexPath.item < count ? itemAttributes(indexPath.item) : nil
    }

    override func layoutAttributesForSupplementaryView(
        ofKind elementKind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath
    ) -> NSCollectionViewLayoutAttributes? {
        elementKind == NSCollectionView.elementKindSectionHeader ? headerAttributes() : nil
    }

    /// 見出しを上端に留めるため、スクロールのたびに並べ直す（行の位置は計算だけで決まるので軽い）。
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { true }
}

/// リストの見出し（並べ替えボタンと列幅の変更）。一覧の中に置き、行と同じ幅で横にスクロールする。
final class MediaListHeaderView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("MediaListHeaderView")
    private var host: NSHostingView<MediaListHeader>?

    @MainActor
    func show(viewModel: MainViewModel) {
        if let host {
            host.rootView = MediaListHeader(viewModel: viewModel)
        } else {
            let host = NSHostingView(rootView: MediaListHeader(viewModel: viewModel))
            host.sizingOptions = []
            host.frame = bounds
            host.autoresizingMask = [.width, .height]
            addSubview(host)
            self.host = host
        }
    }
}
