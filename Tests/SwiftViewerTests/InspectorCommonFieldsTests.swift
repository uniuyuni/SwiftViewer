import XCTest
@testable import SwiftViewerCore

final class InspectorCommonFieldsTests: XCTestCase {
    private func meta(make: String?, iso: Int?, aperture: Double?) -> ExifMetadata {
        var m = ExifMetadata()
        m.cameraMake = make
        m.iso = iso
        m.aperture = aperture
        return m
    }

    func testCommonRowsKeepOnlyIdenticalValuesInFieldOrder() {
        let a = meta(make: "FUJIFILM", iso: 200, aperture: 2.8)
        let b = meta(make: "FUJIFILM", iso: 400, aperture: 2.8)
        let shooting = InspectorFields.commonRows(InspectorFields.shooting, in: [a, b])
        XCTAssertEqual(shooting.map(\.label), ["Aperture"])
        XCTAssertEqual(shooting.first?.value, "f/2.8")
        let camera = InspectorFields.commonRows(
            [InspectorFields.cameraMake, InspectorFields.cameraModel], in: [a, b])
        // Model はどちらにも無いので出さない
        XCTAssertEqual(camera.map(\.label), ["Make"])
    }

    func testCommonRowsSkipValueMissingInOneFile() {
        let a = meta(make: "FUJIFILM", iso: 200, aperture: nil)
        let b = meta(make: nil, iso: 200, aperture: nil)
        XCTAssertEqual(
            InspectorFields.commonRows([InspectorFields.cameraMake], in: [a, b]).count, 0)
        XCTAssertEqual(InspectorFields.commonRows(InspectorFields.shooting, in: [a, b]).map(\.label), ["ISO"])
    }

    func testCommonRowsEmptyWhileAnyMetadataIsLoading() {
        let a = meta(make: "FUJIFILM", iso: 200, aperture: 2.8)
        XCTAssertTrue(InspectorFields.commonRows(InspectorFields.shooting, in: [a, nil]).isEmpty)
    }

    func testSingleValueKeepsPreviousFallbacks() {
        let empty = ExifMetadata()
        XCTAssertEqual(InspectorFields.dimensions.singleValue(empty), "0 x 0")
        XCTAssertNil(InspectorFields.date.singleValue(empty))
        XCTAssertEqual(InspectorFields.shooting.map { $0.singleValue(empty)! },
            ["0 mm", "f/0.0", "-", "0", "0.0 EV", "-", "-", "-", "-", "0.00", "0.00 EV"])
    }

    func testPlaceholderShowsLoadingOnlyWhenSelectedAndLoading() {
        XCTAssertEqual(InspectorPlaceholder.message(hasSelection: true, isLoadingMetadata: true), "Loading metadata…")
        XCTAssertEqual(InspectorPlaceholder.message(hasSelection: true, isLoadingMetadata: false), "No selection or no metadata")
        XCTAssertEqual(InspectorPlaceholder.message(hasSelection: false, isLoadingMetadata: true), "No selection or no metadata")
    }

    // MARK: - レンズの行（2.124）

    private func lens(_ make: String?) -> ExifMetadata {
        var m = ExifMetadata()
        m.lensMake = make
        return m
    }

    func testLensDisplayValue() {
        XCTAssertEqual(LensEditing.displayValue(.make, [lens("FUJIFILM")]), "FUJIFILM")
        XCTAssertEqual(LensEditing.displayValue(.make, [lens(nil), lens("  ")]), "-")
        XCTAssertEqual(LensEditing.displayValue(.make, [lens("A"), lens("A")]), "A")
        XCTAssertEqual(LensEditing.displayValue(.make, [lens("A"), lens(nil)]), LensEditing.mixed)
        XCTAssertEqual(LensEditing.displayValue(.make, [lens("A"), nil]), "…")
    }

    /// 入力できるのは、値が無く（空白だけも無い扱い）、読み込み済みで、編集できるファイルだけ。
    func testLensTargetsOnlyEditableItemsWithoutValue() {
        let items = (0..<5).map { FileItem(url: URL(fileURLWithPath: "/tmp/l\($0).jpg"), isDirectory: false) }
        let metadata: [URL: ExifMetadata] = [
            items[0].url: lens("A"), items[1].url: lens(nil), items[2].url: lens(" "), items[4].url: lens(nil),
        ]
        let targets = LensEditing.targets(
            items, field: .make, metadata: { metadata[$0.url] }, isEditable: { $0 != items[4] })
        XCTAssertEqual(targets, [items[1], items[2]])
    }
}
