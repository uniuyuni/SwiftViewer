import XCTest

@testable import SwiftViewerCore

final class FileSortConsistencyTests: XCTestCase {
    func testNameOrderIsTheSameWhateverTheInputOrder() {
        let names = ["a.d.jpg", "a.cr2", "a.jpg", "b.jpg", "a 2.jpg", "A.ARW"]
        let items = names.map { FileItem(url: URL(fileURLWithPath: "/tmp/\($0)"), isDirectory: false) }
        let expected = FileSortService.sortFiles(items, by: .name, ascending: true).map(\.name)
        for _ in 0..<20 {
            XCTAssertEqual(FileSortService.sortFiles(items.shuffled(), by: .name, ascending: true).map(\.name), expected)
        }
        // 同じ名前の RGB と RAW は RGB を先に、拡張子を除いた名前で並べる。
        XCTAssertLessThan(expected.firstIndex(of: "a.jpg")!, expected.firstIndex(of: "a.cr2")!)
        XCTAssertLessThan(expected.firstIndex(of: "a.cr2")!, expected.firstIndex(of: "a.d.jpg")!)
    }
}
