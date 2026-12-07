import AppKit
import SwiftUI

/// 見た目の値（QuadFinder の `SidebarMetrics` と同じ）。
enum FolderTreeMetrics {
    static let rowHeight: CGFloat = 24
    static let fontSize: CGFloat = 13
    static let iconSize: CGFloat = 16
    static let indentation: CGFloat = 14
    static let countFontSize: CGFloat = 11
}

private extension NSUserInterfaceItemIdentifier {
    static let folderCell = NSUserInterfaceItemIdentifier("FolderTreeCell")
    static let folderRow = NSUserInterfaceItemIdentifier("FolderTreeRow")
}

// MARK: - 行・セル

/// ツリーはフォーカスを取らない（矢印キーはウインドウ全体でグリッドを動かす）ので、
/// 選択色の強調はウインドウがキーのときに合わせる。
final class FolderRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { window?.isKeyWindow ?? false }
        set { super.isEmphasized = newValue }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(keyStateChanged), name: name, object: window)
        }
        keyStateChanged()
    }

    @objc private func keyStateChanged() {
        isEmphasized = window?.isKeyWindow ?? false
        needsDisplay = true
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// ドロップ先の行に描く枠。標準のドロップ表示は source list では行を塗りつぶすため使わず
    /// （`draggingDestinationFeedbackStyle = .none`）、枠だけを自分で描く。選択中の行の色と見分けられるように。
    var showsDropFrame = false {
        didSet { if showsDropFrame != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsDropFrame else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 1.5), xRadius: 5, yRadius: 5)
        path.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

final class FolderCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let nameField = NSTextField(labelWithString: "")
    private let countField = NSTextField(labelWithString: "")
    private var isPlaceholder = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = .folderCell

        iconView.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: FolderTreeMetrics.iconSize, weight: .regular)
        iconView.contentTintColor = .controlAccentColor
        nameField.font = .systemFont(ofSize: FolderTreeMetrics.fontSize)
        nameField.lineBreakMode = .byTruncatingTail
        countField.font = .systemFont(ofSize: FolderTreeMetrics.countFontSize)
        countField.textColor = .secondaryLabelColor
        countField.alignment = .right
        countField.setContentCompressionResistancePriority(.required, for: .horizontal)
        countField.setContentHuggingPriority(.required, for: .horizontal)
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [iconView, nameField, countField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        imageView = iconView
        textField = nameField
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: FolderTreeMetrics.iconSize + 2),
            nameField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),
            countField.leadingAnchor.constraint(greaterThanOrEqualTo: nameField.trailingAnchor, constant: 4),
            countField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            countField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(name: String, count: Int?, isPlaceholder: Bool) {
        self.isPlaceholder = isPlaceholder
        nameField.stringValue = name
        iconView.isHidden = isPlaceholder
        setCount(count)
        applyColors()
    }

    func setCount(_ count: Int?) {
        countField.stringValue = count.map(String.init) ?? ""
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let emphasized = backgroundStyle == .emphasized
        iconView.contentTintColor = emphasized ? .alternateSelectedControlTextColor : .controlAccentColor
        countField.textColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        nameField.textColor = isPlaceholder
            ? (emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor)
            : (emphasized ? .alternateSelectedControlTextColor : .labelColor)
    }
}

// MARK: - NSOutlineView

/// フォーカスを取らない・押した行にメニューを出す・開閉印の 2 度押しを無視する `NSOutlineView`。
final class FolderOutlineView: NSOutlineView {
    var menuProvider: ((FolderNode) -> NSMenu?)?
    var onDragLeft: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        refusesFirstResponder = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { false }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let node = item(atRow: row) as? FolderNode, !node.isPlaceholder else { return nil }
        return menuProvider?(node)
    }

    /// 開閉印は 1 回押しの部品。2 度押しの 2 回目は無視して、閉じ直したり別の操作にならないようにする。
    override func mouseDown(with event: NSEvent) {
        if event.clickCount > 1, isOnDisclosure(event) { return }
        super.mouseDown(with: event)
    }

    func isOnDisclosure(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        return row >= 0 && frameOfOutlineCell(atRow: row).contains(point)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragLeft?()
    }

    /// NSOutlineView は `draggingEnded(_:)` を実装していないので super は呼ばない。呼ぶと unrecognized selector の
    /// 例外でドラッグの終了処理が途中で止まり、ステージマネージャがドラッグ中のままと見なして、このアプリを
    /// 何度も前面に戻していた（2.113〜2.117）。
    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragLeft?()
    }
}

// MARK: - SwiftUI

/// サイドバー下側のフォルダツリー。自分の `NSScrollView` に `NSOutlineView` を持つ。
struct FolderTreeOutlineView: NSViewRepresentable {
    let viewModel: MainViewModel
    let appMode: MainViewModel.AppMode
    let hasCurrentFolder: Bool
    let refreshID: UUID

    func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel, refreshID: refreshID) }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(appMode: appMode, hasCurrentFolder: hasCurrentFolder, refreshID: refreshID)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private let viewModel: MainViewModel
        private let model: FolderTreeModel
        private var outline: FolderOutlineView!
        private var lastRefreshID: UUID
        /// プログラムからの変更中は、選択・閉じる通知をユーザー操作として扱わない。
        private var applying = 0

        // ドロップ
        private var cachedDrop: (key: String, operation: FolderDropOperation)?
        private var springNode: FolderNode?
        private var springTimer: Timer?

        init(viewModel: MainViewModel, refreshID: UUID) {
            self.viewModel = viewModel
            self.model = viewModel.folderTree
            self.lastRefreshID = refreshID
            super.init()
        }

        func makeScrollView() -> NSScrollView {
            let outline = FolderOutlineView()
            self.outline = outline
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
            column.resizingMask = .autoresizingMask
            outline.addTableColumn(column)
            outline.outlineTableColumn = column
            outline.headerView = nil
            outline.style = .sourceList
            outline.rowHeight = FolderTreeMetrics.rowHeight
            outline.indentationPerLevel = FolderTreeMetrics.indentation
            outline.allowsMultipleSelection = false
            outline.allowsEmptySelection = true
            outline.backgroundColor = .clear
            outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            outline.dataSource = self
            outline.delegate = self
            outline.target = self
            outline.action = #selector(clicked(_:))
            outline.doubleAction = #selector(doubleClicked(_:))
            outline.registerForDraggedTypes([.fileURL])
            outline.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
            outline.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
            outline.draggingDestinationFeedbackStyle = .none
            outline.menuProvider = { [weak self] node in self?.makeMenu(for: node) }
            outline.onDragLeft = { [weak self] in self?.cancelSpringLoading() }

            let scroll = NSScrollView()
            scroll.documentView = outline
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = false
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder

            model.onChange = { [weak self] change in self?.handle(change) }
            syncAll()
            return scroll
        }

        // MARK: SwiftUI からの更新（軽くする：値が変わったときだけ動く）

        func update(appMode: MainViewModel.AppMode, hasCurrentFolder: Bool, refreshID: UUID) {
            if refreshID != lastRefreshID {
                lastRefreshID = refreshID
                model.reloadExpanded()
            }
            // カタログ・Photos・コレクションのとき、今のフォルダが無いときは選択を外す。
            if appMode != .folders || !hasCurrentFolder { model.clearSelection() }
        }

        // MARK: モデルの変化

        private func applyingChanges(_ body: () -> Void) {
            applying += 1
            defer { applying -= 1 }
            body()
        }

        /// 根・開閉・選択を、いまのモデルに合わせ直す。
        private func syncAll() {
            applyingChanges {
                outline.reloadData()
                restoreExpansion(under: nil)
                resyncSelection()
            }
        }

        private func handle(_ change: FolderTreeModel.Change) {
            guard outline != nil else { return }
            switch change {
            case .reloadRoots:
                syncAll()
            case let .reload(node, children):
                // 見えていない行（祖先が閉じている）は、開いたときに読み直される。
                guard outline.row(forItem: node) >= 0 else { return }
                applyingChanges {
                    outline.reloadItem(node, reloadChildren: children)
                    if children {
                        if model.isExpanded(node), model.isExpandable(node), !outline.isItemExpanded(node) {
                            outline.expandItem(node)
                        }
                        if outline.isItemExpanded(node) { restoreExpansion(under: node) }
                    }
                    resyncSelection()
                }
            case let .expand(node):
                guard outline.row(forItem: node) >= 0, model.isExpandable(node),
                      !outline.isItemExpanded(node) else { return }
                applyingChanges { outline.expandItem(node) }
            case let .select(node):
                applyingChanges {
                    if let node, outline.row(forItem: node) >= 0 {
                        select(node)
                    } else {
                        outline.deselectAll(nil)
                    }
                }
            case let .fileCount(path):
                let visible = outline.rows(in: outline.visibleRect)
                for row in visible.location..<NSMaxRange(visible) {
                    guard let node = outline.item(atRow: row) as? FolderNode, node.url.path == path,
                          let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FolderCellView
                    else { continue }
                    cell.setCount(model.fileCount(for: node))
                }
            }
        }

        private func select(_ node: FolderNode) {
            let row = outline.row(forItem: node)
            guard row >= 0 else { return }
            if outline.selectedRow != row { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            outline.scrollRowToVisible(row)
        }

        private func resyncSelection() {
            if let node = model.selectedNode, outline.row(forItem: node) >= 0 {
                select(node)
            } else if outline.selectedRow >= 0 {
                outline.deselectAll(nil)
            }
        }

        /// 開いているはずの子を開く（保存された開閉の復元、読み込み後）。
        private func restoreExpansion(under parent: FolderNode?) {
            for child in model.outlineChildren(of: parent) {
                guard model.isExpandable(child), model.isExpanded(child) else { continue }
                if !outline.isItemExpanded(child) { outline.expandItem(child) }
                if child.state == .loaded { restoreExpansion(under: child) }
            }
        }

        // MARK: データソース

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            model.outlineChildren(of: item as? FolderNode).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            model.outlineChildren(of: item as? FolderNode)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let node = item as? FolderNode else { return false }
            return model.isExpandable(node)
        }

        // MARK: デリゲート

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? FolderNode else { return nil }
            let cell = outlineView.makeView(withIdentifier: .folderCell, owner: nil) as? FolderCellView ?? FolderCellView()
            if node.isPlaceholder {
                cell.configure(name: "Loading…", count: nil, isPlaceholder: true)
            } else {
                // 表示される行だけ枚数を数える（結果が来たら `.fileCount` で書き換える）。
                let count = model.fileCount(for: node)
                cell.configure(name: node.name, count: count, isPlaceholder: false)
                if count == nil { model.requestFileCount(for: node) }
            }
            return cell
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            outlineView.makeView(withIdentifier: .folderRow, owner: nil) as? FolderRowView
                ?? { let row = FolderRowView(); row.identifier = .folderRow; return row }()
        }

        func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
            (rowView as? FolderRowView)?.showsDropFrame = dropFrameNode != nil && outlineView.item(atRow: row) as? FolderNode === dropFrameNode
        }

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            FolderTreeMetrics.rowHeight
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            !((item as? FolderNode)?.isPlaceholder ?? true)
        }

        /// 行のクリックで開く。押した時点の選択の変化では開かない（行をドラッグしたときにフォルダを開かないため）。
        /// ドラッグになったときは action が来ないので、ドラッグの終わりで選択を今のフォルダに戻す。
        @objc private func clicked(_ sender: Any?) {
            if let event = NSApp.currentEvent, outline.isOnDisclosure(event) { return }
            let row = outline.clickedRow
            guard row >= 0, let node = outline.item(atRow: row) as? FolderNode, !node.isPlaceholder else { return }
            model.userSelected(node)
            viewModel.openFolder(node.item)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard let node = notification.userInfo?["NSObject"] as? FolderNode else { return }
            model.didExpand(node)
            if node.state == .loaded { applyingChanges { restoreExpansion(under: node) } }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard applying == 0, let node = notification.userInfo?["NSObject"] as? FolderNode else { return }
            model.didCollapse(node)
        }

        // MARK: クリック

        /// 行の 2 度押しで開閉する（開閉印の上の 2 度押しは `FolderOutlineView.mouseDown` で止めている）。
        @objc private func doubleClicked(_ sender: Any?) {
            if let event = NSApp.currentEvent, outline.isOnDisclosure(event) { return }
            let row = outline.clickedRow
            guard row >= 0, let node = outline.item(atRow: row) as? FolderNode,
                  model.isExpandable(node) else { return }
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
        }

        // MARK: ドラッグ元

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard let node = item as? FolderNode, !node.isPlaceholder else { return nil }
            return node.url as NSURL
        }

        func outlineView(
            _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
            willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]
        ) {
            if let node = draggedItems.first as? FolderNode { DragState.shared.startDrag(url: node.url) }
        }

        func outlineView(
            _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
            endedAt screenPoint: NSPoint, operation: NSDragOperation
        ) {
            DragState.shared.clear()
            cancelSpringLoading()
            applyingChanges { resyncSelection() }
        }

        // MARK: ドロップ先

        /// ドロップできるのはフォルダの行の上だけ。カーソルの表示（validateDrop）と実行（acceptDrop）は
        /// 同じ `FolderDropOperation.resolve` の結果を使う。
        func outlineView(
            _ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
            proposedItem item: Any?, proposedChildIndex index: Int
        ) -> NSDragOperation {
            guard let target = dropTarget(for: info), let operation = dropOperation(for: info, target: target),
                  operation != .forbidden else {
                cancelSpringLoading()
                return []
            }
            // 行の間ではなく、押さえている行そのものに落とす。枠は自分で描く。
            outlineView.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
            scheduleSpringLoading(for: target)
            setDropFrame(target)
            return operation == .copy ? .copy : .move
        }

        func outlineView(
            _ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int
        ) -> Bool {
            defer {
                cancelSpringLoading()
                DragState.shared.clear()
            }
            guard let target = item as? FolderNode, !target.isPlaceholder,
                  let operation = dropOperation(for: info, target: target), operation != .forbidden else { return false }
            let items = dropItems(for: info)
            guard !items.isEmpty else { return false }
            let destination = target.url
            // 確認のダイアログは、ドラッグが終わってから出す（`AfterDragEnds` の説明を参照）。
            AfterDragEnds.run { [viewModel] in
                switch operation {
                case .copy: viewModel.requestCopyFiles(items, to: destination)
                case .move: viewModel.requestMoveFiles(items, to: destination)
                case .forbidden: break
                }
            }
            return true
        }

        private func dropTarget(for info: NSDraggingInfo) -> FolderNode? {
            let point = outline.convert(info.draggingLocation, from: nil)
            let row = outline.row(at: point)
            guard row >= 0, let node = outline.item(atRow: row) as? FolderNode, !node.isPlaceholder else { return nil }
            return node
        }

        /// 内部のドラッグ（グリッド・ツリー）は選択か 1 件、外部（Finder など）はペーストボードの URL。
        private func dropSourceURLs(for info: NSDraggingInfo) -> [URL] {
            if DragState.shared.isValid, let dragged = DragState.shared.currentDragSource {
                return FolderDropOperation.internalSources(
                    dragged: dragged, selected: viewModel.selectedFiles.map(\.url))
            }
            let urls = info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            return urls ?? []
        }

        private func dropItems(for info: NSDraggingInfo) -> [FileItem] {
            if DragState.shared.isValid, let dragged = DragState.shared.currentDragSource {
                let selected = viewModel.selectedFiles
                if selected.contains(where: { $0.url == dragged }) { return Array(selected) }
                return [fileItem(for: dragged)]
            }
            return dropSourceURLs(for: info).map(fileItem(for:))
        }

        private func fileItem(for url: URL) -> FileItem {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            return FileItem(url: url, isDirectory: isDirectory.boolValue, isAvailable: exists)
        }

        private func dropOperation(for info: NSDraggingInfo, target: FolderNode) -> FolderDropOperation? {
            let modifiers = NSEvent.modifierFlags
            let option = modifiers.contains(.option)
            let command = modifiers.contains(.command)
            // 選択が多いときも毎回計算しないよう、同じドラッグ・同じ行・同じ修飾キーでは前の結果を使う。
            let key = "\(info.draggingSequenceNumber)|\(target.identity)|\(option)|\(command)"
            if let cachedDrop, cachedDrop.key == key { return cachedDrop.operation }
            let sources = dropSourceURLs(for: info)
            guard !sources.isEmpty else { return nil }
            // ボリュームは先頭の 1 件で見る（内部のドラッグは同じフォルダの中身が普通）。
            let operation = FolderDropOperation.resolve(
                sources: sources, target: target.url,
                sameVolume: FolderDropOperation.sameVolume(sources: Array(sources.prefix(1)), target: target.url),
                option: option, command: command)
            cachedDrop = (key, operation)
            return operation
        }

        // MARK: ドラッグ中に止めると開く

        private func scheduleSpringLoading(for node: FolderNode) {
            guard springNode !== node else { return }
            cancelSpringLoading()
            springNode = node
            guard model.isExpandable(node), !outline.isItemExpanded(node) else { return }
            let timer = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.springNode === node, !self.outline.isItemExpanded(node) else { return }
                    self.outline.expandItem(node)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            springTimer = timer
        }

        /// ドラッグが離れた・終わった・落とせない位置に来たときにも呼ばれ、枠も消す。
        private func cancelSpringLoading() {
            springTimer?.invalidate()
            springTimer = nil
            springNode = nil
            setDropFrame(nil)
        }

        private var dropFrameNode: FolderNode?

        private func setDropFrame(_ node: FolderNode?) {
            guard dropFrameNode !== node else { return }
            dropFrameNode = node
            outline.enumerateAvailableRowViews { rowView, row in
                (rowView as? FolderRowView)?.showsDropFrame =
                    node != nil && outline.item(atRow: row) as? FolderNode === node
            }
        }

        // MARK: 右クリックのメニュー

        private func makeMenu(for node: FolderNode) -> NSMenu {
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector) {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = node
                menu.addItem(item)
            }
            add("Rename", #selector(renameFolder(_:)))
            add("New Folder...", #selector(newFolder(_:)))
            menu.addItem(.separator())
            add("Move to Trash", #selector(moveToTrash(_:)))
            return menu
        }

        @objc private func renameFolder(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FolderNode else { return }
            let url = node.url
            let name = node.name
            // メニューが閉じてからダイアログを出す。
            DispatchQueue.main.async { [viewModel] in
                if let newName = TextInputAlert.run(title: "Rename Folder", text: name, confirmTitle: "Rename") {
                    viewModel.renameFolder(url: url, newName: newName)
                }
            }
        }

        @objc private func newFolder(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FolderNode else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      let name = TextInputAlert.run(
                        title: "New Folder", placeholder: "Folder Name", confirmTitle: "Create") else { return }
                self.viewModel.createFolder(at: node.url, name: name)
                // 作ったフォルダが見えるよう、そのフォルダを開いて読み直す。
                self.model.expandedFolders.insert(node.url.path)
                if self.model.isExpandable(node), !self.outline.isItemExpanded(node) { self.outline.expandItem(node) }
                self.model.reload(url: node.url)
            }
        }

        @objc private func moveToTrash(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FolderNode else { return }
            let url = node.url
            DispatchQueue.main.async { [viewModel] in
                let alert = NSAlert()
                alert.messageText = "Move to Trash"
                alert.informativeText = "Move '\(url.lastPathComponent)' to the Trash?"
                alert.addButton(withTitle: "Move to Trash")
                alert.addButton(withTitle: "Cancel")
                alert.alertStyle = .warning
                if alert.runModal() == .alertFirstButtonReturn {
                    viewModel.moveFolderToTrash(url)
                }
            }
        }
    }
}

/// サイドバー下側の「Locations」見出し（更新ボタン）とフォルダツリー。
struct FolderTreePane: View {
    let viewModel: MainViewModel
    let appMode: MainViewModel.AppMode
    let hasCurrentFolder: Bool
    let refreshID: UUID

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Locations")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await viewModel.loadRootFolders() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Refresh Devices")
            }
            .padding(.horizontal, 12)
            .frame(height: 24)
            FolderTreeOutlineView(
                viewModel: viewModel, appMode: appMode, hasCurrentFolder: hasCurrentFolder, refreshID: refreshID)
        }
    }
}
