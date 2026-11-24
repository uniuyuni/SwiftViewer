import CoreData
import XCTest
@testable import SwiftViewerCore

@MainActor
final class CatalogScaleTests: XCTestCase {
    func testCatalogImportBenchmark() async throws {
        guard let rawCount = ProcessInfo.processInfo.environment["SWIFTVIEWER_CATALOG_BENCHMARK_COUNT"],
              let count = Int(rawCount), count > 0 else {
            throw XCTSkip("件数は SWIFTVIEWER_CATALOG_BENCHMARK_COUNT で指定してください。")
        }
        let root = try makeTemporaryCatalogTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        let jpeg = try makeTestJPEG(cameraMake: "Canon")
        for start in stride(from: 0, to: count, by: 250) {
            let folder = photos.appendingPathComponent("folder-\(start)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in start..<min(start + 250, count) {
                try jpeg.write(to: folder.appendingPathComponent("photo-\(index).jpg"))
            }
        }
        let persistence = PersistenceController(inMemory: true)
        try await persistence.switchToCatalogAsync(at: root.appendingPathComponent("Catalog.sqlite"))
        let context = persistence.currentContext
        let catalog = try CatalogRepository(context: context).createCatalog(name: "Benchmark")
        let repository = MediaRepository(context: context)
        let model = MainViewModel(persistenceController: persistence, inMemory: true)
        model.openCatalog(catalog)
        defer { model.cleanup() }
        let clock = ContinuousClock()
        let start = clock.now
        let progress = CatalogBenchmarkProgress(start: start)
        var longestGap: Duration = .zero
        var heartbeats = 0
        let heartbeat = Task {
            var previous = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
                let now = clock.now
                longestGap = max(longestGap, previous.duration(to: now))
                heartbeats += 1
                previous = now
            }
        }
        defer { heartbeat.cancel() }
        let ids = try await repository.importMediaItems(from: [photos], to: catalog.objectID) { progress.record($0) }
        let importTime = start.duration(to: clock.now)
        XCTAssertEqual(ids.count, count)
        XCTAssertGreaterThan(heartbeats, 0)
        XCTAssertLessThan(longestGap, .seconds(2), "取り込み処理中にメインアクターが長時間応答しませんでした。")
        print("\(count) 枚取り込み: \(importTime)、メインアクター最大間隔: \(longestGap)")

        let refreshStart = clock.now
        await model.refreshCatalogAfterImport(catalog.objectID)
        // 次の心拍に、最後のメインアクター上の一覧反映時間も含める。
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.fileItems.count, count)
        XCTAssertEqual(model.metadataCache.count, count)
        XCTAssertLessThan(longestGap, .seconds(2), "一覧更新中にメインアクターが長時間応答しませんでした。")
        print("保存後の一覧更新: \(refreshStart.duration(to: clock.now))、更新込みの心拍最大間隔: \(longestGap)")

        let verifyStart = clock.now
        let request = MediaItem.fetchRequest()
        request.predicate = NSPredicate(format: "catalog == %@", catalog)
        XCTAssertEqual(try context.count(for: request), count)
        let exif = NSFetchRequest<ExifData>(entityName: "ExifData")
        exif.predicate = NSPredicate(format: "cameraMake == %@", "Canon")
        XCTAssertEqual(try context.count(for: exif), count)
        print("保存後の件数・EXIF 検証: \(verifyStart.duration(to: clock.now))")
        let retryStart = clock.now
        let duplicateIDs = try await repository.importMediaItems(from: [photos], to: catalog.objectID)
        XCTAssertTrue(duplicateIDs.isEmpty)
        XCTAssertEqual(try context.count(for: request), count)
        print("同じ \(count) 枚の再取り込み: \(retryStart.duration(to: clock.now))")
    }
}

private final class CatalogBenchmarkProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let start: ContinuousClock.Instant
    private var lastPercent = 0

    init(start: ContinuousClock.Instant) { self.start = start }

    func record(_ value: Double) {
        let percent = Int((value * 100).rounded())
        lock.lock()
        defer { lock.unlock() }
        for mark in [5, 10, 20, 40, 60, 80, 95, 100] where mark <= percent && mark > lastPercent {
            let line = "取り込み進捗 \(mark)%: \(start.duration(to: .now))\n"
            FileHandle.standardError.write(Data(line.utf8))
            lastPercent = mark
        }
    }
}

func makeTemporaryCatalogTestDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.resolvingSymlinksInPath()
}
