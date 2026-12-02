import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// AppKit のサイドバー分割（`SidebarSplitView`）と `MainViewModel.columnVisibility` の連携。
@MainActor
final class SidebarSplitViewTests: XCTestCase {
    private struct Host: View {
        @ObservedObject var viewModel: MainViewModel
        var body: some View {
            MainSplitContent(viewModel: viewModel, pane: viewModel.paneState)
        }
    }

    private func makeHost() -> (MainViewModel, NSWindow, NSView) {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "filesOnlyWithSidebar")
        defaults.set(true, forKey: "filesOnlyWithSidebar")
        addTeardownBlock {
            if let original { defaults.set(original, forKey: "filesOnlyWithSidebar") }
            else { defaults.removeObject(forKey: "filesOnlyWithSidebar") }
        }
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.columnVisibility = .all
        let host = NSHostingView(rootView: Host(viewModel: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        settle(host)
        return (model, window, host)
    }

    private func settle(_ host: NSView, seconds: TimeInterval = 0.6) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func sidebarSplitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView, split.delegate is NSSplitViewController { return split }
        for subview in view.subviews { if let found = sidebarSplitView(in: subview) { return found } }
        return nil
    }

    private func sidebarWidth(_ split: NSSplitView) -> CGFloat {
        split.arrangedSubviews.first.map { split.isSubviewCollapsed($0) ? 0 : $0.frame.width } ?? -1
    }

    func testViewModelVisibilityCollapsesAndRestoresSidebar() throws {
        let (model, _, host) = makeHost()
        let split = try XCTUnwrap(sidebarSplitView(in: host))
        XCTAssertGreaterThanOrEqual(sidebarWidth(split), 150)

        model.columnVisibility = .detailOnly
        settle(host)
        XCTAssertEqual(sidebarWidth(split), 0)

        model.toggleSidebar()
        settle(host)
        XCTAssertNotEqual(model.columnVisibility, .detailOnly)
        XCTAssertGreaterThanOrEqual(sidebarWidth(split), 150)
    }

    func testToggleSidebarActionThroughResponderChainUpdatesViewModel() throws {
        let (model, _, host) = makeHost()
        let split = try XCTUnwrap(sidebarSplitView(in: host))
        // メニューの「サイドバーを切り替え」と同じく、レスポンダチェーンで toggleSidebar: を送る。
        XCTAssertTrue(split.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil))
        settle(host)
        XCTAssertEqual(model.columnVisibility, .detailOnly)
        XCTAssertEqual(sidebarWidth(split), 0)

        XCTAssertTrue(split.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil))
        settle(host)
        XCTAssertNotEqual(model.columnVisibility, .detailOnly)
    }
}
