import XCTest
@testable import SwiftViewerCore

final class PreviewZoomInteractionTests: XCTestCase {
    @MainActor
    func testConsecutiveDragsStartAtLastDisplayedPosition() async {
        let zoom = PreviewZoomInteraction()
        let image = CGSize(width: 1600, height: 1200)
        let viewport = CGSize(width: 800, height: 600)
        zoom.update(.init(scale: 1), imageSize: image, viewport: viewport)

        zoom.drag(to: CGSize(width: 100, height: 50), imageSize: image, viewport: viewport)
        zoom.endDrag()
        XCTAssertEqual(zoom.transform.offset, CGSize(width: 100, height: 50))
        zoom.drag(to: CGSize(width: 40, height: -10), imageSize: image, viewport: viewport)
        zoom.endDrag()
        XCTAssertEqual(zoom.transform.offset, CGSize(width: 140, height: 40))
    }

    @MainActor
    func testConsecutiveScrollEventsKeepCursorAnchoredAfterPanning() async throws {
        let zoom = PreviewZoomInteraction()
        let image = CGSize(width: 1600, height: 1200)
        let viewport = CGSize(width: 800, height: 600)
        let cursor = CGPoint(x: 600, y: 450)
        zoom.update(.init(scale: 1, offset: CGSize(width: 100, height: 75)),
                    imageSize: image, viewport: viewport)

        for step in [0.1, 0.2, -0.15, 0.1] {
            zoom.scroll(by: step, at: cursor, imageSize: image, viewport: viewport)
            let transform = zoom.transform
            let scale = try XCTUnwrap(transform.scale)
            XCTAssertEqual((cursor.x - viewport.width / 2 - transform.offset.width) / scale, 100, accuracy: 0.001)
            XCTAssertEqual((cursor.y - viewport.height / 2 - transform.offset.height) / scale, 75, accuracy: 0.001)
        }
    }
}
