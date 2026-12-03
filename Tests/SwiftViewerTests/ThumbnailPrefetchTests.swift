import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

/// 見えていない項目のサムネイル先行作成（順番・取り消し・ディスク保存・優先度）。
@MainActor
final class ThumbnailPrefetchTests: XCTestCase {
    private func items(_ count: Int) -> [FileItem] {
        (0..<count).map { FileItem(url: URL(fileURLWithPath: "/tmp/prefetch-\($0).jpg"), isDirectory: false) }
    }

    private func index(of item: FileItem) -> Int {
        Int(item.url.deletingPathExtension().lastPathComponent.split(separator: "-").last!)!
    }

    func testStartsNextToVisibleRangeThenAlternatesOutward() async throws {
        var order: [Int] = []
        let finished = expectation(description: "finished")
        let prefetcher = ThumbnailPrefetcher(workerCount: 1) { item, _ in
            await MainActor.run { order.append(self.index(of: item)) }
            return true
        }
        prefetcher.onFinished = { finished.fulfill() }
        prefetcher.start(items: items(12), size: CGSize(width: 64, height: 64), visible: 5..<8)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(Array(order.prefix(4)), [8, 4, 9, 3], "見えている範囲のすぐ外から前後交互")
        XCTAssertTrue(Set(order).isDisjoint(with: 5..<8), "見えている項目はセルが読むので作らない")
        XCTAssertEqual(Set(order), Set(0..<12).subtracting(5..<8), "最後には見えていない全項目を作る")
        XCTAssertEqual(order.count, 9)
        XCTAssertEqual(prefetcher.completedCount, 9)
    }

    func testVisibleRangeChangeReprioritizesAndRestartCancelsOldFolder() async throws {
        var order: [Int] = []
        var gate: CheckedContinuation<Void, Never>?
        let prefetcher = ThumbnailPrefetcher(workerCount: 1) { item, _ in
            let index = await MainActor.run { () -> Int in
                let index = self.index(of: item)
                order.append(index)
                return index
            }
            if index == 1 { await withCheckedContinuation { continuation in Task { @MainActor in gate = continuation } } }
            return true
        }
        prefetcher.start(items: items(100), size: CGSize(width: 64, height: 64), visible: 0..<1)
        while gate == nil { try await Task.sleep(for: .milliseconds(5)) }
        // 1件目（見えている 0 のすぐ下）の作成中に表示範囲が 50 付近へ移ったら、次はそのすぐ外から作る。
        prefetcher.updateVisible(50..<52)
        gate?.resume()
        while order.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Array(order.prefix(3)), [1, 52, 49])

        // 別のフォルダに切り替えたら、前のフォルダの残りは作らない。
        prefetcher.start(items: [], size: CGSize(width: 64, height: 64), visible: 0..<0)
        let countAfterCancel = order.count
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertLessThanOrEqual(order.count, countAfterCancel + 1)
        XCTAssertFalse(prefetcher.isRunning)
    }

    func testBackgroundWorkDoesNotReduceVisibleSlots() async throws {
        let limiter = ImageWorkLimiter()
        for _ in 0..<3 { let ok = await limiter.acquire(.background); XCTAssertTrue(ok) }
        // 先行作成が枠を使っていても、表示用は従来どおり4件まで同時に始められる。
        for _ in 0..<4 { let ok = await limiter.acquire(.visible); XCTAssertTrue(ok) }
        // 表示用の枠が埋まっている間は、先行作成を新しく始めない。
        await limiter.release(.background)
        let waiting = Task { await limiter.acquire(.background) }
        let deadline = ContinuousClock.now + .seconds(2)
        while await limiter.waitingCount != 1, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        let count = await limiter.waitingCount
        XCTAssertEqual(count, 1)
        await limiter.release(.visible)
        let started = await waiting.value
        XCTAssertTrue(started)
        for _ in 0..<3 { await limiter.release(.visible) }
        for _ in 0..<3 { await limiter.release(.background) }
    }

    func testDiskCacheKeepsProfileAndDepth() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("disk-cache-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailDiskCache(directory: directory)
        for (name, depth) in [(CGColorSpace.displayP3, 8), (CGColorSpace.adobeRGB1998, 16)] {
            let space = try XCTUnwrap(CGColorSpace(name: name))
            let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: depth,
                                                  bytesPerRow: 0, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: [0, 1, 0.25, 1])))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
            let image = try XCTUnwrap(context.makeImage())
            let key = "\(name)-\(depth)"
            cache.store(image, forKey: key)
            cache.waitForPendingWrites()
            XCTAssertTrue(cache.contains(key))
            let loaded = try XCTUnwrap(cache.image(forKey: key))
            XCTAssertEqual(loaded.colorSpace?.copyICCData() as Data?, space.copyICCData() as Data?, "\(name)")
            XCTAssertEqual(loaded.bitsPerComponent, depth, "\(name)")
            XCTAssertEqual([loaded.width, loaded.height], [32, 24])
        }
    }

    func testDiskCacheTrimsOldestFilesOverLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("disk-trim-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailDiskCache(directory: directory, byteLimit: 10_000)
        for index in 0..<10 {
            let url = directory.appendingPathComponent("file-\(index)")
            try Data(count: 2_000).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: Double(index - 100))], ofItemAtPath: url.path)
        }
        cache.trim()
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(remaining.count, 4, "上限の8割（8,000バイト）まで古い順に消す")
        XCTAssertFalse(remaining.contains("file-0"))
        XCTAssertTrue(remaining.contains("file-9"))
    }

    func testPrefetchWritesToDiskWithoutGrowingMemoryCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("prefetch-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let url = directory.appendingPathComponent("photo.jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let generator = ThumbnailGenerator.shared
        let original = generator.diskCache
        generator.diskCache = ThumbnailDiskCache(directory: directory.appendingPathComponent("cache"))
        defer { generator.diskCache = original }
        ImageCacheService.shared.clearCache()

        let size = CGSize(width: 128, height: 128)
        let made = await generator.prefetchThumbnail(for: url, size: size, orientation: nil, revision: nil)
        XCTAssertTrue(made)
        generator.diskCache.waitForPendingWrites()
        let files = try FileManager.default.contentsOfDirectory(atPath: generator.diskCache.directory.path)
        XCTAssertEqual(files.count, 1, "ディスクに1枚保存する")

        // 表示用の読み込みは、ディスクの画像をそのまま使う（色空間も保つ）。
        let shown = await generator.loadVisibleThumbnail(for: url, id: nil, size: size, orientation: nil, revision: nil)
        let pixels = try XCTUnwrap(shown.flatMap(AsyncThumbnailView.displayImage))
        XCTAssertEqual(pixels.colorSpace?.copyICCData() as Data?, space.copyICCData() as Data?)
    }

    func testPrefetchStopsAtWindowAndResumesWhenVisibleRangeMoves() async throws {
        var order: [Int] = []
        let prefetcher = ThumbnailPrefetcher(workerCount: 1, window: 2) { item, _ in
            await MainActor.run { order.append(self.index(of: item)) }
            return true
        }
        prefetcher.start(items: items(30), size: CGSize(width: 64, height: 64), visible: 10..<12)
        let deadline = Date().addingTimeInterval(2)
        while prefetcher.isRunning, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Set(order), Set(8..<14).subtracting(10..<12), "見えている範囲の前後 2 件まで")
        prefetcher.updateVisible(20..<22)
        while order.count < 8, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Set(order.dropFirst(4)), Set(18..<24).subtracting(20..<22), "範囲が動けば、止まっていた作業を再開する")
    }

    func testDiskCacheSkipsHDRAndRemoveAllEmptiesDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("disk-hdr-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let cache = ThumbnailDiskCache(directory: directory)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder16Little.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 16,
                                              bytesPerRow: 0, space: space, bitmapInfo: info))
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: [2, 2, 2, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        cache.store(try XCTUnwrap(context.makeImage()), forKey: "hdr")
        cache.waitForPendingWrites()
        XCTAssertFalse(cache.contains("hdr"), "1.0 を超える値が切れるので HDR は保存しない")

        let sdr = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)).makeImage()
        cache.store(try XCTUnwrap(sdr), forKey: "sdr")
        cache.waitForPendingWrites()
        XCTAssertTrue(cache.contains("sdr"))
        cache.removeAll()
        XCTAssertFalse(cache.contains("sdr"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testRestartWhileWorkIsInFlightProcessesOnlyNewItems() async throws {
        var processed: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        var finishedCount = 0
        let prefetcher = ThumbnailPrefetcher(workerCount: 1) { item, _ in
            let name = item.url.lastPathComponent
            await MainActor.run { processed.append(name) }
            if name.hasPrefix("prefetch-") {
                await withCheckedContinuation { continuation in Task { @MainActor in gate = continuation } }
            }
            return true
        }
        prefetcher.onFinished = { finishedCount += 1 }
        prefetcher.start(items: items(20), size: CGSize(width: 64, height: 64), visible: 0..<0)
        while gate == nil { try await Task.sleep(for: .milliseconds(5)) }

        // 1 件目の作成中に別のフォルダへ切り替える。
        let newItems = (0..<5).map { FileItem(url: URL(fileURLWithPath: "/tmp/new-\($0).jpg"), isDirectory: false) }
        prefetcher.start(items: newItems, size: CGSize(width: 64, height: 64), visible: 0..<0)
        gate?.resume()
        let deadline = Date().addingTimeInterval(2)
        while finishedCount == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }

        XCTAssertEqual(processed.filter { $0.hasPrefix("prefetch-") }, ["prefetch-0.jpg"], "前のフォルダは作りかけの 1 件だけ")
        XCTAssertEqual(processed.filter { $0.hasPrefix("new-") }.sorted(), newItems.map(\.name).sorted(), "新しい項目は各 1 回")
        XCTAssertEqual(prefetcher.completedCount, newItems.count, "前のフォルダの作業は数えない")
        XCTAssertEqual(finishedCount, 1)
    }
}
