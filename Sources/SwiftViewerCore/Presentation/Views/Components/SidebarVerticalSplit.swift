import SwiftUI
import AppKit

/// サイドバーを縦に二つに分ける（上：コレクション・カタログ・Photos の `List`、下：フォルダツリー）。
/// 境目の位置（下側の高さ）は `UserDefaults` に保存し、次の起動で戻す。
struct SidebarVerticalSplit<Top: View, Bottom: View>: NSViewRepresentable {
    let autosaveName: String
    let top: Top
    let bottom: Bottom

    init(autosaveName: String, @ViewBuilder top: () -> Top, @ViewBuilder bottom: () -> Bottom) {
        self.autosaveName = autosaveName
        self.top = top()
        self.bottom = bottom()
    }

    func makeNSView(context: Context) -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = false
        splitView.dividerStyle = .thin
        splitView.delegate = context.coordinator
        let topHost = NSHostingView(rootView: top)
        let bottomHost = NSHostingView(rootView: bottom)
        // SwiftUI 側の大きさを制約にしない（分割の位置は自分で決める）。
        topHost.sizingOptions = []
        bottomHost.sizingOptions = []
        splitView.addArrangedSubview(topHost)
        splitView.addArrangedSubview(bottomHost)
        context.coordinator.layout(splitView)
        return splitView
    }

    func updateNSView(_ splitView: NSSplitView, context: Context) {
        (splitView.arrangedSubviews[0] as? NSHostingView<Top>)?.rootView = top
        (splitView.arrangedSubviews[1] as? NSHostingView<Bottom>)?.rootView = bottom
    }

    func makeCoordinator() -> Coordinator { Coordinator(autosaveName: autosaveName) }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        let minimumTopHeight: CGFloat = 120
        let minimumBottomHeight: CGFloat = 80

        private let autosaveName: String
        private let defaults: UserDefaults
        private var preferredBottomHeight: CGFloat?

        init(autosaveName: String, defaults: UserDefaults = .standard) {
            self.autosaveName = autosaveName
            self.defaults = defaults
            let saved = defaults.double(forKey: autosaveName)
            preferredBottomHeight = saved.isFinite && saved > 0 ? CGFloat(saved) : nil
        }

        /// 下側の高さ。保存値が無ければ 5 割。狭いときは両方の最小値を守る範囲に収める。
        func bottomHeight(available: CGFloat) -> CGFloat {
            let wanted = preferredBottomHeight ?? available / 2
            let upper = max(0, available - minimumTopHeight)
            let lower = min(minimumBottomHeight, upper)
            return min(upper, max(lower, wanted))
        }

        func layout(_ splitView: NSSplitView) {
            guard splitView.arrangedSubviews.count == 2 else { return }
            let bounds = splitView.bounds
            let divider = splitView.dividerThickness
            let available = max(0, bounds.height - divider)
            let bottom = bottomHeight(available: available).rounded()
            let top = available - bottom
            // NSSplitView は上が原点（flipped）。そうでなければ下が原点なので上下を入れ替える。
            let topY = splitView.isFlipped ? bounds.minY : bounds.minY + bottom + divider
            let bottomY = splitView.isFlipped ? bounds.minY + top + divider : bounds.minY
            splitView.arrangedSubviews[0].frame = NSRect(x: bounds.minX, y: topY, width: bounds.width, height: top)
            splitView.arrangedSubviews[1].frame = NSRect(x: bounds.minX, y: bottomY, width: bounds.width, height: bottom)
            splitView.needsDisplay = true
        }

        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            layout(splitView)
        }

        /// ドラッグで境目を動かしたときだけ呼ばれる。ここで下側の高さを保存する。
        func splitView(_ splitView: NSSplitView, constrainSplitPosition proposed: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            let divider = splitView.dividerThickness
            let available = max(0, splitView.bounds.height - divider)
            let topHeight = splitView.isFlipped ? proposed : available - proposed
            let upper = max(0, available - minimumBottomHeight)
            let clampedTop = min(upper, max(min(minimumTopHeight, upper), topHeight))
            let bottom = available - clampedTop
            if bottom != preferredBottomHeight {
                preferredBottomHeight = bottom
                defaults.set(Double(bottom), forKey: autosaveName)
            }
            return splitView.isFlipped ? clampedTop : bottom
        }
    }
}
