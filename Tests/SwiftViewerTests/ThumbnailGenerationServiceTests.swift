import XCTest
import CoreData
import ImageIO
import UniformTypeIdentifiers
@testable import SwiftViewerCore

final class ThumbnailGenerationServiceTests: XCTestCase {
    
    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            ThumbnailGenerationService.shared.cancelAll()
        }
    }
    
    override func tearDown() async throws {
        await MainActor.run {
            ThumbnailGenerationService.shared.cancelAll()
        }
        try await super.tearDown()
    }
    
    @MainActor
    func testProgressLogic() {
        let service = ThumbnailGenerationService.shared
        
        // Mock items
        let context = PersistenceController.shared.container.viewContext
        let item1 = MediaItem(context: context)
        let item2 = MediaItem(context: context)
        try? context.save()
        
        // Enqueue
        service.enqueue(items: [item1.objectID, item2.objectID])
        
        XCTAssertTrue(service.isGenerating)
        XCTAssertEqual(service.statusMessage, "Generating thumbnails...")
        XCTAssertEqual(service.remainingCount, 2)
        // Progress starts at 0
        XCTAssertEqual(service.progress, 0.0)
        
        // We can't easily wait for async task in unit test without expectation,
        // but we can verify initial state which was the bug (UI not showing).
    }
    
    @MainActor
    func testResumeLogic() {
        let service = ThumbnailGenerationService.shared
        
        // Simulate resume by enqueuing
        let context = PersistenceController.shared.container.viewContext
        let item1 = MediaItem(context: context)
        try? context.save()
        
        service.enqueue(items: [item1.objectID])
        
        XCTAssertTrue(service.isGenerating)
        XCTAssertEqual(service.statusMessage, "Generating thumbnails...")
    }
    
    @MainActor
    func testCancellation() async {
        let service = ThumbnailGenerationService.shared
        
        // Enqueue items
        let items = [createMediaItem().objectID, createMediaItem().objectID, createMediaItem().objectID]
        service.enqueue(items: items)
        
        // Cancel immediately
        service.cancelAll()
        
        // Wait for a short period to allow async tasks to process cancellation
        try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s
        XCTAssertFalse(service.isGenerating)
        XCTAssertEqual(service.statusMessage, "Cancelled")
        XCTAssertEqual(service.remainingCount, 0) // All items should be cleared
    }
    
    @MainActor
    func testNormalImportStoresOneHEICAtConfiguredSizeForOfflineDetailAndList() async throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        let package = CatalogPackage(url: directory.appendingPathComponent("Preview.svdata"))
        try package.ensureDirectoryStructure()
        let context = PersistenceController.shared.currentContext
        let repository = MediaRepository(context: context)
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Preview test")
        let cache = ThumbnailCacheService.shared
        let cacheDirectory = cache.directory
        let defaults = UserDefaults.standard
        let previousSize = defaults.object(forKey: "previewImageSize")
        let service = ThumbnailGenerationService.shared
        cache.updateCacheDirectory(to: package.thumbnailsURL)
        service.resume()
        defer {
            service.cancelAll()
            defaults.set(previousSize, forKey: "previewImageSize")
            cache.updateCacheDirectory(to: cacheDirectory)
            try? CatalogRepository(context: context).deleteCatalog(catalog)
            try? FileManager.default.removeItem(at: directory)
        }

        let sourceImage = try XCTUnwrap(CGContext(
            data: nil, width: 2400, height: 1600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )?.makeImage())

        for size in [1024, 1600] {
            defaults.set(size, forKey: "previewImageSize")
            let original = directory.appendingPathComponent("photo-\(size).jpg")
            let output = try XCTUnwrap(CGImageDestinationCreateWithURL(
                original as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(output, sourceImage, nil)
            XCTAssertTrue(CGImageDestinationFinalize(output))

            let inserted = try await repository.importMediaItems(from: [original], to: catalog.objectID)
            let objectID = try XCTUnwrap(inserted.first)
            let imported = try XCTUnwrap(context.existingObject(with: objectID) as? MediaItem)
            let uuid = try XCTUnwrap(imported.id)
            service.enqueue(items: inserted)

            // 1600px の HEIC は画質の二分探索に 6〜7 秒かかり、全体テスト中は 15 秒を超えることがある
            // （修正前の 2.95 でも単独で約 13 秒）。正しさのテストなので待ち時間に余裕を持たせる。
            let deadline = ContinuousClock.now + .seconds(60)
            while service.isGenerating && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(service.isGenerating)
            XCTAssertEqual(service.remainingCount, 0)
            XCTAssertEqual(service.incompleteCount, 0)
            let files = try FileManager.default.contentsOfDirectory(atPath: cache.directory.path)
            XCTAssertTrue(files.allSatisfy { !$0.hasSuffix(".jpg") })

            try FileManager.default.moveItem(
                at: original, to: directory.appendingPathComponent("unmounted-\(size).jpg"))
            cache.updateCacheDirectory(to: package.thumbnailsURL)
            let row = FileItem(url: original, isDirectory: false, uuid: uuid)
            let generator = ThumbnailGenerator.shared
            let detail = await generator.resolveDetailImage(for: row, previewSide: 1024)
            XCTAssertTrue(detail.offline)
            let pixels = try XCTUnwrap(detail.image?.pixels)
            XCTAssertEqual(pixels.width, size)
            XCTAssertEqual(Double(pixels.height), Double(size) * 2 / 3, accuracy: 1)
            let thumbnail = await generator.loadVisibleThumbnail(
                for: original, id: uuid, size: CGSize(width: 96, height: 96), orientation: nil, revision: nil)
            XCTAssertEqual(thumbnail?.size, CGSize(width: 96, height: 64))
            print("オフラインプレビューの作成・再読込を確認しました（\(size) px）。")
        }
    }

    @MainActor
    func testCatalogOpenCreatesMissingHEIC() async throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        let persistence = PersistenceController.shared
        let context = persistence.currentContext
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Resume preview")
        let cache = ThumbnailCacheService.shared
        let previousDirectory = cache.directory
        let service = ThumbnailGenerationService.shared
        let model = MainViewModel(persistenceController: persistence, inMemory: true)
        cache.updateCacheDirectory(to: directory.appendingPathComponent("Thumbnails", isDirectory: true))
        service.resume()
        defer {
            model.cleanup()
            service.cancelAll()
            cache.updateCacheDirectory(to: previousDirectory)
            try? CatalogRepository(context: context).deleteCatalog(catalog)
            try? FileManager.default.removeItem(at: directory)
        }

        let original = directory.appendingPathComponent("photo.jpg")
        try makeTestJPEG(cameraMake: "Canon").write(to: original)
        let ids = try await MediaRepository(context: context).importMediaItems(from: [original], to: catalog.objectID)
        let id = try XCTUnwrap(ids.first)
        let item = try XCTUnwrap(context.existingObject(with: id) as? MediaItem)
        let uuid = try XCTUnwrap(item.id)
        XCTAssertNil(cache.offlinePreviews())

        model.openCatalog(catalog)
        let deadline = ContinuousClock.now + .seconds(10)
        while cache.offlinePreviews()?.contains(uuid) != true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(cache.offlinePreviews()?.image(for: uuid))
    }

    // Helper
    @MainActor
    private func createMediaItem() -> MediaItem {
        let context = PersistenceController.shared.container.viewContext
        let item = MediaItem(context: context)
        item.id = UUID()
        try? context.save()
        return item
    }
    
    @MainActor
    func testSuspendResumeLogic() async {
        let service = ThumbnailGenerationService.shared
        
        // Enqueue items
        let items = [createMediaItem().objectID, createMediaItem().objectID]
        service.enqueue(items: items)
        
        // Suspend immediately
        service.suspend()
        
        try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s
        
        // Resume
        service.resume()
        
        // Wait for resume to take effect
        for _ in 0..<10 {
            if service.isGenerating { break }
            try? await Task.sleep(nanoseconds: 50_000_000) // 0.05s
        }
        
        XCTAssertTrue(service.isGenerating)
    }
}
