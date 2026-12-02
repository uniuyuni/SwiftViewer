import CoreGraphics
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

    func testClearingMemoryKeepsTheOfflinePreview() throws {
        let id = UUID()
        let store = try XCTUnwrap(cache.offlinePreviews(createIfNeeded: true))
        try store.save(makeTestOfflinePreview(), for: id)
        let first = try XCTUnwrap(store.thumbnail(for: id, maxEdge: 24))
        XCTAssertTrue(first === store.thumbnail(for: id, maxEdge: 24))

        cache.clearCache()
        let reloaded = try XCTUnwrap(store.thumbnail(for: id, maxEdge: 24))
        XCTAssertFalse(first === reloaded)
        XCTAssertEqual(reloaded.size, first.size)
    }

    func testDeletionRemovesBothCachedThumbnailAndSavedPreview() throws {
        let id = UUID()
        let store = try XCTUnwrap(cache.offlinePreviews(createIfNeeded: true))
        try store.save(makeTestOfflinePreview(), for: id)
        XCTAssertNotNil(store.thumbnail(for: id, maxEdge: 24))

        cache.deleteThumbnail(for: id)
        XCTAssertNil(store.thumbnail(for: id, maxEdge: 24))
        XCTAssertFalse(store.contains(id))
    }
}

func makeTestOfflinePreview() throws -> CGImage {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    return try XCTUnwrap(context.makeImage())
}
