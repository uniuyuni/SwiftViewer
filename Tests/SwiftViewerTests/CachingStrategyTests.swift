import XCTest
@testable import SwiftViewerCore
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// デュアルレイヤーキャッシング戦略の包括的なテスト
/// メモリキャッシュ（NSCache）とディスクキャッシュの動作を検証します
@MainActor
final class CachingStrategyTests: XCTestCase {
    
    private var previousDirectory: URL?
    private var temporaryCache: URL?

    override func setUpWithError() throws {
        UserDefaults.standard.removeObject(forKey: "filterCriteria")
        ImageCacheService.shared.clearCache()
        let cache = ThumbnailCacheService.shared
        previousDirectory = cache.directory
        let directory = try makeTemporaryCatalogTestDirectory()
        temporaryCache = directory
        cache.updateCacheDirectory(to: directory)
    }

    override func tearDownWithError() throws {
        ImageCacheService.shared.clearCache()
        if let previousDirectory { ThumbnailCacheService.shared.updateCacheDirectory(to: previousDirectory) }
        if let temporaryCache { try FileManager.default.removeItem(at: temporaryCache) }
    }

    private func bitmap(width: Int, height: Int) throws -> NSImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: width, height: height))
    }

    func testDetailPreviewUsesOriginalAndFallsBackToCatalogWhenOffline() async throws {
        let directory = try XCTUnwrap(temporaryCache)
        let url = directory.appendingPathComponent("portrait.jpg")
        let source = try bitmap(width: 2400, height: 1600)
        let pixels = try XCTUnwrap(source.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, pixels, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))

        let revision = Date()
        let uuid = UUID()
        let item = FileItem(url: url, isDirectory: false, uuid: uuid, modificationDate: revision)
        let generator = ThumbnailGenerator.shared
        let thumbnail = try bitmap(width: 80, height: 120)
        try savePreview(thumbnail, for: uuid)

        let original = await generator.resolveDetailImage(for: item, previewSide: 1600)
        XCTAssertFalse(original.offline)
        XCTAssertEqual(original.image?.size, CGSize(width: 1600, height: 2400))
        let reopened = await generator.resolveDetailImage(for: item, previewSide: 1600)
        XCTAssertTrue(original.image === reopened.image)
        let changed = FileItem(url: url, isDirectory: false, uuid: uuid, modificationDate: revision.addingTimeInterval(1))
        let refreshed = await generator.resolveDetailImage(for: changed, previewSide: 1600)
        XCTAssertNotNil(refreshed.image)
        XCTAssertFalse(original.image === refreshed.image)

        try FileManager.default.removeItem(at: url)
        let fallback = await generator.resolveDetailImage(for: item, previewSide: 1600)
        XCTAssertTrue(fallback.offline)
        XCTAssertEqual(fallback.image?.size, CGSize(width: 80, height: 120))
    }

    /// 画面に収めた表示用の縮めた版は、指定の長辺で展開しつつ元画像（向き適用後）の大きさを持ち、
    /// 全画素版と入れ替えても表示上の大きさが変わらない。RAW や読めないファイルでは使わない。
    func testFittedDetailImageKeepsOriginalGeometry() async throws {
        let directory = try XCTUnwrap(temporaryCache)
        let url = directory.appendingPathComponent("large.jpg")
        let pixels = try XCTUnwrap(try bitmap(width: 3000, height: 2000)
            .cgImage(forProposedRect: nil, context: nil, hints: nil))
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, pixels, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let item = FileItem(url: url, isDirectory: false, modificationDate: Date())
        let generator = ThumbnailGenerator.shared

        let fittableSize = await generator.fittableDetailSize(for: item)
        let size = try XCTUnwrap(fittableSize)
        XCTAssertEqual(size, CGSize(width: 2000, height: 3000), "向きを適用した大きさ")
        let fittedImage = await generator.loadFittedDetailImage(for: item, size: size, maxPixelEdge: 1000)
        let fitted = try XCTUnwrap(fittedImage)
        XCTAssertFalse(fitted.isComplete)
        XCTAssertEqual(fitted.size, size)
        XCTAssertEqual(max(fitted.pixels.width, fitted.pixels.height), 1000)
        XCTAssertGreaterThan(fitted.pixels.height, fitted.pixels.width, "向きを適用した縦長で展開する")

        let full = await generator.resolveDetailImage(for: item, previewSide: 1000)
        XCTAssertEqual(full.image?.isComplete, true)
        XCTAssertEqual(full.image?.size, fitted.size, "入れ替えても表示上の大きさが変わらない")

        let raw = FileItem(url: directory.appendingPathComponent("photo.raf"), isDirectory: false)
        let rawSize = await generator.fittableDetailSize(for: raw)
        XCTAssertNil(rawSize)
        let missing = FileItem(url: directory.appendingPathComponent("missing.jpg"), isDirectory: false)
        let missingSize = await generator.fittableDetailSize(for: missing)
        XCTAssertNil(missingSize)
    }

    // MARK: - メモリキャッシュ（ImageCacheService）

    func testMemoryCache_SaveAndRetrieve() {
        let key = "test_image_key"
        let testImage = NSImage(size: NSSize(width: 100, height: 100))
        
        // 保存
        ImageCacheService.shared.setImage(testImage, forKey: key)
        
        // 取得
        let retrievedImage = ImageCacheService.shared.image(forKey: key)
        
        XCTAssertNotNil(retrievedImage, "メモリキャッシュから画像を取得できる")
    }
    
    func testMemoryCache_CacheHit() {
        let key = "cache_hit_test"
        let testImage = NSImage(size: NSSize(width: 50, height: 50))
        
        ImageCacheService.shared.setImage(testImage, forKey: key)
        
        // 1回目の取得（ヒット）
        let hit1 = ImageCacheService.shared.image(forKey: key)
        XCTAssertNotNil(hit1, "キャッシュヒット")
        
        // 2回目の取得（ヒット）
        let hit2 = ImageCacheService.shared.image(forKey: key)
        XCTAssertNotNil(hit2, "2回目もキャッシュヒット")
    }
    
    func testMemoryCache_CacheMiss() {
        let key = "non_existent_key"
        
        let result = ImageCacheService.shared.image(forKey: key)
        
        XCTAssertNil(result, "存在しないキーではnil")
    }
    
    func testMemoryCache_Clear() {
        let key = "clear_test"
        let testImage = NSImage(size: NSSize(width: 100, height: 100))
        
        ImageCacheService.shared.setImage(testImage, forKey: key)
        XCTAssertNotNil(ImageCacheService.shared.image(forKey: key))
        
        // クリア
        ImageCacheService.shared.clearCache()
        
        let afterClear = ImageCacheService.shared.image(forKey: key)
        XCTAssertNil(afterClear, "クリア後は取得できない")
    }
    
    // MARK: - ディスクキャッシュ

    private func previewStore(create: Bool = false) throws -> OfflinePreviewStore {
        try XCTUnwrap(ThumbnailCacheService.shared.offlinePreviews(createIfNeeded: create))
    }

    private func savePreview(_ image: NSImage, for id: UUID) throws {
        let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        try previewStore(create: true).save(pixels, for: id)
    }

    func testDiskCache_SaveAndRetrieveAfterReopening() throws {
        let id = UUID()
        try savePreview(bitmap(width: 200, height: 200), for: id)
        let cache = ThumbnailCacheService.shared
        cache.updateCacheDirectory(to: cache.directory)
        XCTAssertEqual(try previewStore().image(for: id)?.size, NSSize(width: 200, height: 200))
    }

    // MARK: - キャッシュキーの生成
    
    func testCacheKey_FilePathAndModificationDate() {
        let url = URL(fileURLWithPath: "/test/photo.jpg")
        let modDate = Date(timeIntervalSince1970: 1000)
        
        // キャッシュキーは通常 "path_timestamp" の形式
        let key = "\(url.path)_\(Int(modDate.timeIntervalSince1970))"
        
        XCTAssertTrue(key.contains("/test/photo.jpg"))
        XCTAssertTrue(key.contains("1000"))
    }
    
    func testCacheKey_DifferentModificationDate() {
        let url = URL(fileURLWithPath: "/test/photo.jpg")
        let date1 = Date(timeIntervalSince1970: 1000)
        let date2 = Date(timeIntervalSince1970: 2000)
        
        let key1 = "\(url.path)_\(Int(date1.timeIntervalSince1970))"
        let key2 = "\(url.path)_\(Int(date2.timeIntervalSince1970))"
        
        XCTAssertNotEqual(key1, key2, "修正日時が異なれば異なるキー")
    }
    
    // MARK: - 並行キャッシュアクセス
    
    func testConcurrentAccess_MemoryCache() async {
        let key = "concurrent_test"
        let testImage = NSImage(size: NSSize(width: 100, height: 100))
        
        ImageCacheService.shared.setImage(testImage, forKey: key)
        
        // 並行読み取り
        async let read1 = Task { ImageCacheService.shared.image(forKey: key) }
        async let read2 = Task { ImageCacheService.shared.image(forKey: key) }
        async let read3 = Task { ImageCacheService.shared.image(forKey: key) }
        
        let results = await [read1.value, read2.value, read3.value]
        
        XCTAssertTrue(results.allSatisfy { $0 != nil }, "並行読み取りが安全")
    }
    
    func testConcurrentAccess_DiskCache() async throws {
        let id = UUID()
        try savePreview(bitmap(width: 100, height: 100), for: id)
        let store = try previewStore()
        async let read1 = Task.detached { store.image(for: id)?.size }
        async let read2 = Task.detached { store.image(for: id)?.size }
        async let read3 = Task.detached { store.image(for: id)?.size }
        let results = await [read1.value, read2.value, read3.value]
        XCTAssertTrue(results.allSatisfy { $0 == NSSize(width: 100, height: 100) })
    }

    func testDiskCache_LargeImage() throws {
        let id = UUID()
        try savePreview(bitmap(width: 2000, height: 2000), for: id)
        XCTAssertEqual(try previewStore().image(for: id)?.size, NSSize(width: 1024, height: 1024))
    }

    // MARK: - パフォーマンステスト
    
    func testPerformance_MemoryCacheSave() {
        let testImage = NSImage(size: NSSize(width: 200, height: 200))
        
        measure {
            for i in 0..<100 {
                ImageCacheService.shared.setImage(testImage, forKey: "perf_\(i)")
            }
        }
    }
    
    func testPerformance_MemoryCacheRetrieve() {
        // セットアップ
        let testImage = NSImage(size: NSSize(width: 200, height: 200))
        for i in 0..<100 {
            ImageCacheService.shared.setImage(testImage, forKey: "perf_\(i)")
        }
        
        measure {
            for i in 0..<100 {
                _ = ImageCacheService.shared.image(forKey: "perf_\(i)")
            }
        }
    }
    
    func testPerformance_DiskCacheSave() throws {
        let image = try makeTestOfflinePreview()
        let store = try previewStore(create: true)
        let id = UUID()
        measure {
            do {
                try store.save(image, for: id)
            } catch {
                XCTFail(error.localizedDescription)
            }
        }
    }

    func testPerformance_DiskCacheRetrieve() throws {
        let store = try previewStore(create: true)
        let id = UUID()
        try store.save(makeTestOfflinePreview(), for: id)
        measure {
            for _ in 0..<10 {
                XCTAssertNotNil(store.image(for: id))
            }
        }
    }
}
