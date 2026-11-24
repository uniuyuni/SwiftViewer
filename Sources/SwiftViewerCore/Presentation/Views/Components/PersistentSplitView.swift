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
            context.coordinator.isPreviewHidden = hideSecondPane
            context.coordinator.layout(splitView)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(autosaveName: autosaveName, isPreviewHidden: hideSecondPane)
    }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        private let autosaveName: String
        private let defaults: UserDefaults
        private var preferredWidth: CGFloat?
        var isPreviewHidden: Bool

        init(autosaveName: String, isPreviewHidden: Bool, defaults: UserDefaults = .standard) {
            self.autosaveName = autosaveName
            self.defaults = defaults
            self.isPreviewHidden = isPreviewHidden
            let savedWidth = defaults.double(forKey: autosaveName)
            preferredWidth = savedWidth.isFinite && savedWidth > 0 ? CGFloat(savedWidth) : nil
        }

        private func dividerRange(in splitView: NSSplitView) -> ClosedRange<CGFloat> {
            let maximum = max(0, splitView.bounds.width - splitView.dividerThickness - 100)
            return min(400, maximum)...maximum
        }

        func layout(_ splitView: NSSplitView) {
            guard splitView.arrangedSubviews.count == 2 else { return }
            let bounds = splitView.bounds
            let divider = isPreviewHidden ? 0 : min(splitView.dividerThickness, bounds.width)
            let availableWidth = bounds.width - divider
            let width: CGFloat
            if isPreviewHidden {
                width = availableWidth
            } else if let preferredWidth {
                width = clamped(preferredWidth, in: splitView)
            } else {
                width = availableWidth / 2
            }

            let first = NSRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
            let second = NSRect(x: first.maxX + divider, y: bounds.minY,
                                width: availableWidth - width, height: bounds.height)
            splitView.arrangedSubviews[0].frame = first
            splitView.arrangedSubviews[1].frame = second
            splitView.needsDisplay = true
        }

        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            layout(splitView)
        }

        func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
            isPreviewHidden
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
