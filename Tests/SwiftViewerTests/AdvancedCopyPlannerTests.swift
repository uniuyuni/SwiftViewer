import XCTest

@testable import SwiftViewerCore

/// 詳細コピーの振り分けとコピーの規則（本体のコードを直接呼ぶ）。
final class AdvancedCopyPlannerTests: XCTestCase {
    private func item(_ name: String) -> FileItem {
        FileItem(url: URL(fileURLWithPath: "/tmp/\(name)"), isDirectory: false)
    }

    private func source(
        _ name: String, _ date: Date?, make: String? = nil, model: String? = nil, lensMake: String? = nil,
        lensModel: String? = nil
    ) -> AdvancedCopyPlanner.Source {
        var meta = ExifMetadata()
        meta.cameraMake = make
        meta.cameraModel = model
        meta.lensMake = lensMake
        meta.lensModel = lensModel
        return .init(file: item(name), date: date, metadata: meta)
    }

    private func names(_ groups: [(path: String, files: [FileItem])]) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: groups.map { ($0.path, $0.files.map(\.name).sorted()) })
    }

    private func local(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testEventsSplitWhenGapExceedsMinutesAndUndatedGoToUnknownFolder() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let files = [
            source("c.jpg", base.addingTimeInterval(60 * 100)), source("a.jpg", base),
            source("b.jpg", base.addingTimeInterval(60 * 20)), source("x.jpg", nil),
        ]
        let groups = AdvancedCopyPlanner.plan(files, levels: [.date], splitEvents: true, gapMinutes: 30)
        XCTAssertEqual(groups.map { $0.files.map(\.name) }, [["a.jpg", "b.jpg"], ["c.jpg"], ["x.jpg"]])
        XCTAssertEqual(groups.last?.path, AdvancedCopyPlanner.unknownDateFolder)
        XCTAssertFalse(groups.contains { $0.path.hasPrefix("0001") })
    }

    func testDayGroupsAreSorted() {
        let day = 86_400.0
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let groups = AdvancedCopyPlanner.plan(
            [source("late.jpg", base.addingTimeInterval(day)), source("early.jpg", base)],
            levels: [.date], splitEvents: false, gapMinutes: 30)
        XCTAssertEqual(groups.map { $0.files.map(\.name) }, [["early.jpg"], ["late.jpg"]])
    }

    /// 段は固定の順。値が無い写真は「Unknown …」。前の段と同じ値（大文字小文字は無視）の段は作らない。
    func testLevelsFollowFixedOrderAndSkipRepeatedValues() {
        let date = local(2026, 12, 10)
        let groups = AdvancedCopyPlanner.plan(
            [
                source("a.raf", date, make: "FUJIFILM", model: "X-T5", lensMake: "Fujifilm", lensModel: "XF23mm"),
                source("b.jpg", date, make: "Canon", model: "EOS R5"),
            ],
            levels: [.date, .lensModel, .cameraMake, .lensMake, .cameraModel, .year, .month],
            splitEvents: false, gapMinutes: 30)
        XCTAssertEqual(names(groups), [
            "FUJIFILM/X-T5/XF23mm/2026/12/2026-12-10": ["a.raf"],
            "Canon/EOS R5/Unknown Lens Make/Unknown Lens Model/2026/12/2026-12-10": ["b.jpg"],
        ])
    }

    /// 似ているだけの値（`Canon` と `Canon EOS R5`）はまとめない。フォルダ名に使えない文字は置き換える。
    func testOnlyIdenticalValuesMergeAndSlashesAreReplaced() {
        let groups = AdvancedCopyPlanner.plan(
            [source("a.jpg", nil, make: "Canon", model: "Canon EOS R5", lensModel: "RF24-70/2.8 L:IS")],
            levels: [.cameraMake, .cameraModel, .lensModel], splitEvents: false, gapMinutes: 30)
        XCTAssertEqual(groups.map(\.path), ["Canon/Canon EOS R5/RF24-70-2.8 L-IS"])
    }

    /// 日付の段がすべて不明なら「Unknown Date」1 段にまとまる。段が無ければコピー先の直下。
    func testUnknownDatesCollapseAndNoLevelsMeansFlat() {
        let files = [source("x.jpg", nil, make: "SONY")]
        XCTAssertEqual(
            AdvancedCopyPlanner.plan(files, levels: [.cameraMake, .year, .month, .date], splitEvents: false, gapMinutes: 30)
                .map(\.path),
            ["SONY/Unknown Date"])
        XCTAssertEqual(AdvancedCopyPlanner.plan(files, levels: [], splitEvents: true, gapMinutes: 30).map(\.path), [""])
    }

    /// イベントはカメラごとに区切り、年・月はイベントの最初の 1 枚で決める（年越しで割らない）。
    func testEventsAreSplitPerCameraAndUseTheirStartForYearAndMonth() {
        let eve = local(2025, 12, 31, 23, 50)
        let groups = AdvancedCopyPlanner.plan(
            [
                source("a1.jpg", eve, make: "A"), source("a2.jpg", eve.addingTimeInterval(60 * 20), make: "A"),
                source("b1.jpg", eve.addingTimeInterval(60 * 5), make: "B"),
            ],
            levels: [.cameraMake, .year, .date], splitEvents: true, gapMinutes: 30)
        XCTAssertEqual(names(groups), [
            "A/2025/2025-12-31_2350": ["a1.jpg", "a2.jpg"],
            "B/2025/2025-12-31_2355": ["b1.jpg"],
        ])
    }

    func testSameNameFromAnotherFolderIsCopiedUnderANewNameAndIdenticalFileIsSkipped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adv-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let card1 = root.appendingPathComponent("DCIM/100XXX")
        let card2 = root.appendingPathComponent("DCIM/101XXX")
        let destination = root.appendingPathComponent("dest")
        for folder in [card1, card2, destination] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let first = card1.appendingPathComponent("IMG_0001.JPG")
        let second = card2.appendingPathComponent("IMG_0001.JPG")
        try Data("first".utf8).write(to: first)
        try Data("second photo".utf8).write(to: second)

        XCTAssertEqual(
            AdvancedCopyPlanner.copy(first, into: destination), .copied(destination.appendingPathComponent("IMG_0001.JPG")))
        XCTAssertEqual(
            AdvancedCopyPlanner.copy(second, into: destination),
            .copied(destination.appendingPathComponent("IMG_0001_2.JPG")), "別の写真は別名で残す")
        XCTAssertEqual(AdvancedCopyPlanner.copy(first, into: destination), .alreadyPresent, "同じファイルはコピー済み")
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("IMG_0001.JPG"), encoding: .utf8), "first")
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("IMG_0001_2.JPG"), encoding: .utf8), "second photo")
    }
}
