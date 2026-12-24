import AppKit
import SwiftUI

/// サイドバーの枠（上から：コレクション・カタログ・Photos、よく使う項目、フォルダツリー、履歴）の高さの決め方。
/// 設計：docs/sidebar-favorites-history.md §3・§4。
struct SidebarPaneLayout {
    static let headerHeight: CGFloat = 24

    struct Pane: Equatable {
        var id: String
        var minHeight: CGFloat
        /// ユーザーが境目を動かして決めた高さ（無ければ `defaultHeight`）。
        var preferredHeight: CGFloat?
        var defaultHeight: CGFloat
        var isCollapsed = false
        /// 開いていれば、残りの高さを受け取る枠（フォルダツリー）。
        var isFlexible = false
    }

    /// 残りを受け取る枠：開いている `isFlexible` の枠。無ければ一番下の枠（枠を上に詰め、空きを下に残す）。
    static func flexibleIndex(_ panes: [Pane]) -> Int {
        panes.firstIndex { $0.isFlexible && !$0.isCollapsed } ?? panes.count - 1
    }

    /// 枠ごとの高さ（境目の太さは除いた `available` を配る）。閉じた枠は見出しの高さ
    /// （一番下の枠が残りを受け取るときは、見出しの下が空きになる）。
    /// 足りないときは、残りを受け取る枠が最小になるまで、下の枠から順に最小の高さまで縮める。
    static func heights(available: CGFloat, panes: [Pane]) -> [CGFloat] {
        guard !panes.isEmpty else { return [] }
        let flex = flexibleIndex(panes)
        var heights = panes.map { pane -> CGFloat in
            pane.isCollapsed ? headerHeight : max(pane.minHeight, pane.preferredHeight ?? pane.defaultHeight)
        }
        func flexHeight() -> CGFloat { available - heights.enumerated().filter { $0.offset != flex }.map(\.element).reduce(0, +) }
        let flexMin = panes[flex].isCollapsed ? headerHeight : panes[flex].minHeight
        for index in panes.indices.reversed() where index != flex && !panes[index].isCollapsed {
            let deficit = flexMin - flexHeight()
            guard deficit > 0 else { break }
            let floor = min(heights[index], panes[index].minHeight)
            heights[index] -= min(deficit, heights[index] - floor)
        }
        heights[flex] = max(0, flexHeight())
        return heights.map { $0.rounded() }
    }

    /// 境目 `divider`（枠 `divider` と `divider + 1` の間）を動かして、上の枠を `proposedUpper` の高さにしたとき、
    /// 二つの枠の高さ。どちらかが閉じていれば動かさない（nil）。
    static func drag(divider: Int, proposedUpper: CGFloat, heights: [CGFloat], panes: [Pane]) -> (CGFloat, CGFloat)? {
        let lower = divider + 1
        guard heights.indices.contains(lower), !panes[divider].isCollapsed, !panes[lower].isCollapsed else { return nil }
        let total = heights[divider] + heights[lower]
        let upper = min(max(proposedUpper, panes[divider].minHeight), max(panes[divider].minHeight, total - panes[lower].minHeight))
        return (upper, total - upper)
    }
}

/// 開閉の状態と境目の位置を `UserDefaults` に保存する。
@MainActor
final class SidebarPaneState: ObservableObject {
    @Published private(set) var collapsed: Set<String>
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        collapsed = Set(defaults.stringArray(forKey: "sidebarCollapsedPanes") ?? [])
    }

    func isCollapsed(_ id: String) -> Bool { collapsed.contains(id) }

    func toggle(_ id: String) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        defaults.set(Array(collapsed).sorted(), forKey: "sidebarCollapsedPanes")
    }

    func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { !self.isCollapsed(id) }, set: { expanded in
            if expanded == self.isCollapsed(id) { self.toggle(id) }
        })
    }
}

/// NSSplitView の子の frame を自分で動かしたあと、境目の線を描き直させる。
/// `needsDisplay` だけでは古い位置の線が消えずに残る（2.122 で確認）。レイアウトをやり直させると、
/// NSSplitView が境目を新しい位置で描き直す（そのとき `resizeSubviewsWithOldSize` が同じ frame を置き直す）。
@MainActor
enum SplitDividerRefresh {
    static func afterManualFrames(_ splitView: NSSplitView, inResize: Bool) {
        splitView.needsDisplay = true
        if !inResize { splitView.needsLayout = true }
    }
}

/// 枠の見出し（開閉の三角・名前・右端のボタン）。見出しのどこを押しても開閉する。
struct SidebarPaneHeader<Accessory: View>: View {
    let title: String
    let isExpanded: Bool
    let toggle: () -> Void
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 12)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
            Spacer()
            accessory
                .buttonStyle(.plain)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(height: SidebarPaneLayout.headerHeight)
        // 開閉できる見出しだと分かるよう、少しだけ暗い帯にする。
        .background(Color.black.opacity(0.12))
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("\(title), \(isExpanded ? "expanded" : "collapsed")"))
    }
}

/// サイドバーを縦に N 個の枠に分ける。閉じた枠は見出しの高さに固定し、開いている枠どうしの境目は
/// ドラッグで動かせる。高さは枠ごとに `UserDefaults` の `SidebarPaneHeight.<id>` に保存する。
struct SidebarPaneStack: NSViewRepresentable {
    struct Item {
        var pane: SidebarPaneLayout.Pane
        var content: AnyView
    }

    let items: [Item]

    func makeNSView(context: Context) -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = false
        splitView.dividerStyle = .thin
        splitView.delegate = context.coordinator
        Self.setHosts(items, in: splitView)
        context.coordinator.update(items.map(\.pane), in: splitView)
        return splitView
    }

    func updateNSView(_ splitView: NSSplitView, context: Context) {
        if context.coordinator.paneIDs != items.map(\.pane.id) {
            // 枠が増減した（例：Photos モードではコレクションを出さない）。
            Self.setHosts(items, in: splitView)
        } else {
            for (index, item) in items.enumerated() {
                (splitView.arrangedSubviews[index] as? NSHostingView<AnyView>)?.rootView = item.content
            }
        }
        context.coordinator.update(items.map(\.pane), in: splitView)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private static func setHosts(_ items: [Item], in splitView: NSSplitView) {
        splitView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            let host = NSHostingView(rootView: item.content)
            // SwiftUI 側の大きさを制約にしない（枠の高さは自分で決める）。
            host.sizingOptions = []
            splitView.addArrangedSubview(host)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSplitViewDelegate {
        private let defaults: UserDefaults
        private var panes: [SidebarPaneLayout.Pane] = []
        var paneIDs: [String] { panes.map(\.id) }
        private var heights: [CGFloat] = []

        init(defaults: UserDefaults = .standard) {
            self.defaults = defaults
        }

        static func heightKey(_ id: String) -> String { "SidebarPaneHeight.\(id)" }

        static func savedHeight(_ id: String, defaults: UserDefaults = .standard) -> CGFloat? {
            let value = defaults.double(forKey: heightKey(id))
            return value.isFinite && value > 0 ? CGFloat(value) : nil
        }

        func update(_ newPanes: [SidebarPaneLayout.Pane], in splitView: NSSplitView) {
            // 境目のドラッグで決めた高さは、SwiftUI から来る値より新しいので残す。
            let kept = Dictionary(panes.map { ($0.id, $0.preferredHeight) }, uniquingKeysWith: { a, _ in a })
            panes = newPanes.map { pane in
                var pane = pane
                if let height = kept[pane.id] ?? nil { pane.preferredHeight = height }
                return pane
            }
            layout(splitView)
        }

        private func available(_ splitView: NSSplitView) -> CGFloat {
            max(0, splitView.bounds.height - splitView.dividerThickness * CGFloat(max(0, panes.count - 1)))
        }

        /// `inResize`：NSSplitView 自身のレイアウト中（`resizeSubviewsWithOldSize`）から呼ばれたとき true。
        func layout(_ splitView: NSSplitView, inResize: Bool = false) {
            let views = splitView.arrangedSubviews
            guard views.count == panes.count, !panes.isEmpty else { return }
            heights = SidebarPaneLayout.heights(available: available(splitView), panes: panes)
            let bounds = splitView.bounds
            let divider = splitView.dividerThickness
            var offset: CGFloat = 0
            for (index, view) in views.enumerated() {
                let height = heights[index]
                // NSSplitView は上が原点（flipped）。そうでなければ下が原点なので上下を入れ替える。
                let y = splitView.isFlipped ? bounds.minY + offset : bounds.maxY - offset - height
                view.frame = NSRect(x: bounds.minX, y: y, width: bounds.width, height: height)
                offset += height + divider
            }
            SplitDividerRefresh.afterManualFrames(splitView, inResize: inResize)
        }

        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            layout(splitView, inResize: true)
        }

        /// 閉じた枠に接する境目は動かせない（ドラッグの印も出さない）。
        func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                       forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
            guard panes.indices.contains(dividerIndex + 1),
                  !panes[dividerIndex].isCollapsed, !panes[dividerIndex + 1].isCollapsed else { return .zero }
            return proposedEffectiveRect
        }

        /// ドラッグで境目を動かしたときだけ呼ばれる。二つの枠の高さを決めて保存する。
        func splitView(_ splitView: NSSplitView, constrainSplitPosition proposed: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            let divider = splitView.dividerThickness
            let top = heights.prefix(dividerIndex).reduce(0, +) + divider * CGFloat(dividerIndex)
            let current = top + (heights.indices.contains(dividerIndex) ? heights[dividerIndex] : 0)
            let proposedFromTop = splitView.isFlipped ? proposed : splitView.bounds.height - proposed
            guard let (upper, lower) = SidebarPaneLayout.drag(
                divider: dividerIndex, proposedUpper: proposedFromTop - top, heights: heights, panes: panes)
            else { return splitView.isFlipped ? current : splitView.bounds.height - current }
            // 残りを受け取る枠の高さは空きで決まるので覚えない（覚えると、フォルダツリーを開いたときに場所を取る）。
            for (index, height) in [(dividerIndex, upper), (dividerIndex + 1, lower)]
            where index != SidebarPaneLayout.flexibleIndex(panes) {
                panes[index].preferredHeight = height
                defaults.set(Double(height), forKey: Self.heightKey(panes[index].id))
            }
            layout(splitView)
            let position = top + upper
            return splitView.isFlipped ? position : splitView.bounds.height - position
        }
    }
}
