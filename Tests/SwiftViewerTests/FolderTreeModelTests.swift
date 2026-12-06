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
}
