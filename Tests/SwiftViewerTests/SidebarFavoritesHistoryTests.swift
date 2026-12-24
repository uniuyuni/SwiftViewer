import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// よく使う項目・履歴・枠の開閉と高さ（設計：docs/sidebar-favorites-history.md）。
@MainActor
final class SidebarFavoritesHistoryTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "SidebarFavoritesHistoryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func urls(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/f/\($0)") } }

    func testFavoritesInsertMoveWithoutDuplicatesAndPersist() {
        let store = SidebarStore(defaults: defaults)
        let (a, b, c) = (urls("a")[0], urls("b")[0], urls("c")[0])
        store.insertFavorites([a, b, c])
        store.insertFavorites([a], at: 3)          // 末尾の間へ動かす
        XCTAssertEqual(store.favorites, [b, c, a])
        store.insertFavorites([a, a], at: 0)       // 重複させない
        XCTAssertEqual(store.favorites, [a, b, c])
        store.removeFavorite(b)
        XCTAssertEqual(SidebarStore(defaults: defaults).favorites, [a, c], "保存して次の起動で戻る")
    }

    func testHistoryMovesToFrontKeepsTwentyAndFollowsRenames() {
        let store = SidebarStore(defaults: defaults)
        for index in 0..<25 { store.recordHistory(URL(fileURLWithPath: "/h/\(index)")) }
        XCTAssertEqual(store.history.count, SidebarStore.historyLimit)
        XCTAssertEqual(store.history.first?.path, "/h/24")
        store.recordHistory(URL(fileURLWithPath: "/h/10"))
        XCTAssertEqual(store.history.prefix(2).map(\.path), ["/h/10", "/h/24"], "開き直したら先頭へ、重複なし")

        store.insertFavorites([URL(fileURLWithPath: "/h/10/sub")])
        store.replacePaths(from: URL(fileURLWithPath: "/h/10"), to: URL(fileURLWithPath: "/h/ten"))
        XCTAssertEqual(store.history.first?.path, "/h/ten")
        XCTAssertEqual(store.favorites.map(\.path), ["/h/ten/sub"], "下位のパスも書き換える")
        XCTAssertFalse(store.history.contains { $0.path == "/h/100" }, "名前が前方一致するだけの別フォルダ（/h/100 など）は変えない")
    }

    func testOpeningFolderRecordsHistoryExceptLaunchRestore() throws {
        let saved = UserDefaults.standard.stringArray(forKey: SidebarStore.historyKey)
        defer { UserDefaults.standard.set(saved, forKey: SidebarStore.historyKey) }
        UserDefaults.standard.removeObject(forKey: SidebarStore.historyKey)
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        let folder = FileManager.default.temporaryDirectory
        model.openFolder(FileItem(url: folder, isDirectory: true), recordsHistory: false)
        XCTAssertTrue(model.sidebarStore.history.isEmpty, "起動時の復元は履歴に入れない")
        model.openFolder(FileItem(url: folder, isDirectory: true))
        XCTAssertEqual(model.sidebarStore.history, [folder.standardizedFileURL])
        XCTAssertEqual(model.historyTree.selectedNode?.url.path, folder.standardizedFileURL.path, "履歴の行を選ぶ")
    }

    func testRootsOnlyRevealSelectsMatchingRootAndKeepsItAfterReorder() async throws {
        let model = FolderTreeModel(defaults: defaults)
        model.revealsRootsOnly = true
        let tmp = FileManager.default.temporaryDirectory
        let items = [tmp.appendingPathComponent("x"), tmp].map { FileItem(url: $0, isDirectory: true) }
        model.setRoots(items)
        let selected = await model.reveal(tmp).value
        XCTAssertEqual(selected?.url.path, tmp.standardizedFileURL.path)
        XCTAssertTrue(model.expandedFolders.isEmpty, "祖先も自分も開かない")
        let outside = await model.reveal(tmp.appendingPathComponent("elsewhere")).value
        XCTAssertNil(outside, "根に無いフォルダは選ばない")

        _ = await model.reveal(tmp).value
        model.setRoots(items.reversed())          // 並びが変わって根が作り直された
        XCTAssertTrue(model.selectedNode === model.roots.first, "選択は新しい根の同じパスへ")
    }

    func testRootInsertionAcceptsOnlyFolders() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Insert-\(UUID())")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("a.jpg")
        try Data([1]).write(to: file)
        XCTAssertTrue(FolderTreeRootInsertion.accepts(canInsert: true, proposedParentIsRoot: true, sources: [tmp]))
        XCTAssertFalse(FolderTreeRootInsertion.accepts(canInsert: true, proposedParentIsRoot: true, sources: [tmp, file]),
                       "画像を行の間に落としても何もしない")
        XCTAssertFalse(FolderTreeRootInsertion.accepts(canInsert: false, proposedParentIsRoot: true, sources: [tmp]))
        XCTAssertFalse(FolderTreeRootInsertion.accepts(canInsert: true, proposedParentIsRoot: false, sources: [tmp]))
    }

    // MARK: - 枠の高さ

    private func panes(collapsed: Set<String> = []) -> [SidebarPaneLayout.Pane] {
        [("library", 120.0, 260.0, false), ("favorites", 72, 120, false),
         ("locations", 72, 200, true), ("history", 72, 120, false)].map { id, minimum, initial, flexible in
            SidebarPaneLayout.Pane(id: id, minHeight: minimum, preferredHeight: nil, defaultHeight: initial,
                                   isCollapsed: collapsed.contains(id), isFlexible: flexible)
        }
    }

    func testCollapsedPanesKeepHeaderHeightAndSpaceGoesToOpenFolderTree() {
        let open = SidebarPaneLayout.heights(available: 1000, panes: panes())
        XCTAssertEqual(open, [260, 120, 500, 120])
        let closed = SidebarPaneLayout.heights(available: 1000, panes: panes(collapsed: ["favorites", "history"]))
        XCTAssertEqual(closed, [260, 24, 692, 24], "閉じた枠は見出しだけ、空きはフォルダツリーへ")
        let treeClosed = SidebarPaneLayout.heights(available: 1000, panes: panes(collapsed: ["locations"]))
        XCTAssertEqual(treeClosed, [260, 120, 24, 596], "フォルダツリーも閉じたら上に詰め、空きは一番下へ")
        let allClosed = SidebarPaneLayout.heights(
            available: 1000, panes: panes(collapsed: ["library", "favorites", "locations", "history"]))
        XCTAssertEqual(allClosed, [24, 24, 24, 928], "全部閉じたら見出しが上から並ぶ")
    }

    func testShortWindowShrinksLowerPanesToTheirMinimum() {
        // 下の枠から最小の高さまで縮め、フォルダツリーが最小になるまで足りなければ一番上も縮める。
        XCTAssertEqual(SidebarPaneLayout.heights(available: 400, panes: panes()), [184, 72, 72, 72])
    }

    func testDividerDragClampsToMinimumsAndRefusesCollapsedNeighbours() {
        let layout = panes()
        let heights: [CGFloat] = [260, 120, 500, 120]
        XCTAssertEqual(SidebarPaneLayout.drag(divider: 1, proposedUpper: 10, heights: heights, panes: layout)?.0, 72)
        XCTAssertEqual(SidebarPaneLayout.drag(divider: 1, proposedUpper: 600, heights: heights, panes: layout)?.1, 72)
        XCTAssertNil(SidebarPaneLayout.drag(divider: 1, proposedUpper: 100, heights: heights,
                                            panes: panes(collapsed: ["locations"])))
    }
}
