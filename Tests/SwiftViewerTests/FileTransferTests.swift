import XCTest

@testable import SwiftViewerCore

/// コピー・移動でデータを失わないことを確かめる。
final class FileTransferTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileTransferTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFile(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testCopyRefusesToOverwriteExistingFile() throws {
        let source = try makeFile("src/IMG_0001.JPG", "new")
        let existing = try makeFile("dest/IMG_0001.JPG", "keep me")

        XCTAssertThrowsError(try FileTransfer.copy(source, into: existing.deletingLastPathComponent())) {
            XCTAssertEqual($0 as? FileTransfer.TransferError, .destinationExists(existing))
        }
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep me")
    }

    func testMoveRefusesToOverwriteAndKeepsSource() throws {
        let source = try makeFile("src/IMG_0001.JPG", "new")
        let existing = try makeFile("dest/IMG_0001.JPG", "keep me")

        XCTAssertThrowsError(try FileTransfer.move(source, into: existing.deletingLastPathComponent()))
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep me")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "new")
    }

    func testCopyFolderRefusesToMergeIntoExistingFolder() throws {
        _ = try makeFile("src/Photos/a.jpg", "a")
        let existing = try makeFile("dest/Photos/a.jpg", "other a")

        XCTAssertThrowsError(
            try FileTransfer.copy(root.appendingPathComponent("src/Photos"), into: root.appendingPathComponent("dest")))
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "other a")
    }

    func testCopyFolderKeepsHiddenFilesAndExtendedAttributes() throws {
        let photo = try makeFile("src/Shoot/a.jpg", "a")
        _ = try makeFile("src/Shoot/.sidecar", "hidden")
        _ = try makeFile("src/Shoot/.meta/info", "nested hidden")
        try (photo as NSURL).setResourceValue(["Red", "仕事"], forKey: .tagNamesKey)

        var progress: [Double] = []
        let copied = try FileTransfer.copy(
            root.appendingPathComponent("src/Shoot"), into: root.appendingPathComponent("dest").creatingDirectory(),
            progress: { progress.append($0) })

        XCTAssertEqual(try String(contentsOf: copied.appendingPathComponent(".sidecar"), encoding: .utf8), "hidden")
        XCTAssertEqual(
            try String(contentsOf: copied.appendingPathComponent(".meta/info"), encoding: .utf8), "nested hidden")
        let tags = try copied.appendingPathComponent("a.jpg").resourceValues(forKeys: [.tagNamesKey]).tagNames
        XCTAssertEqual(Set(tags ?? []), ["Red", "仕事"])
        XCTAssertEqual(progress.last, 1)
        // 元は残っている（コピー）。
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.path))
    }

    func testCopyIntoMissingFolderFailsWithoutCreatingAnything() throws {
        _ = try makeFile("src/Shoot/a.jpg", "a")
        let missing = root.appendingPathComponent("missing")
        XCTAssertThrowsError(try FileTransfer.copy(root.appendingPathComponent("src/Shoot"), into: missing))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testMoveWithinVolumeMovesAndReturnsDestination() throws {
        let source = try makeFile("src/a.jpg", "a")
        let moved = try FileTransfer.move(source, into: root.appendingPathComponent("src2", isDirectory: true).creatingDirectory())

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "a")
    }

    func testIntoItselfUsesPathComponentsNotStringPrefix() throws {
        let photos = root.appendingPathComponent("Photos")
        XCTAssertTrue(FileTransfer.isSameOrInside(photos, of: photos))
        XCTAssertTrue(FileTransfer.isSameOrInside(photos.appendingPathComponent("2024"), of: photos))
        XCTAssertFalse(FileTransfer.isSameOrInside(root.appendingPathComponent("Photos2"), of: photos))
    }

    func testCopyFolderToSiblingWithSharedPrefixIsAllowed() throws {
        _ = try makeFile("Photos/a.jpg", "a")
        let sibling = try root.appendingPathComponent("Photos2", isDirectory: true).creatingDirectory()
        let copied = try FileTransfer.copy(root.appendingPathComponent("Photos"), into: sibling)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.appendingPathComponent("a.jpg").path))
    }
}

private extension URL {
    func creatingDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
        return self
    }
}
