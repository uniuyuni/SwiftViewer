import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// 境目を自分で動かしたあと、古い位置に線が残らないこと（2.122）。
@MainActor
final class SplitDividerRedrawTests: XCTestCase {
    func testMovedDividerLeavesNoLineAtOldPosition() async throws {
        let defaults = UserDefaults(suiteName: "SplitDividerRedrawTests")!
        defaults.removePersistentDomain(forName: "SplitDividerRedrawTests")
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
        split.isVertical = false
        split.dividerStyle = .thin
        let coordinator = SidebarPaneStack.Coordinator(defaults: defaults)
        split.delegate = coordinator
        split.addArrangedSubview(NSHostingView(rootView: Color.white))
        split.addArrangedSubview(NSHostingView(rootView: Color.white))
        let root = NSView(frame: split.frame)
        root.wantsLayer = true
        root.addSubview(split)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func panes(_ topHeight: CGFloat) -> [SidebarPaneLayout.Pane] {
            [.init(id: "a", minHeight: 50, preferredHeight: topHeight, defaultHeight: topHeight),
             .init(id: "b", minHeight: 50, defaultHeight: 100, isFlexible: true)]
        }
        func dividerRows() async throws -> [Int] {
            try await Task.sleep(for: .milliseconds(300))
            let id = CGWindowID(window.windowNumber)
            let image = try XCTUnwrap(CGWindowListCreateImage(.null, .optionIncludingWindow, id,
                                                              [.boundsIgnoreFraming, .nominalResolution]))
            let rep = NSBitmapImageRep(cgImage: image)
            return (0..<rep.pixelsHigh).filter { (rep.colorAt(x: 100, y: $0)?.brightnessComponent ?? 1) < 0.9 }
        }

        coordinator.update(panes(250), in: split)
        let before = try await dividerRows()
        XCTAssertEqual(before, [250])
        // 一度表示した後で別の Coordinator 状態にするため、新しい高さを最初から渡し直す。
        let moved = SidebarPaneStack.Coordinator(defaults: defaults)
        split.delegate = moved
        moved.update(panes(100), in: split)
        let after = try await dividerRows()
        XCTAssertEqual(after, [100], "古い位置（250）に線が残っていないこと")
    }
}
