import XCTest

@testable import SwiftViewerCore

/// 詳細コピーの振り分けとコピーの規則（本体のコードを直接呼ぶ）。
final class AdvancedCopyPlannerTests: XCTestCase {
    private func item(_ name: String) -> FileItem {
        FileItem(url: URL(fileURLWithPath: "/tmp/\(name)"), isDirectory: false)
    }

    func testEventsSplitWhenGapExceedsMinutesAndUndatedGoToUnknownFolder() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let files: [(FileItem, Date?)] = [
            (item("c.jpg"), base.addingTimeInterval(60 * 100)),
            (item("a.jpg"), base),
            (item("b.jpg"), base.addingTimeInterval(60 * 20)),
            (item("x.jpg"), nil),
        ]
        let groups = AdvancedCopyPlanner.groups(for: files, splitEvents: true, gapMinutes: 30)
        XCTAssertEqual(groups.map { $0.files.map(\.name) }, [["a.jpg", "b.jpg"], ["c.jpg"], ["x.jpg"]])
        XCTAssertEqual(groups.last?.folderName, AdvancedCopyPlanner.unknownDateFolder)
        XCTAssertFalse(groups.contains { $0.folderName.hasPrefix("0001") })
    }

    func testDayGroupsAreSorted() {
        let day = 86_400.0
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let groups = AdvancedCopyPlanner.groups(
            for: [(item("late.jpg"), base.addingTimeInterval(day)), (item("early.jpg"), base)],
            splitEvents: false, gapMinutes: 30)
        XCTAssertEqual(groups.map { $0.files.map(\.name) }, [["early.jpg"], ["late.jpg"]])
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
