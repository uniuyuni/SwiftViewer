import XCTest
@testable import SwiftViewerCore

final class MediaListSortingTests: XCTestCase {
    func testExifDateUsesMetadataAndKeepsMissingDatesLast() {
        let files = ["a.jpg", "b.jpg", "c.jpg"].map {
            FileItem(url: URL(fileURLWithPath: "/photos/\($0)"), isDirectory: false,
                     creationDate: Date(timeIntervalSince1970: 100))
        }
        var old = ExifMetadata()
        old.dateTimeOriginal = Date(timeIntervalSince1970: 200)
        var recent = ExifMetadata()
        recent.dateTimeOriginal = Date(timeIntervalSince1970: 300)
        let cache = [files[1].url: recent, files[2].url: old]

        XCTAssertEqual(FileSortService.sortFiles(files, by: .exifDate, ascending: true, metadataCache: cache),
                       [files[2], files[1], files[0]])
        XCTAssertEqual(FileSortService.sortFiles(files, by: .exifDate, ascending: false, metadataCache: cache),
                       [files[1], files[2], files[0]])
        XCTAssertEqual(FileSortService.sortFiles(files, by: .date, ascending: true, metadataCache: cache),
                       [files[0], files[2], files[1]])
    }

    func testAttributeSortUsesDisplayedMetadataAndNumericFileSize() {
        let a = FileItem(url: URL(fileURLWithPath: "/photos/a.jpg"), isDirectory: false,
                         colorLabel: "Blue", isFavorite: false, flagStatus: -1, fileSize: 400, rating: 5)
        let b = FileItem(url: URL(fileURLWithPath: "/photos/b.jpg"), isDirectory: false,
                         colorLabel: "Green", isFavorite: false, flagStatus: 0, fileSize: 80, rating: 4)
        var metadata = ExifMetadata()
        metadata.rating = 1
        metadata.colorLabel = "Red"
        metadata.isFavorite = true
        metadata.flagStatus = 1
        let cache = [a.url: metadata]
        let ascending: [MainViewModel.SortOption: [FileItem]] = [
            .size: [b, a], .rating: [a, b], .colorLabel: [b, a], .favorite: [b, a], .flag: [b, a]
        ]
        for (option, order) in ascending {
            XCTAssertEqual(FileSortService.sortFiles([a, b], by: option, ascending: true, metadataCache: cache), order)
            XCTAssertEqual(FileSortService.sortFiles([a, b], by: option, ascending: false, metadataCache: cache),
                           Array(order.reversed()))
        }
    }
}
