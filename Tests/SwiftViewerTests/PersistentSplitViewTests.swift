import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

final class PersistentSplitViewTests: XCTestCase {
    @MainActor
    func testDividerWidthSurvivesRecreatingAndTemporarilyNarrowingTheSplit() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let name = "MainSplitView"
        typealias Coordinator = PersistentSplitView<EmptyView, EmptyView>.Coordinator

        let coordinator = Coordinator(autosaveName: name, isPreviewHidden: false, defaults: defaults)
        let initial = split(width: 1000, delegate: coordinator)
        initial.setPosition(560, ofDividerAt: 0)
        XCTAssertEqual(initial.arrangedSubviews[0].frame.width, 560, accuracy: 1)
        XCTAssertEqual(defaults.double(forKey: name), 560, accuracy: 1)

        let restored = Coordinator(autosaveName: name, isPreviewHidden: true, defaults: defaults)
        let reopened = split(width: 1000, delegate: restored)
        XCTAssertEqual(reopened.arrangedSubviews[0].frame.width, 1000)
        XCTAssertEqual(reopened.arrangedSubviews[1].frame.width, 0)

        restored.isPreviewHidden = false
        restored.layout(reopened)
        XCTAssertEqual(reopened.arrangedSubviews[0].frame.width, 560, accuracy: 1)
        reopened.setFrameSize(NSSize(width: 530, height: 400))
        XCTAssertEqual(reopened.arrangedSubviews[1].frame.width, 100, accuracy: 1)
        XCTAssertEqual(defaults.double(forKey: name), 560, accuracy: 1)

        reopened.setFrameSize(NSSize(width: 1000, height: 400))
        XCTAssertEqual(reopened.arrangedSubviews[0].frame.width, 560, accuracy: 1)
    }

    @MainActor
    private func split(width: CGFloat, delegate: PersistentSplitView<EmptyView, EmptyView>.Coordinator) -> NSSplitView {
        let view = NSSplitView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        view.isVertical = true
        view.dividerStyle = .thin
        view.delegate = delegate
        view.addArrangedSubview(NSView())
        view.addArrangedSubview(NSView())
        delegate.layout(view)
        return view
    }
}
