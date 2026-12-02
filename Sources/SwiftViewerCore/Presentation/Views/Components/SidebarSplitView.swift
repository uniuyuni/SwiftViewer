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

    init(isSidebarVisible: Binding<Bool>, animatesToggle: Bool = true, autosaveName: String = "SidebarSplitView",
         @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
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
        return controller
    }

    func updateNSViewController(_ controller: SidebarSplitViewController<Sidebar, Detail>, context: Context) {
        controller.onSidebarVisibilityChange = { visible in
            if isSidebarVisible != visible { isSidebarVisible = visible }
        }
        controller.update(sidebar: sidebar, detail: detail)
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
        splitView.autosaveName = autosaveName
        addSplitViewItem(sidebarItem)
        let content = NSSplitViewItem(viewController: detailHost)
        content.minimumThickness = 400
        addSplitViewItem(content)

        // メニューやドラッグで開閉したときも、表示状態を SwiftUI 側へ伝える。
        collapseObservation = sidebarItem.observe(\.isCollapsed, options: [.new]) { [weak self] item, _ in
            let visible = !item.isCollapsed
            DispatchQueue.main.async { self?.onSidebarVisibilityChange?(visible) }
        }
    }

    var isSidebarVisible: Bool { !sidebarItem.isCollapsed }

    func update(sidebar: Sidebar, detail: Detail) {
        sidebarHost.rootView = sidebar
        detailHost.rootView = detail
    }

    func setSidebarVisible(_ visible: Bool, animated: Bool) {
        guard sidebarItem.isCollapsed == visible else { return }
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
