import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

final class InspectorColorInformationTests: XCTestCase {
    func testEmbeddedDisplayP3ProfileAndExifDateAreRead() async throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(bitmap.makeImage())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString,
                                                                      1, nil))
        let properties = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeDigitized as String: "2024:01:02 03:04:05"
            ]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let information = await ExifReader.shared.readColorInformation(from: url)
        XCTAssertEqual(information.profile, "Display P3")
        XCTAssertEqual(information.space, "Display P3")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertNotNil(ExifReader.extractMetadata(from: source)?.dateTimeOriginal)
        if let exifTool = ExifReader.shared.readExifUsingExifTool(from: url) {
            XCTAssertEqual(exifTool.iccProfileName, "Display P3")
            XCTAssertNotNil(exifTool.dateTimeOriginal)
        }
    }

    func testUnavailableOriginalHasNoColorInformation() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jpg")
        let information = await ExifReader.shared.readColorInformation(from: url)
        XCTAssertNil(information.profile)
        XCTAssertNil(information.space)
    }

    func testTIFFDateIsUsedWhenExifDatesAreMissing() throws {
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tif")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString,
                                                                      1, nil))
        let properties = [
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFDateTime as String: "2020:05:06 07:08:09"]
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(bitmap.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let date = try XCTUnwrap(ExifReader.extractMetadata(from: source)?.dateTimeOriginal)
        XCTAssertEqual(Calendar.current.component(.year, from: date), 2020)
    }
}
