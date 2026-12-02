import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

/// 回転・縮小の再描画で、埋め込み ICC・ビット深度・画素値が保たれることを確かめる。
final class ColorPreservingTransformTests: XCTestCase {
    private static let wideSpaces: [CFString] = [
        CGColorSpace.adobeRGB1998, CGColorSpace.displayP3, CGColorSpace.rommrgb
    ]

    // MARK: - 回転（RAF の向き補正・RAW プレビューの回転）

    func testRotationKeepsEmbeddedProfileDepthAndPixelValues() throws {
        for name in Self.wideSpaces {
            for depth in [8, 16] {
                let source = try embeddedTIFF(gradient(width: 6, height: 4, space: name, depth: depth))
                let label = "\(name) \(depth)bit"
                XCTAssertEqual(source.bitsPerComponent, depth, label)

                for orientation in [3, 6, 8] {
                    let extractor = EmbeddedPreviewExtractor.shared
                        .fixOrientation(of: wrap(source), orientation: orientation)
                    let generator = try XCTUnwrap(
                        ThumbnailGenerator.shared.rotate(image: wrap(source), orientation: orientation))
                    for (path, image) in [("extractor", extractor), ("generator", generator)] {
                        let rotated = try cgImage(image)
                        let context = "\(label) orientation \(orientation) \(path)"
                        assertSameColorSpace(rotated, source, context)
                        XCTAssertEqual(rotated.bitsPerComponent, depth, context)
                        if orientation == 3 {
                            XCTAssertEqual([rotated.width, rotated.height], [6, 4], context)
                        } else {
                            XCTAssertEqual([rotated.width, rotated.height], [4, 6], context)
                        }
                        // 回転は画素の並べ替えだけなので、値の集合は一致する。
                        assertEqual(sortedPixels(rotated), sortedPixels(source),
                                    tolerance: tolerance(depth), context)
                    }
                }
            }
        }
    }

    // MARK: - 縮小（一覧・カタログ用プレビュー、埋め込みプレビューの縮小）

    func testScalingKeepsEmbeddedProfileDepthAndPixelValues() throws {
        // sRGB の外側にある色（各色空間の純色の緑）を含む一様画像。
        for name in Self.wideSpaces {
            for depth in [8, 16] {
                let source = try embeddedTIFF(uniform(width: 64, height: 48, space: name, depth: depth,
                                                      rgb: [0.0, 1.0, 0.25]))
                let label = "\(name) \(depth)bit"
                let expected = pixels(source)[0..<3].map { $0 }

                let catalog = try XCTUnwrap(ThumbnailGenerator.scaled(source, to: 16), label)
                let thumbnail = try cgImage(XCTUnwrap(
                    ThumbnailGenerator.shared.resize(image: wrap(source), to: CGSize(width: 16, height: 16)),
                    label))
                for (path, scaled) in [("scaled", catalog), ("resize", thumbnail)] {
                    let context = "\(label) \(path)"
                    XCTAssertEqual(max(scaled.width, scaled.height), 16, context)
                    assertSameColorSpace(scaled, source, context)
                    XCTAssertEqual(scaled.bitsPerComponent, depth, context)
                    let values = pixels(scaled)
                    for index in stride(from: 0, to: values.count, by: 4) {
                        assertEqual(Array(values[index..<index + 3]), expected,
                                    tolerance: tolerance(depth), context)
                    }
                }
            }
        }
    }

    // MARK: - HDR・色空間なし

    func testHDRSourcesKeepTransferFunctionAndHighlights() throws {
        // 拡張レンジ（1.0 超）の浮動小数点画像
        let extended = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let bright = try uniform(width: 32, height: 32, space: CGColorSpace.extendedLinearDisplayP3,
                                 depth: 16, float: true, rgb: [3.0, 1.5, 0.25])
        let rotated = try cgImage(EmbeddedPreviewExtractor.shared.fixOrientation(of: wrap(bright), orientation: 6))
        let scaled = try XCTUnwrap(ThumbnailGenerator.scaled(bright, to: 8))
        for (path, image) in [("rotate", rotated), ("scale", scaled)] {
            XCTAssertEqual(image.colorSpace?.name, extended.name, path)
            XCTAssertTrue(image.bitmapInfo.contains(.floatComponents), path)
            XCTAssertEqual(image.bitsPerComponent, 16, path)
            assertEqual(Array(pixels(image)[0..<3]), [3.0, 1.5, 0.25], tolerance: 0.01, path)
        }

        // PQ の16ビット画像は PQ のまま
        let pq = try uniform(width: 32, height: 32, space: CGColorSpace.itur_2100_PQ, depth: 16,
                             rgb: [0.75, 0.5, 0.25])
        let pqScaled = try XCTUnwrap(ThumbnailGenerator.scaled(pq, to: 8))
        let pqRotated = try cgImage(EmbeddedPreviewExtractor.shared.fixOrientation(of: wrap(pq), orientation: 8))
        for (path, image) in [("scale", pqScaled), ("rotate", pqRotated)] {
            XCTAssertEqual(image.colorSpace?.name, CGColorSpace.itur_2100_PQ, path)
            XCTAssertGreaterThanOrEqual(image.bitsPerComponent, 16, path)
            assertEqual(Array(pixels(image)[0..<3]), Array(pixels(pq)[0..<3]), tolerance: tolerance(16), path)
        }
    }

    func testSourceWithoutRGBProfileIsTreatedAsSRGB() throws {
        let gray = try XCTUnwrap(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let image = try XCTUnwrap(context.makeImage())

        let rotated = try cgImage(EmbeddedPreviewExtractor.shared.fixOrientation(of: wrap(image), orientation: 6))
        XCTAssertEqual(rotated.colorSpace?.name, CGColorSpace.sRGB)
        XCTAssertEqual(ColorPreservingContext.colorSpace(for: image).name, CGColorSpace.sRGB)
    }

    // MARK: - 一覧のサムネイル保持（CGImage）

    func testThumbnailDisplayImageKeepsProfileDepthAndPixels() throws {
        for name in Self.wideSpaces {
            for depth in [8, 16] {
                let source = try embeddedTIFF(gradient(width: 6, height: 4, space: name, depth: depth))
                let label = "\(name) \(depth)bit"
                // 生成済みサムネイル（CGImage を包んだ NSImage）
                let wrapped = try XCTUnwrap(AsyncThumbnailView.displayImage(from: wrap(source)), label)
                // ファイルから直接読んだ NSImage（フォールバック経路）
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tiff")
                defer { try? FileManager.default.removeItem(at: url) }
                try tiffData(source).write(to: url)
                let loaded = try XCTUnwrap(NSImage(contentsOf: url))
                let fromFile = try XCTUnwrap(AsyncThumbnailView.displayImage(from: loaded), label)
                for (path, image) in [("wrapped", wrapped), ("file", fromFile)] {
                    let context = "\(label) \(path)"
                    assertSameColorSpace(image, source, context)
                    XCTAssertEqual(image.bitsPerComponent, depth, context)
                    assertEqual(pixels(image), pixels(source), tolerance: tolerance(depth), context)
                }
            }
        }
    }

    // MARK: - 補助

    private func tiffData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func tolerance(_ depth: Int) -> Float {
        depth > 8 ? 2.0 / 65535.0 : 0.6 / 255.0
    }

    private func wrap(_ image: CGImage) -> NSImage {
        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private func cgImage(_ image: NSImage) throws -> CGImage {
        try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    private func makeContext(width: Int, height: Int, space name: CFString, depth: Int,
                             float: Bool = false) throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: name))
        var info = CGImageAlphaInfo.noneSkipLast.rawValue
        if float { info |= CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue }
        return try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: depth,
                                       bytesPerRow: 0, space: space, bitmapInfo: info))
    }

    private func gradient(width: Int, height: Int, space: CFString, depth: Int) throws -> CGImage {
        let context = try makeContext(width: width, height: height, space: space, depth: depth)
        let colorSpace = try XCTUnwrap(context.colorSpace)
        for y in 0..<height {
            for x in 0..<width {
                let components: [CGFloat] = [CGFloat(x) / CGFloat(width - 1), CGFloat(y) / CGFloat(height - 1),
                                             CGFloat(x + y) / CGFloat(width + height), 1]
                context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: components)))
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func uniform(width: Int, height: Int, space: CFString, depth: Int, float: Bool = false,
                         rgb: [CGFloat]) throws -> CGImage {
        let context = try makeContext(width: width, height: height, space: space, depth: depth, float: float)
        let colorSpace = try XCTUnwrap(context.colorSpace)
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: rgb + [1])))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    /// TIFF に ICC を埋め込んで保存し、Image I/O で読み戻す。
    private func embeddedTIFF(_ image: CGImage) throws -> CGImage {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.colorSpace?.copyICCData() as Data?, image.colorSpace?.copyICCData() as Data?,
                       "ICC が埋め込まれていない")
        return decoded
    }

    private func assertSameColorSpace(_ image: CGImage, _ source: CGImage, _ message: String,
                                      file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(image.colorSpace?.copyICCData(), message, file: file, line: line)
        XCTAssertEqual(image.colorSpace?.copyICCData() as Data?, source.colorSpace?.copyICCData() as Data?,
                       message, file: file, line: line)
    }

    /// 画像自身の色空間（変換なし）で 32ビット浮動小数点 RGBA に展開する。
    private func pixels(_ image: CGImage) -> [Float] {
        let space = image.colorSpace ?? ColorPreservingContext.sRGB
        var buffer = [Float](repeating: 0, count: image.width * image.height * 4)
        buffer.withUnsafeMutableBytes { raw in
            let context = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 32,
                bytesPerRow: image.width * 16, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.interpolationQuality = .none
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return buffer
    }

    private func sortedPixels(_ image: CGImage) -> [Float] {
        let values = pixels(image)
        let triples = stride(from: 0, to: values.count, by: 4).map { Array(values[$0..<$0 + 3]) }
        return triples.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 }
    }

    private func assertEqual(_ actual: [Float], _ expected: [Float], tolerance: Float, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, message, file: file, line: line)
        let worst = zip(actual, expected).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThanOrEqual(worst, tolerance, "\(message) 最大差 \(worst)", file: file, line: line)
    }
}
