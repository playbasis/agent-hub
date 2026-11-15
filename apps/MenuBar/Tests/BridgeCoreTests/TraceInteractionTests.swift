import XCTest
@testable import BridgeCore

final class TraceInteractionTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func later(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    func testHoveringAMarkFreezesAtTheMomentItWasReached() {
        var lane = TraceInteraction()
        lane.pointerMoved(over: "a", at: t0)
        lane.pointerMoved(over: "b", at: later(3))
        XCTAssertEqual(lane.frozenAt, t0, "Moving between marks must not move the freeze forward")
        XCTAssertEqual(lane.shownID, "b")
    }

    func testLeavingOrCrossingEmptySpaceResumesUnlessFocused() {
        var lane = TraceInteraction()
        lane.pointerMoved(over: "a", at: t0)
        lane.pointerMoved(over: nil, at: later(1))
        XCTAssertNil(lane.frozenAt)
        lane.pointerMoved(over: "a", at: later(2))
        lane.pointerLeft()
        XCTAssertNil(lane.frozenAt)
        XCTAssertNil(lane.hoveredID)

        lane.focusChanged(true, newestMarkID: "z", at: later(3))
        lane.pointerMoved(over: "a", at: later(4))
        lane.pointerLeft()
        XCTAssertEqual(lane.frozenAt, later(3), "Keyboard focus keeps the lane paused when the pointer leaves")
    }

    func testFocusFreezesSelectsNewestAndBlurClears() {
        var lane = TraceInteraction()
        lane.focusChanged(true, newestMarkID: "newest", at: t0)
        XCTAssertEqual(lane.frozenAt, t0)
        XCTAssertEqual(lane.selectedID, "newest")
        lane.focusChanged(false, newestMarkID: "newest", at: later(5))
        XCTAssertNil(lane.selectedID)
        XCTAssertNil(lane.frozenAt)

        lane.pointerMoved(over: "a", at: later(6))
        lane.focusChanged(true, newestMarkID: "z", at: later(7))
        lane.focusChanged(false, newestMarkID: "z", at: later(8))
        XCTAssertEqual(lane.frozenAt, later(6), "Still hovering a mark: stay paused after focus leaves")
    }

    func testCatchUpResumesAndDoesNotRefreezeUntilThePointerReturns() {
        var lane = TraceInteraction()
        lane.pointerMoved(over: "a", at: t0)
        lane.catchUp()
        XCTAssertNil(lane.frozenAt)
        lane.pointerMoved(over: "a", at: later(1))
        XCTAssertNil(lane.frozenAt, "The pointer is still where it was; the lane keeps following")
        lane.pointerLeft()
        lane.pointerMoved(over: "a", at: later(9))
        XCTAssertEqual(lane.frozenAt, later(9))
    }

    func testSteppingIsClampedAndStartsFromTheNewest() {
        var lane = TraceInteraction()
        let ids = ["a", "b", "c"]
        lane.step(.older, among: [])
        XCTAssertNil(lane.selectedID)
        lane.step(.older, among: ids)
        XCTAssertEqual(lane.selectedID, "b", "From nothing, start at the newest and move one older")
        lane.step(.older, among: ids); lane.step(.older, among: ids)
        XCTAssertEqual(lane.selectedID, "a")
        lane.step(.newer, among: ids); lane.step(.newer, among: ids); lane.step(.newer, among: ids)
        XCTAssertEqual(lane.selectedID, "c")
        lane.select("gone")
        lane.step(.newer, among: ids)
        XCTAssertEqual(lane.selectedID, "c", "A selection that has expired restarts from the newest")
    }

    func testNewRecordsNeverChangeTheSelectionAndAreCountedWhilePaused() {
        func moment(_ id: String, _ offset: Double) -> LiveMoment {
            LiveMoment(id: id, provider: .codex, sessionID: "codex:s", kind: .tool, startedAt: t0.addingTimeInterval(offset), outcome: .succeeded)
        }
        var lane = TraceInteraction()
        XCTAssertEqual(lane.newCount(in: [moment("a", 1)]), 0, "Nothing is paused, nothing is counted")
        lane.focusChanged(true, newestMarkID: "a", at: t0)
        let arrived = [moment("a", -5), moment("b", 2), moment("c", 3)]
        XCTAssertEqual(lane.newCount(in: arrived), 2)
        XCTAssertEqual(lane.selectedID, "a")
        lane.catchUp()
        XCTAssertEqual(lane.newCount(in: arrived), 0)
    }
}
