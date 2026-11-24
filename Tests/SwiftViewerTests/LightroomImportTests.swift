import CoreData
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
        let inserted = try await repository.importLightroomCatalog(at: manifest, to: catalogID)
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
        try context.save()
        let repeated = try await repository.importLightroomCatalog(at: manifest, to: catalogID)
        XCTAssertTrue(repeated.isEmpty)

        try await persistence.switchToCatalogAsync(at: database)
        let reopened = persistence.currentContext
        let reopenedCatalog = try XCTUnwrap(CatalogRepository(context: reopened).fetchCatalogs().first)
        let reopenedItems = try MediaRepository(context: reopened).fetchMediaItems(in: reopenedCatalog)
        XCTAssertEqual(reopenedItems.count, 2)
        XCTAssertEqual(reopenedItems.first { $0.originalPath == photo.path }?.rating, 2)
        let groups = try CollectionRepository(context: reopened).getCollections(in: reopenedCatalog)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first { $0.name == "旅行 / 選択" }?.mediaItems?.count, 2)
        XCTAssertEqual(groups.first { $0.name == "Empty" }?.mediaItems?.count ?? 0, 0)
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
