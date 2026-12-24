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
    /// 名前の色分け。予定のフォルダ（詳細コピーのコピー先）は、まだ無いものを灰色、既にあるものを赤で出す。
    enum Style { case normal, placeholder, planned, conflict }

    private let iconView = NSImageView()
    let nameField = NSTextField(labelWithString: "")
    let countField = NSTextField(labelWithString: "")
    let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var style = Style.normal
    private var onToggle: (() -> Void)?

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
        checkbox.controlSize = .small
        checkbox.target = self
        checkbox.action = #selector(toggled(_:))
        checkbox.toolTip = "Include this folder's files in the copy"
        checkbox.setContentCompressionResistancePriority(.required, for: .horizontal)
        checkbox.setContentHuggingPriority(.required, for: .horizontal)
        checkbox.isHidden = true

        for view in [iconView, nameField, countField, checkbox] {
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
            countField.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkbox.leadingAnchor.constraint(equalTo: countField.trailingAnchor, constant: 4),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        countTrailing = countField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        checkboxTrailing = checkbox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        countTrailing.isActive = true
    }

    private var countTrailing: NSLayoutConstraint!
    private var checkboxTrailing: NSLayoutConstraint!

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `accessory` があれば、件数の代わりにチェックとその左の件数（コピーする数）を出す。
    func configure(name: String, countText: String?, style: Style,
                   accessory: FolderTreeModel.Accessory? = nil, onToggle: (() -> Void)? = nil) {
        self.style = style
        nameField.stringValue = name
        iconView.isHidden = style == .placeholder
        setCount(countText, accessory: accessory)
        self.onToggle = onToggle
        applyColors()
    }

    func setCount(_ countText: String?, accessory: FolderTreeModel.Accessory?) {
        let showsCheckbox = accessory != nil
        countField.stringValue = accessory.map { "\($0.count)" } ?? countText ?? ""
        countField.toolTip = accessory != nil ? "Files to copy into this folder" : nil
        checkbox.isHidden = !showsCheckbox
        checkbox.state = accessory?.isOn == true ? .on : .off
        // 先に外してから付ける（両方が同時に有効だと制約が食い違う）。
        if showsCheckbox {
            countTrailing.isActive = false
            checkboxTrailing.isActive = true
        } else {
            checkboxTrailing.isActive = false
            countTrailing.isActive = true
        }
    }

    @objc private func toggled(_ sender: NSButton) { onToggle?() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let emphasized = backgroundStyle == .emphasized
        iconView.contentTintColor = emphasized ? .alternateSelectedControlTextColor : .controlAccentColor
        countField.textColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
        if style == .planned { iconView.contentTintColor = .tertiaryLabelColor }
        switch style {
        case _ where emphasized: nameField.textColor = .alternateSelectedControlTextColor
        case .normal: nameField.textColor = .labelColor
        case .placeholder, .planned: nameField.textColor = .secondaryLabelColor
        case .conflict: nameField.textColor = .systemRed
        }
    }
}

// MARK: - NSOutlineView

/// フォーカスを取らない・押した行にメニューを出す・開閉印の 2 度押しを無視する `NSOutlineView`。
final class FolderOutlineView: NSOutlineView {
    var menuProvider: ((FolderNode) -> NSMenu?)?
    var onDragLeft: (() -> Void)?
    /// 2 度押しの 1 回目を押したときに開いていたか（詳細コピーでは 1 回目でコピー先が開くため）。
    private(set) var wasExpandedOnFirstClick = false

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
        if event.clickCount == 1 {
            let item = item(atRow: row(at: convert(event.locationInWindow, from: nil)))
            wasExpandedOnFirstClick = item.map { isItemExpanded($0) } ?? false
        }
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

/// フォルダツリーを使う画面ごとの操作。nil の操作は右クリックのメニューに出さない。
@MainActor
struct FolderTreeActions {
    /// 行を押した（そのフォルダを開く・選ぶ）。
    var open: (FileItem) -> Void
    var rename: ((URL, String) -> Void)?
    var createFolder: ((URL, String) -> Void)?
    var moveToTrash: ((URL) -> Void)?
    /// 行のドラッグとドロップ（メイン画面）。nil なら行をドラッグできず、ドロップも受けない。
    var dragAndDrop: FolderTreeDragAndDrop?
    /// 行のチェック（`FolderTreeModel.setAccessories`）を押した。
    var toggleAccessory: ((FileItem) -> Void)?
    /// 根の行と行の間にフォルダを落とした（よく使う項目への追加・並べ替え）。Int は落とした位置。
    /// nil なら行の間には落とせない（いつも押さえている行へのドロップになる）。
    var insertRoots: (([URL], Int) -> Void)?
    /// 右クリックのメニューに足す項目（よく使う項目への追加・削除など）。Bool はその行が根かどうか。
    var extraMenuItems: ((FileItem, Bool) -> [FolderTreeMenuItem])?
}

/// 右クリックのメニューに足す 1 項目。
@MainActor
struct FolderTreeMenuItem {
    var title: String
    var perform: () -> Void
}

/// 根の行と行の間へのドロップ（よく使う項目への追加・並べ替え）を受けるかどうか。
/// 受けるのは、操作があり、根の段の「間」（行の下の空いた場所を含む）で、落とすものが全部フォルダのときだけ。
/// NSOutlineView は根の行の上なら、その行を落とし先として出すので、根の段（親が nil）なら行の間か空いた場所。
enum FolderTreeRootInsertion {
    static func accepts(canInsert: Bool, proposedParentIsRoot: Bool, sources: [URL]) -> Bool {
        guard canInsert, proposedParentIsRoot, !sources.isEmpty else { return false }
        return sources.allSatisfy { url in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }
}

@MainActor
struct FolderTreeDragAndDrop {
    /// グリッドで選んでいるファイル（選択の 1 件をドラッグしたら選択全体を運ぶ）。
    var selectedFiles: () -> [FileItem]
    var copy: ([FileItem], URL) -> Void
    var move: ([FileItem], URL) -> Void
}

/// フォルダツリー（メイン画面のサイドバー下側、詳細コピーのコピー元・コピー先）。
/// 自分の `NSScrollView` に `NSOutlineView` を持つ。
struct FolderTreeOutlineView: NSViewRepresentable {
    let model: FolderTreeModel
    let actions: FolderTreeActions
    /// 変わったら開いているノードをすべて読み直す。
    var refreshID: UUID?
    /// true の間は選択を外す（メイン画面でカタログ・Photos・コレクションを見ているときなど）。
    var clearsSelection = false
    /// サイドバー（すりガラスの背景）の中に置くとき true。source list の見た目は、背景のすりガラスと
    /// 合わせて文字色を混ぜるので、普通の背景（詳細コピー）に置くと名前もアイコンも灰色にくすむ（2.119）。
    var isInSidebar = true

    func makeCoordinator() -> Coordinator { Coordinator(model: model, actions: actions, refreshID: refreshID, isInSidebar: isInSidebar) }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(actions: actions, refreshID: refreshID, clearsSelection: clearsSelection)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private var actions: FolderTreeActions
        private let model: FolderTreeModel
        private var outline: FolderOutlineView!
        private var lastRefreshID: UUID?
        /// プログラムからの変更中は、選択・閉じる通知をユーザー操作として扱わない。
        private var applying = 0

        // ドロップ
        private var cachedDrop: (key: String, operation: FolderDropOperation)?
        private var springNode: FolderNode?
        private var springTimer: Timer?

        private let isInSidebar: Bool

        init(model: FolderTreeModel, actions: FolderTreeActions, refreshID: UUID?, isInSidebar: Bool) {
            self.isInSidebar = isInSidebar
            self.model = model
            self.actions = actions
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
            outline.style = isInSidebar ? .sourceList : .plain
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
            if actions.dragAndDrop != nil || actions.insertRoots != nil {
                outline.registerForDraggedTypes([.fileURL])
                outline.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
                outline.setDraggingSourceOperationMask([.copy, .move], forLocal: false)
            }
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

        func update(actions: FolderTreeActions, refreshID: UUID?, clearsSelection: Bool) {
            self.actions = actions
            if refreshID != lastRefreshID {
                lastRefreshID = refreshID
                model.reloadExpanded()
            }
            if clearsSelection { model.clearSelection() }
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
                refreshVisibleRows { $0.url.path == path }
            case .refreshVisibleRows:
                refreshVisibleRows { _ in true }
            }
        }

        /// 表示中の行の件数・チェックを書き直す（足りない件数は数え始める）。
        private func refreshVisibleRows(where matches: (FolderNode) -> Bool) {
            let visible = outline.rows(in: outline.visibleRect)
            for row in visible.location..<NSMaxRange(visible) {
                guard let node = outline.item(atRow: row) as? FolderNode, !node.isPlaceholder, matches(node),
                      let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FolderCellView
                else { continue }
                cell.setCount(model.countText(for: node), accessory: model.accessory(for: node))
                model.requestCounts(for: node)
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
                cell.configure(name: "Loading…", countText: nil, style: .placeholder)
                return cell
            }
            let style: FolderCellView.Style = !node.item.isAvailable ? .planned
                : node.item.isConflict ? .conflict : .normal
            let toggle = actions.toggleAccessory
            let item = node.item
            cell.configure(
                name: node.name, countText: model.countText(for: node), style: style,
                accessory: model.accessory(for: node), onToggle: toggle.map { action in { action(item) } })
            // 表示される行だけ枚数を数える（結果が来たら `.fileCount` で書き換える）。
            model.requestCounts(for: node)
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
            guard let node = item as? FolderNode else { return false }
            return !node.isPlaceholder && node.item.isAvailable
        }

        /// 行のクリックで開く。押した時点の選択の変化では開かない（行をドラッグしたときにフォルダを開かないため）。
        /// ドラッグになったときは action が来ないので、ドラッグの終わりで選択を今のフォルダに戻す。
        @objc private func clicked(_ sender: Any?) {
            if let event = NSApp.currentEvent, outline.isOnDisclosure(event) { return }
            let row = outline.clickedRow
            guard row >= 0, let node = outline.item(atRow: row) as? FolderNode, !node.isPlaceholder,
                  node.item.isAvailable else { return }
            model.userSelected(node)
            actions.open(node.item)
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
            if outline.wasExpandedOnFirstClick { outline.collapseItem(node) } else { outline.expandItem(node) }
        }

        // MARK: ドラッグ元

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
            guard actions.dragAndDrop != nil, let node = item as? FolderNode, !node.isPlaceholder,
                  node.item.isAvailable else { return nil }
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
            // 根の行と行の間（または空の場所）にフォルダを落とす：よく使う項目への追加・並べ替え。
            if FolderTreeRootInsertion.accepts(
                canInsert: actions.insertRoots != nil, proposedParentIsRoot: item == nil,
                sources: dropSourceURLs(for: info)) {
                cancelSpringLoading()
                outlineView.draggingDestinationFeedbackStyle = .gap
                // 行の下の空いた場所（index が -1）は末尾へ。
                let position = index == NSOutlineViewDropOnItemIndex ? model.roots.count : index
                outlineView.setDropItem(nil, dropChildIndex: position)
                // ドラッグ元が許す操作で返す（ツリーの行からのドラッグは .link を許さない）。
                let mask = info.draggingSourceOperationMask
                return [NSDragOperation.link, .generic, .copy].first { mask.contains($0) } ?? []
            }
            outlineView.draggingDestinationFeedbackStyle = .none
            guard actions.dragAndDrop != nil, let target = dropTarget(for: info),
                  let operation = dropOperation(for: info, target: target),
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
                outlineView.draggingDestinationFeedbackStyle = .none
            }
            if item == nil, let insert = actions.insertRoots {
                let sources = dropSourceURLs(for: info)
                guard FolderTreeRootInsertion.accepts(
                    canInsert: true, proposedParentIsRoot: true, sources: sources) else { return false }
                insert(sources, index == NSOutlineViewDropOnItemIndex ? model.roots.count : index)
                return true
            }
            guard let dragAndDrop = actions.dragAndDrop, let target = item as? FolderNode, !target.isPlaceholder,
                  let operation = dropOperation(for: info, target: target), operation != .forbidden else { return false }
            let items = dropItems(for: info)
            guard !items.isEmpty else { return false }
            let destination = target.url
            // 確認のダイアログは、ドラッグが終わってから出す（`AfterDragEnds` の説明を参照）。
            AfterDragEnds.run {
                switch operation {
                case .copy: dragAndDrop.copy(items, destination)
                case .move: dragAndDrop.move(items, destination)
                case .forbidden: break
                }
            }
            return true
        }

        private func dropTarget(for info: NSDraggingInfo) -> FolderNode? {
            let point = outline.convert(info.draggingLocation, from: nil)
            let row = outline.row(at: point)
            guard row >= 0, let node = outline.item(atRow: row) as? FolderNode, !node.isPlaceholder,
                  node.item.isAvailable else { return nil }
            return node
        }

        /// 内部のドラッグ（グリッド・ツリー）は選択か 1 件、外部（Finder など）はペーストボードの URL。
        private func dropSourceURLs(for info: NSDraggingInfo) -> [URL] {
            if let dragged = DragState.shared.source(in: info.draggingPasteboard) {
                return FolderDropOperation.internalSources(
                    dragged: dragged, selected: (actions.dragAndDrop?.selectedFiles() ?? []).map(\.url))
            }
            let urls = info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            return urls ?? []
        }

        private func dropItems(for info: NSDraggingInfo) -> [FileItem] {
            if let dragged = DragState.shared.source(in: info.draggingPasteboard) {
                let selected = actions.dragAndDrop?.selectedFiles() ?? []
                if selected.contains(where: { $0.url == dragged }) { return selected }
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
            // 全部が行き先と同じボリュームのときだけ移動にする。件数が多くても読むのは親フォルダの数だけ。
            let parents = Array(Set(sources.map { $0.deletingLastPathComponent() }))
            let operation = FolderDropOperation.resolve(
                sources: sources, target: target.url,
                sameVolume: FolderDropOperation.sameVolume(sources: parents, target: target.url),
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

        private func makeMenu(for node: FolderNode) -> NSMenu? {
            let menu = NSMenu()
            let extras = actions.extraMenuItems?(node.item, node.parent == nil) ?? []
            for extra in extras {
                let item = NSMenuItem(title: extra.title, action: #selector(performExtra(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ExtraAction(extra.perform)
                menu.addItem(item)
            }
            // 消えたフォルダ（よく使う項目・履歴）は足した項目だけ。
            guard node.item.isAvailable else { return menu.items.isEmpty ? nil : menu }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            func add(_ title: String, _ action: Selector) {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = node
                menu.addItem(item)
            }
            if actions.rename != nil { add("Rename", #selector(renameFolder(_:))) }
            if actions.createFolder != nil { add("New Folder...", #selector(newFolder(_:))) }
            if actions.moveToTrash != nil {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                add("Move to Trash", #selector(moveToTrash(_:)))
            }
            return menu.items.isEmpty ? nil : menu
        }

        private final class ExtraAction {
            let perform: () -> Void
            init(_ perform: @escaping () -> Void) { self.perform = perform }
        }

        @objc private func performExtra(_ sender: NSMenuItem) {
            guard let action = sender.representedObject as? ExtraAction else { return }
            // メニューが閉じてから動かす（根の作り直しでメニューの行が消えるため）。
            DispatchQueue.main.async { action.perform() }
        }

        @objc private func renameFolder(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FolderNode else { return }
            let url = node.url
            let name = node.name
            // メニューが閉じてからダイアログを出す。
            guard let rename = actions.rename else { return }
            TextInputAlert.presentLater {
                if let newName = TextInputAlert.run(title: "Rename Folder", text: name, confirmTitle: "Rename") {
                    rename(url, newName)
                }
            }
        }

        @objc private func newFolder(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FolderNode, let create = actions.createFolder else { return }
            TextInputAlert.presentLater { [weak self] in
                guard let self,
                      let name = TextInputAlert.run(
                        title: "New Folder", placeholder: "Folder Name", confirmTitle: "Create") else { return }
                create(node.url, name)
                // 作ったフォルダが見えるよう、そのフォルダを開いて読み直す。
                self.model.expandedFolders.insert(node.url.path)
                if self.model.isExpandable(node), !self.outline.isItemExpanded(node) { self.outline.expandItem(node) }
                self.model.reload(url: node.url)
            }
        }

        @objc private func moveToTrash(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FolderNode, let trash = actions.moveToTrash else { return }
            let url = node.url
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Move to Trash"
                alert.informativeText = "Move '\(url.lastPathComponent)' to the Trash?"
                alert.addButton(withTitle: "Move to Trash")
                alert.addButton(withTitle: "Cancel")
                alert.alertStyle = .warning
                if alert.runModal() == .alertFirstButtonReturn {
                    trash(url)
                }
            }
        }
    }
}

/// サイドバーのフォルダの枠（よく使う項目・Locations・履歴）。見出しで開閉し、中身はフォルダツリー。
struct FolderTreePane: View {
    enum Kind: String, CaseIterable {
        case favorites, locations, history

        var title: String {
            switch self {
            case .favorites: "Favorites"
            case .locations: "Locations"
            case .history: "History"
            }
        }
    }

    let kind: Kind
    let viewModel: MainViewModel
    let appMode: MainViewModel.AppMode
    let hasCurrentFolder: Bool
    let refreshID: UUID
    let isExpanded: Bool
    let toggle: () -> Void
    /// よく使う項目が空か（空なら「ここへドラッグ」と出す）。
    var isEmpty = false

    private var model: FolderTreeModel {
        switch kind {
        case .favorites: viewModel.favoritesTree
        case .locations: viewModel.folderTree
        case .history: viewModel.historyTree
        }
    }

    private var actions: FolderTreeActions {
        let viewModel = viewModel
        let store = viewModel.sidebarStore
        let kind = kind
        return FolderTreeActions(
            open: { viewModel.openFolder($0) },
            rename: { viewModel.renameFolder(url: $0, newName: $1) },
            createFolder: { viewModel.createFolder(at: $0, name: $1) },
            moveToTrash: { viewModel.moveFolderToTrash($0) },
            dragAndDrop: FolderTreeDragAndDrop(
                selectedFiles: { Array(viewModel.selectedFiles) },
                copy: { viewModel.requestCopyFiles($0, to: $1) },
                move: { viewModel.requestMoveFiles($0, to: $1) }),
            insertRoots: kind == .favorites ? { store.insertFavorites($0, at: $1) } : nil,
            extraMenuItems: { item, isRoot in
                var items: [FolderTreeMenuItem] = []
                if kind == .favorites, isRoot {
                    items.append(FolderTreeMenuItem(title: "Remove from Favorites") { store.removeFavorite(item.url) })
                } else if item.isAvailable, !store.isFavorite(item.url) {
                    items.append(FolderTreeMenuItem(title: "Add to Favorites") { store.insertFavorites([item.url]) })
                }
                if kind == .history, isRoot {
                    items.append(FolderTreeMenuItem(title: "Remove from History") { store.removeHistory(item.url) })
                    items.append(FolderTreeMenuItem(title: "Clear History") { store.clearHistory() })
                }
                return items
            })
    }

    var body: some View {
        VStack(spacing: 0) {
            SidebarPaneHeader(title: kind.title, isExpanded: isExpanded, toggle: toggle) {
                switch kind {
                case .favorites:
                    Button {
                        viewModel.addCurrentFolderToFavorites()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("Add Current Folder to Favorites (⌘D)")
                    .disabled(appMode != .folders || !hasCurrentFolder)
                case .locations:
                    Button {
                        Task { await viewModel.loadRootFolders() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh Devices")
                case .history:
                    EmptyView()
                }
            }
            if isExpanded {
                FolderTreeOutlineView(
                    model: model, actions: actions, refreshID: refreshID,
                    clearsSelection: appMode != .folders || !hasCurrentFolder)
                .overlay {
                    if isEmpty {
                        Text(kind == .favorites ? "Drag folders here" : "No folders yet")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
