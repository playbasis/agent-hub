import XCTest
@testable import BridgeCore

final class KeyMomentsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func call(_ id: String, ago: Double, _ outcome: LiveMoment.Outcome = .succeeded, category: String = "tests", provider: AgentName = .codex,
                      kind: LiveMoment.Kind = .tool, related: [String] = []) -> LiveMoment {
        LiveMoment(id: id, provider: provider, sessionID: "\(provider.rawValue):s", turnID: "t1", kind: kind, category: category,
                   startedAt: now.addingTimeInterval(-ago), endedAt: outcome == .open ? nil : now.addingTimeInterval(-ago + 1), outcome: outcome, relatedSessionIDs: related)
    }

    private func lane(_ moments: [LiveMoment], provider: AgentName = .codex, plan: DeclaredPlan? = nil, goal: DeclaredGoal? = nil) -> LiveTailLane {
        LiveTailLane(sessionID: "\(provider.rawValue):s", provider: provider, status: .watching, moments: moments, plan: plan, goal: goal,
                     lastWrittenAt: now, lastCheckedAt: now, evicted: 0, skippedStretches: 0)
    }

    func testARunOfFailuresAndTheOrderThatFollowedAreReportedWithoutClaimingAFix() {
        let moments = KeyMoments.moments(lanes: [lane([call("a", ago: 300, .failed), call("b", ago: 250, .failed), call("c", ago: 200, .failed), call("d", ago: 100)])], now: now)
        XCTAssertEqual(moments.map(\.kind), [.passedAfterFailures, .failures])
        XCTAssertEqual(moments.last?.headline, "3 tests calls failed in a row")
        XCTAssertEqual(moments.first?.headline, "Tests call succeeded after 3 failures")
        XCTAssertEqual(moments.first?.detail, "Order only; not proof of a fix")
    }

    func testASingleFailureOrAnUnrelatedSuccessIsNotNews() {
        XCTAssertTrue(KeyMoments.moments(lanes: [lane([call("a", ago: 100, .failed), call("b", ago: 50)])], now: now).isEmpty)
        let mixed = [call("a", ago: 300, .failed), call("b", ago: 250, .failed), call("c", ago: 200, category: "research")]
        XCTAssertEqual(KeyMoments.moments(lanes: [lane(mixed)], now: now).map(\.kind), [.failures], "A success in another category is not a recovery")
    }

    func testHandOffsNeedARecordedReceiverAndUseTheNameWhenKnown() {
        let named = call("h", ago: 60, kind: .handoff, related: ["codex:kid"])
        let unlinked = call("u", ago: 50, kind: .handoff)
        let result = KeyMoments.moments(lanes: [lane([named, unlinked])], titles: ["codex:kid": "Explore the failure"], now: now)
        XCTAssertEqual(result.map(\.headline), ["Handed work to Explore the failure"])
        XCTAssertEqual(KeyMoments.moments(lanes: [lane([named])], now: now).first?.headline, "Handed work to another agent")
    }

    func testOnlyAHelpersStartAndEndAreListedAndNeverASessionAsItsOwnHelper() {
        func update(_ id: String, _ what: String, ago: Double, helper: String = "codex:kid") -> LiveMoment {
            var moment = call(id, ago: ago, what == "completed" ? .succeeded : what == "interrupted" ? .interrupted : .unknown, category: "coordination", kind: .helperUpdate, related: [helper])
            moment.toolName = what
            return moment
        }
        let moments = [call("start", ago: 400, kind: .helperJoined, related: ["codex:kid"]),
                       update("i1", "interacted", ago: 300), update("i2", "interacted", ago: 200), update("i3", "interacted", ago: 150),
                       update("done", "completed", ago: 100),
                       update("stopped", "interrupted", ago: 50),
                       call("self", ago: 40, kind: .helperJoined, related: ["codex:s"])]
        let result = KeyMoments.moments(lanes: [lane(moments)], titles: ["codex:kid": "Audit the schema"], now: now)
        XCTAssertEqual(result.map(\.headline), ["A helper was interrupted: Audit the schema", "A helper finished: Audit the schema", "A helper started: Audit the schema"],
                       "Routine interactions stay in the lane, and a session is not listed as its own helper")
    }

    func testQuestionsDenialsAndInterruptionsAreListed() {
        let question = LiveMoment(id: "q", provider: .claude, sessionID: "claude:s", kind: .question, startedAt: now.addingTimeInterval(-30), outcome: .open)
        let denied = call("d", ago: 20, .denied, provider: .claude)
        let interrupted = call("i", ago: 10, .interrupted, provider: .claude)
        let result = KeyMoments.moments(lanes: [lane([question, denied, interrupted], provider: .claude)], now: now)
        XCTAssertEqual(Set(result.map(\.kind)), [.question, .denied, .interrupted])
        XCTAssertEqual(result.first { $0.kind == .question }?.headline, "Asked you a question")
    }

    func testPlanChangesAreDeclaredNotObserved() {
        var plan = DeclaredPlan(source: .codex)
        plan.replace(with: [("a", .active), ("b", .pending)], at: now.addingTimeInterval(-600))
        plan.replace(with: [("a", .done), ("b", .active)], at: now.addingTimeInterval(-300))
        plan.replace(with: [("a", .done), ("b", .active), ("c", .pending), ("d", .pending)], at: now.addingTimeInterval(-100))
        let result = KeyMoments.moments(lanes: [lane([], plan: plan)], now: now)
        XCTAssertEqual(result.map(\.kind), [.planChanged, .stepDone, .planDeclared])
        XCTAssertTrue(result.allSatisfy { $0.evidence == .declared })
        XCTAssertEqual(result.first?.headline, "Added 2 steps to the route")
        XCTAssertEqual(result.first?.detail, "Now 4 steps; 1 of 4 steps done")
    }

    func testGoalStatusOnlyWhenItSaysSomethingHappened() {
        XCTAssertTrue(KeyMoments.moments(lanes: [lane([], goal: DeclaredGoal(status: "active", tokensUsed: 1, timeUsedSeconds: 1, at: now))], now: now).isEmpty)
        let paused = KeyMoments.moments(lanes: [lane([], goal: DeclaredGoal(status: "paused", tokensUsed: 1, timeUsedSeconds: 1, at: now))], now: now)
        XCTAssertEqual(paused.first?.headline, "Goal paused")
    }

    func testBothProvidersShareOneFeedNewestFirstAndBounded() {
        let codex = lane([call("a", ago: 300, .failed), call("b", ago: 280, .failed)])
        let claude = lane([call("x", ago: 100, .denied, provider: .claude)], provider: .claude)
        let result = KeyMoments.moments(lanes: [codex, claude], now: now)
        XCTAssertEqual(result.map(\.provider), [.claude, .codex])
        let many = lane((0..<60).flatMap { [call("f\($0)a", ago: Double($0) * 20 + 10, .failed, category: "c\($0)"), call("f\($0)b", ago: Double($0) * 20 + 5, .failed, category: "c\($0)")] })
        XCTAssertLessThanOrEqual(KeyMoments.moments(lanes: [many], now: now, window: 10_000, limit: 5).count, 5)
        XCTAssertTrue(KeyMoments.moments(lanes: [codex], now: now, window: 60).isEmpty, "Only the requested window")
    }
}

final class NewestEvidenceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func lane(_ moments: [LiveMoment]) -> LiveTailLane {
        LiveTailLane(sessionID: "codex:s", provider: .codex, status: .watching, moments: moments, lastWrittenAt: now, lastCheckedAt: now, evicted: 0, skippedStretches: 0)
    }

    func testALiveRecordNewerThanTheSnapshotWinsAndFutureOrSkippedOnesDoNot() {
        let snapshot = now.addingTimeInterval(-60)
        func moment(_ id: String, ago: Double, kind: LiveMoment.Kind = .tool) -> LiveMoment {
            LiveMoment(id: id, provider: .codex, sessionID: "codex:s", kind: kind, startedAt: now.addingTimeInterval(-ago), endedAt: now.addingTimeInterval(-ago), outcome: .succeeded)
        }
        XCTAssertEqual(LiveReading.newestEvidence(snapshot: snapshot, lanes: [lane([moment("a", ago: 10)])], now: now), now.addingTimeInterval(-10))
        XCTAssertEqual(LiveReading.newestEvidence(snapshot: snapshot, lanes: [lane([moment("f", ago: -30), moment("g", ago: 2, kind: .gap)])], now: now), snapshot)
        XCTAssertEqual(LiveReading.newestEvidence(snapshot: snapshot, lanes: [], now: now), snapshot)
    }
}
