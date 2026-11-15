import XCTest
@testable import BridgeCore

final class TraceLayoutTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func moment(_ id: String, start: TimeInterval, end: TimeInterval?, kind: LiveMoment.Kind = .tool,
                        outcome: LiveMoment.Outcome = .succeeded, category: String? = "tests") -> LiveMoment {
        LiveMoment(id: id, provider: .codex, sessionID: "codex:s", kind: kind, category: category,
                   startedAt: now.addingTimeInterval(start), endedAt: end.map { now.addingTimeInterval($0) }, outcome: outcome)
    }

    private func marks(_ moments: [LiveMoment], window: TraceWindow = .tenMinutes, width: Double = 600) -> [TraceMark] {
        TraceLayout.marks(moments: moments, now: now, window: window, width: width)
    }

    func testPositionsFollowTimeFromOldestToNow() throws {
        // 600 s over 600 pt: one point per second.
        let result = marks([moment("a", start: -300, end: -240), moment("b", start: -10, end: -5)])
        XCTAssertEqual(result[0].x, 300, accuracy: 0.001)
        XCTAssertEqual(result[0].width, 60, accuracy: 0.001)
        XCTAssertEqual(result[1].x, 590, accuracy: 0.001)
        XCTAssertEqual(marks([moment("a", start: -300, end: -240)], window: .thirtyMinutes, width: 1_800)[0].x, 1_500, accuracy: 0.001)
    }

    func testShortCallsStayVisibleAndInsideTheLane() throws {
        let tiny = try XCTUnwrap(marks([moment("a", start: -0.2, end: -0.1)]).first)
        XCTAssertGreaterThanOrEqual(tiny.width, TraceLayout.minimumBarWidth)
        XCTAssertLessThanOrEqual(tiny.x + tiny.width, 600.001)
    }

    func testOlderThanTheWindowIsDroppedAndOverhangIsClipped() throws {
        let result = marks([moment("gone", start: -900, end: -700), moment("cut", start: -700, end: -500)])
        XCTAssertEqual(result.map(\.id), ["cut"])
        XCTAssertTrue(result[0].clippedLeft)
        XCTAssertEqual(result[0].x, 0)
        XCTAssertEqual(result[0].width, 100, accuracy: 0.001)
    }

    func testOpenCallsRunToNowAndStayEvenWhenOld() throws {
        let open = try XCTUnwrap(marks([moment("o", start: -120, end: nil, outcome: .open)]).first)
        XCTAssertTrue(open.extendsToNow)
        XCTAssertEqual(open.x + open.width, 600, accuracy: 0.001)
        let ancient = try XCTUnwrap(marks([moment("o", start: -5_000, end: nil, outcome: .open)]).first)
        XCTAssertTrue(ancient.clippedLeft)
        XCTAssertEqual(ancient.width, 600, accuracy: 0.001, "An old open call is still shown, spanning the lane")
    }

    func testConcurrentBarsStackAndSequentialOnesShareTheBaseline() {
        let result = marks([moment("a", start: -100, end: -50), moment("b", start: -90, end: -40), moment("c", start: -80, end: -30),
                            moment("d", start: -70, end: -20), moment("e", start: -10, end: -5)])
        XCTAssertEqual(result.map(\.row), [0, 1, 2, 2, 0], "Overlaps stack to three rows, then share the last; later calls drop back")
        XCTAssertLessThanOrEqual(result.map(\.row).max() ?? 0, TraceLayout.maximumRows - 1)
    }

    func testRowLimitIsHonouredPerStyle() {
        let overlapping = (0..<4).map { moment("o\($0)", start: -100 + Double($0) * 5, end: -50) }
        XCTAssertEqual(TraceLayout.marks(moments: overlapping, now: now, window: .tenMinutes, width: 600, maximumRows: 2).map(\.row), [0, 1, 1, 1])
        XCTAssertEqual(TraceLayout.marks(moments: overlapping, now: now, window: .tenMinutes, width: 600, maximumRows: 1).map(\.row), [0, 0, 0, 0])
        XCTAssertEqual(TraceLayout.marks(moments: overlapping, now: now, window: .tenMinutes, width: 600, maximumRows: 99).map(\.row).max(), 2, "Never more than the layout's own maximum")
    }

    func testShapesFollowKind() {
        let kinds: [LiveMoment.Kind] = [.tool, .fileChange, .handoff, .modelStep, .reply, .request, .turnStarted, .gap, .plan]
        let shapes = marks(kinds.enumerated().map { moment("k\($0.offset)", start: -Double(100 - $0.offset), end: -Double(99 - $0.offset), kind: $0.element) }).map(\.shape)
        XCTAssertEqual(shapes, [.bar, .bar, .bar, .dot, .tick, .tick, .tick, .gap, .marker])
    }

    func testFailuresCarryAGlyphNotJustAColour() {
        let result = marks([moment("f", start: -50, end: -40, outcome: .failed), moment("d", start: -40, end: -30, outcome: .denied),
                            moment("i", start: -30, end: -20, outcome: .interrupted), moment("s", start: -20, end: -10),
                            moment("q", start: -10, end: nil, kind: .question, outcome: .open, category: nil)])
        XCTAssertEqual(result.map(\.glyph), [.failed, .denied, .interrupted, nil, .question])
    }

    func testSameInputGivesTheSameMarks() {
        let input = (0..<30).map { moment("m\($0)", start: -Double($0 * 7), end: -Double($0 * 7) + 3) }
        XCTAssertEqual(marks(input), marks(input.reversed()), "Input order must not change the drawing")
    }

    func testFutureAndInvalidInputsFailClosed() {
        XCTAssertTrue(marks([moment("future", start: 3_600, end: 3_601)]).isEmpty)
        XCTAssertTrue(marks([moment("a", start: -5, end: -4)], width: .nan).isEmpty)
        XCTAssertTrue(marks([moment("a", start: -5, end: -4)], width: 4).isEmpty)
        XCTAssertTrue(marks([]).isEmpty)
    }

    func testLastRecordPositionMarksWhereTheBaselineTurnsDashed() {
        XCTAssertNil(TraceLayout.lastRecordX(marks: []))
        XCTAssertEqual(TraceLayout.lastRecordX(marks: marks([moment("a", start: -300, end: -240)])) ?? 0, 360, accuracy: 0.001)
        XCTAssertEqual(TraceLayout.lastRecordX(marks: marks([moment("o", start: -30, end: nil, outcome: .open)])), .infinity)
    }

    func testDescriptionsStateWhatWasRecordedOnly() {
        let failed = marks([LiveMoment(id: "x", provider: .claude, sessionID: "claude:s", kind: .tool, category: "execution",
            startedAt: now.addingTimeInterval(-130), endedAt: now.addingTimeInterval(-126), outcome: .failed, toolName: "Bash")])[0]
        XCTAssertEqual(failed.description(now: now), "execution (Bash) call, failed, 2m 10s ago, took 4s")
        let open = marks([moment("o", start: -20, end: nil, outcome: .open)])[0]
        XCTAssertEqual(open.description(now: now), "tests call, no result recorded yet, 20s ago")
        let unknown = marks([moment("u", start: -20, end: nil, outcome: .unknown)])[0]
        XCTAssertEqual(unknown.description(now: now), "tests call, outcome not recorded, 20s ago")
        let file = marks([LiveMoment(id: "f", provider: .codex, sessionID: "codex:s", kind: .fileChange, category: "implementation",
            startedAt: now.addingTimeInterval(-5), endedAt: now.addingTimeInterval(-5), outcome: .succeeded, artifact: "Core.swift")])[0]
        XCTAssertEqual(file.description(now: now), "File change: Core.swift, succeeded, 5s ago")
    }

    func testRedrawFollowsHowFastTheAxisMoves() {
        XCTAssertEqual(TraceLayout.redrawInterval(window: .tenMinutes, width: 540), 4)
        XCTAssertEqual(TraceLayout.redrawInterval(window: .tenMinutes, width: 1_200), 2, "A wider lane moves faster and redraws more often")
        XCTAssertEqual(TraceLayout.redrawInterval(window: .thirtyMinutes, width: 540), 10)
        XCTAssertEqual(TraceLayout.redrawInterval(window: .twoHours, width: 540), 10, "Never slower than ten seconds")
        XCTAssertEqual(TraceLayout.redrawInterval(window: .tenMinutes, width: .nan), 1)
        XCTAssertEqual(TraceLayout.redrawInterval(window: .tenMinutes, width: 0), 1)
    }

    func testWindowsAreOrderedAndNamed() {
        XCTAssertEqual(TraceWindow.allCases.map(\.title), ["10 min", "30 min", "2 hours"])
        XCTAssertEqual(TraceWindow.allCases.map(\.seconds), [600, 1_800, 7_200])
    }
}
