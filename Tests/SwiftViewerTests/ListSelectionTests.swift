import XCTest
@testable import SwiftViewerCore

/// 本体の一覧と詳細コピーの一覧で共通の選択規則（`ListSelection`）。
final class ListSelectionTests: XCTestCase {
    private let items = (0..<20).map { "f\($0)" }

    private func indexes(_ selection: ListSelection<String>) -> [Int] {
        selection.selected.compactMap { items.firstIndex(of: $0) }.sorted()
    }

    func testAllSelectedThenPlainClickSelectsOnlyThatFile() {
        // 詳細コピーは読み込み直後に全件が選ばれている。
        var selection = ListSelection<String>()
        selection.reset(to: Set(items), anchor: nil)
        selection.select("f5", modifier: .none, in: items, current: nil)
        XCTAssertEqual(indexes(selection), [5])
    }

    func testCommandTogglesFromAllSelectedAndShiftRemovesRange() {
        var selection = ListSelection<String>()
        selection.reset(to: Set(items), anchor: nil)
        selection.select("f3", modifier: .toggle, in: items, current: nil)
        XCTAssertEqual(indexes(selection), Array(0...2) + Array(4...19), "⌘で1件だけ外す")
        selection.select("f6", modifier: .extend, in: items, current: "f3")
        XCTAssertEqual(indexes(selection), Array(0...2) + Array(7...19), "外した後の⇧は範囲で外す")
        selection.select("f4", modifier: .extend, in: items, current: "f6")
        XCTAssertEqual(indexes(selection), Array(0...2) + Array(5...19), "戻れば縮む")
    }

    func testShiftWithoutAnchorStartsAtCurrent() {
        var selection = ListSelection<String>()
        selection.reset(to: [], anchor: nil)
        selection.select("f8", modifier: .extend, in: items, current: "f5")
        XCTAssertEqual(indexes(selection), Array(5...8))
        XCTAssertEqual(selection.anchor, "f5")
    }

    func testResetAfterExternalChangeMakesItTheBase() {
        var selection = ListSelection<String>()
        selection.select("f2", modifier: .none, in: items, current: nil)
        selection.select("f4", modifier: .extend, in: items, current: "f2")
        // フォルダ単位のチェックなどで選択が外から変わった。
        selection.reset(to: ["f2", "f3", "f4", "f10"], anchor: "f4")
        selection.select("f6", modifier: .extend, in: items, current: "f4")
        XCTAssertEqual(indexes(selection), [2, 3, 4, 5, 6, 10], "外から変えた選択は確定済みとして残る")
    }
}
