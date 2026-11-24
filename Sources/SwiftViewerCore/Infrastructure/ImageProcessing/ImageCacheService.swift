import Foundation
import AppKit

class ImageCacheService {
    static let shared = ImageCacheService()
    
    private let cache = NSCache<NSString, NSImage>()
    
    private init() {
        cache.countLimit = 2000 // Cache up to 2000 images
        cache.totalCostLimit = 500 * 1024 * 1024 // 500 MB
    }
    
    func image(forKey key: String) -> NSImage? {
        return cache.object(forKey: key as NSString)
    }
    
    func setImage(_ image: NSImage, forKey key: String) {
        let representation = image.representations.first
        let width = max(representation?.pixelsWide ?? 0, 1)
        let height = max(representation?.pixelsHigh ?? 0, 1)
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixelCount <= Int.max / 4 else { return }
        cache.setObject(image, forKey: key as NSString, cost: pixelCount * 4)
    }
    
    func clearCache() {
        cache.removeAllObjects()
    }
}
