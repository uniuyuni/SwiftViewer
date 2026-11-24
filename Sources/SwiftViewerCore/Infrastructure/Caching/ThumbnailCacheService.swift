import Foundation
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

final class ThumbnailCacheService: @unchecked Sendable {
    static let shared = ThumbnailCacheService()
    
    private var cacheDirectory: URL
    private let directoryLock = NSLock()
    private let memoryCache = NSCache<NSString, NSImage>()
    
    init(directory: URL? = nil) {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let appSupport = paths[0].appendingPathComponent("SwiftViewer")
        cacheDirectory = directory ?? appSupport.appendingPathComponent("Thumbnails")
        
        // NOTE: Do NOT create directory here to avoid creating empty folders in Application Support
        // unless actually used (e.g. default catalog).
        // try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        
        // Configure memory cache
        memoryCache.countLimit = 500 // Keep 500 thumbnails in memory
        memoryCache.totalCostLimit = 100 * 1024 * 1024 // 100 MB
    }
    
    var directory: URL { directoryLock.withLock { cacheDirectory } }

    public func updateCacheDirectory(to url: URL) {
        directoryLock.withLock {
            cacheDirectory = url
            memoryCache.removeAllObjects()
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public enum ThumbnailType {
        case thumbnail
        case preview
    }

    func cachePath(
        for id: UUID, type: ThumbnailType = .thumbnail, in directory: URL? = nil, originalURL: URL? = nil
    ) -> URL {
        cachePath(for: id, type: type, in: directory ?? self.directory,
                  isRAF: originalURL?.pathExtension.lowercased() == "raf")
    }

    private func cachePath(for id: UUID, type: ThumbnailType, in directory: URL, isRAF: Bool) -> URL {
        let version = isRAF ? "_raf_v2" : ""
        let suffix = type == .preview ? "_preview" : ""
        return directory.appendingPathComponent(id.uuidString + version + suffix + ".jpg")
    }

    @discardableResult
    func saveThumbnail(image: NSImage, for id: UUID, type: ThumbnailType = .thumbnail) -> Bool {
        let directory = self.directory
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        return saveThumbnail(pixels: pixels, for: id, type: type, in: directory)
    }

    @discardableResult
    func saveThumbnail(
        pixels: CGImage, for id: UUID, type: ThumbnailType, in directory: URL, originalURL: URL? = nil
    ) -> Bool {
        if Task.isCancelled { return false }
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(encoder, pixels, [
            kCGImageDestinationLossyCompressionQuality: 0.35,
            kCGImagePropertyOrientation: 1
        ] as CFDictionary)
        guard CGImageDestinationFinalize(encoder), !Task.isCancelled else { return false }

        let path = cachePath(for: id, type: type, in: directory, originalURL: originalURL)
        do {
            try (data as Data).write(to: path, options: .atomic)
            if type == .thumbnail {
                let image = NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
                directoryLock.withLock {
                    if cacheDirectory == directory {
                        memoryCache.setObject(image, forKey: path.deletingPathExtension().lastPathComponent as NSString,
                                              cost: pixels.bytesPerRow * pixels.height)
                    }
                }
            }
            return true
        } catch {
            Logger.shared.log("キャッシュ画像を保存できませんでした: \(error)")
            return false
        }
    }

    func loadFromMemory(for id: UUID) -> NSImage? {
        return memoryCache.object(forKey: id.uuidString as NSString)
    }
    
    func loadThumbnail(for id: UUID, type: ThumbnailType = .thumbnail, originalURL: URL? = nil) -> NSImage? {
        let url = cachePath(for: id, type: type, originalURL: originalURL)
        let key = url.deletingPathExtension().lastPathComponent as NSString
        // 1. Try Memory (only for thumbnails)
        if type == .thumbnail, let cached = memoryCache.object(forKey: key) {
            return cached
        }
        
        // 2. Try Disk
        if let image = NSImage(contentsOf: url) {
            // Populate Memory (only thumbnails)
            if type == .thumbnail {
                memoryCache.setObject(image, forKey: key)
            }
            return image
        }
        return nil
    }
    
    func hasThumbnail(for id: UUID, type: ThumbnailType = .thumbnail) -> Bool {
        if type == .thumbnail && memoryCache.object(forKey: id.uuidString as NSString) != nil { return true }
        return FileManager.default.fileExists(atPath: cachePath(for: id, type: type).path)
    }
    
    func clearCache() {
        memoryCache.removeAllObjects()
        let directory = self.directory
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    
    func deleteThumbnail(for id: UUID) {
        memoryCache.removeObject(forKey: id.uuidString as NSString)
        let directory = self.directory
        for isRAF in [false, true] {
            let thumbnail = cachePath(for: id, type: .thumbnail, in: directory, isRAF: isRAF)
            let preview = cachePath(for: id, type: .preview, in: directory, isRAF: isRAF)
            memoryCache.removeObject(forKey: thumbnail.deletingPathExtension().lastPathComponent as NSString)
            for url in [thumbnail, preview] where FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    Logger.shared.log("キャッシュ画像を削除できませんでした: \(error)")
                }
            }
        }
    }
    
    func cleanupOrphanedThumbnails(validUUIDs: Set<UUID>) {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return }
        
        var deletedCount = 0
        let validStrings = Set(validUUIDs.map { $0.uuidString })
        
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jpg" else { continue }
            
            let filename = fileURL.deletingPathExtension().lastPathComponent
            // UUID の後ろにキャッシュ世代とプレビュー種別が付く場合がある。
            let uuidString = String(filename.prefix(while: { $0 != "_" }))
            
            if !validStrings.contains(uuidString) {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                    deletedCount += 1
                    // Also remove from memory cache if present
                    memoryCache.removeObject(forKey: filename as NSString)
                } catch {
                    print("Failed to delete orphaned thumbnail: \(fileURL.lastPathComponent)")
                }
            }
        }
        
        print("Cleanup: Removed \(deletedCount) orphaned thumbnail files.")
    }
}
