import Foundation
import AppKit

class ImageCacheService {
    static let shared = ImageCacheService()
    
    private let cache = NSCache<NSString, NSImage>()
    /// 詳細表示用の大きな画像。グリッドのサムネイルを追い出さないように分けて持つ。
    private let largeCache = NSCache<NSString, NSImage>()
    private static let largeCost = 8 * 1024 * 1024
    private let lock = NSLock()
    /// ファイルごとのキー。NSCache は中身を列挙できないので、ファイル単位で消すために覚えておく。
    private var keysByPath: [String: Set<String>] = [:]
    
    private init() {
        cache.countLimit = 2000 // Cache up to 2000 images
        cache.totalCostLimit = 500 * 1024 * 1024 // 500 MB
        largeCache.totalCostLimit = 320 * 1024 * 1024
    }
    
    func image(forKey key: String) -> NSImage? {
        return cache.object(forKey: key as NSString) ?? largeCache.object(forKey: key as NSString)
    }
    
    func setImage(_ image: NSImage, forKey key: String) {
        guard let cost = Self.cost(of: image) else { return }
        // キーが「パス\0…」の形なら、ファイル単位の削除のために覚える。
        if let end = key.firstIndex(of: "\0") {
            lock.withLock { _ = keysByPath[String(key[..<end]), default: []].insert(key) }
        }
        (cost < Self.largeCost ? cache : largeCache).setObject(image, forKey: key as NSString, cost: cost)
    }
    
    /// 実際の画素データの大きさ（16ビットや浮動小数点は1画素4バイトより大きい）。
    static func cost(of image: NSImage) -> Int? {
        let bytesPerRow: Int, height: Int
        if let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            (bytesPerRow, height) = (pixels.bytesPerRow, pixels.height)
        } else {
            let representation = image.representations.first
            (bytesPerRow, height) = (max(representation?.pixelsWide ?? 0, 1) * 4,
                                     max(representation?.pixelsHigh ?? 0, 1))
        }
        let (cost, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        return overflow ? nil : cost
    }
    
    /// 指定したファイルの画像をすべて捨てる。
    func removeImages(for urls: [URL]) {
        let keys = lock.withLock { urls.flatMap { keysByPath.removeValue(forKey: $0.path) ?? [] } }
        for key in keys {
            cache.removeObject(forKey: key as NSString)
            largeCache.removeObject(forKey: key as NSString)
        }
    }
    
    func clearCache() {
        lock.withLock { keysByPath.removeAll() }
        cache.removeAllObjects()
        largeCache.removeAllObjects()
    }
}
