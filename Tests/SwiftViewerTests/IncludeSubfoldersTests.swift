import XCTest
@testable import SwiftViewerCore

/// 「下位フォルダの内容を含める」：一覧は切のとき直下だけ、入のとき下位も。
@MainActor
final class IncludeSubfoldersTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("IncludeSub-\(UUID().uuidString)")
        let deeper = folder.appendingPathComponent("sub/deeper")
        try FileManager.default.createDirectory(at: deeper, withIntermediateDirectories: true)
        for path in ["a.jpg", "sub/b.jpg", "sub/deeper/c.jpg"] {
            try Data(repeating: 1, count: 10).write(to: folder.appendingPathComponent(path))
        }
        try Data("x".utf8).write(to: folder.appendingPathComponent("sub/note.txt"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removeObject(forKey: "includeSubfolders")
    }

    func testRecursiveListingIncludesNestedFilesWithDatesAndSizes() throws {
        let direct = try FileSystemService.shared.getFiles(in: folder, recursive: false, fetchMetadata: false)
        XCTAssertEqual(direct.map(\.name), ["a.jpg"])

        let nested = try FileSystemService.shared.getFiles(in: folder, recursive: true, fetchMetadata: false)
        XCTAssertEqual(Set(nested.map(\.name)), ["a.jpg", "b.jpg", "c.jpg"], "画像だけ、下位も")
        for item in nested {
            XCTAssertNotNil(item.creationDate, item.name)
            XCTAssertNotNil(item.modificationDate, item.name)
            XCTAssertEqual(item.fileSize, 10, item.name)
        }
    }

    /// フォルダツリーの「(下位込みの件数)」：一覧と同じ数え方（画像・動画だけ、下位も）。たどる上限で止まる。
    func testRecursiveFileCountMatchesRecursiveListingAndStopsAtLimit() {
        let full = FileSystemService.shared.getRecursiveFileCount(at: folder)
        XCTAssertEqual(full.count, 3)
        XCTAssertTrue(full.isComplete)
        XCTAssertFalse(FileSystemService.shared.getRecursiveFileCount(at: folder, entryLimit: 2).isComplete)
    }

    func testViewModelListsSubfoldersOnlyWhenOptionIsOn() async throws {
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        let item = FileItem(url: folder, isDirectory: true)
        model.currentFolder = item

        model.loadFiles(in: item)
        try await waitUntil { model.fileItems.count == 1 }

        // 今のフォルダが無いうちに切り替える（あれば openFolder で開き直すが、それは UserDefaults を書くので避ける）。
        model.currentFolder = nil
        model.includeSubfolders = true
        model.currentFolder = item
        model.loadFiles(in: item)
        try await waitUntil { model.fileItems.count == 3 }
        XCTAssertEqual(Set(model.fileItems.map(\.name)), ["a.jpg", "b.jpg", "c.jpg"])
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(5)
        while !condition() {
            if Date() > end { return XCTFail("条件が満たされなかった") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}
