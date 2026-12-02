import CoreImage
import Foundation
import ImageIO

enum OfflinePreviewImage {
    struct Alternative {
        let source: CGImageSource
        let longEdge: Int
        let orientation: CGImagePropertyOrientation
        let colorSpace: CGColorSpace?
    }

    private static let renderer = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: NSNull()])

    static func make(
        from url: URL, orientation: Int?, maxEdge: Int, alternative: (() -> Alternative?)? = nil
    ) -> CGImage? {
        let available = FileManager.default.isReadableFile(atPath: url.path)
        let isRaw = FileConstants.rawExtensions.contains(url.pathExtension.lowercased())
        if available, !isRaw, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = decode(source, orientation: nil, maxEdge: maxEdge) {
            return image
        }

        let fallback = alternative?()
        func decodeAlternative() -> CGImage? {
            guard let fallback else { return nil }
            return decode(fallback.source, orientation: fallback.orientation, maxEdge: maxEdge,
                          colorSpace: fallback.colorSpace)
        }

        func preferLargerOriginal(over embedded: CGImage, source: @autoclosure () -> CGImageSource?) -> CGImage {
            let edge = max(embedded.width, embedded.height)
            guard alternative == nil, edge < maxEdge, let source = source(),
                  let decoded = decode(source, orientation: nil, maxEdge: maxEdge),
                  max(decoded.width, decoded.height) > edge else { return embedded }
            return decoded
        }

        guard available, isRaw else { return decodeAlternative() }
        // 縮小前の長辺で比較し、同じ場合は元ファイルの埋め込み画像を使う。
        if let (source, orientation) = EmbeddedPreviewExtractor.shared.offlinePreviewSource(from: url, orientation: orientation) {
            if let fallback, fallback.longEdge > longestEdge(source), let image = decodeAlternative() {
                return image
            }
            let transform = CGImagePropertyOrientation(rawValue: UInt32(clamping: orientation))
            if let image = decode(source, orientation: transform, maxEdge: maxEdge) {
                return preferLargerOriginal(over: image, source: CGImageSourceCreateWithURL(url as CFURL, nil))
            }
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return decodeAlternative() }
        if let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ] as CFDictionary) {
            if let fallback, fallback.longEdge > max(embedded.width, embedded.height),
               let image = decodeAlternative() { return image }
            return preferLargerOriginal(over: embedded, source: source)
        }
        return decodeAlternative() ?? decode(source, orientation: nil, maxEdge: maxEdge)
    }

    private static func longestEdge(_ source: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                   properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private static func decode(
        _ source: CGImageSource, orientation: CGImagePropertyOrientation?, maxEdge: Int, colorSpace: CGColorSpace? = nil
    ) -> CGImage? {
        let edge = longestEdge(source)
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: orientation == nil,
            kCGImageSourceThumbnailMaxPixelSize: edge > 0 ? min(maxEdge, edge) : maxEdge,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ] as CFDictionary) else { return nil }
        if let colorSpace {
            guard let tagged = image.copy(colorSpace: colorSpace) else { return nil }
            image = tagged
        }
        guard let orientation, orientation != .up else { return image }
        let oriented = CIImage(cgImage: image).oriented(orientation)
        let format: CIFormat = image.bitsPerComponent > 8 ? .RGBAh : .RGBA8
        return renderer.createCGImage(oriented, from: oriented.extent, format: format, colorSpace: image.colorSpace)
    }
}
