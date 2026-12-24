import AppKit
import Combine
import SwiftUI
import XCTest
@testable import SwiftViewerCore

private final class RootsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [FileItem]
    init(_ items: [FileItem]) { self.items = items }
    var value: [FileItem] {
        get { lock.withLock { items } }
        set { lock.withLock { items = newValue } }
    }
}

/// 詳細コピーの画面の動き（コピー元・コピー先の選び直し、予定のフォルダ、ディスクの抜き差し、コピー中の表示）。
@MainActor
final class AdvancedCopyViewModelTests: XCTestCase {
    private var tmp: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("AdvCopyVM-\(UUID())").standardizedFileURL
        suiteName = "AdvancedCopyViewModelTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        for name in ["cardA", "cardB", "out/dest1/old", "out/dest2"] {
            try FileManager.default.createDirectory(at: url(name), withIntermediateDirectories: true)
        }
        for name in ["cardA/a1.jpg", "cardA/a2.jpg", "cardB/b1.jpg"] { try Data(name.utf8).write(to: url(name)) }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func url(_ name: String) -> URL { tmp.appendingPathComponent(name) }
    private func folder(_ name: String) -> FileItem { FileItem(url: url(name), isDirectory: true) }

    private func waitUntil(_ message: String, _ condition: () -> Bool, line: UInt = #line) async throws {
        let end = Date().addingTimeInterval(10)
        while !condition() {
            if Date() > end { return XCTFail(message, line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func makeModel(_ roots: RootsBox) -> AdvancedCopyViewModel {
        AdvancedCopyViewModel(loadsFolders: false, defaults: defaults, rootsProvider: { roots.value })
    }

    private func plannedParents(_ model: AdvancedCopyViewModel) -> Set<String> {
        Set(model.virtualFolders.map { $0.url.deletingLastPathComponent().path })
    }

    func testMountAndUnmountUpdateBothTreesAndDropVanishedSelections() async throws {
        let roots = RootsBox([folder("out")])
        defaults.set("/", forKey: AdvancedCopyViewModel.sourceDefaultsKey)
        let model = makeModel(roots)
        await model.loadRootFolders()
        XCTAssertNil(model.selectedSourceFolder, "2.128 が保存した「/」は戻さず、勝手にディスク全体を読み始めない")

        roots.value = [folder("cardA"), folder("out")]
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        try await waitUntil("つないだデバイスが両方のツリーに出る") {
            model.sourceTree.roots.count == 2 && model.destinationTree.roots.count == 2
        }

        model.selectedSourceFolder = url("cardA")
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("予定のフォルダが出る") { !model.virtualFolders.isEmpty && !model.isLoading }

        try FileManager.default.moveItem(at: url("cardA"), to: url("ejected"))
        roots.value = [folder("out")]
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        try await waitUntil("外したデバイスが消える") { model.sourceTree.roots.count == 1 }
        XCTAssertNil(model.selectedSourceFolder)
        XCTAssertTrue(model.files.isEmpty)
        XCTAssertTrue(model.virtualFolders.isEmpty)
        XCTAssertEqual(model.selectedDestinationFolder, url("out/dest1"), "残っているコピー先はそのまま")

        try FileManager.default.moveItem(at: url("ejected"), to: url("cardA"))
        roots.value = [folder("cardA"), folder("out")]
        await model.loadRootFolders()
        XCTAssertEqual(model.selectedSourceFolder, url("cardA"), "つなぎ直したら前回のコピー元に戻る")
    }

    /// 閉じたウインドウは、前面に戻るまでディスクの抜き差しで読み直さない。
    func testClosedWindowWaitsUntilReopenedToReadNewDevices() async throws {
        let roots = RootsBox([folder("out")])
        let model = makeModel(roots)
        await model.loadRootFolders()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        model.setWindow(window)
        roots.value = [folder("cardA"), folder("out")]
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.sourceTree.roots.count, 1)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await waitUntil("前面に戻ったら読み直す") { model.sourceTree.roots.count == 2 }
    }

    /// 既存の確認中にコピー元を変えたら、確認をやめて新しい一覧をすぐ使える。
    func testChangingSourceCancelsTheExistingFileCheck() async throws {
        let model = makeModel(RootsBox([]))
        model.selectedSourceFolder = url("cardA")
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("読み終わる") { !model.isLoading }
        model.unselectExistingFiles()
        model.selectedSourceFolder = url("cardB")
        try await waitUntil("新しいコピー元が読まれる") { !model.isLoading && model.files.map(\.name) == ["b1.jpg"] }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(model.statusMessage.hasPrefix("Deselected"))
    }

    /// 読み込み中・予定を作っている間に選び直しても、最後に選んだコピー元の一覧と予定になる。
    func testChangingSourceWhileBusyLoadsTheNewSource() async throws {
        let model = makeModel(RootsBox([]))
        model.selectedDestinationFolder = url("out/dest1")
        model.selectedSourceFolder = url("cardA")
        XCTAssertTrue(model.isLoading)
        model.selectedSourceFolder = url("cardB")
        try await waitUntil("新しいコピー元が読まれる") { !model.isLoading }
        XCTAssertEqual(model.files.map(\.name), ["b1.jpg"])
        XCTAssertEqual(model.virtualFolderFileMapping.values.reduce(into: Set()) { $0.formUnion($1) },
                       Set(model.files.map(\.id)))
    }

    func testChangingDestinationReusesTheMetadataAlreadyRead() async throws {
        let model = makeModel(RootsBox([]))
        model.selectedSourceFolder = url("cardA")
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("予定ができる") { !model.isLoading && !model.virtualFolders.isEmpty }
        let read = try XCTUnwrap(model.sourceRead).task

        model.selectedDestinationFolder = url("out/dest2")
        model.selectedCatalog = nil
        try await waitUntil("新しいコピー先の予定ができる") { !model.isLoading }
        XCTAssertEqual(plannedParents(model), [url("out/dest2").path])
        XCTAssertEqual(model.sourceRead?.task, read, "コピー先を変えただけでは読み直さない")
        XCTAssertEqual(model.files.count, 2)
    }

    func testOptionChangedBackWhileBuildingKeepsTheCurrentPreview() async throws {
        let model = makeModel(RootsBox([]))
        model.selectedSourceFolder = url("cardA")
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("予定ができる") { !model.isLoading && !model.virtualFolders.isEmpty }
        let shown = model.virtualFolders
        model.dateFormat = "yyyy"
        model.updatePreview()
        model.dateFormat = "yyyy-MM-dd"
        model.updatePreview()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.virtualFolders.map(\.url), shown.map(\.url), "取り消した予定が後から上書きしない")

        model.selectedDestinationFolder = nil
        XCTAssertTrue(model.virtualFolders.isEmpty)
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("外して選び直しても出る") { model.virtualFolders.map(\.url) == shown.map(\.url) }
    }

    /// コピー先やその上のフォルダを閉じたあとでも、予定のフォルダが行として見える。
    func testPlannedFoldersAreShownEvenWhenTheDestinationWasClosed() async throws {
        let roots = RootsBox([folder("out")])
        let model = makeModel(roots)
        let host = NSHostingView(rootView: FolderTreeOutlineView(
            model: model.destinationTree, actions: FolderTreeActions(open: { _ in }), isInSidebar: false)
            .frame(width: 320, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        addTeardownBlock { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> FolderOutlineView? {
            (view as? FolderOutlineView) ?? view.subviews.lazy.compactMap(find).first
        }
        let outline = try XCTUnwrap(find(host))
        func node(_ name: String) -> FolderNode? {
            (0..<outline.numberOfRows).lazy.compactMap { outline.item(atRow: $0) as? FolderNode }
                .first { !$0.isPlaceholder && $0.name == name }
        }
        func plannedIsVisible() -> Bool {
            guard let planned = model.virtualFolders.first else { return false }
            return node(planned.name) != nil
        }

        await model.loadRootFolders()
        model.selectedDestinationFolder = url("out/dest1")
        _ = await model.destinationTree.reveal(url("out/dest1"), expandingTarget: true).value
        try await waitUntil("コピー先が開く") { node("old") != nil }

        // 上のフォルダごと閉じている間に予定ができる。
        outline.collapseItem(try XCTUnwrap(node("out")))
        model.selectedSourceFolder = url("cardA")
        try await waitUntil("上のフォルダを開いて見せる") { plannedIsVisible() }

        // 閉じてから同じコピー先を押し直す（予定は変わらない）。
        outline.collapseItem(try XCTUnwrap(node("dest1")))
        XCTAssertFalse(plannedIsVisible())
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("押し直すと開く") { plannedIsVisible() }

        // コピー先のフォルダが一度消えて作り直された（ノードが新しくなる）。
        try FileManager.default.moveItem(at: url("out/dest1"), to: url("moved"))
        let out = try XCTUnwrap(node("out"))
        await model.destinationTree.load(out).value
        XCTAssertNil(node("dest1"))
        try FileManager.default.moveItem(at: url("moved"), to: url("out/dest1"))
        await model.destinationTree.load(out).value
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("作り直されたフォルダでも開く") { plannedIsVisible() }
        XCTAssertTrue(model.destinationTree.selectedNode === node("dest1"))
    }

    func testStatusShowsCopyProgressWhileCopying() async throws {
        let model = makeModel(RootsBox([]))
        model.selectedSourceFolder = url("cardA")
        model.selectedDestinationFolder = url("out/dest1")
        try await waitUntil("予定ができる") { !model.isLoading && !model.virtualFolders.isEmpty }
        var messages: [String] = []
        let observation = model.$statusMessage.sink { messages.append($0) }
        defer { observation.cancel() }
        model.performCopy()
        try await waitUntil("コピーが終わる") { !model.isCopying }
        XCTAssertEqual(messages.suffix(3), [
            "Copying 0 of 2...", "Copying 2 of 2...", "Copy complete. 2 files copied.",
        ])
    }
}
