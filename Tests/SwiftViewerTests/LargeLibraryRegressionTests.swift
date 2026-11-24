import CoreData
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

@MainActor
final class LargeLibraryRegressionTests: XCTestCase {
    func testMixedFolderFinishesMetadataAndAppliesLatestFilter() async throws {
        let directory = try temporaryDirectory()
        let defaults = UserDefaults.standard
        let keys = ["filterCriteria", "lastOpenedFolder", "lastSelectedFile", "showMediaAsList"]
        let original = keys.compactMap { key in defaults.object(forKey: key).map { (key, $0) } }
        keys.forEach { defaults.removeObject(forKey: $0) }
        defaults.set(true, forKey: "showMediaAsList")
        defer {
            keys.forEach { defaults.removeObject(forKey: $0) }
            original.forEach { defaults.set($0.1, forKey: $0.0) }
            try? FileManager.default.removeItem(at: directory)
        }

        let mixed = directory.appendingPathComponent("Mixed", isDirectory: true)
        let second = directory.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: mixed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let canon = try makeTestJPEG(cameraMake: "Canon")
        let nikon = try makeTestJPEG(cameraMake: "Nikon")
        for index in 0..<1_200 {
            try (index.isMultiple(of: 2) ? canon : nikon)
                .write(to: mixed.appendingPathComponent("photo-\(index).jpg"))
        }
        for index in 0..<1_200 {
            try Data().write(to: mixed.appendingPathComponent("document-\(index).txt"))
        }
        try FileManager.default.createDirectory(
            at: mixed.appendingPathComponent("folder.jpg", isDirectory: true),
            withIntermediateDirectories: false)
        let secondImage = second.appendingPathComponent("second.jpg")
        try nikon.write(to: secondImage)

        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        defer { model.cleanup() }
        let start = ContinuousClock.now
        model.openFolder(FileItem(url: mixed, isDirectory: true))
        model.filterCriteria.selectedMakers = ["Canon"]
        try await eventually { !model.isLoading && !model.isLoadingMetadata }
        print("混在フォルダ 2,400 ファイルの一覧・メタデータ取得: \(start.duration(to: .now))")
        XCTAssertEqual(model.allFiles.count, 1_200)
        XCTAssertEqual(model.metadataCache.count, 1_200)
        XCTAssertEqual(model.availableMakers, ["Canon", "Nikon"])
        XCTAssertEqual(model.fileItems.count, 600)

        let selected = try XCTUnwrap(model.fileItems.first)
        model.selectFile(selected)
        model.filterCriteria.selectedMakers = ["Nikon"]
        XCTAssertEqual(model.fileItems.count, 600)
        XCTAssertNil(model.currentFile)
        XCTAssertTrue(model.selectedFiles.isEmpty)

        model.openFolder(FileItem(url: mixed, isDirectory: true))
        try await eventually { model.isLoadingMetadata }
        model.openFolder(FileItem(url: second, isDirectory: true))
        try await eventually { !model.isLoading && !model.isLoadingMetadata }
        XCTAssertEqual(model.metadataCache.keys.map(\.lastPathComponent), ["second.jpg"])
        XCTAssertEqual(model.availableMakers, ["Nikon"])
        XCTAssertEqual(model.fileItems.map(\.url), [secondImage.standardizedFileURL])
    }

    func testCatalogFiltersImmediatelyUsingCurrentScopeAndUnknownMetadata() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.currentContext
        let catalog = Catalog(context: context)
        catalog.id = UUID()
        catalog.name = "Filter"
        for (name, make) in [("A/one.jpg", "Canon"), ("B/two.png", nil)] {
            let item = MediaItem(context: context)
            item.id = UUID()
            item.originalPath = "/tmp/" + name
            item.fileName = URL(fileURLWithPath: name).lastPathComponent
            item.mediaType = "image"
            item.catalog = catalog
            if let make {
                let exif = ExifData(context: context)
                exif.id = UUID()
                exif.cameraMake = make
                item.exifData = exif
            }
        }
        try context.save()

        let model = MainViewModel(persistenceController: persistence, inMemory: true)
        defer { model.cleanup() }
        model.openCatalog(catalog)
        XCTAssertEqual(model.availableFileTypes, ["JPG", "PNG"])
        XCTAssertEqual(model.availableMakers, ["Unknown", "Canon"])
        model.filterCriteria.selectedMakers = ["Unknown"]
        XCTAssertEqual(model.fileItems.map(\.name), ["two.png"])

        for _ in 0..<8 {
            model.selectCatalogFolder(URL(fileURLWithPath: "/tmp/A", isDirectory: true))
            XCTAssertEqual(model.availableMakers, ["Canon"])
            model.selectCatalogFolder(URL(fileURLWithPath: "/tmp/B", isDirectory: true))
            XCTAssertEqual(model.availableFileTypes, ["PNG"])
            model.filterCriteria.selectedMakers = ["Unknown"]
            XCTAssertEqual(model.fileItems.map(\.name), ["two.png"])
        }
    }

    func testSQLiteCatalogSurvivesConcurrentImportsAndRepeatedReopen() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = CatalogPackage(url: directory.appendingPathComponent("Stress.svdata"))
        try package.ensureDirectoryStructure()
        let originals = directory.appendingPathComponent("Originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)

        let jpeg = try makeTestJPEG(cameraMake: "Canon")
        let fileCount = 1_250
        let files = try (0..<fileCount).map { index in
            let url = originals.appendingPathComponent("photo-\(index).jpg")
            try jpeg.write(to: url)
            return url
        }

        let model = PersistenceController(inMemory: true).container.managedObjectModel
        let catalogID = UUID()
        let start = ContinuousClock.now
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: package.databaseURL)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let catalog = Catalog(context: context)
        catalog.id = catalogID
        catalog.name = "Stress"
        try context.save()
        let objectID = catalog.objectID
        let repository = MediaRepository(context: context)
        async let first = repository.importMediaItems(from: [originals, files[0]], to: objectID)
        async let second = repository.importMediaItems(from: Array(files.suffix(100)), to: objectID)
        let initial = try await first
        let overlapping = try await second
        XCTAssertEqual(Set(initial + overlapping).count, fileCount)
        XCTAssertEqual(initial.count + overlapping.count, fileCount)
        let retry = try await repository.importMediaItems(from: [originals], to: objectID)
        XCTAssertTrue(retry.isEmpty)
        context.reset()
        try coordinator.remove(store)

        let firstTen = Set(files.prefix(10).map(\.path))
        for cycle in 0..<10 {
            let reopened = NSPersistentStoreCoordinator(managedObjectModel: model)
            let store = try reopened.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: package.databaseURL)
            let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            context.persistentStoreCoordinator = reopened
            let catalog = try XCTUnwrap(context.fetch(Catalog.fetchRequest()).first)
            let media = try MediaRepository(context: context).fetchMediaItems(in: catalog)
            XCTAssertEqual(catalog.id, catalogID)
            XCTAssertEqual(media.count, fileCount)
            XCTAssertEqual(Set(media.compactMap(\.originalPath)).count, fileCount)
            XCTAssertEqual(media.filter { $0.exifData?.cameraMake == "Canon" }.count, fileCount)
            let subset = media.filter { firstTen.contains($0.originalPath ?? "") }
            XCTAssertEqual(subset.count, 10)

            let collections = CollectionRepository(context: context)
            if cycle == 0 {
                let collection = try collections.createCollection(name: "Selected", in: catalog)
                try collections.addMediaItems(subset, to: collection)
            } else {
                let collection = try XCTUnwrap(collections.getCollections(in: catalog).first)
                XCTAssertEqual(collection.mediaItems?.count, 10)
                XCTAssertTrue(subset.allSatisfy { $0.rating == Int16(cycle % 6) && $0.isFavorite })
            }
            for item in subset {
                item.rating = Int16((cycle + 1) % 6)
                item.isFavorite = true
            }
            try context.save()
            context.reset()
            try reopened.remove(store)
        }
        print("SQLite カタログ 1,250 件の重複取り込み・10 回の再オープン: \(start.duration(to: .now))")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(40)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("読み込みが制限時間内に完了しませんでした。")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

func makeTestJPEG(cameraMake: String) throws -> Data {
    let pixels = try XCTUnwrap(CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try XCTUnwrap(pixels.makeImage())
    let data = NSMutableData()
    let writer = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, [
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: cameraMake]
    ] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    return data as Data
}
