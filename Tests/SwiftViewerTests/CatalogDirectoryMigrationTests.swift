import XCTest
@testable import SwiftViewerCore

final class CatalogDirectoryMigrationTests: XCTestCase {
    /// 新しく作るカタログは拡張子の無いフォルダ（旧形式の .svdata を付けない）。
    func testNewCatalogLocationDropsLegacyExtension() {
        let folder = URL(fileURLWithPath: "/tmp/My Catalog", isDirectory: true)
        XCTAssertEqual(CatalogPackage.newCatalogLocation(for: folder.appendingPathExtension("svdata")).path, folder.path)
        XCTAssertEqual(CatalogPackage.newCatalogLocation(for: folder).path, folder.path)
    }

    func testStartupMovesWholeDirectoryAndReopensRememberedCatalog() throws {
        let destination = try makeDestination()
        let legacy = CatalogPackage(url: CatalogPackage.legacyLocation(for: destination))
        try legacy.ensureDirectoryStructure()
        let contents = [
            "Catalog.sqlite": Data("DB".utf8),
            "Catalog.sqlite-wal": Data("WAL".utf8),
            "Thumbnails/OfflinePreviews.sqlite": Data("preview".utf8)
        ]
        for (path, bytes) in contents {
            try bytes.write(to: legacy.url.appendingPathComponent(path))
        }

        XCTAssertEqual(CatalogService.startupLocation(defaultURL: destination, previousURL: legacy.url).path,
                       destination.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.url.path))
        for (path, bytes) in contents {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(path)), bytes)
        }

        XCTAssertEqual(CatalogService.startupLocation(defaultURL: destination, previousURL: legacy.url).path,
                       destination.path)
    }

    func testStartupPreservesBothCatalogsWhenDestinationExists() throws {
        let destination = try makeDestination()
        let legacy = CatalogPackage(url: CatalogPackage.legacyLocation(for: destination))
        let current = CatalogPackage(url: destination)
        try legacy.ensureDirectoryStructure()
        try current.ensureDirectoryStructure()
        try Data([1]).write(to: legacy.databaseURL)
        try Data([2]).write(to: current.databaseURL)

        XCTAssertEqual(CatalogService.startupLocation(defaultURL: destination, previousURL: legacy.url).path,
                       legacy.url.path)
        XCTAssertEqual(CatalogService.startupLocation(defaultURL: destination, previousURL: nil).path,
                       destination.path)
        XCTAssertEqual(try Data(contentsOf: legacy.databaseURL), Data([1]))
        XCTAssertEqual(try Data(contentsOf: current.databaseURL), Data([2]))
    }

    private func makeDestination() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("SwiftViewer Catalog", isDirectory: true)
    }
}
