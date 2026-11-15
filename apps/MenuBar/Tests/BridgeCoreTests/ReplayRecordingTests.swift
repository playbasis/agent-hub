import Foundation
import XCTest
@testable import BridgeCore

final class ReplayRecordingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ offset: Double) -> Date { now.addingTimeInterval(offset) }

    private func turn(_ id: String, start: Double?, end: Double? = nil, status: String = "completed") -> ActivityTurn {
        ActivityTurn(id: id, startedAt: start.map(at), completedAt: end.map(at), status: status)
    }
    private func session(_ id: String, provider: AgentName = .codex, parent: String? = nil, goal: Bool = false,
                         turns: [ActivityTurn]) -> ActivitySession {
        ActivitySession(id: id, provider: provider, nativeID: id, title: id, projectPath: "/p",
            createdAt: at(-86_400), updatedAt: at(-1), observedAt: now, parentSessionID: parent,
            goal: goal ? ActivityGoal(id: "g", sessionID: id, objective: "Goal", status: "active", createdAt: at(-80_000), updatedAt: at(-50)) : nil,
            turns: turns, historyComplete: true, source: "fixture")
    }
    private func recording(_ sessions: [ActivitySession]) -> ReplayRecording {
        let index = GoalReplayIndex.build(overview: ActivityOverview(generatedAt: now, sessions: sessions), rootSessionID: "root")
        return ReplayRecording.build(index: index, now: now)
    }

    func testLanesAreLeadFirstThenHelpersAndBarsKeepRecordedStatus() {
        let root = session("root", goal: true, turns: [turn("a", start: -3_000, end: -2_900), turn("b", start: -2_000, end: -1_900, status: "failed")])
        let helper = session("helper", parent: "root", turns: [turn("c", start: -2_950, end: -2_800)])
        let value = recording([helper, root])
        XCTAssertEqual(value.lanes.map(\.sessionID), ["root", "helper"])
        XCTAssertTrue(value.lanes[0].isRoot)
        XCTAssertEqual(value.lanes[0].bars.map(\.status), [.finished, .failed])
        XCTAssertEqual(value.barCount, 3)
        XCTAssertEqual(value.start, at(-3_000))
        XCTAssertEqual(value.end, at(-1_900))
    }

    func testPositionsAreOrderedAndWithinTheAxis() {
        let root = session("root", goal: true, turns: [turn("a", start: -3_000, end: -2_000), turn("b", start: -1_500, end: -1_000)])
        let value = recording([root])
        let bars = value.lanes[0].bars
        XCTAssertEqual(bars[0].x0, 0, accuracy: 1e-9)
        XCTAssertEqual(bars.last!.x1, 1, accuracy: 1e-9)
        XCTAssertLessThan(bars[0].x1, bars[1].x0)
        XCTAssertTrue(value.skips.isEmpty)   // a 500 s gap is below the threshold
    }

    func testLongQuietStretchIsShortenedAndNamed() {
        let root = session("root", goal: true, turns: [turn("a", start: -40_000, end: -39_900), turn("b", start: -300, end: -200)])
        let value = recording([root])
        XCTAssertEqual(value.skips.count, 1)
        XCTAssertEqual(value.skips[0].duration, 39_600 - 0, accuracy: 1)   // from -39,900 to -300
        let gapShare = value.lanes[0].bars[1].x0 - value.lanes[0].bars[0].x1
        XCTAssertLessThan(gapShare, 0.15, "an eleven-hour pause is drawn as a small fixed share")
        XCTAssertGreaterThan(gapShare, 0)
        XCTAssertTrue(value.skips[0].x > value.lanes[0].bars[0].x1 && value.skips[0].x < value.lanes[0].bars[1].x0)
        XCTAssertTrue(value.summary.contains("1 quiet stretch shortened"))
    }

    func testTurnWithoutAnEndIsAPointAndWithoutAStartIsCountedNotPlaced() {
        let root = session("root", goal: true, turns: [turn("open", start: -500), turn("undated", start: nil, end: -100), turn("done", start: -400, end: -300)])
        let value = recording([root])
        let open = value.lanes[0].bars.first { $0.end == nil }
        XCTAssertNotNil(open)
        XCTAssertEqual(open?.x0, open?.x1)
        XCTAssertEqual(value.undated, 1)
        XCTAssertEqual(value.barCount, 2)
        XCTAssertTrue(value.summary.contains("1 undated left out"))
    }

    func testFutureAndBackwardsTimesNeverMakeADuration() {
        let root = session("root", goal: true, turns: [turn("future", start: 500), turn("backwards", start: -300, end: -400)])
        let value = recording([root])
        XCTAssertEqual(value.barCount, 1)
        XCTAssertNil(value.lanes.first?.bars.first?.end)
    }

    func testSteppingMovesThroughTimeOrderAcrossLanes() {
        let root = session("root", goal: true, turns: [turn("a", start: -3_000, end: -2_900), turn("b", start: -2_000, end: -1_900)])
        let helper = session("helper", parent: "root", turns: [turn("c", start: -2_500, end: -2_400)])
        let value = recording([root, helper])
        let order = value.orderedBars
        XCTAssertEqual(order.count, 3)
        XCTAssertEqual(value.neighbour(of: nil, forward: true)?.rowID, order[0].rowID)
        XCTAssertEqual(value.neighbour(of: nil, forward: false)?.rowID, order[2].rowID)
        XCTAssertEqual(value.neighbour(of: order[0].rowID, forward: true)?.rowID, order[1].rowID)
        XCTAssertEqual(value.neighbour(of: order[1].rowID, forward: true)?.rowID, order[2].rowID)
        XCTAssertNil(value.neighbour(of: order[2].rowID, forward: true))
        XCTAssertNil(value.neighbour(of: order[0].rowID, forward: false))
        XCTAssertEqual(order[1].rowID.contains("helper"), true)
    }

    func testHitTestingPicksTheContainingBarWithinTolerance() {
        let root = session("root", goal: true, turns: [turn("a", start: -3_000, end: -2_000), turn("b", start: -500, end: -400)])
        let value = recording([root])
        let b = value.lanes[0].bars[1]
        XCTAssertEqual(value.bar(near: (b.x0 + b.x1) / 2, lane: 0, tolerance: 0)?.rowID, b.rowID)
        XCTAssertEqual(value.bar(near: b.x1 + 0.004, lane: 0, tolerance: 0.005)?.rowID, b.rowID)
        let a = value.lanes[0].bars[0]
        XCTAssertNil(value.bar(near: (a.x1 + b.x0) / 2, lane: 0, tolerance: 0), "the shortened stretch has no bar")
        XCTAssertNil(value.bar(near: 0, lane: 9, tolerance: 1))
    }

    func testEmptyAndUndatedOnly() {
        XCTAssertTrue(ReplayRecording.empty.isEmpty)
        let root = session("root", goal: true, turns: [turn("x", start: nil)])
        let value = recording([root])
        XCTAssertTrue(value.isEmpty)
        XCTAssertEqual(value.summary, "1 turn has no recorded time")
    }

    func testDescriptionsStateRecordedFactsOnly() {
        let root = session("root", goal: true, turns: [turn("a", start: -300, end: -240, status: "failed"), turn("b", start: -100)])
        let value = recording([root])
        let text = value.description(of: value.lanes[0].bars[0], laneTitle: "Lead")
        XCTAssertTrue(text.contains("Lead, failed"))
        XCTAssertTrue(text.contains("1m"))
        XCTAssertTrue(value.description(of: value.lanes[0].bars[1], laneTitle: "Lead").contains("no end recorded"))
    }

    func testBarLimitIsExplicit() {
        let many = (0..<(ReplayRecording.maximumBars + 5)).map { turn("t\($0)", start: Double(-3_000 + $0 % 2_500)) }
        let value = recording([session("root", goal: true, turns: many)])
        XCTAssertEqual(value.barCount, ReplayRecording.maximumBars)
        XCTAssertEqual(value.omitted, 5)
    }
}
