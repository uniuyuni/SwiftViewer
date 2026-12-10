import XCTest
@testable import SwiftViewerCore

/// カタログ管理画面（2.126、docs/catalog-manager-redesign.md）の決まりごと。
final class CatalogManagerTests: XCTestCase {
    /// 最近開いた Library：新しい順、同じ場所は 1 つ、上限で切る。
    func testRecentLibrariesKeepNewestFirstWithoutDuplicates() {
        let a = URL(fileURLWithPath: "/tmp/A", isDirectory: true)
        var recents = CatalogService.recents([], adding: a)
        recents = CatalogService.recents(recents, adding: URL(fileURLWithPath: "/tmp/B"))
        recents = CatalogService.recents(recents, adding: a)
        XCTAssertEqual(recents, ["/tmp/A", "/tmp/B"])

        let many = (0..<20).map { "/tmp/\($0)" }
        XCTAssertEqual(CatalogService.recents(many, adding: a).count, CatalogService.recentLibrariesLimit)
    }

    /// `+` で足すカタログの名前は、使われていない「New Catalog」「New Catalog 2」…。
    @MainActor
    func testNewCatalogNameAvoidsExistingNames() {
        XCTAssertEqual(CatalogViewModel.newCatalogName(existing: []), "New Catalog")
        XCTAssertEqual(CatalogViewModel.newCatalogName(existing: ["New Catalog", "New Catalog 2"]), "New Catalog 3")
    }
}
