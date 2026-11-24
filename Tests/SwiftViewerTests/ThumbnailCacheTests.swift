import XCTest
@testable import SwiftViewerCore

final class ThumbnailCacheTests: XCTestCase {
    private var directory: URL!
    private var cache: ThumbnailCacheService!

    override func setUpWithError() throws {
        directory = try makeTemporaryCatalogTestDirectory()
        cache = ThumbnailCacheService(directory: directory)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testMemoryCache() throws {
        let id = UUID()
        let image = try XCTUnwrap(NSImage(data: makeTestJPEG(cameraMake: "Canon")))
        XCTAssertTrue(cache.saveThumbnail(image: image, for: id))
        XCTAssertNotNil(cache.loadFromMemory(for: id), "Should be in memory cache")

        cache.updateCacheDirectory(to: directory)
        XCTAssertNil(cache.loadFromMemory(for: id))
        XCTAssertNotNil(cache.loadThumbnail(for: id), "Should be on disk")
    }

    func testDeletion() throws {
        let id = UUID()
        let image = try XCTUnwrap(NSImage(data: makeTestJPEG(cameraMake: "Canon")))
        XCTAssertTrue(cache.saveThumbnail(image: image, for: id))
        cache.deleteThumbnail(for: id)

        XCTAssertNil(cache.loadFromMemory(for: id))
        XCTAssertFalse(cache.hasThumbnail(for: id))
    }
}
