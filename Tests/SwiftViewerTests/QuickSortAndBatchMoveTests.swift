import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SwiftViewerCore

/// フォルダを開いたときの並べ替え用の先読み（撮影日時・評価）と、複数ファイルの移動のまとめ処理。
@MainActor
final class QuickSortAndBatchMoveTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("QuickSort-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - 並べ替え

    func testQuickKeysAreUsedOnlyUntilFullMetadataArrives() {
        let a = FileItem(url: URL(fileURLWithPath: "/p/a.jpg"), isDirectory: false)
        let b = FileItem(url: URL(fileURLWithPath: "/p/b.jpg"), isDirectory: false, rating: 1)
        var early = ExifMetadata()
        early.dateTimeOriginal = Date(timeIntervalSince1970: 100)
        early.rating = 5
        var late = ExifMetadata()
        late.dateTimeOriginal = Date(timeIntervalSince1970: 200)
        late.rating = 3
        let quick = [a.url: late, b.url: early]

        // 全項目のメタデータが無い間は先読みの値で並ぶ。
        XCTAssertEqual(FileSortService.sortFiles([a, b], by: .exifDate, ascending: true, quickKeys: quick), [b, a])
        // 全項目のメタデータがあればそちらを使う。
        var full = ExifMetadata()
        full.dateTimeOriginal = Date(timeIntervalSince1970: 50)
        XCTAssertEqual(FileSortService.sortFiles([a, b], by: .exifDate, ascending: true,
                                                 metadataCache: [a.url: full], quickKeys: quick), [a, b])
        // カタログの評価（FileItem.rating）は先読みの評価より優先する。b はカタログで 1、a は先読みで 3。
        XCTAssertEqual(FileSortService.sortFiles([a, b], by: .rating, ascending: false, quickKeys: quick), [a, b])
    }

    func testReadSortKeysReadsJPEGAndRAFEmbeddedPreview() async throws {
        let jpeg = try makeJPEG(date: "2026:11:18 15:26:29", rating: 4)
        let jpegURL = folder.appendingPathComponent("a.jpg")
        try jpeg.write(to: jpegURL)
        // RAF：92 バイトのヘッダーの 84〜91 バイト目が埋め込み JPEG の位置と長さ（ビッグエンディアン）。
        let rafJPEG = try makeJPEG(date: "2026:11:19 08:00:00", rating: nil)
        var raf = Data("FUJIFILMCCD-RAW ".utf8) + Data(count: 92 - 16)
        let offset = UInt32(148)
        raf.replaceSubrange(84..<88, with: withUnsafeBytes(of: offset.bigEndian) { Data($0) })
        raf.replaceSubrange(88..<92, with: withUnsafeBytes(of: UInt32(rafJPEG.count).bigEndian) { Data($0) })
        raf += Data(count: Int(offset) - raf.count) + rafJPEG
        let rafURL = folder.appendingPathComponent("b.RAF")
        try raf.write(to: rafURL)
        let textURL = folder.appendingPathComponent("c.jpg")
        try Data("not an image".utf8).write(to: textURL)

        let keys = await ExifReader.shared.readSortKeys(from: [jpegURL, rafURL, textURL])
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        XCTAssertEqual(keys[jpegURL]?.dateTimeOriginal, formatter.date(from: "2026:11:18 15:26:29"))
        XCTAssertEqual(keys[jpegURL]?.rating, 4)
        XCTAssertEqual(keys[rafURL]?.dateTimeOriginal, formatter.date(from: "2026:11:19 08:00:00"))
        XCTAssertNil(keys[textURL])
    }

    // MARK: - 移動

    func testMovingSeveralFilesUpdatesListAndCatalogOnce() async throws {
        let names = ["1.jpg", "2.jpg", "3.jpg", "4.jpg"]
        for name in names { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        let destination = folder.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for name in names {
            try FileManager.default.moveItem(at: folder.appendingPathComponent(name),
                                             to: source.appendingPathComponent(name))
        }

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let catalog = Catalog(context: context)
        catalog.id = UUID()
        catalog.name = "Move"
        for name in names {
            let item = MediaItem(context: context)
            item.id = UUID()
            item.originalPath = source.appendingPathComponent(name).standardizedFileURL.path
            item.fileName = name
            item.mediaType = "image"
            item.catalog = catalog
        }
        try context.save()

        let model = MainViewModel(persistenceController: persistence, inMemory: true)
        defer { model.cleanup() }
        model.openFolder(FileItem(url: source, isDirectory: true))
        try await waitUntil { model.fileItems.count == 4 && !model.isLoading && !model.isLoadingMetadata }
        let moving = model.fileItems.filter { ["1.jpg", "3.jpg"].contains($0.name) }
        model.selectedFiles = Set(moving)
        model.currentFile = moving.first

        var listUpdates = 0
        let observer = model.$allFiles.dropFirst().sink { _ in listUpdates += 1 }
        defer { observer.cancel() }
        model.requestMoveFiles(moving, to: destination)
        model.confirmMoveFiles()
        try await waitUntil { !model.isBlockingOperation }

        // 移動が終わった時点で一覧から外れ、選択も外れている。読み直しは移動中に起きない。
        XCTAssertEqual(model.fileItems.map(\.name), ["2.jpg", "4.jpg"])
        XCTAssertTrue(model.selectedFiles.isEmpty)
        XCTAssertNil(model.currentFile)
        XCTAssertEqual(listUpdates, 1)
        for name in ["1.jpg", "3.jpg"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent(name).path))
        }
        let request = MediaItem.fetchRequest()
        let paths = Set(try context.fetch(request).compactMap(\.originalPath))
        XCTAssertEqual(paths, Set([
            destination.appendingPathComponent("1.jpg"), source.appendingPathComponent("2.jpg"),
            destination.appendingPathComponent("3.jpg"), source.appendingPathComponent("4.jpg"),
        ].map(\.path)))

        // 移動の後、変更通知による読み直しは 1 回にまとまり、内容は変わらない。
        try await Task.sleep(for: .seconds(1.5))
        try await waitUntil { !model.isLoading && !model.isLoadingMetadata }
        XCTAssertEqual(model.fileItems.map(\.name), ["2.jpg", "4.jpg"])
    }

    // MARK: - Helpers

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            guard Date() < deadline else { return XCTFail("時間内に終わらなかった") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func makeJPEG(date: String, rating: Int?) throws -> Data {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata = CGImageMetadataCreateMutable()
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, date as CFString)
        if let rating {
            CGImageMetadataSetValueWithPath(metadata, nil, "xmp:Rating" as CFString, "\(rating)" as CFString)
        }
        CGImageDestinationAddImageAndMetadata(destination, image, metadata, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
