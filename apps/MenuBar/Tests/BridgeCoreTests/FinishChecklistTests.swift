import XCTest
@testable import BridgeCore

final class FinishChecklistTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func moment(_ id: String, ago: Double, kind: LiveMoment.Kind = .tool, _ outcome: LiveMoment.Outcome = .succeeded,
                        category: String? = nil, artifact: String? = nil) -> LiveMoment {
        LiveMoment(id: id, provider: .codex, sessionID: "codex:s", turnID: "t1", kind: kind, category: category,
                   startedAt: now.addingTimeInterval(-ago), endedAt: outcome == .open ? nil : now.addingTimeInterval(-ago + 1),
                   outcome: outcome, artifact: artifact)
    }

    private func rows(_ moments: [LiveMoment]) -> [FinishChecklist.Row.Topic: FinishChecklist.Row] {
        let list = FinishChecklist.build(moments: moments, now: now)?.rows ?? []
        return Dictionary(uniqueKeysWithValues: list.map { ($0.topic, $0) })
    }

    private let start = { (ago: Double) in LiveMoment(id: "req", provider: .codex, sessionID: "codex:s", kind: .request, startedAt: Date(timeIntervalSince1970: 1_800_000_000 - ago), outcome: .succeeded) }

    func testNothingIsListedWhileTheSessionIsStillMoving() {
        XCTAssertNil(FinishChecklist.build(moments: [start(100), moment("a", ago: 50, category: "execution")], now: now), "A call as the newest record means work in flight")
        XCTAssertNil(FinishChecklist.build(moments: [], now: now))
    }

    func testAnEditNotFollowedByATestRunIsFlaggedAndNeverCalledDone() {
        let list = FinishChecklist.build(moments: [start(300), moment("e", ago: 200, kind: .fileChange, category: "edits", artifact: "a.swift"),
                                                   moment("r", ago: 10, kind: .reply)], now: now)
        let byTopic = Dictionary(uniqueKeysWithValues: (list?.rows ?? []).map { ($0.topic, $0) })
        XCTAssertEqual(byTopic[.tests]?.tone, .attention)
        XCTAssertEqual(byTopic[.tests]?.text, "No test run is recorded in this turn")
        XCTAssertEqual(byTopic[.edits]?.text, "1 file changed")
        XCTAssertFalse(list?.rows.contains { $0.text.lowercased().contains("done") || $0.text.lowercased().contains("ready") } ?? true)
    }

    func testATestRunBeforeTheLastEditIsNotCreditedToTheEdit() {
        let r = rows([start(400), moment("t", ago: 300, category: "tests"), moment("e", ago: 200, kind: .fileChange, category: "edits", artifact: "a.swift"),
                      moment("r", ago: 10, kind: .reply)])
        XCTAssertEqual(r[.tests]?.tone, .attention)
        XCTAssertEqual(r[.tests]?.text, "Files changed after the last test run")
        XCTAssertEqual(r[.tests]?.detail, "That run passed before the last edit")
    }

    func testAPassingRunAfterTheLastEditReadsClearWithItsLimits() {
        let r = rows([start(400), moment("e", ago: 300, kind: .fileChange, category: "edits", artifact: "a.swift"),
                      moment("t", ago: 200, category: "tests"), moment("r", ago: 10, kind: .reply)])
        XCTAssertEqual(r[.tests]?.tone, .clear)
        XCTAssertEqual(r[.tests]?.text, "The last test run passed after the last edit")
        XCTAssertEqual(r[.tests]?.detail, "Recorded outcome of a command; not a check of coverage")
    }

    func testAFailureWithNoLaterCallOfThatKindIsUnresolvedAndALaterSuccessIsOrderOnly() {
        let unresolved = rows([start(400), moment("t1", ago: 300, .failed, category: "tests"), moment("r", ago: 10, kind: .reply)])
        XCTAssertEqual(unresolved[.failures]?.tone, .attention)
        XCTAssertEqual(unresolved[.failures]?.text, "The last tests call failed")
        let recovered = rows([start(400), moment("t1", ago: 300, .failed, category: "tests"), moment("t2", ago: 200, category: "tests"), moment("r", ago: 10, kind: .reply)])
        XCTAssertEqual(recovered[.failures]?.tone, .clear)
        XCTAssertEqual(recovered[.failures]?.detail, "Order only; not proof of a fix")
    }

    func testAnOpenCallAnOpenQuestionAndADenialAreEachNamed() {
        let r = rows([start(400), moment("c", ago: 300, .open, category: "execution"), moment("q", ago: 250, kind: .question, .open),
                      moment("d", ago: 200, .denied, category: "execution"), moment("r", ago: 10, kind: .reply)])
        XCTAssertEqual(r[.openCalls]?.text, "2 calls have no recorded result", "An open question is also an open record")
        XCTAssertEqual(r[.question]?.tone, .attention)
        XCTAssertEqual(r[.denied]?.text, "1 request was denied")
    }

    func testOnlyTheNewestTurnIsRead() {
        let older = LiveMoment(id: "req0", provider: .codex, sessionID: "codex:s", kind: .request, startedAt: now.addingTimeInterval(-900), outcome: .succeeded)
        let r = rows([older, moment("old", ago: 800, .failed, category: "tests"), start(100), moment("ok", ago: 50, category: "execution"), moment("r", ago: 10, kind: .reply)])
        XCTAssertEqual(r[.failures]?.text, "No call failed in this turn")
    }

    func testASkippedStretchIsSaidOutLoudAndAnInterruptedTurnIsFlagged() {
        let gap = LiveMoment(id: "gap", provider: .codex, sessionID: "codex:s", kind: .gap, startedAt: now.addingTimeInterval(-350), outcome: .unknown)
        let r = rows([start(400), gap, moment("x", ago: 300, category: "execution"), moment("end", ago: 10, kind: .turnFinished, .interrupted)])
        XCTAssertEqual(r[.earlier]?.tone, .unknown)
        XCTAssertEqual(r[.ended]?.text, "The turn was interrupted")
        XCTAssertEqual(r[.ended]?.tone, .attention)
    }
}
