import Accelerate
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum OfflinePreviewHEICEncoder {
    static let defaultMaxEdge = 1024
    private static let minimumSSIM: Float = 0.90

    enum EncodingError: LocalizedError {
        case unsupportedColorSpace, cannotEncode, qualityBelowMinimum

        var errorDescription: String? {
            switch self {
            case .unsupportedColorSpace:
                return "オフラインプレビューの色空間または階調を HEIC で維持できません。"
            case .cannotEncode:
                return "オフラインプレビューを HEIC で書き出せません。"
            case .qualityBelowMinimum:
                return "オフラインプレビューが画質の下限に達しません。"
            }
        }
    }

    static func encode(_ image: CGImage, maxEdge: Int = defaultMaxEdge) throws -> Data {
        try Task.checkCancellation()
        guard let space = image.colorSpace else { throw EncodingError.unsupportedColorSpace }
        if CGColorSpaceUsesITUR_2100TF(space) {
            return try encodeHDR(image, space: space, maxEdge: maxEdge)
        }
        // 拡張レンジ（PQ/HLG 以外の HDR）は SDR の HEIC に入れると 1.0 を超える部分が切れるので保存しない。
        guard !CGColorSpaceUsesExtendedRange(space) else { throw EncodingError.unsupportedColorSpace }
        // 8 ビットを超える SDR（16 ビット TIFF・PNG など）は 10 ビット HEIC で保存する。
        return try encodeSDR(image, space: space, maxEdge: maxEdge, minimumDepth: image.bitsPerComponent > 8 ? 10 : 8)
    }

    private static func encodeHDR(_ image: CGImage, space: CGColorSpace, maxEdge: Int) throws -> Data {
        guard #available(macOS 15.0, *) else { throw EncodingError.unsupportedColorSpace }
        let data = try makeHEIC(image, quality: 100, maxEdge: maxEdge, extra: [
            kCGImageDestinationEncodeRequest: kCGImageDestinationEncodeToISOHDR
        ])
        let decoded = try decode(data, maxEdge: maxEdge)
        guard decoded.bitsPerComponent >= 10,
              let returnedSpace = decoded.colorSpace,
              CGColorSpaceIsPQBased(returnedSpace) == CGColorSpaceIsPQBased(space),
              CGColorSpaceIsHLGBased(returnedSpace) == CGColorSpaceIsHLGBased(space),
              returnedSpace.name == space.name else {
            throw EncodingError.unsupportedColorSpace
        }
        return data
    }

    private static func encodeSDR(
        _ image: CGImage, space: CGColorSpace, maxEdge: Int, minimumDepth: Int
    ) throws -> Data {
        var reference: SSIMReference?
        var best: Data?
        var lower = 1
        var upper = 100
        while lower <= upper {
            try Task.checkCancellation()
            let quality = best == nil && lower == 1 && upper == 100 ? 25 : (lower + upper) / 2
            let data = try makeHEIC(image, quality: quality, maxEdge: maxEdge)
            let decoded = try decode(data, maxEdge: maxEdge)
            // 広色域が狭まっていないこと。広色域どうしで名前の分かる色空間が別のものに変わった場合
            // （ProPhoto が P3 になるなど）も拒否する。階調は求めた深度以上で戻ること。
            guard let returnedSpace = decoded.colorSpace,
                  decoded.bitsPerComponent >= minimumDepth,
                  !space.isWideGamutRGB || returnedSpace.isWideGamutRGB,
                  !(space.isWideGamutRGB && space.name != nil && returnedSpace.name != nil
                    && space.name != returnedSpace.name)
            else {
                throw EncodingError.unsupportedColorSpace
            }
            if reference == nil || reference?.width != decoded.width || reference?.height != decoded.height {
                reference = try SSIMReference(image: image, width: decoded.width, height: decoded.height)
            }
            let acceptable = (try reference?.score(decoded) ?? 0) >= minimumSSIM
            if acceptable {
                if best.map({ data.count < $0.count }) ?? true { best = data }
                upper = quality - 1
            } else {
                lower = quality + 1
            }
        }
        guard let best else { throw EncodingError.qualityBelowMinimum }
        return best
    }

    private static func makeHEIC(_ image: CGImage, quality: Int, maxEdge: Int, extra: [CFString: Any] = [:]) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else {
            throw EncodingError.cannotEncode
        }
        var options = extra
        options[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100
        if max(image.width, image.height) > maxEdge {
            options[kCGImageDestinationImageMaxPixelSize] = maxEdge
        }
        options[kCGImageDestinationEmbedThumbnail] = false
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw EncodingError.cannotEncode }
        return data as Data
    }

    private static func decode(_ data: Data, maxEdge: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
              ] as CFDictionary), max(image.width, image.height) <= maxEdge else {
            throw EncodingError.cannotEncode
        }
        return image
    }

    /// 出力解像度の輝度で計測した構造的類似性。色変換は画質の計測だけに使う。
    private struct SSIMReference {
        let width: Int
        let height: Int
        let luma: [Float]
        let mean: [Float]
        let meanSquare: [Float]

        private static let kernel: [Float] = {
            let weights = (-5...5).map { exp(-Float($0 * $0) / 4.5) }
            let sum = weights.reduce(0, +)
            return weights.map { $0 / sum }
        }()

        init(image: CGImage, width: Int, height: Int) throws {
            self.width = width
            self.height = height
            let values = try Self.luminance(image, width: width, height: height)
            luma = values
            mean = try Self.blurred(values, width: width, height: height)
            meanSquare = try Self.blurred(values.map { $0 * $0 }, width: width, height: height)
        }

        func score(_ image: CGImage) throws -> Float {
            let values = try Self.luminance(image, width: width, height: height)
            let otherMean = try Self.blurred(values, width: width, height: height)
            let otherMeanSquare = try Self.blurred(values.map { $0 * $0 }, width: width, height: height)
            let correlation = try Self.blurred(zip(luma, values).map { $0 * $1 }, width: width, height: height)
            let margin = min(width, height) > 10 ? 5 : 0
            var sum: Double = 0
            for y in margin..<(height - margin) {
                for x in margin..<(width - margin) {
                    let index = y * width + x
                    let a = mean[index]
                    let b = otherMean[index]
                    let variance = max(0, meanSquare[index] - a * a)
                    let otherVariance = max(0, otherMeanSquare[index] - b * b)
                    let covariance = correlation[index] - a * b
                    let brightness = (2 * a * b + 0.0001) / (a * a + b * b + 0.0001)
                    let structure = (2 * covariance + 0.0009) / (variance + otherVariance + 0.0009)
                    sum += Double(brightness * structure)
                }
            }
            return Float(sum / Double((width - 2 * margin) * (height - 2 * margin)))
        }

        private static func luminance(_ image: CGImage, width: Int, height: Int) throws -> [Float] {
            guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: srgb,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ), let data = context.data else { throw EncodingError.cannotEncode }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let rgba = data.assumingMemoryBound(to: UInt8.self)
            return (0..<(width * height)).map { i in
                let index = i * 4
                return (Float(rgba[index]) * 0.299 + Float(rgba[index + 1]) * 0.587
                        + Float(rgba[index + 2]) * 0.114) / 255
            }
        }

        private static func blurred(_ values: [Float], width: Int, height: Int) throws -> [Float] {
            var output = [Float](repeating: 0, count: values.count)
            let stride = width * MemoryLayout<Float>.stride
            let result = values.withUnsafeBufferPointer { input in
                output.withUnsafeMutableBufferPointer { result in
                    var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress),
                                            height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
                    var dest = vImage_Buffer(data: result.baseAddress,
                                             height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
                    return vImageSepConvolve_PlanarF(
                        &src, &dest, nil, 0, 0, kernel, UInt32(kernel.count), kernel, UInt32(kernel.count), 0, 0,
                        vImage_Flags(kvImageEdgeExtend)
                    )
                }
            }
            guard result == kvImageNoError else { throw EncodingError.cannotEncode }
            return output
        }
    }
}
