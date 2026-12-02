import XCTest

@testable import SwiftViewerCore

final class ExifToolWriterTests: XCTestCase {
    func testColorLabelSyncKeepsOtherFinderTags() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tags-\(UUID()).jpg")
        try Data("x".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try (url as NSURL).setResourceValue(["仕事", "Blue"], forKey: .tagNamesKey)

        ExifToolWriter.syncFinderColorTag(label: "red", for: [url])
        var tags = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
        XCTAssertEqual(Set(tags), ["仕事", "Red"], "色以外のタグは残し、色だけ差し替える")

        ExifToolWriter.syncFinderColorTag(label: "", for: [url])
        tags = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
        XCTAssertEqual(tags, ["仕事"])

        ExifToolWriter.syncFinderColorTag(label: nil, for: [url])
        tags = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
        XCTAssertEqual(tags, ["仕事"], "nil は変えない")
    }

    func testArgumentsOnlyTouchGivenFields() {
        XCTAssertEqual(ExifToolWriter.arguments(rating: nil, label: nil, isFavorite: nil, flagStatus: nil), [])
        let args = ExifToolWriter.arguments(rating: 3, label: "Green", isFavorite: nil, flagStatus: -1)
        XCTAssertTrue(args.contains("-Rating=3"))
        XCTAssertTrue(args.contains("-Photoshop:Urgency=4"))
        XCTAssertTrue(args.contains("-Subject+=Reject"))
        XCTAssertFalse(args.contains { $0.contains("Favorite") })
    }

    func testPathsAreSplitBelowArgumentLimit() {
        let urls = (0..<5000).map { URL(fileURLWithPath: "/Volumes/Photos/2024/long-folder-name/IMG_\($0).JPG") }
        let chunks = ExifToolWriter.chunked(urls)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.flatMap { $0 }, urls)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.reduce(0) { $0 + $1.path.utf8.count + 1 }, 96 * 1024)
        }
    }
}
