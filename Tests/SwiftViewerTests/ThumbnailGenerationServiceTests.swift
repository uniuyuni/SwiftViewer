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
    func testCreatesDiskPreviewAtConfiguredSizeAndLoadsItWithoutOriginalOrThumbnail() async throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        let package = CatalogPackage(url: directory.appendingPathComponent("Preview.svdata"))
        try package.ensureDirectoryStructure()
        let context = PersistenceController.shared.currentContext
        let repository = MediaRepository(context: context)
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Preview test")
        let cache = ThumbnailCacheService.shared
        let cacheDirectory = cache.cachePath(for: UUID()).deletingLastPathComponent()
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
            let previewURL = cache.cachePath(for: uuid, type: .preview)
            let thumbnailURL = cache.cachePath(for: uuid)
            XCTAssertFalse(FileManager.default.fileExists(atPath: previewURL.path))
            service.enqueue(items: inserted)

            let deadline = ContinuousClock.now + .seconds(15)
            while service.isGenerating && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(service.isGenerating)
            XCTAssertEqual(service.remainingCount, 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: thumbnailURL.path))

            let preview = try XCTUnwrap(CGImageSourceCreateWithURL(previewURL as CFURL, nil))
            let pixels = try XCTUnwrap(CGImageSourceCreateImageAtIndex(preview, 0, nil))
            XCTAssertEqual(pixels.width, size)
            XCTAssertEqual(Double(pixels.height), Double(size) * 2 / 3, accuracy: 1)

            try FileManager.default.moveItem(
                at: original, to: directory.appendingPathComponent("unmounted-\(size).jpg"))
            try FileManager.default.removeItem(at: thumbnailURL)
            cache.updateCacheDirectory(to: package.thumbnailsURL)
            XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
            XCTAssertNil(cache.loadThumbnail(for: uuid, type: .thumbnail))
            let offlinePreview = try XCTUnwrap(cache.loadThumbnail(for: uuid, type: .preview))
            XCTAssertEqual(offlinePreview.representations.first?.pixelsWide, size)
            print("オフラインプレビューの作成・再読込を確認しました（\(size) px）。")
        }
    }

    @MainActor
    func testCatalogOpenResumesMissingPreviewWhileKeepingThumbnail() async throws {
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
        let thumbnail = cache.cachePath(for: uuid)
        let preview = cache.cachePath(for: uuid, type: .preview)
        let thumbnailData = try makeTestJPEG(cameraMake: "Different")
        try thumbnailData.write(to: thumbnail)
        XCTAssertFalse(FileManager.default.fileExists(atPath: preview.path))

        model.openCatalog(catalog)
        let deadline = ContinuousClock.now + .seconds(10)
        while !FileManager.default.fileExists(atPath: preview.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(cache.loadThumbnail(for: uuid, type: .preview))
        XCTAssertEqual(try Data(contentsOf: thumbnail), thumbnailData)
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
