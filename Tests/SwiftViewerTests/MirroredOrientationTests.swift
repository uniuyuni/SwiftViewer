import CoreGraphics
import XCTest

@testable import SwiftViewerCore

/// 反転を含む EXIF の向き（2・4・5・7）を、画素の位置で確かめる。
final class MirroredOrientationTests: XCTestCase {
    /// 幅 3・高さ 2 の画像。画素の赤の値に、行と列の番号（10×行＋列）を入れる。
    private func makeImage() throws -> CGImage {
        let width = 3, height = 2
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for col in 0..<width { pixels[(row * width + col) * 4] = UInt8(10 * row + col) }
        }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// 上の行から順に、各画素の値（10×元の行＋元の列）を読む。
    private func grid(_ image: CGImage) throws -> [[Int]] {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).map { row in
            (0..<image.width).map { col in Int(data[(row * image.width + col) * 4]) }
        }
    }

    func testMirroredOrientationsPlacePixelsAsExifDefines() throws {
        let source = try makeImage()
        XCTAssertEqual(try grid(source), [[0, 1, 2], [10, 11, 12]])
        let cases: [(Int, [[Int]])] = [
            (2, [[2, 1, 0], [12, 11, 10]]),  // 左右反転
            (4, [[10, 11, 12], [0, 1, 2]]),  // 上下反転
            (5, [[0, 10], [1, 11], [2, 12]]),  // 転置
            (7, [[12, 2], [11, 1], [10, 0]]),  // 反転した転置
            (6, [[10, 0], [11, 1], [12, 2]]),  // 右 90°
            (8, [[2, 12], [1, 11], [0, 10]]),  // 左 90°
        ]
        for (orientation, expected) in cases {
            let result = try XCTUnwrap(ColorPreservingContext.applyOrientation(source, orientation: orientation))
            XCTAssertEqual(try grid(result), expected, "向き \(orientation)")
        }
    }
}
