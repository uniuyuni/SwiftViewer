import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

/// レビューで見つかった画像読み込みの不具合の回帰テスト。
@MainActor
final class ImageReviewFixTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-fix-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func jpeg(width: Int = 64, height: Int = 48, gray: CGFloat = 0.5,
                      embedThumbnail: Bool = false) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImageDestinationEmbedThumbnail: embedThumbnail] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testOutOfRangeNumbersDoNotTrap() {
        for value in [1e30, -1e30, .nan, .infinity] {
            XCTAssertNil(ExifReader.shared.parseISO(value))
        }
    }

    func testMalformedRatingFromExifToolIsIgnored() throws {
        let tool = try XCTUnwrap(ExifToolWriter.toolPath(), "exiftool がありません")
        let url = directory.appendingPathComponent("rating.jpg")
        try jpeg().write(to: url)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-q", "-n", "-overwrite_original", "-XMP-xmp:Rating=1e30", url.path]
        try process.run()
        process.waitUntilExit()
        let metadata = try XCTUnwrap(ExifReader.shared.readExifUsingExifTool(from: url))
        XCTAssertNotNil(metadata.rawProps?["Rating"])
        XCTAssertNil(metadata.rating)
    }

    func testExifDateIsGregorian() throws {
        let date = try XCTUnwrap(ExifReader.shared.parseDate("2024:05:01 12:00:00"))
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .hour], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.hour], [2024, 5, 12])
    }

    func testThumbnailPixelSizeFollowsBackingScale() {
        XCTAssertEqual(ThumbnailGenerator.visibleThumbnailSize(for: 100, scale: 1).width, 128)
        XCTAssertEqual(ThumbnailGenerator.visibleThumbnailSize(for: 100, scale: 2).width, 256)
    }

    func testBinaryScanIsNotCutAtTheInnerThumbnailEnd() throws {
        let whole = try jpeg(width: 640, height: 480, embedThumbnail: true)
        let file = Data(count: 100) + Data([0xFF, 0xD8, 0x00]) + whole + Data(count: 100)
        XCTAssertEqual(EmbeddedPreviewExtractor.shared.largestJPEG(in: file), whole)
    }

    func testToolIsTerminatedOnTimeout() {
        let start = Date()
        XCTAssertNil(EmbeddedPreviewExtractor.shared.runTool(["30"], executable: "/bin/sleep", timeout: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testAdobeRGBPreviewWithoutProfileIsTagged() throws {
        // ExifIFD に ColorSpace=0xFFFF、InteropIFD に "R03" を持つ EXIF。
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16) }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: [UInt8]) -> [UInt8] {
            le16(tag) + le16(type) + le32(count) + value
        }
        func tiff(interop: String) -> [UInt8] {
            var bytes: [UInt8] = [0x49, 0x49] + le16(42) + le32(8)
            bytes += le16(1) + entry(0x8769, 4, 1, le32(26)) + le32(0)
            bytes += le16(2) + entry(0xA001, 3, 1, le16(0xFFFF) + le16(0))
            bytes += entry(0xA005, 4, 1, le32(56)) + le32(0)
            bytes += le16(1) + entry(1, 2, 4, Array(interop.utf8) + [0]) + le32(0)
            return bytes
        }
        var plain = try jpeg()
        // ImageIO が付けた APP1 の前に、テスト用の EXIF を置き換えて入れる。
        func withExif(_ tiff: [UInt8]) -> Data {
            var app1: [UInt8] = [0xFF, 0xE1, 0, UInt8(tiff.count + 8)]
            app1 += Array("Exif".utf8) + [0, 0] + tiff
            return plain.prefix(2) + Data(app1) + plain.dropFirst(2)
        }
        while plain.count > 6, plain[2] == 0xFF, (0xE0...0xEF).contains(plain[3]) {
            let length = Int(plain[4]) << 8 | Int(plain[5])
            plain = Data(plain.prefix(2) + plain.dropFirst(4 + length))
        }
        func profile(_ data: Data) throws -> Data? {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)).colorSpace?.copyICCData() as Data?
        }
        let adobe = CGColorSpace(name: CGColorSpace.adobeRGB1998)?.copyICCData() as Data?

        let tagged = RawEmbeddedJPEG.taggingAdobeRGB(withExif(tiff(interop: "R03")), rawURL: nil)
        XCTAssertEqual(try profile(tagged), adobe)
        // 2 回目はプロファイルがあるので何もしない。
        XCTAssertEqual(RawEmbeddedJPEG.taggingAdobeRGB(tagged, rawURL: nil), tagged)
        let srgb = withExif(tiff(interop: "R98"))
        XCTAssertEqual(RawEmbeddedJPEG.taggingAdobeRGB(srgb, rawURL: nil), srgb)

        // JPEG に指定がないときは RAW（TIFF）の EXIF を見る。
        let raw = directory.appendingPathComponent("a.arw")
        try Data(tiff(interop: "R03")).write(to: raw)
        XCTAssertEqual(try profile(RawEmbeddedJPEG.taggingAdobeRGB(plain, rawURL: raw)), adobe)
    }

    func testThumbnailFollowsExternalEditAndCanBeDropped() async throws {
        let url = directory.appendingPathComponent("photo.jpg")
        try jpeg(gray: 0).write(to: url)
        let generator = ThumbnailGenerator.shared
        let original = generator.diskCache
        generator.diskCache = ThumbnailDiskCache(directory: directory.appendingPathComponent("cache"))
        defer { generator.diskCache = original }
        let cacheDirectory = generator.diskCache.directory.path
        let size = CGSize(width: 64, height: 64)
        let revision = Date(timeIntervalSince1970: 1)

        let first = await generator.generateThumbnail(for: url, size: size, priority: .selected, revision: revision)
        XCTAssertNotNil(first)
        generator.diskCache.waitForPendingWrites()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory), [],
                       "詳細表示は非可逆のディスクキャッシュに書かない")

        ImageCacheService.shared.clearCache()
        let dark = await generator.generateThumbnail(for: url, size: size, revision: revision)
        try jpeg(width: 32, height: 24, gray: 1).write(to: url)
        let edited = await generator.generateThumbnail(for: url, size: size, revision: revision)
        XCTAssertEqual(dark?.size.width, 64)
        XCTAssertEqual(edited?.size.width, 32, "カタログの更新日時が同じでも、外部の編集に追従する")

        generator.diskCache.waitForPendingWrites()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory).count, 2)
        generator.removeCachedImages(for: [url])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory), [])
        let again = await generator.generateThumbnail(for: url, size: size, revision: revision)
        XCTAssertNotNil(again)
        XCTAssertFalse(again === edited, "メモリキャッシュからも消える")
        generator.diskCache.waitForPendingWrites()
    }

    func testRawDevelopmentKeepsDepthAndWideGamut() throws {
        let url = directory.appendingPathComponent("large.jpg")
        try jpeg(width: 2100, height: 16).write(to: url)
        let image = try XCTUnwrap(RawImageLoader.loadRaw(url: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(image.bitsPerComponent, 16)
        XCTAssertTrue(image.bitmapInfo.contains(.floatComponents))
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.extendedDisplayP3)
        XCTAssertEqual(ImageCacheService.cost(of: NSImage(cgImage: image, size: .zero)), image.bytesPerRow * image.height)
    }

    func testVideoThumbnailComesFromTheFirstFrame() async throws {
        let url = directory.appendingPathComponent("clip.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32ARGB, nil, &buffer)
        XCTAssertTrue(adaptor.append(try XCTUnwrap(buffer), withPresentationTime: .zero))
        input.markAsFinished()
        await writer.finishWriting()

        let image = await ThumbnailGenerator.shared.generateThumbnail(for: url, size: CGSize(width: 128, height: 128))
        XCTAssertEqual(image?.size, CGSize(width: 128, height: 96))
    }
}
