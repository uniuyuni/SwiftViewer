import CoreData
import SQLite3
import XCTest
@testable import SwiftViewerCore

@MainActor
final class CatalogMixedDurabilityTests: XCTestCase {
    func test120MixedCatalogCycles() async throws {
        let root = try makeTemporaryCatalogTestDirectory()
        let package = CatalogPackage(url: root.appendingPathComponent("Mixed.svdata"))
        try package.ensureDirectoryStructure()
        let cache = ThumbnailCacheService.shared
        let previousCache = cache.directory
        cache.updateCacheDirectory(to: package.thumbnailsURL)
        ThumbnailGenerationService.shared.cancelAll()
        ThumbnailGenerationService.shared.suspend()
        defer {
            ThumbnailGenerationService.shared.cancelAll()
            ThumbnailGenerationService.shared.resume()
            cache.updateCacheDirectory(to: previousCache)
            try? FileManager.default.removeItem(at: root)
        }

        let folder = root.appendingPathComponent("Photos", isDirectory: true)
        let nested = folder.appendingPathComponent("Nested", isDirectory: true)
        let sibling = root.appendingPathComponent("Photos-other", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("first.jpg")
        let second = nested.appendingPathComponent("second.jpg")
        let control = sibling.appendingPathComponent("control.jpg")
        let newPhoto = folder.appendingPathComponent("new.jpg")
        let jpeg = try makeTestJPEG(cameraMake: "Canon")
        try jpeg.write(to: first)
        try jpeg.write(to: second)
        try jpeg.write(to: control)
        let persistence = PersistenceController(inMemory: true)
        try await persistence.switchToCatalogAsync(at: package.databaseURL)
        let initial = persistence.currentContext
        let shadow = try CatalogRepository(context: initial).createCatalog(name: "Other catalog")
        let shadowUUID = try XCTUnwrap(shadow.id)
        let sourceRepository = MediaRepository(context: initial)
        _ = try await sourceRepository.importMediaItems(from: [first], to: shadow.objectID)
        let shadowPhoto = try XCTUnwrap(sourceRepository.fetchMediaItems(in: shadow).first)
        let shadowPreviewID = try XCTUnwrap(shadowPhoto.id)
        let store = try XCTUnwrap(cache.offlinePreviews(createIfNeeded: true))
        let pixels = try makeTestOfflinePreview()
        try store.save(pixels, for: shadowPreviewID)

        let clock = ContinuousClock()
        let started = clock.now
        let orders = independentOperationOrders(Array(MixedOperation.allCases))
        XCTAssertEqual(Set(orders).count, 120)
        for (cycle, order) in orders.enumerated() {
            if cycle > 0 && cycle.isMultiple(of: 10) {
                try await persistence.switchToCatalogAsync(at: package.databaseURL)
                try verifySQLite(package.databaseURL)
            }
            let context = persistence.currentContext
            let catalogs = CatalogRepository(context: context)
            let media = MediaRepository(context: context)
            let collections = CollectionRepository(context: context)
            let catalog = try catalogs.createCatalog(name: "Cycle \(cycle)")
            let other = try XCTUnwrap(catalogs.fetchCatalogs().first { $0.id == shadowUUID })
            let inputs = cycle.isMultiple(of: 2) ? [folder, first] : [first, second, second]
            let inserted = try await media.importMediaItems(from: inputs, to: catalog.objectID)
            XCTAssertEqual(inserted.count, 2, "cycle \(cycle)")
            _ = try await media.addMediaItem(from: control, to: catalog)
            var items = try media.fetchMediaItems(in: catalog)
            XCTAssertEqual(Set(items.compactMap(\.originalPath)), Set([first.path, second.path, control.path]))
            let photo = try XCTUnwrap(items.first { $0.originalPath == first.path })
            let nestedPhoto = try XCTUnwrap(items.first { $0.originalPath == second.path })
            let flag = Int16(cycle % 3 - 1)
            let model = MainViewModel(persistenceController: persistence, inMemory: true)
            model.openCatalog(catalog)
            var editedGroup: SwiftViewerCore.Collection?

            for operation in order {
                switch operation {
                case .rename:
                    try catalogs.renameCatalog(catalog, newName: "Renamed \(cycle)")
                    XCTAssertEqual(catalog.name, "Renamed \(cycle)")
                case .reimport:
                    let duplicates = try await media.importMediaItems(from: inputs, to: catalog.objectID)
                    XCTAssertTrue(duplicates.isEmpty)
                case .editMetadata:
                    media.updateFavorite(for: [photo], isFavorite: true)
                    media.updateFlagStatus(for: [photo], status: flag)
                    photo.rating = Int16(cycle % 6)
                    photo.colorLabel = cycle.isMultiple(of: 2) ? "Red" : "Blue"
                    try context.save()
                case .editCollection:
                    let group = try collections.createCollection(name: "Selection", in: catalog)
                    try collections.addMediaItems([photo, nestedPhoto, photo], to: group)
                    try collections.renameCollection(group, to: "Group \(cycle)")
                    XCTAssertEqual(group.mediaItems?.count, 2)
                    try collections.removeMediaItems([nestedPhoto], from: group)
                    XCTAssertEqual(group.mediaItems?.count, 1)
                    XCTAssertEqual(group.name, "Group \(cycle)")
                    editedGroup = group
                case .optimize:
                    let orphan = UUID()
                    try store.save(pixels, for: orphan)
                    await model.removeOrphanedCatalogThumbnails()
                    XCTAssertFalse(store.contains(orphan))
                    XCTAssertTrue(store.contains(shadowPreviewID))
                }
            }
            let group = try XCTUnwrap(editedGroup)
            model.openCollection(group)
            XCTAssertEqual(model.fileItems.map(\.url), [first])
            model.filterCriteria.showOnlyFavorites = true
            XCTAssertEqual(model.fileItems.count, 1)
            model.filterCriteria.flagFilter = flag == 0 ? .unflagged : flag > 0 ? .pick : .reject
            XCTAssertEqual(model.fileItems.count, 1)
            if cycle.isMultiple(of: 2) { try collections.deleteCollection(group) }
            model.selectCatalogFolder(folder)
            XCTAssertEqual(model.fileItems.map(\.url), [first])
            XCTAssertEqual(model.fileItems.first?.rating, Int(cycle % 6))

            try jpeg.write(to: newPhoto)
            try FileManager.default.removeItem(at: second)
            var updates: MainViewModel.CatalogUpdateStats
            if cycle.isMultiple(of: 3) {
                updates = await model.checkForUpdates(catalog: catalog, scope: folder)
                XCTAssertTrue(updates.added.contains { $0.path == newPhoto.path })
                XCTAssertTrue(updates.removed.contains { $0.path == second.path })
            } else {
                updates = MainViewModel.CatalogUpdateStats()
                updates.added = [newPhoto]
                updates.removed = [second]
            }
            if cycle.isMultiple(of: 3) { updates.updated.append(control) }
            updates.metadataMismatches = [first]
            let strategy: MainViewModel.MetadataResolutionStrategy = cycle.isMultiple(of: 2) ? .preferFile : .preferCatalog
            model.performCatalogUpdate(catalog: catalog, stats: updates, strategy: strategy)
            try await waitForUpdate(model)
            items = try media.fetchMediaItems(in: catalog)
            XCTAssertEqual(Set(items.compactMap(\.originalPath)), Set([first.path, control.path, newPhoto.path]))

            let single = cycle.isMultiple(of: 2) ? first : newPhoto
            let singleItem = try XCTUnwrap(model.fileItems.first { $0.url == single })
            model.deleteFile(singleItem)
            XCTAssertFalse(try media.fetchMediaItems(in: catalog).contains { $0.originalPath == single.path })
            XCTAssertEqual(try media.fetchMediaItems(in: other).map(\.originalPath), [first.path])
            XCTAssertTrue(FileManager.default.fileExists(atPath: single.path))
            try await model.removeCatalogFolder(folder)
            XCTAssertEqual(try media.fetchMediaItems(in: catalog).map(\.originalPath), [control.path])
            XCTAssertTrue(FileManager.default.fileExists(atPath: newPhoto.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: control.path))
            if !cycle.isMultiple(of: 2) {
                XCTAssertEqual(group.mediaItems?.count ?? 0, 0)
                try collections.deleteCollection(group)
            }

            let controlItem = try XCTUnwrap(media.fetchMediaItems(in: catalog).first)
            let previewID = try XCTUnwrap(controlItem.id)
            try store.save(pixels, for: previewID)
            model.cleanup()
            try catalogs.deleteCatalog(catalog)
            // オフライン画像はメインスレッドの外でまとめて消すので、終わるまで待つ。
            for _ in 0..<500 where store.contains(previewID) { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(store.contains(previewID))
            XCTAssertEqual(try catalogs.fetchCatalogs().count, 1)
            XCTAssertEqual(try media.fetchMediaItems(in: other).count, 1)

            try FileManager.default.removeItem(at: newPhoto)
            try jpeg.write(to: second)
            ThumbnailGenerationService.shared.cancelAll()
            if (cycle + 1).isMultiple(of: 20) {
                FileHandle.standardError.write(Data("混合耐久テスト \(cycle + 1)/120 周完了\n".utf8))
            }
        }
        try verifySQLite(package.databaseURL, thorough: true)
        print("混合耐久テスト 120 周: \(started.duration(to: .now))、SQLite 整合性正常")
    }

    func testFolderImportEntryPointPublishesProgressAndRefreshesTheCatalog() async throws {
        let root = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let photo = photos.appendingPathComponent("visible.jpg")
        try makeTestJPEG(cameraMake: "Canon").write(to: photo)
        let persistence = PersistenceController(inMemory: true)
        try await persistence.switchToCatalogAsync(at: root.appendingPathComponent("Catalog.sqlite"))
        let catalog = try CatalogRepository(context: persistence.currentContext).createCatalog(name: "Import UI")
        let model = MainViewModel(persistenceController: persistence, inMemory: true)
        defer {
            model.cleanup()
            ThumbnailGenerationService.shared.cancelAll()
        }
        model.openCatalog(catalog)
        model.importFolderToCatalog(url: photos)
        XCTAssertTrue(model.isImporting)
        XCTAssertEqual(model.pendingImports, [photos])
        let deadline = ContinuousClock.now + .seconds(10)
        while model.isImporting, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(model.isImporting)
        XCTAssertFalse(model.showError)
        XCTAssertTrue(model.pendingImports.isEmpty)
        XCTAssertEqual(model.importProgress, 1)
        XCTAssertEqual(model.fileItems.map(\.url), [photo])
        XCTAssertEqual(model.metadataCache[photo]?.cameraMake, "Canon")
    }

    private enum MixedOperation: CaseIterable {
        case rename, reimport, editMetadata, editCollection, optimize
    }

    private func independentOperationOrders(_ operations: [MixedOperation]) -> [[MixedOperation]] {
        guard !operations.isEmpty else { return [[]] }
        return operations.indices.flatMap { index in
            var remaining = operations
            let first = remaining.remove(at: index)
            return independentOperationOrders(remaining).map { [first] + $0 }
        }
    }

    func testCancellationDuringInsertionRollsBackAndCanRetry() async throws {
        let root = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let jpeg = try makeTestJPEG(cameraMake: "Canon")
        for index in 0..<600 {
            try jpeg.write(to: photos.appendingPathComponent("\(index).jpg"))
        }
        let persistence = PersistenceController(inMemory: true)
        let database = root.appendingPathComponent("Catalog.sqlite")
        try await persistence.switchToCatalogAsync(at: database)
        let context = persistence.currentContext
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Cancellation")
        let id = catalog.objectID
        let repository = MediaRepository(context: context)
        let reached = AsyncStream<Void>.makeStream()
        let resumeWrite = DispatchSemaphore(value: 0)
        let writer = Task {
            try await repository.importMediaItems(from: [photos], to: id) { progress in
                if progress > 0.8 && progress < 0.95 {
                    reached.continuation.yield(())
                    reached.continuation.finish()
                    _ = resumeWrite.wait(timeout: .now() + 5)
                }
            }
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(20))
            reached.continuation.finish()
        }
        var iterator = reached.stream.makeAsyncIterator()
        let paused = await iterator.next()
        writer.cancel()
        resumeWrite.signal()
        timeout.cancel()
        XCTAssertNotNil(paused, "書き込み途中の検証地点に到達しませんでした。")
        do {
            _ = try await writer.value
            XCTFail("取り込みが中止されませんでした。")
        } catch is CancellationError {
            XCTAssertTrue(try repository.fetchMediaItems(in: catalog).isEmpty)
        }
        try verifySQLite(database)
        let result = try await repository.importMediaItems(from: [photos], to: id)
        XCTAssertEqual(result.count, 600)
        try verifySQLite(database)
    }

    private func waitForUpdate(_ model: MainViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while model.isSyncingCatalog {
            guard ContinuousClock.now < deadline else {
                XCTFail("カタログ更新が制限時間内に終わりませんでした。")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(model.showError, model.errorMessage)
    }
}

private func verifySQLite(_ url: URL, thorough: Bool = false) throws {
    var database: OpaquePointer?
    let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
    defer { sqlite3_close(database) }
    XCTAssertEqual(opened, SQLITE_OK)
    guard opened == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
    var statement: OpaquePointer?
    let command = thorough ? "PRAGMA integrity_check" : "PRAGMA quick_check"
    let prepared = sqlite3_prepare_v2(database, command, -1, &statement, nil)
    defer { sqlite3_finalize(statement) }
    XCTAssertEqual(prepared, SQLITE_OK)
    guard prepared == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW,
          let text = sqlite3_column_text(statement, 0) else { throw CocoaError(.fileReadCorruptFile) }
    XCTAssertEqual(String(cString: text), "ok")
}
