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
        preserveUserDefaults(selectionDefaultsKeys, in: self)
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
        // 開閉のアニメーションは最低 `seconds` 待ち、その後は配置が落ち着くまで待つ。
        waitForLayoutToSettle(host, minimum: seconds)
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

/// サイドバーの幅を次の起動でも保つ（2.90〜2.104 は保存されても戻らず、常に最小幅で開いていた）。
@MainActor
final class SidebarWidthPersistenceTests: XCTestCase {
    private struct Host: View {
        @ObservedObject var viewModel: MainViewModel
        var body: some View { MainSplitContent(viewModel: viewModel, pane: viewModel.paneState) }
    }

    private func splitViews(in view: NSView) -> [NSSplitView] {
        ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap(splitViews)
    }

    private func make(collapsed: Bool) -> (MainViewModel, NSWindow, NSView, NSSplitView) {
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.columnVisibility = collapsed ? .detailOnly : .all
        let host = NSHostingView(rootView: Host(viewModel: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        waitForLayoutToSettle(host, minimum: 0.4)
        return (model, window, host, splitViews(in: host).first!)
    }

    func testSidebarWidthIsRestoredOnNextLaunch() throws {
        preserveUserDefaults(selectionDefaultsKeys + ["filesOnlyWithSidebar", "MainSplitView"], in: self)
        UserDefaults.standard.set(false, forKey: "filesOnlyWithSidebar")
        let (_, window, host, split) = make(collapsed: false)
        split.setPosition(260, ofDividerAt: 0)
        waitForLayoutToSettle(host)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "SidebarSplitView.sidebarWidth"), 260, accuracy: 0.5)
        window.orderOut(nil); window.contentView = nil

        let (_, _, _, reopened) = make(collapsed: false)
        XCTAssertEqual(reopened.arrangedSubviews[0].frame.width, 260, accuracy: 0.5, "開いて起動したとき")

        UserDefaults.standard.set(310.0, forKey: "SidebarSplitView.sidebarWidth")
        let (model, _, host3, collapsed) = make(collapsed: true)
        model.toggleSidebar()
        waitForLayoutToSettle(host3, minimum: 0.4)
        XCTAssertEqual(collapsed.arrangedSubviews[0].frame.width, 310, accuracy: 0.5, "閉じて起動した後に開いたとき")
    }

    func testLegacyAutosavedWidthIsUsedOnce() throws {
        preserveUserDefaults(selectionDefaultsKeys + ["filesOnlyWithSidebar", "MainSplitView"], in: self)
        UserDefaults.standard.set(false, forKey: "filesOnlyWithSidebar")
        UserDefaults.standard.removeObject(forKey: "SidebarSplitView.sidebarWidth")
        UserDefaults.standard.set(["0.000000, 0.000000, 333.000000, 811.000000, NO, NO",
                                   "334.000000, 0.000000, 900.000000, 811.000000, NO, NO"],
                                  forKey: "NSSplitView Subview Frames SidebarSplitView")
        let (_, _, _, split) = make(collapsed: false)
        XCTAssertEqual(split.arrangedSubviews[0].frame.width, 333, accuracy: 0.5, "以前の版が保存した幅を引き継ぐ")
    }
}
