import Foundation
import XCTest
@testable import BridgeCore

final class TurnHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func turn(_ id: String, minutes: Double, endedAgo: Double = 100, status: String = "completed") -> ActivityTurn {
        let end = now.addingTimeInterval(-endedAgo)
        return ActivityTurn(id: id, startedAt: end.addingTimeInterval(-minutes * 60), completedAt: end, status: status)
    }
    private func session(_ id: String, provider: AgentName = .codex, project: String = "/p", turns: [ActivityTurn]) -> ActivitySession {
        ActivitySession(id: id, provider: provider, nativeID: id, title: id, projectPath: project, createdAt: now.addingTimeInterval(-9_999),
                        updatedAt: now, observedAt: now, turns: turns, source: "test")
    }

    func testOnlyFinishedTurnsWithRecordedStartAndEndCount() {
        var undated = turn("u", minutes: 4); undated.startedAt = nil
        var open = turn("o", minutes: 4); open.completedAt = nil
        let history = TurnHistory.build(sessions: [session("s", turns: [
            turn("ok", minutes: 4), turn("fail", minutes: 4, status: "failed"), undated, open,
            turn("tiny", minutes: 0.05), turn("huge", minutes: 13 * 60),
        ])], now: now)
        XCTAssertEqual(history.samples(provider: .codex, project: "/p"), [240])
    }

    func testFutureEndsAreIgnoredAndDuplicatesCountOnce() {
        let future = turn("f", minutes: 3, endedAgo: -50)
        let twice = turn("dup", minutes: 3)
        let history = TurnHistory.build(sessions: [session("a", turns: [future, twice]), session("b", turns: [twice])], now: now)
        XCTAssertEqual(history.samples(provider: .codex, project: "/p").count, 1)
    }

    func testProjectTurnsAreUsedOnlyWhenThereAreEnoughOtherwiseTheToolsWholeHistory() {
        let mine = (0..<RouteEstimate.minimumHistory).map { turn("m\($0)", minutes: 5, endedAgo: Double($0 * 10 + 10)) }
        let others = (0..<3).map { turn("o\($0)", minutes: 20, endedAgo: Double($0 * 10 + 10)) }
        let history = TurnHistory.build(sessions: [session("a", project: "/mine", turns: mine), session("b", project: "/other", turns: others)], now: now)
        XCTAssertEqual(history.samples(provider: .codex, project: "/mine").count, RouteEstimate.minimumHistory)
        XCTAssertEqual(history.scope(provider: .codex, project: "/mine"), "in this project")
        XCTAssertEqual(history.samples(provider: .codex, project: "/other").count, RouteEstimate.minimumHistory + 3, "too few of its own: the tool's whole history")
        XCTAssertEqual(history.scope(provider: .codex, project: "/other"), "for this tool")
        XCTAssertTrue(history.samples(provider: .claude, project: "/mine").isEmpty, "never another tool's turns")
    }

    func testEachGroupKeepsOnlyTheNewestTurns() {
        let many = (0..<(TurnHistory.maximumPerGroup + 20)).map { turn("t\($0)", minutes: Double($0 % 7 + 1), endedAgo: Double($0 + 1)) }
        XCTAssertEqual(TurnHistory.build(sessions: [session("s", turns: many)], now: now).samples(provider: .codex, project: "/p").count, TurnHistory.maximumPerGroup)
    }

    private func moment(_ id: String, _ kind: LiveMoment.Kind, _ provider: AgentName, at offset: TimeInterval) -> LiveMoment {
        LiveMoment(id: id, provider: provider, sessionID: "s", kind: kind, startedAt: now.addingTimeInterval(offset))
    }

    func testOpenTurnStartForCodexFollowsStartAndFinish() {
        let started = [moment("a", .turnStarted, .codex, at: -300), moment("b", .tool, .codex, at: -200)]
        XCTAssertEqual(RouteStatus.openTurnStart(moments: started), now.addingTimeInterval(-300))
        XCTAssertNil(RouteStatus.openTurnStart(moments: started + [moment("c", .turnFinished, .codex, at: -100)]))
        XCTAssertEqual(RouteStatus.openTurnStart(moments: started + [moment("c", .turnFinished, .codex, at: -100), moment("d", .turnStarted, .codex, at: -50)]),
                       now.addingTimeInterval(-50))
        XCTAssertEqual(RouteStatus.openTurnStart(moments: started + [moment("r", .reply, .codex, at: -150)]), now.addingTimeInterval(-300),
                       "a Codex message mid-turn does not end the turn")
    }

    func testOpenTurnStartForClaudeIsTheRequestUntilAReply() {
        let asked = [moment("a", .request, .claude, at: -300), moment("b", .tool, .claude, at: -200)]
        XCTAssertEqual(RouteStatus.openTurnStart(moments: asked), now.addingTimeInterval(-300))
        XCTAssertNil(RouteStatus.openTurnStart(moments: asked + [moment("c", .reply, .claude, at: -100)]))
        XCTAssertNil(RouteStatus.openTurnStart(moments: []))
    }
}
