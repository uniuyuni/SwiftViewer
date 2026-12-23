import CoreData
import SQLite3
import XCTest

@testable import SwiftViewerCore

/// カタログの値を黙って失わないこと（同期・削除判定・写真ライブラリの読み取り）。
@MainActor
final class CatalogIntegrityTests: XCTestCase {
    func testFileMetadataWithoutValuesKeepsCatalogRatingFlagAndFavorite() {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let item = MediaItem(context: context)
        item.id = UUID()
        item.rating = 4
        item.flagStatus = 1
        item.isFavorite = true
        item.colorLabel = "Red"

        // RAW や Lightroom から移行した項目：ファイルには評価などが書かれていない。
        var metadata = ExifMetadata()
        metadata.cameraModel = "Camera"
        MediaRepository.applyExifMetadata(metadata, to: item, in: context)
        XCTAssertEqual(item.rating, 4)
        XCTAssertEqual(item.flagStatus, 1)
        XCTAssertTrue(item.isFavorite)
        XCTAssertEqual(item.colorLabel, "Red")
        XCTAssertEqual(item.exifData?.cameraModel, "Camera")

        // 同期などの経路では、ファイルに値があってもカタログの評価を変えない。
        metadata.rating = 0
        metadata.flagStatus = 0
        metadata.isFavorite = false
        MediaRepository.applyExifMetadata(metadata, to: item, in: context)
        XCTAssertEqual(item.rating, 4)
        XCTAssertEqual(item.flagStatus, 1)
        XCTAssertTrue(item.isFavorite)

        // ファイル側を選んだときや新規の取り込みでは、書かれている値を使う。
        metadata.rating = 2
        metadata.flagStatus = -1
        metadata.isFavorite = false
        MediaRepository.applyUserMetadata(metadata, to: item)
        XCTAssertEqual(item.rating, 2)
        XCTAssertEqual(item.flagStatus, -1)
        XCTAssertFalse(item.isFavorite)
    }

    func testOnlyFilesMissingFromAReachableFolderCountAsRemoved() throws {
        let model = MainViewModel(persistenceController: PersistenceController(inMemory: true), inMemory: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gone-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let present = folder.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: present)

        XCTAssertFalse(model.isFileGone(present), "ある")
        XCTAssertTrue(model.isFileGone(folder.appendingPathComponent("b.jpg")), "フォルダはあるのにファイルが無い")
        XCTAssertFalse(
            model.isFileGone(URL(fileURLWithPath: "/Users/someone-else-\(UUID())/Pictures/c.jpg")),
            "別のマシンのパスなど、フォルダごと無いものは削除扱いにしない")
        XCTAssertFalse(
            model.isFileGone(URL(fileURLWithPath: "/Volumes/NotMounted-\(UUID())/d.jpg")), "外れているボリューム")
    }

    func testPhotosLibraryIsReadWithoutModifyingTheDatabase() async throws {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID()).photoslibrary")
        let database = library.appendingPathComponent("database/Photos.sqlite")
        try FileManager.default.createDirectory(
            at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: library) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &db), SQLITE_OK)
        let sql = """
            CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZUUID TEXT, ZDATECREATED REAL, ZDIRECTORY TEXT,
                                 ZFILENAME TEXT, ZTRASHEDSTATE INTEGER);
            CREATE TABLE ZADDITIONALASSETATTRIBUTES (Z_PK INTEGER PRIMARY KEY, ZASSET INTEGER, ZORIGINALFILENAME TEXT);
            INSERT INTO ZASSET VALUES (1, 'ABCD-1', 700000000, NULL, NULL, 0);
            INSERT INTO ZASSET VALUES (2, 'ABCD-2', 700000000, NULL, NULL, 1);
            INSERT INTO ZADDITIONALASSETATTRIBUTES VALUES (1, 1, 'IMG_0001.JPG');
            INSERT INTO ZADDITIONALASSETATTRIBUTES VALUES (2, 2, 'IMG_0002.JPG');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let originals = library.appendingPathComponent("originals/A")
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        try Data("jpg".utf8).write(to: originals.appendingPathComponent("ABCD-1.JPG"))
        try Data("raw".utf8).write(to: originals.appendingPathComponent("ABCD-1.ARW"))

        let before = try Data(contentsOf: database)
        let groups = try await PhotosLibraryService.shared.fetchAssets(from: library)
        let assets = groups.flatMap(\.assets)
        XCTAssertEqual(Set(assets.map(\.filename)), ["IMG_0001.JPG", "IMG_0001.ARW"], "ゴミ箱は除き、同じ UUID の RAW を加える")
        XCTAssertEqual(try Data(contentsOf: database), before, "データベースを書き換えない")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: database.deletingLastPathComponent().path)
        XCTAssertEqual(siblings, ["Photos.sqlite"], "-wal や -journal を作らない")
    }
}
