import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class ProjectOverviewScrollTests: XCTestCase {
    func testSnapshotOffsetsClampAndSupportBothDocumentOrientations() {
        let document = CGRect(x: 0, y: 20, width: 800, height: 1_100)
        func origin(_ offset: CGFloat, _ flipped: Bool) -> CGFloat? {
            OverviewSnapshotScrollGeometry.origin(offset: offset, document: document, viewportHeight: 500, isFlipped: flipped)
        }
        XCTAssertEqual(origin(-100, true), 20)
        XCTAssertEqual(origin(2_000, true), 620)
        XCTAssertEqual(origin(0, false), 620)
        XCTAssertEqual(origin(450, false), 170)
        XCTAssertEqual(origin(2_000, false), 20)
        XCTAssertNil(origin(.infinity, true))
        XCTAssertEqual(OverviewSnapshotScrollGeometry.origin(offset: 500, document: document, viewportHeight: 2_000, isFlipped: false), 20)
    }

    func testSourceReviewMustMatchBothProjectAndRevisionBeforeRestore() {
        let revision = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(ProjectOverviewScrollState.sourcesReady(required: false, project: "/a", revision: revision,
                                                               reviewedProject: nil, reviewedRevision: nil))
        XCTAssertFalse(ProjectOverviewScrollState.sourcesReady(required: true, project: "/a", revision: revision,
                                                                reviewedProject: "/b", reviewedRevision: revision))
        XCTAssertFalse(ProjectOverviewScrollState.sourcesReady(required: true, project: "/a", revision: revision,
                                                                reviewedProject: "/a", reviewedRevision: revision.addingTimeInterval(-1)))
        XCTAssertTrue(ProjectOverviewScrollState.sourcesReady(required: true, project: "/a", revision: revision,
                                                               reviewedProject: "/a", reviewedRevision: revision))
    }

    func testRemountWaitsForHydrationAndClampsAfterContentShrinks() {
        var state = ProjectOverviewScrollState()
        let first = state.mount("/a")
        state.record(first, offset: 900)
        state.unmount(first)
        let next = state.mount("/a")
        XCTAssertNil(state.target(next, ready: false, documentHeight: 2000, viewportHeight: 500))
        XCTAssertNil(state.target(next, ready: true, documentHeight: 0, viewportHeight: 500))
        XCTAssertEqual(state.target(next, ready: true, documentHeight: 1100, viewportHeight: 500), 600)
        state.finish(next, at: 600)
        XCTAssertNil(state.pendingOffset)
        state.unmount(next)
        let later = state.mount("/a")
        XCTAssertEqual(state.target(later, ready: true, documentHeight: 2000, viewportHeight: 500), 600)
    }

    func testUserInputOrExplicitJumpCancelsPendingRestoration() {
        var state = ProjectOverviewScrollState()
        let first = state.mount("/a")
        state.record(first, offset: 800)
        state.unmount(first)
        let second = state.mount("/a")
        state.cancel(second)
        XCTAssertNil(state.target(second, ready: true, documentHeight: 2000, viewportHeight: 500))
        state.record(second, offset: 250)
        state.unmount(second)
        let third = state.mount("/a")
        XCTAssertEqual(state.target(third, ready: true, documentHeight: 2000, viewportHeight: 500), 250)
    }

    func testProjectSwitchAndOldViewCallbacksCannotCrossScopes() {
        var state = ProjectOverviewScrollState()
        let a = state.mount("/a")
        state.record(a, offset: 450)
        let b = state.mount("/b")
        state.record(a, offset: 999) // A stale bounds notification.
        state.unmount(a)             // A late disappearing view.
        state.record(b, offset: 125)
        let aAgain = state.mount("/a")
        state.cancel(b)
        state.finish(b, at: 999)
        XCTAssertEqual(state.target(aAgain, ready: true, documentHeight: 1000, viewportHeight: 200), 450)
        let bAgain = state.mount("/b")
        XCTAssertEqual(state.target(bAgain, ready: true, documentHeight: 1000, viewportHeight: 200), 125)
    }

    func testRefreshDoesNotScheduleASecondRestoreOrSaveInvalidOffsets() {
        var state = ProjectOverviewScrollState()
        let token = state.mount("/a")
        state.record(token, offset: 42)
        state.record(token, offset: .nan)
        XCTAssertNil(state.target(token, ready: true, documentHeight: 1000, viewportHeight: 200))
        state.unmount(token)
        let next = state.mount("/a")
        XCTAssertEqual(state.target(next, ready: true, documentHeight: 1000, viewportHeight: 200), 42)
        XCTAssertNil(state.target(next, ready: true, documentHeight: .infinity, viewportHeight: 200))
    }
}
