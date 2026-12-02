import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// 実際のサイドバー・一覧・詳細の配置（`MainSplitContent`）で、サイドバーを開閉したときの
/// メインスレッドの停止時間を測る。実写フォルダが必要なので、
/// `SWIFTVIEWER_SIDEBAR_BENCH_DIR` を指定したときだけ実行する。
/// 例：`SWIFTVIEWER_SIDEBAR_BENCH_DIR=/path/to/folder swift test --filter SidebarToggleAppBenchmarkTests`
@MainActor
final class SidebarToggleAppBenchmarkTests: XCTestCase {
    func testSidebarToggleHitches() async throws {
        guard let path = ProcessInfo.processInfo.environment["SWIFTVIEWER_SIDEBAR_BENCH_DIR"] else {
            throw XCTSkip("SWIFTVIEWER_SIDEBAR_BENCH_DIR が未指定")
        }
        let filesOnlyValues: [Bool] = ProcessInfo.processInfo.environment["SWIFTVIEWER_SIDEBAR_BENCH_FILES_ONLY"]
            .map { [$0 == "1"] } ?? [true, false]
        for filesOnly in filesOnlyValues {
            try await measure(folder: URL(fileURLWithPath: path), filesOnly: filesOnly)
        }
    }

    private func measure(folder: URL, filesOnly: Bool) async throws {
        let defaults = UserDefaults.standard
        let keys = ["showMediaAsList", "MainSplitView", "lastOpenedFolder", "lastSelectedFile", "filterCriteria",
                    "filesOnlyWithSidebar"]
        let original = keys.compactMap { key in defaults.object(forKey: key).map { (key, $0) } }
        defaults.set(false, forKey: "showMediaAsList")
        defaults.set(filesOnly, forKey: "filesOnlyWithSidebar")
        defaults.set(437.0, forKey: "MainSplitView")
        defer {
            keys.forEach { defaults.removeObject(forKey: $0) }
            original.forEach { defaults.set($0.1, forKey: $0.0) }
        }

        // ユーザーの表示設定（2026-12-02 に読み取った値）に合わせる。
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.thumbnailSize = 76.3427734375
        model.isInspectorVisible = false
        model.isPreviewVisible = true
        model.columnVisibility = .all
        model.openFolder(FileItem(url: folder, isDirectory: true))

        let host = NSHostingView(rootView: Host(viewModel: model, filesOnlyWithSidebar: filesOnly))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1493, height: 996),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        // 一覧の読み込みと表示中サムネイルの生成を待つ。
        let deadline = Date().addingTimeInterval(60)
        while model.fileItems.isEmpty, Date() < deadline { await idle(0.1) }
        XCTAssertFalse(model.fileItems.isEmpty)
        if let first = model.fileItems.first(where: { $0.url.pathExtension.uppercased() == "JPG" }) {
            model.selectFile(first)
        }
        await idle(15)

        var results: [(label: String, maxGap: Double, over16: Int, over33: Int, first: Double)] = []
        for cycle in 0..<5 {
            for target in [NavigationSplitViewVisibility.detailOnly, .all] {
                let monitor = GapMonitor()
                monitor.start()
                let start = CACurrentMediaTime()
                withAnimation { model.columnVisibility = target }
                host.layoutSubtreeIfNeeded()
                let first = (CACurrentMediaTime() - start) * 1000
                await idle(1.0)
                let gaps = monitor.stop()
                let label = "\(cycle) \(target == .all ? "show" : "hide")"
                print(String(format: "SIDEBAR_APP_BENCH   maxGapStart=%.0fms", monitor.maxGapStart))
                results.append((label, gaps.max() ?? 0, gaps.filter { $0 > 16.7 }.count,
                                gaps.filter { $0 > 33.4 }.count, first))
            }
        }
        for result in results {
            print(String(format: "SIDEBAR_APP_BENCH filesOnly=%d %@ first=%.1fms maxGap=%.1fms over16=%d over33=%d",
                         filesOnly ? 1 : 0, result.label, result.first, result.maxGap, result.over16, result.over33))
        }
        for kind in ["hide", "show"] {
            let maxGaps = results.filter { $0.label.hasSuffix(kind) }.map(\.maxGap).sorted()
            let over33 = results.filter { $0.label.hasSuffix(kind) }.map(\.over33).reduce(0, +)
            print(String(format: "SIDEBAR_APP_BENCH filesOnly=%d summary %@ medianMaxGap=%.1fms worst=%.1fms over33=%d",
                         filesOnly ? 1 : 0, kind, maxGaps[maxGaps.count / 2], maxGaps.last ?? 0, over33))
        }
    }

    private struct Host: View {
        @ObservedObject var viewModel: MainViewModel
        let filesOnlyWithSidebar: Bool

        var body: some View {
            MainSplitContent(viewModel: viewModel, pane: viewModel.paneState)
        }
    }

    /// メインスレッドで短い間隔のタイマーを回し、発火の間隔（＝メインスレッドが塞がった時間）を記録する。
    private final class GapMonitor {
        private var timer: Timer?
        private var last = CACurrentMediaTime()
        private var gaps: [Double] = []
        private var origin = CACurrentMediaTime()
        /// 最大の停止が始まった時刻（開始からの ms）。
        private(set) var maxGapStart: Double = 0
        private var maxGap: Double = 0

        func start() {
            last = CACurrentMediaTime()
            origin = last
            let timer = Timer(timeInterval: 1.0 / 240.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = CACurrentMediaTime()
                let gap = (now - last) * 1000
                if gap > maxGap { maxGap = gap; maxGapStart = (last - origin) * 1000 }
                gaps.append(gap)
                last = now
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stop() -> [Double] {
            timer?.invalidate()
            let now = CACurrentMediaTime()
            gaps.append((now - last) * 1000)
            return gaps
        }
    }

    private func idle(_ seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            await Task.yield()
        }
    }
}
