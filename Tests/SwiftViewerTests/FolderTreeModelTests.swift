import XCTest
@testable import SwiftViewerCore

/// 読み込みを外から止めておける読み込み役（古い結果が後から届く場面を作る）。
private final class GatedLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<[FileItem], Never>] = []
    var callCount: Int { lock.withLock { waiting.count } }

    func load(_ url: URL) async -> [FileItem] {
        await withCheckedContinuation { continuation in lock.withLock { waiting.append(continuation) } }
    }

    func resolve(call index: Int, with items: [FileItem]) {
        let continuation = lock.withLock { waiting[index] }
        continuation.resume(returning: items)
    }
}

@MainActor
final class FolderTreeModelTests: XCTestCase {
    private var tmp: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("FolderTree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        suiteName = "FolderTreeModelTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeDirs(_ names: [String]) throws {
        for name in names {
            try FileManager.default.createDirectory(
                at: tmp.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    private func folder(_ name: String) -> FileItem {
        FileItem(url: tmp.appendingPathComponent(name), isDirectory: true)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 5) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return XCTFail("条件が満たされなかった") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testStaleLoadIsDiscardedAfterCollapseAndExpandAgain() async throws {
        let gate = GatedLoader()
        let model = FolderTreeModel(defaults: defaults, loader: { await gate.load($0) })
        model.setRoots([FileItem(url: tmp, isDirectory: true)])
        let root = try XCTUnwrap(model.roots.first)

        model.didExpand(root)          // 1 回目の読み込み（止めておく）
        try await waitUntil { gate.callCount == 1 }
        model.didCollapse(root)        // 閉じて取り消す
        model.didExpand(root)          // 2 回目の読み込み
        try await waitUntil { gate.callCount == 2 }

        let fresh = folder("fresh"), stale = folder("stale")
        gate.resolve(call: 1, with: [fresh])
        try await waitUntil { root.state == .loaded }
        gate.resolve(call: 0, with: [stale])   // 古い結果が後から届く
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(root.children.map(\.url.lastPathComponent), ["fresh"], "古い結果は捨てる")
        XCTAssertEqual(model.outlineChildren(of: root).map(\.name), ["fresh"])
    }

    func testPlaceholderUntilLoadedAndEmptyFolderHidesDisclosure() async throws {
        try makeDirs(["empty"])
        let model = FolderTreeModel(defaults: defaults)
        model.setRoots([folder("empty")])
        let node = try XCTUnwrap(model.roots.first)
        XCTAssertTrue(model.isExpandable(node), "読むまでは子があるものとして扱う")
        model.didExpand(node)
        XCTAssertEqual(model.outlineChildren(of: node).map(\.isPlaceholder), [true], "読み込み中の行")
        try await waitUntil { node.state == .loaded }
        XCTAssertFalse(model.isExpandable(node), "空と分かったら開閉印を消す")
    }

    func testRevealPicksDeepestRootAndExpandsAncestors() async throws {
        try makeDirs(["a/b/c"])
        // 同じフォルダが二つの根に出る：tmp（根 0）と tmp/a（根 1）。
        let model = FolderTreeModel(defaults: defaults)
        model.setRoots([FileItem(url: tmp, isDirectory: true), folder("a")])
        let target = tmp.appendingPathComponent("a/b/c")
        let node = await model.reveal(target).value

        let selected = try XCTUnwrap(node)
        XCTAssertEqual(selected.rootIndex, 1, "一番深い根の下に出す")
        XCTAssertEqual(selected.url.lastPathComponent, "c")
        XCTAssertTrue(model.selectedNode === selected)
        XCTAssertTrue(model.expandedFolders.contains(folder("a").url.path))
        XCTAssertTrue(model.expandedFolders.contains(folder("a/b").url.path))
        XCTAssertFalse(model.expandedFolders.contains(tmp.path), "浅い方の根は開かない")
        XCTAssertEqual(model.roots[0].state, .notLoaded)
    }

    func testRevealOutsideEveryRootDoesNothing() async throws {
        try makeDirs(["inside"])
        let model = FolderTreeModel(defaults: defaults)
        model.setRoots([folder("inside")])
        var changes = 0
        model.onChange = { _ in changes += 1 }
        let node = await model.reveal(tmp.appendingPathComponent("elsewhere")).value
        XCTAssertNil(node)
        XCTAssertNil(model.selectedNode)
        XCTAssertEqual(changes, 0)
        XCTAssertTrue(model.expandedFolders.isEmpty)
    }

    func testExpandedFoldersAreStoredAsPathStringsUnderTheSameKey() {
        let model = FolderTreeModel(defaults: defaults)
        model.expandedFolders = ["/Users/x/Pictures", "/Volumes/A"]
        XCTAssertEqual(Set(defaults.stringArray(forKey: "expandedFolders") ?? []), ["/Users/x/Pictures", "/Volumes/A"])
        defaults.set(["/saved"], forKey: "expandedFolders")
        XCTAssertEqual(FolderTreeModel(defaults: defaults).expandedFolders, ["/saved"], "起動時に復元")
    }

    /// 詳細コピーのコピー先：予定のフォルダを読み込んだ子に混ぜる。既にあるものは同じノードのまま赤の印、
    /// まだ無いものは開けない行。予定が消えたら元に戻る。
    func testVirtualFoldersMergeIntoLoadedChildren() async throws {
        try makeDirs(["2026-12-01", "Other"])
        let model = FolderTreeModel(defaults: defaults)
        model.setRoots([FileItem(url: tmp, isDirectory: true)])
        let root = try XCTUnwrap(model.roots.first)
        await model.load(root).value
        let existingNode = try XCTUnwrap(root.children.first { $0.name == "2026-12-01" })

        var conflict = FileItem(url: tmp.appendingPathComponent("2026-12-01"), isDirectory: true, isAvailable: true)
        conflict.isConflict = true
        let planned = FileItem(url: tmp.appendingPathComponent("2026-12-02"), isDirectory: true, isAvailable: false)
        model.setVirtualFolders([conflict, planned])
        XCTAssertEqual(root.children.map(\.name), ["2026-12-01", "2026-12-02", "Other"])
        XCTAssertTrue(root.children[0] === existingNode, "既にあるフォルダは同じノードのまま")
        XCTAssertTrue(existingNode.item.isConflict)
        XCTAssertFalse(model.isExpandable(root.children[1]), "まだ無いフォルダは開けない")

        model.setVirtualFolders([])
        XCTAssertEqual(root.children.map(\.name), ["2026-12-01", "Other"])
        XCTAssertFalse(existingNode.item.isConflict)
    }

    /// 入れ子の予定のフォルダ（まだ無いフォルダの下の予定）は開いて見られ、親は自動で開く（保存はしない）。
    func testNestedVirtualFoldersAreExpandableAndAutoExpanded() async throws {
        try makeDirs(["Other"])
        let model = FolderTreeModel(defaults: defaults)
        model.setRoots([FileItem(url: tmp, isDirectory: true)])
        let root = try XCTUnwrap(model.roots.first)
        await model.load(root).value

        let camera = tmp.appendingPathComponent("FUJIFILM")
        let leaf = camera.appendingPathComponent("2026-12-10")
        let groups: [(path: String, files: [FileItem])] = [("FUJIFILM/2026-12-10", [])]
        model.setVirtualFolders(AdvancedCopyViewModel.previewFolders(groups, destination: tmp).folders)

        let cameraNode = try XCTUnwrap(root.children.first { $0.url.path == camera.standardizedFileURL.path })
        XCTAssertFalse(cameraNode.item.isAvailable)
        XCTAssertTrue(model.isExpandable(cameraNode), "下に予定があれば開ける")
        XCTAssertTrue(model.isExpanded(cameraNode))
        XCTAssertTrue(model.isExpanded(root), "予定のフォルダの親は自動で開く")
        XCTAssertEqual(cameraNode.children.map(\.url.path), [leaf.standardizedFileURL.path])
        XCTAssertFalse(model.isExpandable(cameraNode.children[0]))
        model.didExpand(root)
        XCTAssertFalse(model.expandedFolders.contains(root.url.path), "自動で開いた分は保存しない")

        model.setVirtualFolders([])
        XCTAssertFalse(root.children.contains { $0.url.path == camera.standardizedFileURL.path })
    }

    /// 「下位フォルダを含める」が入っているときだけ「直下 (下位込み)」と出す。上限で止めたら「+」。
    /// フォルダの中身が変わったら、そのフォルダと祖先の下位込みの件数を数え直す。
    func testSubfolderCountsAreShownInParenthesesOnlyWhenIncluded() async throws {
        try makeDirs(["a/b"])
        let total = LockedCounter()
        let model = FolderTreeModel(
            defaults: defaults, countProvider: { _ in 2 },
            recursiveCountProvider: { _ in FolderTreeModel.RecursiveCount(count: total.next(), isComplete: true) })
        model.setRoots([FileItem(url: tmp, isDirectory: true)])
        let root = try XCTUnwrap(model.roots.first)
        await model.load(root).value
        let child = try XCTUnwrap(root.children.first)

        model.requestCounts(for: root)
        try await waitUntil { model.countText(for: root) == "2" }
        XCTAssertEqual(total.value, 0, "切っている間は下位を数えない")

        model.includesSubfolderCounts = true
        model.requestCounts(for: root)
        model.requestCounts(for: child)
        try await waitUntil { model.recursiveCount(for: root) != nil && model.recursiveCount(for: child) != nil }
        XCTAssertNotNil(model.countText(for: root)?.range(of: #"^2 \(\d+\)$"#, options: .regularExpression))

        model.reload(url: child.url)
        XCTAssertNil(model.recursiveCount(for: root), "子の中身が変わったら祖先も数え直す")
        XCTAssertNil(model.recursiveCount(for: child))

        model.includesSubfolderCounts = false
        XCTAssertNil(model.recursiveCount(for: root))

        let truncated = FolderTreeModel(
            defaults: defaults, countProvider: { _ in 1 },
            recursiveCountProvider: { _ in FolderTreeModel.RecursiveCount(count: 500, isComplete: false) })
        truncated.includesSubfolderCounts = true
        truncated.setRoots([FileItem(url: tmp, isDirectory: true)])
        let node = try XCTUnwrap(truncated.roots.first)
        truncated.requestCounts(for: node)
        try await waitUntil { truncated.countText(for: node) == "1 (500+)" }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}
