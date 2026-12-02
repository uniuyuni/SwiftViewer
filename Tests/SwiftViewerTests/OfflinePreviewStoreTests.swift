import AppKit
import CoreGraphics
import XCTest
@testable import SwiftViewerCore

final class OfflinePreviewStoreTests: XCTestCase {
    func testStoreUsesOnePreviewForDetailAndThumbnailAndDoesNotCreateOnRead() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(OfflinePreviewStore(catalogDirectory: directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let store = try XCTUnwrap(OfflinePreviewStore(catalogDirectory: directory, createIfNeeded: true))
        let id = UUID()
        let cg = try image(width: 1600, height: 800, bits: 8, colorSpace: CGColorSpace.sRGB)
        XCTAssertFalse(store.contains(id))
        try store.save(cg, for: id)

        let reopened = try XCTUnwrap(OfflinePreviewStore(catalogDirectory: directory))
        XCTAssertTrue(reopened.contains(id))
        XCTAssertEqual(reopened.image(for: id)?.size, NSSize(width: 1024, height: 512))
        XCTAssertEqual(reopened.image(for: id, maxEdge: 256)?.size, NSSize(width: 256, height: 128))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["OfflinePreviews.sqlite"])

        reopened.delete(for: id)
        XCTAssertFalse(store.contains(id))
        XCTAssertNil(store.image(for: id))
    }

    func testUnsupportedDepthDoesNotReplaceAStoredImage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try XCTUnwrap(OfflinePreviewStore(catalogDirectory: directory, createIfNeeded: true))
        let id = UUID()
        try store.save(image(width: 120, height: 60, bits: 8, colorSpace: CGColorSpace.sRGB), for: id)
        let deepSDR = try image(width: 60, height: 120, bits: 16, colorSpace: CGColorSpace.sRGB)
        XCTAssertThrowsError(try store.save(deepSDR, for: id))
        XCTAssertEqual(store.image(for: id)?.size, NSSize(width: 120, height: 60))
    }

    func testPQIsStoredWithTenBitDepthAndPQTransfer() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("ISO HDR の保存には macOS 15 が必要です。") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try XCTUnwrap(OfflinePreviewStore(catalogDirectory: directory, createIfNeeded: true))
        let id = UUID()
        try store.save(image(width: 1024, height: 64, bits: 16, colorSpace: CGColorSpace.itur_2100_PQ), for: id)
        let image = try XCTUnwrap(store.image(for: id))
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertGreaterThanOrEqual(pixels.bitsPerComponent, 10)
        XCTAssertEqual(pixels.colorSpace?.name, CGColorSpace.itur_2100_PQ)

        let thumbnail = try XCTUnwrap(store.image(for: id, maxEdge: 256))
        let thumbnailPixels = try XCTUnwrap(thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(thumbnailPixels.width, 256)
        XCTAssertGreaterThanOrEqual(thumbnailPixels.bitsPerComponent, 10)
        XCTAssertEqual(thumbnailPixels.colorSpace?.name, CGColorSpace.itur_2100_PQ)
    }

    func testSDRPreviewRetainsDisplayP3() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try XCTUnwrap(OfflinePreviewStore(catalogDirectory: directory, createIfNeeded: true))
        let id = UUID()
        try store.save(image(width: 256, height: 64, bits: 8, colorSpace: CGColorSpace.displayP3), for: id)
        let image = try XCTUnwrap(store.image(for: id))
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(pixels.colorSpace?.name, CGColorSpace.displayP3)
    }

    private func image(width: Int, height: Int, bits: Int, colorSpace: CFString) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: colorSpace))
        let count = width * height * 4
        let data: Data
        if bits == 16 {
            var pixels = [UInt16](repeating: 65535, count: count)
            for index in 0..<(width * height) {
                let value = UInt16((index % width) * 65535 / (width - 1))
                for channel in 0..<3 { pixels[index * 4 + channel] = value }
            }
            data = pixels.withUnsafeBytes { Data($0) }
        } else {
            var pixels = [UInt8](repeating: 255, count: count)
            for index in 0..<(width * height) {
                let value = UInt8((index % width) * 255 / (width - 1))
                for channel in 0..<3 { pixels[index * 4 + channel] = value }
            }
            data = Data(pixels)
        }
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * 4,
            bytesPerRow: width * bits / 2, space: space,
            bitmapInfo: bits == 16 ? bitmap.union(.byteOrder16Little) : bitmap,
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}
