import XCTest
@testable import SwiftViewerCore

/// 実写フォルダを開いてから、ソート済みの並びが一覧に出るまでの時間を測る。
/// `SWIFTVIEWER_SORT_BENCH_DIR` を指定したときだけ実行する（並びは `SWIFTVIEWER_SORT_BENCH_ORDER`、既定は EXIF Date）。
/// 例：`SWIFTVIEWER_SORT_BENCH_DIR=/path/to/folder swift test --filter FolderSortBenchmarkTests`
@MainActor
final class FolderSortBenchmarkTests: XCTestCase {
    func testTimeUntilSortedOrderIsShown() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SWIFTVIEWER_SORT_BENCH_DIR"] else {
            throw XCTSkip("SWIFTVIEWER_SORT_BENCH_DIR が未指定")
        }
        let option = env["SWIFTVIEWER_SORT_BENCH_ORDER"].flatMap(MainViewModel.SortOption.init) ?? .exifDate
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.sortOption = option
        model.isSortAscending = false

        let start = ContinuousClock.now
        model.openFolder(FileItem(url: URL(fileURLWithPath: path), isDirectory: true))
        var snapshots: [(Duration, [URL])] = []
        var last: [URL] = []
        let deadline = start.advanced(by: .seconds(180))
        while ContinuousClock.now < deadline {
            let current = model.fileItems.map(\.url)
            if current != last {
                snapshots.append((start.duration(to: .now), current))
                last = current
            }
            if !current.isEmpty, !model.isLoading, !model.isLoadingMetadata { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let final = model.fileItems.map(\.url)
        XCTAssertFalse(final.isEmpty)
        let firstShown = snapshots.first { !$0.1.isEmpty }?.0
        let sortedShown = snapshots.first { $0.1 == final }?.0
        for (time, order) in snapshots.dropFirst() where order != final {
            let diff = zip(order, final).enumerated().filter { $0.element.0 != $0.element.1 }.prefix(4)
                .map { "\($0.offset): \($0.element.0.lastPathComponent) vs \($0.element.1.lastPathComponent)" }
            print("[sort-bench] \(time) differs: \(diff)")
        }
        print("[sort-bench] loading=\(model.isLoading) metadata=\(model.isLoadingMetadata)")
        print("[sort-bench] order=\(option.rawValue) files=\(final.count) "
              + "first=\(firstShown.map { "\($0)" } ?? "-") sorted=\(sortedShown.map { "\($0)" } ?? "-") "
              + "done=\(start.duration(to: .now)) changes=\(snapshots.count)")
    }
}
