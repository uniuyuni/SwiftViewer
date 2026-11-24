import XCTest
@testable import SwiftViewerCore

final class ImageWorkLimiterTests: XCTestCase {
    func testForegroundCanStartWhileBackgroundQuotaIsFull() async throws {
        let limiter = ImageWorkLimiter()
        for _ in 0..<3 { try await acquire(.background, in: limiter) }
        let waitingBackground = Task { await limiter.acquire(.background) }
        try await waitForRequests(1, in: limiter)

        try await acquire(.visible, in: limiter)
        await limiter.release(.visible)
        let count = await limiter.waitingCount
        XCTAssertEqual(count, 1, "バックグラウンド処理が表示用の枠を使わない")

        await limiter.release(.background)
        let backlogStarted = await waitingBackground.value
        XCTAssertTrue(backlogStarted)
        for _ in 0..<3 { await limiter.release(.background) }
    }

    func testCancelsOldScrollRequestsAndSelectsCurrentPhotoBeforeGrid() async throws {
        let limiter = ImageWorkLimiter(capacity: 2)
        try await acquire(.visible, in: limiter)
        let stale = (0..<80).map { _ in Task { await limiter.acquire(.visible) } }
        try await waitForRequests(80, in: limiter)
        stale.forEach { $0.cancel() }
        try await waitForRequests(0, in: limiter)
        for request in stale {
            let started = await request.value
            XCTAssertFalse(started)
        }

        let grid = Task { await limiter.acquire(.visible) }
        try await waitForRequests(1, in: limiter)
        try await acquire(.selected, in: limiter)
        let count = await limiter.waitingCount
        XCTAssertEqual(count, 1)
        await limiter.release(.selected)
        await limiter.release(.visible)
        let gridStarted = await grid.value
        XCTAssertTrue(gridStarted)
        await limiter.release(.visible)
    }

    private func acquire(_ priority: ImageWorkLimiter.Priority, in limiter: ImageWorkLimiter) async throws {
        let accepted = await limiter.acquire(priority)
        XCTAssertTrue(accepted)
    }

    private func waitForRequests(_ count: Int, in limiter: ImageWorkLimiter) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while await limiter.waitingCount != count {
            guard ContinuousClock.now < deadline else {
                XCTFail("画像の処理待ち件数が制限時間内に更新されませんでした。")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}
