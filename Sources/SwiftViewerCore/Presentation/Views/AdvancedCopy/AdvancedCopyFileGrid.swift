import AppKit
import SwiftUI

/// 詳細コピーのファイル一覧。本体のグリッドと同じ部品（`MediaCollectionNSView`・`MediaGridItem`・
/// `ThumbnailPrefetcher`）で並べ、サムネイルの読み込みと選択の規則を本体と揃える。
/// - 見えているセルは高い優先度で読み込み、見えていない残りは表示範囲のすぐ外から低い優先度で先に作る。
/// - クリック・⇧クリック・⌘クリックと矢印キーの選択は本体の一覧と同じ（`ListSelection`）。
struct AdvancedCopyFileGrid: NSViewRepresentable {
    @ObservedObject var viewModel: AdvancedCopyViewModel

    func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel) }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let collectionView = MediaCollectionNSView()
        collectionView.collectionViewLayout = coordinator.layout
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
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
        coordinator.apply(files: viewModel.files, thumbnailSize: viewModel.thumbnailSize, force: true)
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.prefetcher.cancel()
        if let observer = coordinator.boundsObserver { NotificationCenter.default.removeObserver(observer) }
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.viewModel = viewModel
        coordinator.setPrefetchPaused(viewModel.isCopying)
        coordinator.apply(files: viewModel.files, thumbnailSize: viewModel.thumbnailSize, force: false)
        coordinator.refreshVisibleCells()
        if coordinator.lastRevealed != viewModel.currentFileID {
            coordinator.lastRevealed = viewModel.currentFileID
            if viewModel.isAutoScrollEnabled { coordinator.revealCurrentFile() }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout,
        MediaCollectionMetrics, MediaCollectionInteraction {
        var viewModel: AdvancedCopyViewModel
        weak var collectionView: NSCollectionView?
        let layout = MediaCollectionLayout()
        /// 見えていない項目のサムネイルを先に作る（本体の一覧と同じ）。
        let prefetcher = ThumbnailPrefetcher()
        var boundsObserver: NSObjectProtocol?
        var lastRevealed: String?
        private var files: [FileItem] = []
        private var fileIDs: [String] = []
        private var thumbnailSize: CGFloat = 0

        init(viewModel: AdvancedCopyViewModel) {
            self.viewModel = viewModel
            super.init()
            layout.metrics = self
        }

        var mode: MediaCollectionView.Mode { .grid }

        /// コピー中は先行作成を止め、カードからの読み込みをコピーに譲る。終わったら作り直す
        /// （作り終えた分はディスクキャッシュにあるので、すぐに飛ばされる）。
        private var isPrefetchPaused = false
        func setPrefetchPaused(_ paused: Bool) {
            guard paused != isPrefetchPaused else { return }
            isPrefetchPaused = paused
            if paused {
                prefetcher.cancel()
            } else {
                restartPrefetch()
            }
        }

        private func restartPrefetch() {
            guard !isPrefetchPaused else { return }
            prefetcher.start(items: files, size: prefetchSize, visible: visibleRange())
        }

        func apply(files newFiles: [FileItem], thumbnailSize newSize: CGFloat, force: Bool) {
            let ids = newFiles.map(\.id)
            let itemsChanged = force || ids != fileIDs
            let oldPrefetchSize = prefetchSize
            let sizeChanged = newSize != thumbnailSize
            files = newFiles
            thumbnailSize = newSize
            // スライダーを動かしても、作るサムネイルの大きさ（64 単位に丸めた値）が同じなら作り直さない。
            if itemsChanged || prefetchSize != oldPrefetchSize {
                restartPrefetch()
            }
            if itemsChanged {
                fileIDs = ids
                collectionView?.reloadData()
                DispatchQueue.main.async { [weak self] in self?.visibleRangeDidChange() }
            } else if sizeChanged {
                collectionView?.collectionViewLayout?.invalidateLayout()
                refreshVisibleCells()
            }
        }

        /// セルが読み込むのと同じ大きさで先に作る。
        private var prefetchSize: CGSize { ThumbnailGenerator.visibleThumbnailSize(for: thumbnailSize) }

        func visibleRange() -> Range<Int> {
            guard let collectionView else { return 0..<0 }
            let indexes = collectionView.indexPathsForVisibleItems().map(\.item)
            guard let low = indexes.min(), let high = indexes.max() else { return 0..<0 }
            return low..<(high + 1)
        }

        func visibleRangeDidChange() {
            guard !isPrefetchPaused else { return }
            prefetcher.updateVisible(visibleRange())
        }

        func refreshVisibleCells() {
            guard let collectionView else { return }
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard let cell = collectionView.item(at: indexPath) as? MediaGridItem,
                      indexPath.item < files.count else { continue }
                configure(cell, file: files[indexPath.item])
            }
        }

        private func configure(_ cell: MediaGridItem, file: FileItem) {
            cell.configure(item: file, state: MediaGridCellState(
                name: file.name, thumbnailSize: thumbnailSize,
                isSelected: viewModel.selectedFileIDs.contains(file.id),
                isCurrent: viewModel.currentFileID == file.id,
                showsOverlay: false, colorLabel: nil, flagStatus: 0, rating: 0, isFavorite: false))
        }

        /// カレントが全部見えていなければ、近い方の端に合わせて最小限スクロールする。
        func revealCurrentFile() {
            guard let collectionView, let id = viewModel.currentFileID,
                  let index = fileIDs.firstIndex(of: id) else { return }
            collectionView.layoutSubtreeIfNeeded()
            guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame,
                  let clip = collectionView.enclosingScrollView?.contentView else { return }
            let y: CGFloat
            if frame.minY < clip.bounds.minY {
                y = frame.minY
            } else if frame.maxY > clip.bounds.maxY {
                y = frame.maxY - clip.bounds.height
            } else {
                return
            }
            let maxY = max(0, collectionView.frame.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(maxY, max(0, y))))
            collectionView.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        // MARK: MediaCollectionInteraction

        func select(index: Int, modifiers: NSEvent.ModifierFlags) {
            guard index < files.count else { return }
            // マウスでの選択では表示位置を動かさない（本体と同じ）。
            viewModel.select(id: files[index].id, modifier: .init(modifiers), autoScroll: false)
        }

        func activate(index: Int) {}
        func captureAnchor() -> MediaCollectionView.Coordinator.ScrollAnchor? { nil }
        func restore(_ anchor: MediaCollectionView.Coordinator.ScrollAnchor) {}
        func dragURLs(startingAt index: Int) -> [URL] { [] }
        func dragImage(at index: Int) -> NSImage? { nil }
        func menu(at index: Int) -> NSMenu? {
            guard index < files.count else { return nil }
            let url = files[index].url
            let menu = NSMenu()
            menu.addItem(ActionMenuItem(title: "パスをコピー") { FilePathMenuItems.copyPath(url) })
            menu.addItem(ActionMenuItem(title: "Finderで表示") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
            return menu
        }

        // MARK: MediaCollectionMetrics

        func layoutAttributes(for width: CGFloat, contentWidth: CGFloat) -> MediaCollectionLayout.Attributes {
            .init(itemSize: NSSize(width: ceil(thumbnailSize + 10),
                                   height: thumbnailSize + 10 + GridCellMetrics.labelHeight),
                  spacing: GridViewContent.columnSpacing,
                  insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
        }

        func layoutDidPrepare(columns: Int) {
            viewModel.gridColumnsCount = max(1, columns)
        }

        // MARK: NSCollectionViewDataSource

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            files.count
        }

        func collectionView(_ collectionView: NSCollectionView,
                            itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let cell = collectionView.makeItem(withIdentifier: MediaGridItem.identifier, for: indexPath)
            if let cell = cell as? MediaGridItem, indexPath.item < files.count {
                configure(cell, file: files[indexPath.item])
            }
            return cell
        }
    }
}
