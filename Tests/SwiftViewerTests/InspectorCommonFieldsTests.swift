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
}
