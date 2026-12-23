import AppKit
import CoreData
import XCTest

@testable import SwiftViewerCore

/// レビューで見つかった不具合の回帰テスト。
@MainActor
final class ReviewFixTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReviewFix-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFile(_ path: String, _ data: Data = Data("a".utf8)) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func makeModel() -> (MainViewModel, PersistenceController) {
        let persistence = PersistenceController(inMemory: true)
        return (MainViewModel(persistenceController: persistence, inMemory: true), persistence)
    }

    @discardableResult
    private func record(_ path: String, in catalog: Catalog, _ context: NSManagedObjectContext) -> MediaItem {
        let item = MediaItem(context: context)
        item.id = UUID()
        item.originalPath = path
        item.catalog = catalog
        return item
    }

    // MARK: ファイル操作

    func testPlacingACopyNeverReplacesAFileCreatedMeanwhile() throws {
        let temporary = try makeFile("dest/.tmp", Data("copy".utf8))
        let other = try makeFile("dest/a.jpg", Data("someone else".utf8))
        XCTAssertThrowsError(try FileTransfer.place(temporary, at: other)) {
            XCTAssertEqual($0 as? FileTransfer.TransferError, .destinationExists(other))
        }
        XCTAssertEqual(try Data(contentsOf: other), Data("someone else".utf8))
    }

    func testCopyKeepsLockedFlagAndLeavesNoTemporaryFile() throws {
        let source = try makeFile("src/a.jpg")
        XCTAssertEqual(chflags(source.path, UInt32(UF_IMMUTABLE)), 0)
        let folder = root.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copied = try FileTransfer.copy(source, into: folder)
        var info = stat()
        XCTAssertEqual(lstat(copied.path, &info), 0)
        XCTAssertNotEqual(info.st_flags & UInt32(UF_IMMUTABLE), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["a.jpg"])
        _ = chflags(source.path, 0)
        _ = chflags(copied.path, 0)
    }

    func testCrossVolumeMoveSucceedsWithWarningWhenSourceCannotBeTrashed() throws {
        let source = try makeFile("src/a.jpg")
        let folder = root.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var warnings: [Error] = []
        let moved = try FileTransfer.move(
            source, into: folder, onWarning: { warnings.append($0) }, sameVolume: false,
            trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(warnings.count, 1)
    }

    func testPhotosLibraryOriginalsCannotBeMovedOrDeleted() throws {
        let original = try makeFile("P.photoslibrary/originals/A/a.jpg")
        XCTAssertThrowsError(try FileTransfer.move(original, into: root))
        XCTAssertThrowsError(try FileOperationService.shared.deleteFile(at: original))
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertFalse(FileTransfer.isInsidePhotosLibrary(root.appendingPathComponent("P.photoslibrary")))
    }

    // MARK: 詳細コピー

    func testSameSizeAndTimeButDifferentContentIsNotTreatedAsCopied() throws {
        let first = try makeFile("card1/IMG_0001.CR3", Data("camera A".utf8))
        let second = try makeFile("card2/IMG_0001.CR3", Data("camera B".utf8))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for url in [first, second] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        let folder = root.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(
            AdvancedCopyPlanner.copy(first, into: folder), .copied(folder.appendingPathComponent("IMG_0001.CR3")))
        XCTAssertEqual(
            AdvancedCopyPlanner.copy(second, into: folder), .copied(folder.appendingPathComponent("IMG_0001_2.CR3")))
    }

    func testRawAndJpegOfOneShotGetTheSameSuffix() throws {
        _ = try makeFile("dest/IMG_0001.CR3", Data("other camera".utf8))
        let files = [
            try makeFile("card/IMG_0001.CR3", Data("raw".utf8)), try makeFile("card/IMG_0001.JPG", Data("jpg".utf8)),
        ]
        XCTAssertEqual(AdvancedCopyPlanner.pairGroups(files), [files])
        let folder = root.appendingPathComponent("dest")
        XCTAssertEqual(AdvancedCopyPlanner.copy(group: files, into: folder), [
            .copied(folder.appendingPathComponent("IMG_0001_2.CR3")),
            .copied(folder.appendingPathComponent("IMG_0001_2.JPG")),
        ])
    }

    func testDateFolderNamesUseGregorianCalendar() {
        let formatter = AdvancedCopyPlanner.formatter("yyyy")
        XCTAssertEqual(formatter.calendar.identifier, .gregorian)
        XCTAssertEqual(formatter.locale.identifier, "en_US_POSIX")
    }

    // MARK: 選択とメタデータ

    func testRatingKeepsCurrentItemAndNavigation() {
        let (model, _) = makeModel()
        let items = (0..<4).map { FileItem(url: root.appendingPathComponent("\($0).jpg"), isDirectory: false) }
        model.allFiles = items
        model.fileItems = items
        model.selectFile(items[2])
        model.updateRating(for: items[2], rating: 3)
        XCTAssertEqual(model.currentFile?.rating, 3)
        XCTAssertEqual(model.selectedFiles.first?.rating, 3)
        XCTAssertTrue(model.isSelected(model.fileItems[2]))
        model.moveRight()
        XCTAssertEqual(model.currentFile?.id, items[3].id)
    }

    func testPhotosModeIgnoresMetadataEditsAndDeletion() throws {
        let (model, _) = makeModel()
        let url = try makeFile("a.jpg")
        let item = FileItem(url: url, isDirectory: false)
        model.fileItems = [item]
        model.allFiles = [item]
        model.selectedPhotosGroupID = "library/date"
        model.updateRating(for: [item], rating: 5)
        model.updateColorLabel(for: [item], label: "Red")
        model.toggleFavorite(for: [item])
        model.setFlagStatus(for: [item], status: 1)
        model.applyLensMetadata(for: [item], field: .lensModel("X"))
        model.deleteFile(item)
        XCTAssertEqual(model.fileItems, [item])
        XCTAssertTrue(model.metadataCache.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(model.showError)
    }

    func testFolderModeUpdatesEveryCatalogRecordAndSkipsRaw() async throws {
        let (model, persistence) = makeModel()
        let context = persistence.container.viewContext
        let jpg = try makeFile("a.jpg")
        let raw = try makeFile("a.ARW")
        let repository = CatalogRepository(context: context)
        let first = try repository.createCatalog(name: "A")
        let second = try repository.createCatalog(name: "B")
        let records = [record(jpg.path, in: first, context), record(jpg.path, in: second, context),
                       record(raw.path, in: first, context)]
        try context.save()
        model.appMode = .folders
        let items = [
            FileItem(url: jpg, isDirectory: false, uuid: records[0].id),
            FileItem(url: raw, isDirectory: false, uuid: records[2].id),
        ]
        model.updateRating(for: items, rating: 4)
        for _ in 0..<100 where records[1].rating != 4 {
            try await Task.sleep(for: .milliseconds(20))
            context.refreshAllObjects()
        }
        XCTAssertEqual(records.map(\.rating), [4, 4, 0])
    }

    func testSortOrderAndDirectionAreRestored() {
        let keys = ["defaultSortOrder", "isSortAscending"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { zip(keys, saved).forEach { UserDefaults.standard.set($1, forKey: $0) } }
        let persistence = PersistenceController(inMemory: true)
        let first = MainViewModel(persistenceController: persistence)
        first.sortOption = .size
        first.isSortAscending = false
        let second = MainViewModel(persistenceController: persistence)
        XCTAssertEqual(second.sortOption, .size)
        XCTAssertFalse(second.isSortAscending)
    }

    // MARK: カタログ

    func testMovingOntoPathOfStaleRecordLeavesOneRecord() async throws {
        let (model, persistence) = makeModel()
        let context = persistence.container.viewContext
        let source = try makeFile("src/a.jpg")
        let folder = root.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("a.jpg")
        let catalog = try CatalogRepository(context: context).createCatalog(name: "A")
        let moving = record(source.path, in: catalog, context)
        moving.rating = 5
        record(destination.path, in: catalog, context)  // ゴミ箱へ入れたファイルの記録
        try context.save()

        model.moveFile(FileItem(url: source, isDirectory: false), to: folder)
        let request = MediaItem.fetchRequest()
        var records: [MediaItem] = []
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(20))
            context.refreshAllObjects()
            records = try context.fetch(request)
            if records.count == 1 { break }
        }
        XCTAssertEqual(records.map(\.originalPath), [destination.path])
        XCTAssertEqual(records.first?.rating, 5)
    }

    func testImportInBatchesImportsEverything() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let catalog = try CatalogRepository(context: context).createCatalog(name: "A")
        let files = try (0..<5).map { try makeFile("in/\($0).jpg") }
        let batchSize = MediaRepository.importBatchSize
        MediaRepository.importBatchSize = 2
        defer { MediaRepository.importBatchSize = batchSize }
        let ids = try await MediaRepository(context: context)
            .importMediaItems(from: files, to: catalog.objectID, progress: nil)
        XCTAssertEqual(ids.count, 5)
        XCTAssertFalse(ids.contains(where: \.isTemporaryID))
        XCTAssertEqual(try MediaRepository(context: context).fetchMediaItems(in: catalog).count, 5)
    }

    // MARK: 監視とドラッグ

    func testChangeWhileSuspendedIsReportedOnResume() async throws {
        let monitor = FileSystemMonitor()
        let reported = expectation(description: "resume")
        reported.assertForOverFulfill = false
        var resumed = false
        monitor.startMonitoring(url: root) {
            XCTAssertTrue(resumed)
            reported.fulfill()
        }
        monitor.suspend()
        _ = try makeFile("new.jpg")
        try await Task.sleep(for: .milliseconds(300))
        resumed = true
        monitor.resume()
        await fulfillment(of: [reported], timeout: 2)
        monitor.stopMonitoring()
    }

    func testRecursiveMonitorSeesChangesInSubfolders() async throws {
        let folder = root.appendingPathComponent("sub/deeper")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(500))
        let monitor = FileSystemMonitor()
        let reported = expectation(description: "subfolder")
        reported.assertForOverFulfill = false
        monitor.startMonitoring(url: root, recursive: true) { reported.fulfill() }
        try await Task.sleep(for: .milliseconds(300))
        _ = try makeFile("sub/deeper/new.jpg")
        await fulfillment(of: [reported], timeout: 5)
        monitor.stopMonitoring()
    }

    func testStaleDragStateIsNotUsedForAnotherDrop() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ReviewFix-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let dragged = root.appendingPathComponent("a.jpg")
        DragState.shared.startDrag(url: dragged)
        defer { DragState.shared.clear() }
        pasteboard.clearContents()
        pasteboard.writeObjects([root.appendingPathComponent("b.jpg") as NSURL])
        XCTAssertNil(DragState.shared.source(in: pasteboard))
        pasteboard.clearContents()
        pasteboard.writeObjects([dragged as NSURL])
        XCTAssertEqual(DragState.shared.source(in: pasteboard), dragged)
    }
}
