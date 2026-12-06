import AppKit
import SwiftUI

/// サイドバーと本体の分割を AppKit の `NSSplitViewController` で行う。
///
/// サイドバーの開閉アニメーションは AppKit が分割ビューの枠だけを動かす。
/// SwiftUI のアニメーショントランザクションを使わないため、一覧や詳細の SwiftUI ビューを
/// 毎フレーム補間・再評価しない。メニューの「サイドバーを切り替え」（`toggleSidebar:`）も
/// このコントローラーが受け、開閉状態は `isSidebarVisible` に書き戻す。
struct SidebarSplitView<Sidebar: View, Detail: View>: NSViewControllerRepresentable {
    @Binding var isSidebarVisible: Bool
    var animatesToggle = true
    var autosaveName = "SidebarSplitView"
    let sidebar: Sidebar
    let detail: Detail
    /// ウインドウのタイトルバーのうち、サイドバーの真上の右端に置くビュー。サイドバーを閉じると消える。
    var sidebarTitlebar: AnyView?

    init(isSidebarVisible: Binding<Bool>, animatesToggle: Bool = true, autosaveName: String = "SidebarSplitView",
         sidebarTitlebar: AnyView? = nil,
         @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        self.sidebarTitlebar = sidebarTitlebar
        _isSidebarVisible = isSidebarVisible
        self.animatesToggle = animatesToggle
        self.autosaveName = autosaveName
        self.sidebar = sidebar()
        self.detail = detail()
    }

    func makeNSViewController(context: Context) -> SidebarSplitViewController<Sidebar, Detail> {
        let controller = SidebarSplitViewController(
            sidebar: sidebar, detail: detail, autosaveName: autosaveName, isSidebarVisible: isSidebarVisible)
        controller.onSidebarVisibilityChange = { visible in
            if isSidebarVisible != visible { isSidebarVisible = visible }
        }
        controller.update(sidebar: sidebar, detail: detail, titlebar: sidebarTitlebar)
        return controller
    }

    func updateNSViewController(_ controller: SidebarSplitViewController<Sidebar, Detail>, context: Context) {
        controller.onSidebarVisibilityChange = { visible in
            if isSidebarVisible != visible { isSidebarVisible = visible }
        }
        controller.update(sidebar: sidebar, detail: detail, titlebar: sidebarTitlebar)
        controller.setSidebarVisible(isSidebarVisible, animated: animatesToggle && !context.transaction.disablesAnimations)
    }
}

final class SidebarSplitViewController<Sidebar: View, Detail: View>: NSSplitViewController {
    static var sidebarMinimumWidth: CGFloat { 150 }
    /// 開閉アニメーションの長さ。詳細ペインの表示切り替えも同じ長さで動かす。
    static var toggleDuration: TimeInterval { PaneAnimation.duration }
    static var sidebarMaximumWidth: CGFloat { 400 }

    private let sidebarHost: NSHostingController<Sidebar>
    private let detailHost: NSHostingController<Detail>
    private let sidebarItem: NSSplitViewItem
    private let autosaveName: String
    private var collapseObservation: NSKeyValueObservation?
    /// サイドバーの上のタイトルバーに重ねるビュー。SwiftUI の `.toolbar` はウインドウ全体の
    /// ツールバーにしか置けず、サイドバー側に置けないため、タイトルバーへ直接載せる。
    private var titlebarHost: NSHostingView<AnyView>?
    var onSidebarVisibilityChange: ((Bool) -> Void)?

    init(sidebar: Sidebar, detail: Detail, autosaveName: String, isSidebarVisible: Bool) {
        sidebarHost = NSHostingController(rootView: sidebar)
        detailHost = NSHostingController(rootView: detail)
        // SwiftUI 側の大きさを Auto Layout の制約にしない（開閉中の制約計算を避ける）。
        sidebarHost.sizingOptions = []
        detailHost.sizingOptions = []
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebarItem.minimumThickness = Self.sidebarMinimumWidth
        sidebarItem.maximumThickness = Self.sidebarMaximumWidth
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = !isSidebarVisible
        self.autosaveName = autosaveName
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        // NSSplitView の autosaveName は保存はするが、この構成では起動時に幅を戻さない（2.90 以降、
        // 常に最小幅 150pt で開いていた）。幅は自分で保存し、最初の配置で戻す。
        if let width = savedSidebarWidth {
            sidebarHost.view.frame = NSRect(x: 0, y: 0, width: width, height: 1)
        }
        addSplitViewItem(sidebarItem)
        let content = NSSplitViewItem(viewController: detailHost)
        content.minimumThickness = 400
        addSplitViewItem(content)

        // メニューやドラッグで開閉したときも、表示状態を SwiftUI 側へ伝える。
        collapseObservation = sidebarItem.observe(\.isCollapsed, options: [.new]) { [weak self] item, _ in
            let visible = !item.isCollapsed
            DispatchQueue.main.async {
                self?.onSidebarVisibilityChange?(visible)
                self?.layoutTitlebarAccessory()
            }
        }
    }

    var isSidebarVisible: Bool { !sidebarItem.isCollapsed }

    /// 利用者がドラッグで決めたサイドバーの幅を保存する UserDefaults のキー。
    var sidebarWidthKey: String { autosaveName + ".sidebarWidth" }
    private var didRestoreWidth = false

    private var savedSidebarWidth: CGFloat? {
        var width = UserDefaults.standard.double(forKey: sidebarWidthKey)
        if width <= 0,
           // 以前の版が NSSplitView の autosave で保存した幅（"x, y, 幅, 高さ, 閉じているか, …"）を引き継ぐ。
           let frames = UserDefaults.standard.array(forKey: "NSSplitView Subview Frames \(autosaveName)") as? [String],
           let first = frames.first?.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }),
           first.count > 2, let legacy = Double(first[2]) {
            width = legacy
        }
        guard width.isFinite, width > 0 else { return nil }
        return min(Self.sidebarMaximumWidth, max(Self.sidebarMinimumWidth, CGFloat(width)))
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        restoreSidebarWidthIfNeeded()
        layoutTitlebarAccessory()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        titlebarHost?.removeFromSuperview()
    }

    /// タイトルバーのビューを、サイドバーの右端に合わせて置き直す。サイドバーが閉じている間は隠す。
    /// macOS のフルスクリーンではタイトルバーが別のウインドウに移るため、毎回つなぎ先を確かめる。
    private func layoutTitlebarAccessory() {
        guard let host = titlebarHost else { return }
        guard let window = view.window,
              let titlebar = window.standardWindowButton(.closeButton)?.superview,
              !sidebarItem.isCollapsed else {
            host.isHidden = true
            return
        }
        if host.superview !== titlebar { titlebar.addSubview(host) }
        let size = host.fittingSize
        let sidebarFrame = sidebarHost.view.convert(sidebarHost.view.bounds, to: nil)
        let trailing = titlebar.convert(NSPoint(x: sidebarFrame.maxX, y: 0), from: nil).x
        host.frame = NSRect(x: (trailing - 10 - size.width).rounded(), y: ((titlebar.bounds.height - size.height) / 2).rounded(),
                            width: size.width, height: size.height)
        // 狭いサイドバーでウインドウのボタンに重なるときは出さない。
        let buttonsEnd = window.standardWindowButton(.zoomButton).map { $0.frame.maxX } ?? 0
        host.isHidden = host.frame.minX < buttonsEnd + 8
    }

    /// 開いているサイドバーが実際の大きさで並んだ最初の1回だけ、保存した幅に合わせる。
    private func restoreSidebarWidthIfNeeded() {
        guard !didRestoreWidth, !sidebarItem.isCollapsed, splitView.bounds.width > 0 else { return }
        didRestoreWidth = true
        guard let width = savedSidebarWidth, abs(sidebarHost.view.frame.width - width) >= 0.5 else { return }
        splitView.setPosition(width, ofDividerAt: 0)
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        layoutTitlebarAccessory()
        // 仕切りのドラッグで変わったときだけ保存する（ウインドウの大きさの変化や開閉では保存しない）。
        guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, !sidebarItem.isCollapsed else { return }
        let width = sidebarHost.view.frame.width
        guard width >= Self.sidebarMinimumWidth else { return }
        UserDefaults.standard.set(Double(width), forKey: sidebarWidthKey)
    }

    func update(sidebar: Sidebar, detail: Detail, titlebar: AnyView?) {
        sidebarHost.rootView = sidebar
        detailHost.rootView = detail
        if let titlebar {
            if let host = titlebarHost { host.rootView = titlebar } else { titlebarHost = NSHostingView(rootView: titlebar) }
            layoutTitlebarAccessory()
        } else {
            titlebarHost?.removeFromSuperview()
            titlebarHost = nil
        }
    }

    func setSidebarVisible(_ visible: Bool, animated: Bool) {
        guard sidebarItem.isCollapsed == visible else { return }
        // 閉じた状態で起動した後に初めて開くときも、保存した幅で開く。
        if visible, !didRestoreWidth, let width = savedSidebarWidth {
            sidebarHost.view.setFrameSize(NSSize(width: width, height: sidebarHost.view.frame.height))
        }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.toggleDuration
                context.allowsImplicitAnimation = true
                sidebarItem.animator().isCollapsed = !visible
            }
        } else {
            sidebarItem.isCollapsed = !visible
        }
    }

    /// メニューの「サイドバーを切り替え」も同じ長さのアニメーションで開閉する。
    override func toggleSidebar(_ sender: Any?) {
        setSidebarVisible(sidebarItem.isCollapsed, animated: UserDefaults.standard.object(forKey: "animatesSidebarToggle")
            .map { ($0 as? Bool) ?? true } ?? true)
    }
}

/// サイドバーと詳細ペインの開閉アニメーションの共通設定。
enum PaneAnimation {
    static let duration: TimeInterval = 0.075
}
