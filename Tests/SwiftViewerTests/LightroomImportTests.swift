import CoreData
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

@MainActor
final class LightroomImportTests: XCTestCase {
    func testMigrationPreservesReferencesMetadataAndCollectionMembership() async throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let photo = directory.appendingPathComponent("写真 \"001\".jpg")
        let offline = directory.appendingPathComponent("offline.nef")
        let jpeg = try makeTestJPEG(cameraMake: "Canon")
        try jpeg.write(to: photo)
        let manifest = directory.appendingPathComponent("Lightroom.json")
        let export: [String: Any] = [
            "version": 1,
            "name": "Lightroom test",
            "photos": [
                ["path": photo.path, "rating": 5, "label": "Red", "flag": 1],
                ["path": offline.path, "rating": 3, "flag": -1],
                ["path": photo.path, "rating": 0, "flag": 0],
                ["path": directory.appendingPathComponent("ignored.txt").path, "rating": 0, "flag": 0],
            ],
            "collections": [
                ["name": "旅行 / 選択", "paths": [photo.path, offline.path, photo.path]],
                ["name": "Empty", "paths": []],
            ],
        ]
        try JSONSerialization.data(withJSONObject: export).write(to: manifest)
        let persistence = PersistenceController(inMemory: true)
        let database = directory.appendingPathComponent("Catalog.sqlite")
        try await persistence.switchToCatalogAsync(at: database)
        let context = persistence.currentContext
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Migration")
        let catalogID = catalog.objectID
        let repository = MediaRepository(context: context)
        let inserted = try await repository.importLightroomCatalog(at: manifest, to: catalogID).itemIDs
        XCTAssertEqual(inserted.count, 1, "ローカルに存在する画像だけをサムネイル生成に渡す")
        let items = try repository.fetchMediaItems(in: catalog)
        XCTAssertEqual(items.count, 2)
        let live = try XCTUnwrap(items.first { $0.originalPath == photo.path })
        let unavailable = try XCTUnwrap(items.first { $0.originalPath == offline.path })
        XCTAssertEqual(live.exifData?.cameraMake, "Canon")
        XCTAssertEqual(live.rating, 5)
        XCTAssertEqual(live.colorLabel, "Red")
        XCTAssertEqual(live.flagStatus, 1)
        XCTAssertEqual(unavailable.flagStatus, -1)
        XCTAssertEqual(unavailable.rating, 3)
        XCTAssertFalse(unavailable.fileExists)
        XCTAssertEqual(try Data(contentsOf: photo), jpeg)

        live.rating = 2
        unavailable.rating = 0
        try context.save()
        let repeated = try await repository.importLightroomCatalog(at: manifest, to: catalogID)
        XCTAssertTrue(repeated.itemIDs.isEmpty)
        // 登録済みでも値の無い項目には Lightroom の値を入れ、このアプリで付けた値は残す。
        XCTAssertEqual(repeated.added, 0)
        XCTAssertEqual(repeated.updated, 1)
        XCTAssertEqual(repeated.kept, 1)

        try await persistence.switchToCatalogAsync(at: database)
        let reopened = persistence.currentContext
        let reopenedCatalog = try XCTUnwrap(CatalogRepository(context: reopened).fetchCatalogs().first)
        let reopenedItems = try MediaRepository(context: reopened).fetchMediaItems(in: reopenedCatalog)
        XCTAssertEqual(reopenedItems.count, 2)
        XCTAssertEqual(reopenedItems.first { $0.originalPath == photo.path }?.rating, 2)
        XCTAssertEqual(reopenedItems.first { $0.originalPath == offline.path }?.rating, 3)
        let groups = try CollectionRepository(context: reopened).getCollections(in: reopenedCatalog)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first { $0.name == "旅行 / 選択" }?.mediaItems?.count, 2)
        XCTAssertEqual(groups.first { $0.name == "Empty" }?.mediaItems?.count ?? 0, 0)
    }

    func testModernMigrationSavesOnlineOriginalAndOfflineLightroomPreviewAndResumes() async throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let photo = directory.appendingPathComponent("original.jpg")
        let offline = directory.appendingPathComponent("offline.raf")
        let absent = directory.appendingPathComponent("not-cached.jpg")
        let lightroomCatalog = directory.appendingPathComponent("Photos.lrcat")
        let lightroomCache = directory.appendingPathComponent("Photos Previews.lrdata")
        let shard = lightroomCache.appendingPathComponent("0/0101")
        try FileManager.default.createDirectory(at: shard, withIntermediateDirectories: true)
        let cacheID = "01012345-6789-4ABC-8DEF-0123456789AB"
        let digest = "0123456789abcdef0123456789abcdef"
        try makePreviewJPEG(width: 240, height: 160)
            .write(to: shard.appendingPathComponent("\(cacheID)-\(digest)_240"))
        try makePreviewJPEG(width: 192, height: 128).write(to: photo)

        var index: OpaquePointer?
        XCTAssertEqual(sqlite3_open(lightroomCache.appendingPathComponent("previews.db").path, &index), SQLITE_OK)
        let sql = """
            CREATE TABLE ImageCacheEntry (imageId, uuid, digest, orientation);
            INSERT INTO ImageCacheEntry VALUES (73, '\(cacheID)', '\(digest)', 'DA');
            INSERT INTO ImageCacheEntry VALUES (74, '\(cacheID)', '\(digest)', 'DA');
            CREATE TABLE PyramidLevel (uuid, digest, longDimension);
            INSERT INTO PyramidLevel VALUES ('\(cacheID)', '\(digest)', 240);
            """
        let result = sqlite3_exec(index, sql, nil, nil, nil)
        sqlite3_close(index)
        XCTAssertEqual(result, SQLITE_OK)

        let reader = try XCTUnwrap(LightroomPreviewReader(catalogURL: lightroomCatalog))
        for (width, height, expected) in [
            (192, 128, CGSize(width: 160, height: 240)),
            (240, 160, CGSize(width: 240, height: 160)),
            (288, 192, CGSize(width: 288, height: 192)),
        ] {
            let raw = directory.appendingPathComponent("embedded-\(width).raf")
            let jpeg = try makePreviewJPEG(width: width, height: height)
            var container = Data(repeating: 0, count: 92)
            container.replaceSubrange(0..<16, with: "FUJIFILMCCD-RAW ".utf8)
            container[87] = 92
            var length = UInt32(jpeg.count).bigEndian
            withUnsafeBytes(of: &length) { container.replaceSubrange(88..<92, with: $0) }
            container.append(jpeg)
            try container.write(to: raw)
            let source = LightroomOfflinePreviewImport.Item(uuid: UUID(), url: raw, imageID: 73, orientation: 1)
            let chosen = try XCTUnwrap(LightroomOfflinePreviewImport.makeImage(source, reader: reader))
            XCTAssertEqual(CGSize(width: chosen.width, height: chosen.height), expected)
        }

        let manifest = directory.appendingPathComponent("Lightroom.json")
        let export: [String: Any] = [
            "version": 1, "name": "Photos", "catalogPath": lightroomCatalog.path,
            "photos": [
                ["path": photo.path, "rating": 4, "flag": 0, "imageID": 73],
                ["path": offline.path, "rating": 2, "flag": 0, "imageID": 74],
                ["path": absent.path, "rating": 0, "flag": 0, "imageID": 75],
            ],
            "collections": [],
        ]
        try JSONSerialization.data(withJSONObject: export).write(to: manifest)
        let persistence = PersistenceController(inMemory: true)
        try await persistence.switchToCatalogAsync(at: directory.appendingPathComponent("Catalog.sqlite"))
        let context = persistence.currentContext
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Migration")
        let repository = MediaRepository(context: context)
        let imported = try await repository.importLightroomCatalog(at: manifest, to: catalog.objectID)
        let report = try XCTUnwrap(imported.previews)
        XCTAssertEqual(report.saved, 2, report.firstError ?? "")
        XCTAssertEqual(report.missing, 1)
        XCTAssertEqual(report.failed, 0)
        let items = try repository.fetchMediaItems(in: catalog)
        XCTAssertEqual(items.count, 3)
        let liveItem = try XCTUnwrap(items.first { $0.originalPath == photo.path })
        let offlineItem = try XCTUnwrap(items.first { $0.originalPath == offline.path })
        XCTAssertFalse(offlineItem.fileExists)
        let store = try XCTUnwrap(OfflinePreviewStore(catalogDirectory: CatalogPackage(url: directory).thumbnailsURL))
        let livePreview = try XCTUnwrap(store.image(for: try XCTUnwrap(liveItem.id)))
        let offlinePreview = try XCTUnwrap(store.image(for: try XCTUnwrap(offlineItem.id)))
        XCTAssertEqual(livePreview.size, CGSize(width: 192, height: 128))
        XCTAssertEqual(offlinePreview.size, CGSize(width: 160, height: 240))

        let cache = ThumbnailCacheService.shared
        let previousDirectory = cache.directory
        cache.updateCacheDirectory(to: CatalogPackage(url: directory).thumbnailsURL)
        defer { cache.updateCacheDirectory(to: previousDirectory) }
        cache.clearCache()
        let itemID = try XCTUnwrap(liveItem.id)
        let row = FileItem(url: photo, isDirectory: false, uuid: itemID)
        let generator = ThumbnailGenerator.shared
        let gridSize = CGSize(width: 96, height: 96)
        try makePreviewJPEG(width: 256, height: 256).write(to: photo)
        let connected = await generator.resolveDetailImage(for: row, previewSide: 1024)
        let connectedThumbnail = await generator.loadVisibleThumbnail(
            for: photo, id: itemID, size: gridSize, orientation: nil, revision: nil)
        XCTAssertFalse(connected.offline)
        XCTAssertEqual(connected.image?.size, CGSize(width: 256, height: 256))
        XCTAssertEqual(connectedThumbnail?.size, gridSize)

        try FileManager.default.removeItem(at: photo)
        let disconnected = await generator.resolveDetailImage(for: row, previewSide: 1024)
        let disconnectedThumbnail = await generator.loadVisibleThumbnail(
            for: photo, id: itemID, size: gridSize, orientation: nil, revision: nil)
        XCTAssertTrue(disconnected.offline)
        XCTAssertEqual(disconnected.image?.size, CGSize(width: 192, height: 128))
        XCTAssertEqual(disconnectedThumbnail?.size, CGSize(width: 96, height: 64))
        try FileManager.default.removeItem(at: lightroomCache)
        let repeated = try await repository.importLightroomCatalog(at: manifest, to: catalog.objectID)
        XCTAssertTrue(repeated.itemIDs.isEmpty)
        XCTAssertEqual(repeated.previews?.existing, 2)
        XCTAssertEqual(repeated.previews?.missing, 1)
    }

    private func makePreviewJPEG(width: Int, height: Int) throws -> Data {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let data = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        return data as Data
    }

    func testInvalidExportLeavesCatalogUntouched() async throws {
        let directory = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.currentContext
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Invalid export")
        let repository = MediaRepository(context: context)
        for json in [
            #"{"version":2,"name":"new","photos":[],"collections":[]}"#,
            #"{"version":1,"name":"Windows","photos":[{"path":"C:/original.jpg","rating":1,"flag":0}],"collections":[]}"#,
            "invalid JSON",
        ] {
            let url = directory.appendingPathComponent("invalid.json")
            try Data(json.utf8).write(to: url)
            do {
                _ = try await repository.importLightroomCatalog(at: url, to: catalog.objectID)
                XCTFail("無効な書き出しデータを取り込みました。")
            } catch is LightroomCatalogExport.ImportError {
                XCTAssertTrue(try repository.fetchMediaItems(in: catalog).isEmpty)
            }
        }
    }
}
