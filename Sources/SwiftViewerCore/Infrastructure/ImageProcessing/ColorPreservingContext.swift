import CoreGraphics

/// 回転・縮小などの再描画で、元画像の色空間（ICC）と階調を保つための描画先を作る。
///
/// - RGB の色空間はそのまま引き継ぐ（Display P3 / Adobe RGB / ProPhoto / PQ / HLG など）。
///   色空間がない、または RGB 以外の場合は sRGB とみなす。
/// - ビット深度は元画像に合わせる。浮動小数点や拡張レンジ（HDR）は浮動小数点、
///   8ビット超の整数は16ビット整数、それ以外は8ビットで描画する。
enum ColorPreservingContext {
    static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// 描画先に使う色空間。
    static func colorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb { return space }
        return sRGB
    }

    /// `image` の色空間とビット深度に合わせた空のビットマップコンテキストを作る。
    static func make(like image: CGImage, width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        let space = colorSpace(for: image)
        let alpha: CGImageAlphaInfo
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: alpha = .noneSkipLast
        default: alpha = .premultipliedLast
        }

        for format in formats(for: image, space: space) {
            if let context = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: format.bitsPerComponent, bytesPerRow: 0, space: space,
                bitmapInfo: alpha.rawValue | format.bitmapInfo) {
                return context
            }
        }
        // 最後の手段：sRGB 8ビット（Core Graphics が非対応の色空間など）。階調・色域が落ちるので記録を残す。
        Logger.shared.log(
            "ColorPreservingContext: falling back to 8-bit sRGB for \(space.name.map { $0 as String } ?? "unnamed space"), "
                + "\(image.bitsPerComponent)-bit source")
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: 0, space: sRGB, bitmapInfo: alpha.rawValue)
    }

    private struct Format {
        let bitsPerComponent: Int
        let bitmapInfo: UInt32
    }

    private static let float16 = Format(
        bitsPerComponent: 16,
        bitmapInfo: CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
    private static let float32 = Format(
        bitsPerComponent: 32,
        bitmapInfo: CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    private static let int16 = Format(bitsPerComponent: 16, bitmapInfo: 0)
    private static let int8 = Format(bitsPerComponent: 8, bitmapInfo: 0)

    /// 優先順の候補。元より低い深度へは、上位の候補が作れない場合にだけ下がる。
    private static func formats(for image: CGImage, space: CGColorSpace) -> [Format] {
        let isFloat = image.bitmapInfo.contains(.floatComponents)
        let extended = CGColorSpaceUsesExtendedRange(space)
        if isFloat || extended {
            return image.bitsPerComponent >= 32 ? [float32, float16] : [float16, float32]
        }
        if image.bitsPerComponent > 8 {
            return [int16, float16]
        }
        return [int8]
    }
}

extension ColorPreservingContext {
    /// EXIF の向き（1〜8、反転を含む）を画素に適用する。色空間とビット深度は元の画像のまま。
    /// 向きが 1 または不明なら nil を返す（呼び出し側で元の画像を使う）。
    static func applyOrientation(_ image: CGImage, orientation: Int) -> CGImage? {
        let degrees: CGFloat
        let mirrored: Bool
        switch orientation {
        case 2: degrees = 0; mirrored = true
        case 3: degrees = 180; mirrored = false
        case 4: degrees = 180; mirrored = true
        case 5: degrees = 90; mirrored = true
        case 6: degrees = 90; mirrored = false
        case 7: degrees = -90; mirrored = true
        case 8: degrees = -90; mirrored = false
        default: return nil
        }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let swapsAxes = abs(degrees) == 90
        // 縦横は入れ替えだけで決める（浮動小数点の外接矩形だと 1px 広がることがある）。
        let newWidth = swapsAxes ? height : width
        let newHeight = swapsAxes ? width : height
        guard let context = make(like: image, width: Int(newWidth), height: Int(newHeight)) else { return nil }
        context.interpolationQuality = .high
        // 回転してから左右反転する（5: 90° 右回転＋反転 = 転置、7: 90° 左回転＋反転）。
        context.translateBy(x: newWidth / 2, y: newHeight / 2)
        if mirrored { context.scaleBy(x: -1, y: 1) }
        context.rotate(by: -degrees * .pi / 180)
        context.translateBy(x: -width / 2, y: -height / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
