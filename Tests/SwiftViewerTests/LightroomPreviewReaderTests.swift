import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

final class LightroomPreviewReaderTests: XCTestCase {
    private let uuid = "01012345-6789-4ABC-8DEF-0123456789AB"
    private let digest = "0123456789abcdef0123456789abcdef"

    func testReadsLargestAvailableLevelAndOrientation() throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try makeCache(in: directory)
        try jpeg(width: 96, height: 64).write(to: fixture.shard.appendingPathComponent("\(uuid)-\(digest)_96"))
        try jpeg(width: 240, height: 160).write(to: fixture.shard.appendingPathComponent("\(uuid)-\(digest)_240"))
        try Data("破損したプレビュー".utf8)
            .write(to: fixture.shard.appendingPathComponent("\(uuid)-\(digest)_480"))

        let reader = try XCTUnwrap(LightroomPreviewReader(catalogURL: fixture.catalog))
        let preview = try XCTUnwrap(reader.preview(for: 73))
        XCTAssertEqual(preview.pixelWidth, 240)
        XCTAssertEqual(preview.pixelHeight, 160)
        XCTAssertEqual(preview.orientation, .left)
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(preview.source, 0, nil))
        XCTAssertNil(reader.preview(for: 74))
    }

    func testReadsLegacyPyramidWithoutItsLevelsIndex() throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try makeCache(in: directory, withLevels: false)
        let pyramid = chunk(Data("header".utf8), padding: 3)
            + chunk(try jpeg(width: 96, height: 64), padding: 7)
            + chunk(try jpeg(width: 256, height: 176), padding: 3)
        try pyramid.write(to: fixture.shard.appendingPathComponent("\(uuid)-\(digest).lrprev"))

        let reader = try XCTUnwrap(LightroomPreviewReader(catalogURL: fixture.catalog))
        let preview = try XCTUnwrap(reader.preview(for: 73))
        XCTAssertEqual(preview.longEdge, 256)
        XCTAssertEqual(preview.orientation, .left)
    }

    private func makeCache(in directory: URL, withLevels: Bool = true) throws -> (catalog: URL, shard: URL) {
        let catalog = directory.appendingPathComponent("Photos.lrcat")
        let cache = directory.appendingPathComponent("Photos Previews.lrdata")
        let shard = cache.appendingPathComponent("0/0101")
        try FileManager.default.createDirectory(at: shard, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        guard sqlite3_open(cache.appendingPathComponent("previews.db").path, &handle) == SQLITE_OK,
              let handle else {
            throw NSError(domain: "LightroomPreviewReaderTests", code: 1)
        }
        defer { sqlite3_close(handle) }
        let sql = """
        CREATE TABLE ImageCacheEntry (imageId, uuid, digest, orientation);
        INSERT INTO ImageCacheEntry VALUES (73, '\(uuid)', '\(digest)', 'DA');
        CREATE TABLE Pyramid (uuid, digest, colorProfile);
        INSERT INTO Pyramid VALUES ('\(uuid)', '\(digest)', 'AdobeRGB');
        """
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        if withLevels {
            XCTAssertEqual(sqlite3_exec(handle, """
                CREATE TABLE PyramidLevel (uuid, digest, longDimension);
                INSERT INTO PyramidLevel VALUES
                    ('\(uuid)', '\(digest)', 96), ('\(uuid)', '\(digest)', 240), ('\(uuid)', '\(digest)', 480);
                """, nil, nil, nil), SQLITE_OK)
        }
        return (catalog, shard)
    }

    private func jpeg(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let data = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        return data as Data
    }

    private func chunk(_ payload: Data, padding: Int) -> Data {
        var data = Data("AgHg".utf8) + Data([0, 32, 0, 0])
        for value in [UInt64(payload.count), UInt64(padding)] {
            var bigEndian = value.bigEndian
            withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
        }
        data.append(Data(repeating: 0, count: 8))
        data.append(payload)
        data.append(Data(repeating: 0, count: padding))
        return data
    }
}
