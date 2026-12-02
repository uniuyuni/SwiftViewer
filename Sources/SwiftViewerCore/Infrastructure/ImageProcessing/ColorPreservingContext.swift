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
        // 最後の手段：sRGB 8ビット（Core Graphics が非対応の色空間など）。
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
