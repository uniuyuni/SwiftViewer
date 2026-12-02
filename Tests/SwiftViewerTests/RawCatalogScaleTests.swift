import SQLite3
import CoreData
import ImageIO
import XCTest
@testable import SwiftViewerCore

@MainActor
final class RawCatalogScaleTests: XCTestCase {
    func testImportOneHundredThousandRawPaths() async throws {
        let (samples, root, count) = try inputs()
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for start in stride(from: 0, to: count, by: 250) {
            let folder = photos.appendingPathComponent("album-\(start)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in start..<min(count, start + 250) {
                let sample = samples[i % samples.count]
                let path = folder.appendingPathComponent("image-\(i).\(sample.pathExtension)")
                if !FileManager.default.fileExists(atPath: path.path) {
                    try FileManager.default.linkItem(at: sample, to: path)
                }
            }
        }

        let persistence = PersistenceController(inMemory: true)
        try await persistence.switchToCatalogAsync(at: root.appendingPathComponent("Catalog.sqlite"))
        let context = persistence.currentContext
        let catalogRepository = CatalogRepository(context: context)
        let catalog: Catalog
        if let existing = try catalogRepository.fetchCatalogs().first {
            catalog = existing
        } else {
            catalog = try catalogRepository.createCatalog(name: "RAW benchmark")
        }
        let request = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "catalog == %@", catalog)
        let initialCount = try context.count(for: request)
        let stopwatch = ContinuousClock.now
        let progress = RawScaleProgress(start: stopwatch)
        let ids = try await MediaRepository(context: context)
            .importMediaItems(from: [photos], to: catalog.objectID) { progress.record($0) }
        print("RAW 登録 \(count) 件、追加 \(ids.count) 件、\(stopwatch.duration(to: .now))")
        XCTAssertEqual(ids.count, count - initialCount)
        XCTAssertEqual(try context.count(for: request), count)

        let model = MainViewModel(persistenceController: persistence, inMemory: true)
        defer { model.cleanup() }
        let opening = ContinuousClock.now
        model.openCatalog(catalog)
        while model.isLoading {
            guard opening.duration(to: .now) < .seconds(180) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.fileItems.count, count)
        XCTAssertEqual(model.metadataCache.values.compactMap(\.cameraModel).count, count)
        print("RAW カタログ一覧 \(count) 件、\(opening.duration(to: .now))")
    }

    func testBuildAllRawPreviewsAndPrioritizeVisibleRequests() async throws {
        let (samples, root, count) = try inputs()
        let database = root.appendingPathComponent("Catalog.sqlite")
        guard FileManager.default.fileExists(atPath: database.path) else {
            throw XCTSkip("先に RAW 登録ベンチマークを実行してください。")
        }
        let persistence = PersistenceController(inMemory: true)
        try await persistence.switchToCatalogAsync(at: database)
        let context = persistence.currentContext
        let catalog = try XCTUnwrap(CatalogRepository(context: context).fetchCatalogs().first)
        let request = NSFetchRequest<NSManagedObjectID>(entityName: "MediaItem")
        request.resultType = .managedObjectIDResultType
        request.predicate = NSPredicate(format: "catalog == %@", catalog)
        let ids = try context.fetch(request)
        XCTAssertEqual(ids.count, count)

        let previewDirectory = root.appendingPathComponent("Thumbnails", isDirectory: true)
        let cache = ThumbnailCacheService(directory: previewDirectory)
        let service = ThumbnailGenerationService(persistence: persistence, cache: cache)
        let oldSize = UserDefaults.standard.object(forKey: "previewImageSize")
        UserDefaults.standard.set(1024, forKey: "previewImageSize")
        defer {
            service.cancelAll()
            UserDefaults.standard.set(oldSize, forKey: "previewImageSize")
        }

        let clock = ContinuousClock()
        let started = clock.now
        var longestGap: Duration = .zero
        let heartbeat = Task {
            var latest = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                longestGap = max(longestGap, latest.duration(to: clock.now))
                latest = clock.now
            }
        }
        defer { heartbeat.cancel() }
        service.enqueue(items: ids)
        try await Task.sleep(for: .milliseconds(80))
        // 実 RAW の要求をプレビュー作成の最中に追加し、古いスクロール要求は取り消す。
        let size = CGSize(width: 192, height: 192)
        let obsolete = (0..<40).map { index in
            Task {
                await ThumbnailGenerator.shared.generateThumbnail(
                    for: samples[index % samples.count], size: size,
                    revision: Date(timeIntervalSinceReferenceDate: Double(index + 1)))
            }
        }
        obsolete.forEach { $0.cancel() }
        let visibleStarted = clock.now
        let firstVisible = await ThumbnailGenerator.shared.generateThumbnail(for: samples[0], size: size)
        let visibleTime = visibleStarted.duration(to: clock.now)
        XCTAssertNotNil(firstVisible)
        print("大量生成中の可視サムネイル: \(visibleTime)")
        XCTAssertLessThan(visibleTime, .seconds(2))
        for task in obsolete { _ = await task.value }

        var logged = 0
        while service.isGenerating {
            try await Task.sleep(for: .milliseconds(250))
            guard started.duration(to: .now) < .seconds(max(2400, count * 2)) else { throw CancellationError() }
            let percent = Int(service.progress * 100)
            if percent / 5 > logged / 5 {
                logged = percent
                FileHandle.standardError.write(Data(
                    "RAW プレビュー \(percent)% 残り \(service.remainingCount) 件、\(started.duration(to: .now))\n".utf8))
            }
        }
        let duration = started.duration(to: clock.now)
        XCTAssertEqual(service.incompleteCount, 0)
        XCTAssertLessThan(longestGap, .seconds(2))

        let (savedCount, sample) = try previewCheckpoint(in: previewDirectory)
        XCTAssertEqual(savedCount, count)
        let files = try FileManager.default.contentsOfDirectory(atPath: previewDirectory.path)
        XCTAssertFalse(files.contains { $0.hasSuffix(".jpg") })
        let source = try XCTUnwrap(CGImageSourceCreateWithData(try XCTUnwrap(sample.first?.value) as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(max(image.width, image.height), 1024)
        print("RAW プレビュー \(count) 件、\(duration)、メインアクター最大間隔 \(longestGap)")
    }

    func testResumeRawPreviewQueueFromDiskCheckpoint() async throws {
        let (_, root, count) = try inputs()
        let directory = root.appendingPathComponent("Thumbnails", isDirectory: true)
        guard FileManager.default.fileExists(atPath: OfflinePreviewStore.databaseURL(in: directory).path) else {
            throw XCTSkip("途中まで生成された RAW の HEIC 試験キャッシュを指定してください。")
        }
        let (baseline, preserved) = try previewCheckpoint(in: directory)
        guard baseline > 0, baseline + 100 < count else {
            throw XCTSkip("途中まで生成された RAW の HEIC 試験キャッシュを指定してください。")
        }

        let persistence = PersistenceController(inMemory: true)
        try await persistence.switchToCatalogAsync(at: root.appendingPathComponent("Catalog.sqlite"))
        let context = persistence.currentContext
        let request = NSFetchRequest<NSManagedObjectID>(entityName: "MediaItem")
        request.resultType = .managedObjectIDResultType
        let ids = try context.fetch(request)
        XCTAssertEqual(ids.count, count)

        let cache = ThumbnailCacheService(directory: directory)
        let service = ThumbnailGenerationService(persistence: persistence, cache: cache)
        let oldSize = UserDefaults.standard.object(forKey: "previewImageSize")
        UserDefaults.standard.set(1024, forKey: "previewImageSize")
        defer {
            service.cancelAll()
            UserDefaults.standard.set(oldSize, forKey: "previewImageSize")
        }

        let started = ContinuousClock.now
        let target = baseline + 100
        service.enqueue(items: ids)
        var generated = baseline
        while service.isGenerating, generated < target, started.duration(to: .now) < .seconds(300) {
            try await Task.sleep(for: .milliseconds(500))
            generated = try previewCheckpoint(in: directory).0
        }
        service.cancelAll()

        XCTAssertGreaterThanOrEqual(generated, target)
        let (_, current) = try previewCheckpoint(in: directory, ids: Array(preserved.keys))
        XCTAssertEqual(current, preserved)
        print("RAW プレビュー中断後の再開: 既存 \(baseline) 件、確認時点 \(generated) 件、\(started.duration(to: .now))")
    }

    private func previewCheckpoint(in directory: URL, ids: [String]? = nil) throws -> (Int, [String: Data]) {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        let url = OfflinePreviewStore.databaseURL(in: directory)
        XCTAssertEqual(sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        let handle = try XCTUnwrap(database)
        sqlite3_busy_timeout(handle, 5000)

        var countQuery: OpaquePointer?
        defer { sqlite3_finalize(countQuery) }
        XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT count(*) FROM previews", -1, &countQuery, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(countQuery), SQLITE_ROW)
        let count = Int(sqlite3_column_int64(countQuery, 0))

        var dataQuery: OpaquePointer?
        defer { sqlite3_finalize(dataQuery) }
        let sql = ids.map { values in
            let placeholders = Array(repeating: "?", count: values.count).joined(separator: ",")
            return "SELECT id, payload FROM previews WHERE id IN (\(placeholders))"
        } ?? "SELECT id, payload FROM previews ORDER BY id LIMIT 24"
        XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &dataQuery, nil), SQLITE_OK)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in (ids ?? []).enumerated() {
            XCTAssertEqual(sqlite3_bind_text(dataQuery, Int32(index + 1), id, -1, transient), SQLITE_OK)
        }
        var rows: [String: Data] = [:]
        while sqlite3_step(dataQuery) == SQLITE_ROW {
            let id = String(cString: try XCTUnwrap(sqlite3_column_text(dataQuery, 0)))
            let bytes = try XCTUnwrap(sqlite3_column_blob(dataQuery, 1))
            rows[id] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(dataQuery, 1)))
        }
        return (count, rows)
    }

    func testRawFolderSwitchPublishesRowsWhileMetadataIsPending() async throws {
        let (samples, root, _) = try inputs()
        let first = root.appendingPathComponent("Photos/album-0", isDirectory: true)
        let second = root.appendingPathComponent("Photos/album-250", isDirectory: true)
        guard FileManager.default.fileExists(atPath: first.path),
              FileManager.default.fileExists(atPath: second.path) else { throw XCTSkip("先に RAW の登録が必要です。") }
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        defer { model.cleanup() }
        let initial = ContinuousClock.now
        model.openFolder(FileItem(url: first, isDirectory: true))
        try await waitForFolderRows(model, folder: first)
        let firstTime = initial.duration(to: .now)
        XCTAssertTrue(model.isLoadingMetadata)
        XCTAssertEqual(model.fileItems.count, 250)

        let thumbSize = CGSize(width: 192, height: 192)
        let previous = model.fileItems.prefix(40).map { item in
            Task {
                await ThumbnailGenerator.shared.loadVisibleThumbnail(
                    for: item.url, id: item.uuid, size: thumbSize, orientation: item.orientation,
                    revision: item.modificationDate)
            }
        }
        let switched = ContinuousClock.now
        model.openFolder(FileItem(url: second, isDirectory: true))
        previous.forEach { $0.cancel() }
        try await waitForFolderRows(model, folder: second)
        let secondTime = switched.duration(to: .now)
        let file = try XCTUnwrap(model.fileItems.last)
        let visible = ContinuousClock.now
        let image = await ThumbnailGenerator.shared.loadVisibleThumbnail(
            for: file.url, id: file.uuid, size: thumbSize, orientation: file.orientation, revision: file.modificationDate)
        XCTAssertNotNil(image)
        XCTAssertTrue(model.fileItems.allSatisfy { $0.url.deletingLastPathComponent().path == second.path })
        print("RAW フォルダ初回一覧 \(firstTime)、切り替え \(secondTime)、移動先のサムネイル \(visible.duration(to: .now))")
        for task in previous { _ = await task.value }
        XCTAssertFalse(samples.isEmpty)
    }

    private func waitForFolderRows(_ model: MainViewModel, folder: URL) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isLoading || model.fileItems.first?.url.deletingLastPathComponent().path != folder.path {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func inputs() throws -> ([URL], URL, Int) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SWIFTVIEWER_RAW_SCALE_SAMPLES"],
              let rawCount = env["SWIFTVIEWER_RAW_SCALE_COUNT"],
              let count = Int(rawCount), count > 0 else {
            throw XCTSkip("RAW サンプルと件数の環境変数を指定してください。")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let extensions = Set(FileConstants.rawExtensions)
        let samples = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
            .filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
        XCTAssertFalse(samples.isEmpty)
        guard !samples.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        let workspace = directory.appendingPathComponent("scale-\(count)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return (samples, workspace, count)
    }
}


private final class RawScaleProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let start: ContinuousClock.Instant
    private var last = 0

    init(start: ContinuousClock.Instant) { self.start = start }

    func record(_ progress: Double) {
        lock.withLock {
            let percent = Int((progress * 100).rounded())
            if percent / 10 > last / 10 {
                last = percent
                FileHandle.standardError.write(Data(
                    "RAW 登録進捗 \(percent)%、\(start.duration(to: .now))\n".utf8))
            }
        }
    }
}
