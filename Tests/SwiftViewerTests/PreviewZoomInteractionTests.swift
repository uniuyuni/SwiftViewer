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

    /// 全画素版を裏で読み始めるまでの時間は設定で変えられ、未設定なら 0.6 秒、
    /// 「拡大したときだけ」なら見続けても読まない。
    func testFullImageLoadDelaySetting() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: FullImageLoadDelay.key)
        defer {
            if let saved { defaults.set(saved, forKey: FullImageLoadDelay.key) }
            else { defaults.removeObject(forKey: FullImageLoadDelay.key) }
        }
        defaults.removeObject(forKey: FullImageLoadDelay.key)
        XCTAssertEqual(FullImageLoadDelay.current, 0.6)
        defaults.set(2.0, forKey: FullImageLoadDelay.key)
        XCTAssertEqual(FullImageLoadDelay.current, 2)
        defaults.set(0.0, forKey: FullImageLoadDelay.key)
        XCTAssertEqual(FullImageLoadDelay.current, 0)
        defaults.set(FullImageLoadDelay.never, forKey: FullImageLoadDelay.key)
        XCTAssertNil(FullImageLoadDelay.current)
        XCTAssertTrue(FullImageLoadDelay.choices.contains(FullImageLoadDelay.defaultValue))
        XCTAssertEqual(FullImageLoadDelay.label(FullImageLoadDelay.never), "拡大したときだけ")
        XCTAssertEqual(FullImageLoadDelay.label(0), "すぐ")
    }
}
