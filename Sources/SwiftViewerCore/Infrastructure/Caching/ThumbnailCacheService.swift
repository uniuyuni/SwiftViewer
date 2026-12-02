import Foundation

final class ThumbnailCacheService: @unchecked Sendable {
    static let shared = ThumbnailCacheService()
    
    private var cacheDirectory: URL
    private let directoryLock = NSLock()
    private var offlineStore: OfflinePreviewStore?
    
    init(directory: URL? = nil) {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let appSupport = paths[0].appendingPathComponent("SwiftViewer")
        cacheDirectory = directory ?? appSupport.appendingPathComponent("Thumbnails")
    }
    
    var directory: URL { directoryLock.withLock { cacheDirectory } }

    public func updateCacheDirectory(to url: URL) {
        directoryLock.withLock {
            cacheDirectory = url
            offlineStore = nil
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func offlinePreviews(in directory: URL? = nil, createIfNeeded: Bool = false) -> OfflinePreviewStore? {
        directoryLock.withLock {
            if let directory, directory != cacheDirectory {
                return OfflinePreviewStore(catalogDirectory: directory, createIfNeeded: createIfNeeded)
            }
            if let offlineStore { return offlineStore }
            let store = OfflinePreviewStore(catalogDirectory: cacheDirectory, createIfNeeded: createIfNeeded)
            offlineStore = store
            return store
        }
    }

    /// サムネイルのキャッシュ（メモリとディスク）を消す。カタログに保存したオフライン画像は消さない。
    func clearCache() {
        offlinePreviews()?.clearThumbnails()
        ThumbnailGenerator.shared.diskCache.removeAll()
        ImageCacheService.shared.clearCache()
    }

    func deleteThumbnail(for id: UUID) {
        offlinePreviews()?.delete(for: id)
    }
}
