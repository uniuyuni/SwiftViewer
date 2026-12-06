import AppKit
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// 実写フォルダの画像を別フォルダへ移動し、一覧が落ち着くまでの時間を測る。
/// `SWIFTVIEWER_MOVE_BENCH_DIR`（書き換えてよいコピーのフォルダ）を指定したときだけ実行する。
/// 先頭から `SWIFTVIEWER_MOVE_BENCH_COUNT` 件（既定 20）を隣の `moved` フォルダへ移し、測った後で元に戻す。
/// 実際のサイドバー・一覧・詳細の画面（`MainSplitContent`）をウィンドウに出した状態で測る。
@MainActor
final class FileMoveBenchmarkTests: XCTestCase {
    func testMoveSelectedFiles() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SWIFTVIEWER_MOVE_BENCH_DIR"] else {
            throw XCTSkip("SWIFTVIEWER_MOVE_BENCH_DIR が未指定")
        }
        let count = env["SWIFTVIEWER_MOVE_BENCH_COUNT"].flatMap(Int.init) ?? 20
        let folder = URL(fileURLWithPath: path)
        let destination = folder.deletingLastPathComponent().appendingPathComponent("moved")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let defaults = UserDefaults.standard
        let keys = ["showMediaAsList", "lastOpenedFolder", "lastSelectedFile", "filterCriteria"]
        let original = keys.compactMap { key in defaults.object(forKey: key).map { (key, $0) } }
        defaults.set(false, forKey: "showMediaAsList")
        defer {
            keys.forEach { defaults.removeObject(forKey: $0) }
            original.forEach { defaults.set($0.1, forKey: $0.0) }
        }

        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        model.thumbnailSize = 76.3427734375
        model.isInspectorVisible = false
        model.isPreviewVisible = true
        model.columnVisibility = .all
        model.openFolder(FileItem(url: folder, isDirectory: true))
        let host = NSHostingView(rootView: Host(viewModel: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1493, height: 996),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        await idle(until: { !model.fileItems.isEmpty && !model.isLoading && !model.isLoadingMetadata }, limit: 600)
        await idle(3)
        let before = model.fileItems.count
        let items = Array(model.fileItems.prefix(count))
        model.selectedFiles = Set(items)
        model.currentFile = items.first
        await idle(1)
        defer {
            for item in items {
                try? FileManager.default.moveItem(at: destination.appendingPathComponent(item.name), to: item.url)
            }
        }

        var listUpdates = 0
        var lastChange = CACurrentMediaTime()
        let observer = model.$fileItems.dropFirst().sink { _ in listUpdates += 1; lastChange = CACurrentMediaTime() }
        let loading = model.$isLoadingMetadata.dropFirst().sink { _ in lastChange = CACurrentMediaTime() }
        defer { observer.cancel(); loading.cancel() }
        let monitor = GapMonitor()
        monitor.start()
        let start = CACurrentMediaTime()
        model.requestMoveFiles(items, to: destination)
        model.confirmMoveFiles()
        var removedAt: Double?
        await idle(until: {
            if removedAt == nil, model.fileItems.count == before - items.count { removedAt = CACurrentMediaTime() }
            return removedAt != nil && !model.isBlockingOperation
        }, limit: 120)
        let operationDone = CACurrentMediaTime()
        let gapsDuringMove = monitor.snapshot()
        // ファイル監視による読み直しも含めて落ち着くのを待つ。
        await idle(3)
        await idle(until: { !model.isLoading && !model.isLoadingMetadata }, limit: 600)
        let gaps = monitor.stop()
        XCTAssertEqual(model.fileItems.count, before - items.count)
        print(String(format: "[move-bench] files=%d moved=%d removed=%.0fms done=%.0fms settled=%.0fms "
                     + "listUpdates=%d maxGapDuringMove=%.0fms maxGap=%.0fms over100=%d",
                     before, items.count, ((removedAt ?? .nan) - start) * 1000, (operationDone - start) * 1000,
                     (lastChange - start) * 1000, listUpdates, gapsDuringMove.max() ?? 0, gaps.max() ?? 0, gaps.filter { $0 > 100 }.count))
    }

    private struct Host: View {
        @ObservedObject var viewModel: MainViewModel
        var body: some View { MainSplitContent(viewModel: viewModel, pane: viewModel.paneState) }
    }

    private final class GapMonitor {
        private var timer: Timer?
        private var last = CACurrentMediaTime()
        private var gaps: [Double] = []

        func start() {
            last = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 240.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = CACurrentMediaTime()
                gaps.append((now - last) * 1000)
                last = now
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func snapshot() -> [Double] { gaps }

        func stop() -> [Double] {
            timer?.invalidate()
            return gaps
        }
    }

    private func idle(_ seconds: TimeInterval) async {
        await idle(until: { false }, limit: seconds)
    }

    private func idle(until done: () -> Bool, limit: TimeInterval) async {
        let end = Date().addingTimeInterval(limit)
        while Date() < end, !done() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            await Task.yield()
        }
    }
}
