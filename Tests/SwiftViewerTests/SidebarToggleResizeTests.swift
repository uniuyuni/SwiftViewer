import AppKit
import Combine
import SwiftUI
import XCTest
@testable import SwiftViewerCore

/// サイドバーの開閉でファイル一覧の幅が連続して変わるときの負荷を測る。
/// 幅を1フレームずつ変えながら、レイアウトと描画の時間、`MainViewModel` の変更通知、
/// 一覧とは無関係な（同じ ViewModel を観測する）ビューの再評価回数を記録する。
@MainActor
final class SidebarToggleResizeTests: XCTestCase {
    private final class Counter { var value = 0 }

    /// サイドバーや詳細表示の代わりに、同じ ViewModel を観測するだけのビュー。
    private struct ObserverProbe: View {
        @ObservedObject var viewModel: MainViewModel
        let counter: Counter

        var body: some View {
            counter.value += 1
            return Color.clear.frame(width: 1)
        }
    }

    private struct Result {
        var steps: [Double] = []
        var willChange = 0
        var probeEvaluations = 0

        var median: Double { steps.sorted()[steps.count / 2] }
        var p95: Double { steps.sorted()[Int(Double(steps.count - 1) * 0.95)] }
        var maximum: Double { steps.max() ?? 0 }
        var total: Double { steps.reduce(0, +) }
    }

    func testResizingFileListDoesNotInvalidateWholeViewModel() throws {
        for showsList in [false, true] {
            let result = try measureResize(showsList: showsList)
            let mode = showsList ? "list" : "grid"
            print(String(format: "SIDEBAR_BENCH %@ steps=%d median=%.2fms p95=%.2fms max=%.2fms total=%.1fms "
                         + "willChange=%d probeEvaluations=%d",
                         mode, result.steps.count, result.median, result.p95, result.maximum, result.total,
                         result.willChange, result.probeEvaluations))
            // 幅が変わっても ViewModel 全体の変更通知は出さない（観測中の全ビューが再評価されるため）。
            XCTAssertEqual(result.willChange, 0, mode)
            XCTAssertEqual(result.probeEvaluations, 0, mode)
        }
    }

    func testColumnCountFollowsWidthForKeyboardNavigation() throws {
        let (model, window, hosting, cleanup) = try makeHost(showsList: false)
        defer { cleanup() }
        for width in [1400.0, 900.0, 600.0] {
            window.setContentSize(NSSize(width: width, height: 800))
            hosting.layoutSubtreeIfNeeded()
            // 配置用の幅は間引いて更新されるため、更新間隔より長く待つ。
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            hosting.layoutSubtreeIfNeeded()
            pump()
            // 左右の余白16pt×2、スクロールバー16pt、間隔10pt、サムネイル150pt＋セル余白10pt。
            let available = width - 32 - 16
            let expected = max(1, Int((available + 10) / (model.thumbnailSize + 10)))
            XCTAssertEqual(model.gridColumnsCount, expected, "width \(width)")
        }
    }

    // MARK: - 補助

    private func measureResize(showsList: Bool) throws -> Result {
        let (model, window, hosting, cleanup) = try makeHost(showsList: showsList)
        defer { cleanup() }

        // 最初の描画を済ませてから計測する。
        hosting.layoutSubtreeIfNeeded()
        hosting.display()
        pump()

        let probeCounter = probeCounters[ObjectIdentifier(model)]!
        var result = Result()
        var willChange = 0
        let subscription = model.objectWillChange.sink { willChange += 1 }
        defer { subscription.cancel() }
        let baseProbe = probeCounter.value

        // サイドバー（約250pt）を2回開閉するアニメーションを、1回あたり20フレームで再現する。
        let wide = 1400.0, narrow = 1150.0, frames = 20
        var widths: [Double] = []
        for _ in 0..<2 {
            widths += (1...frames).map { wide - (wide - narrow) * Double($0) / Double(frames) }
            widths += (1...frames).map { narrow + (wide - narrow) * Double($0) / Double(frames) }
        }
        for width in widths {
            let start = DispatchTime.now().uptimeNanoseconds
            window.setContentSize(NSSize(width: width, height: 800))
            hosting.layoutSubtreeIfNeeded()
            hosting.display()
            pump()
            result.steps.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        result.willChange = willChange
        result.probeEvaluations = probeCounter.value - baseProbe
        return result
    }

    private var probeCounters: [ObjectIdentifier: Counter] = [:]

    private func makeHost(showsList: Bool) throws
        -> (MainViewModel, NSWindow, NSView, () -> Void) {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "showMediaAsList")
        defaults.set(showsList, forKey: "showMediaAsList")

        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SidebarResize-\(UUID().uuidString)", isDirectory: true)
        model.fileItems = (0..<3_000).map { index in
            FileItem(url: directory.appendingPathComponent(String(format: "photo-%05d.jpg", index)),
                     isDirectory: false, fileSize: 1_000)
        }
        let counter = Counter()
        probeCounters[ObjectIdentifier(model)] = counter

        let root = HStack(spacing: 0) {
            ObserverProbe(viewModel: model, counter: counter)
            GridView(viewModel: model)
        }
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()

        return (model, window, hosting, {
            window.orderOut(nil)
            window.contentView = nil
            if let original { defaults.set(original, forKey: "showMediaAsList") }
            else { defaults.removeObject(forKey: "showMediaAsList") }
        })
    }

    /// SwiftUI の状態更新（onChange など）を反映させる。
    private func pump() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.001))
    }
}
