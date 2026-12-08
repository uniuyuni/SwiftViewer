import SwiftUI
import AppKit

struct PersistentSplitView<Content1: View, Content2: View>: NSViewRepresentable {
    let content1: Content1
    let content2: Content2
    let autosaveName: String
    let hideSecondPane: Bool

    init(
        autosaveName: String,
        hideSecondPane: Bool = false,
        @ViewBuilder content1: () -> Content1,
        @ViewBuilder content2: () -> Content2
    ) {
        self.autosaveName = autosaveName
        self.hideSecondPane = hideSecondPane
        self.content1 = content1()
        self.content2 = content2()
    }

    func makeNSView(context: Context) -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = context.coordinator

        let first = NSHostingView(rootView: content1)
        let second = NSHostingView(rootView: content2)
        first.setContentHuggingPriority(.defaultLow, for: .horizontal)
        second.setContentHuggingPriority(.defaultLow, for: .horizontal)
        splitView.addArrangedSubview(first)
        splitView.addArrangedSubview(second)
        context.coordinator.layout(splitView)
        return splitView
    }

    func updateNSView(_ splitView: NSSplitView, context: Context) {
        (splitView.arrangedSubviews[0] as? NSHostingView<Content1>)?.rootView = content1
        (splitView.arrangedSubviews[1] as? NSHostingView<Content2>)?.rootView = content2
        if context.coordinator.isPreviewHidden != hideSecondPane {
            let from = context.coordinator.currentPreviewFraction
            context.coordinator.isPreviewHidden = hideSecondPane
            // 一括で切り替えず、サイドバーの開閉と同じ長さで詳細ペインの幅を連続的に変える。
            let animated = !context.transaction.disablesAnimations && splitView.window != nil
            context.coordinator.animatePreview(in: splitView, from: from, animated: animated)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(autosaveName: autosaveName, isPreviewHidden: hideSecondPane)
    }

    @MainActor
    final class Coordinator: NSObject, NSSplitViewDelegate {
        private let autosaveName: String
        private let defaults: UserDefaults
        private var preferredWidth: CGFloat?
        /// 直接変更したとき（アニメーションなし）は、見え具合もすぐに合わせる。
        var isPreviewHidden: Bool {
            didSet { if animation == nil { previewFraction = isPreviewHidden ? 0 : 1 } }
        }
        var currentPreviewFraction: CGFloat { previewFraction }
        /// 詳細ペインの見え具合（0＝非表示、1＝表示）。アニメーション中は途中の値をとる。
        private var previewFraction: CGFloat
        private var animation: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?
        private var displayLink: CADisplayLink?
        private weak var animatingSplitView: NSSplitView?

        init(autosaveName: String, isPreviewHidden: Bool, defaults: UserDefaults = .standard) {
            self.autosaveName = autosaveName
            self.defaults = defaults
            self.isPreviewHidden = isPreviewHidden
            self.previewFraction = isPreviewHidden ? 0 : 1
            let savedWidth = defaults.double(forKey: autosaveName)
            preferredWidth = savedWidth.isFinite && savedWidth > 0 ? CGFloat(savedWidth) : nil
        }

        private func dividerRange(in splitView: NSSplitView) -> ClosedRange<CGFloat> {
            let maximum = max(0, splitView.bounds.width - splitView.dividerThickness - 100)
            return min(400, maximum)...maximum
        }

        func animatePreview(in splitView: NSSplitView, from: CGFloat, animated: Bool) {
            let target: CGFloat = isPreviewHidden ? 0 : 1
            previewFraction = from
            guard animated, PaneAnimation.duration > 0 else {
                stopAnimation()
                previewFraction = target
                layout(splitView)
                return
            }
            animation = (previewFraction, target, CACurrentMediaTime())
            animatingSplitView = splitView
            if displayLink == nil {
                let link = splitView.displayLink(target: self, selector: #selector(step(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
            layout(splitView)
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let animation, let splitView = animatingSplitView else { stopAnimation(); return }
            let progress = min(1, (CACurrentMediaTime() - animation.start) / PaneAnimation.duration)
            // ease-in-out
            let eased = progress < 0.5 ? 2 * progress * progress : 1 - pow(-2 * progress + 2, 2) / 2
            previewFraction = animation.from + (animation.to - animation.from) * CGFloat(eased)
            layout(splitView)
            if progress >= 1 { stopAnimation() }
        }

        private func stopAnimation() {
            displayLink?.invalidate()
            displayLink = nil
            animation = nil
            if let animatingSplitView { previewFraction = isPreviewHidden ? 0 : 1; layout(animatingSplitView) }
            animatingSplitView = nil
        }

        func layout(_ splitView: NSSplitView, inResize: Bool = false) {
            guard splitView.arrangedSubviews.count == 2 else { return }
            let bounds = splitView.bounds
            let fraction = max(0, min(1, previewFraction))
            let divider = fraction == 0 ? 0 : min(splitView.dividerThickness, bounds.width)
            let availableWidth = bounds.width - divider
            let shownWidth: CGFloat
            if let preferredWidth {
                shownWidth = clamped(preferredWidth, in: splitView)
            } else {
                shownWidth = availableWidth / 2
            }
            // 表示時の幅と全幅の間を、見え具合に応じて補間する。
            let width = (shownWidth + (availableWidth - shownWidth) * (1 - fraction)).rounded()

            let first = NSRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
            let second = NSRect(x: first.maxX + divider, y: bounds.minY,
                                width: availableWidth - width, height: bounds.height)
            splitView.arrangedSubviews[0].frame = first
            splitView.arrangedSubviews[1].frame = second
            SplitDividerRefresh.afterManualFrames(splitView, inResize: inResize)
        }

        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            layout(splitView, inResize: true)
        }

        func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
            previewFraction == 0
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            max(proposed, dividerRange(in: splitView).lowerBound)
        }

        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            min(proposed, dividerRange(in: splitView).upperBound)
        }

        func splitView(_ splitView: NSSplitView, constrainSplitPosition proposed: CGFloat,
                       ofSubviewAt dividerIndex: Int) -> CGFloat {
            guard !isPreviewHidden else { return splitView.bounds.width }
            let width = clamped(proposed, in: splitView)
            // ドラッグ等で実際に幅が変わるときだけ保存する。
            // 狭いウィンドウで一時的に制限された幅や、プレビューを隠した幅は保存しない。
            if width > 0, width != splitView.arrangedSubviews.first?.frame.width, width != preferredWidth {
                preferredWidth = width
                defaults.set(Double(width), forKey: autosaveName)
            }
            return width
        }

        private func clamped(_ width: CGFloat, in splitView: NSSplitView) -> CGFloat {
            let range = dividerRange(in: splitView)
            return min(range.upperBound, max(range.lowerBound, width))
        }
    }
}
