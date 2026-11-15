import XCTest
@testable import BridgeCore

/// Invented numbers. Estimates must appear only with enough evidence, always
/// as a range with a basis, and never claim more than the records support.
final class RouteEstimateTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: Double) -> Date { base.addingTimeInterval(s) }

    private func plan(done times: [Double], total: Int, declared: Double = 0) -> DeclaredPlan {
        var plan = DeclaredPlan(source: .codex)
        var steps: [(title: String, status: DeclaredPlan.Status)] = (0..<total).map { ("step \($0)", .pending) }
        plan.replace(with: steps, at: at(declared))
        for (index, time) in times.enumerated() {
            steps[index].status = .done
            if index + 1 < total { steps[index + 1].status = .active }
            plan.replace(with: steps, at: at(time))
        }
        return plan
    }

    // MARK: Plan pace

    func testPlanPaceNeedsTwoFinishedStepsAndIsAnchoredAtTheLastOne() throws {
        XCTAssertNil(RouteEstimate.planPace(nil))
        XCTAssertNil(RouteEstimate.planPace(plan(done: [], total: 5)))
        XCTAssertNil(RouteEstimate.planPace(plan(done: [300], total: 5)), "One step is not a pace")
        // Steps took 300 s and 600 s: remaining 3 at 300–600 s each, from the last finish.
        let range = try XCTUnwrap(RouteEstimate.planPace(plan(done: [300, 900], total: 5)))
        XCTAssertEqual(range.basis, .planPace)
        XCTAssertEqual(range.low, at(900 + 3 * 300))
        XCTAssertEqual(range.high, at(900 + 3 * 600))
        XCTAssertEqual(range.samples, 2)
        XCTAssertEqual(range.explanation, "If the 3 remaining steps go like the 2 finished (5m–10m each)")
    }

    func testAStalledAgentDoesNotLookNewlyOnTrack() throws {
        let range = try XCTUnwrap(RouteEstimate.planPace(plan(done: [300, 600], total: 4)))
        XCTAssertTrue(range.isOverdue(at: at(600 + 2 * 300 + 3_600)), "An hour on, the same range is in the past, not re-anchored to now")
        XCTAssertFalse(range.isOverdue(at: at(900)))
    }

    func testPlanPaceDeclinesWhenTheRouteCannotBeTrusted() {
        XCTAssertNil(RouteEstimate.planPace(plan(done: [300, 600, 900], total: 3)), "Nothing remains")
        var partial = DeclaredPlan(source: .claude)
        partial.apply(.status(at: at(0), taskID: "1", status: .done, removed: false))
        partial.apply(.status(at: at(60), taskID: "2", status: .done, removed: false))
        partial.apply(.create(at: at(70), key: "k", title: "next"))
        XCTAssertNil(RouteEstimate.planPace(partial), "A plan with steps created outside the followed history is only a lower bound")
    }

    func testQuartilesReplaceMinAndMaxWithFourOrMoreSteps() throws {
        let range = try XCTUnwrap(RouteEstimate.planPace(plan(done: [100, 300, 700, 1_000, 5_000], total: 7)))
        // Intervals 100, 200, 400, 300, 4000: quartiles 200 and 400.
        XCTAssertEqual(range.low, at(5_000 + 2 * 200))
        XCTAssertEqual(range.high, at(5_000 + 2 * 400))
    }

    // MARK: History

    func testHistoryNeedsEightSimilarTurnsAndUsesTheMiddleHalf() throws {
        XCTAssertNil(RouteEstimate.typicalDuration(of: [60, 120, 180]))
        let samples = [60, 90, 120, 150, 180, 210, 240, 600].map(Double.init)
        let typical = try XCTUnwrap(RouteEstimate.typicalDuration(of: samples))
        XCTAssertEqual(typical.count, 8)
        XCTAssertEqual(typical.low, 112.5, accuracy: 0.01)
        XCTAssertEqual(typical.high, 217.5, accuracy: 0.01)
        XCTAssertNil(RouteEstimate.typicalDuration(of: samples + [.nan, -1, 0, .infinity]).flatMap { $0.count == 8 ? nil : $0 }, "Invalid durations are ignored")
    }

    func testHistoryArrivalIsAnchoredAtTheStartAndDropsOutOncePast() throws {
        let samples = [100, 110, 120, 130, 140, 150, 160, 170].map(Double.init)
        let range = try XCTUnwrap(RouteEstimate.fromHistory(startedAt: at(0), now: at(60), samples: samples))
        XCTAssertEqual(range.basis, .history)
        XCTAssertEqual(range.low, at(117.5))
        XCTAssertNil(RouteEstimate.fromHistory(startedAt: at(0), now: at(500), samples: samples), "Past the usual range there is no usual arrival")
        XCTAssertNil(RouteEstimate.fromHistory(startedAt: at(0), now: at(60), samples: Array(samples.prefix(5))))
    }

    func testLongerThanUsualUsesNineInTen() {
        let samples = (1...10).map { Double($0) * 60 }
        XCTAssertFalse(RouteEstimate.isLongerThanUsual(elapsed: 500, samples: samples))
        XCTAssertTrue(RouteEstimate.isLongerThanUsual(elapsed: 600, samples: samples))
        XCTAssertFalse(RouteEstimate.isLongerThanUsual(elapsed: 10_000, samples: [60, 70]), "Too little history to call anything unusual")
    }

    // MARK: Budget

    func testBudgetRunsOutAtTheRecentRateOnlyWithEnoughReadings() throws {
        let samples = [RouteEstimate.UsageSample(at: at(0), tokens: 0), RouteEstimate.UsageSample(at: at(120), tokens: 12_000)]
        XCTAssertNil(RouteEstimate.budget(used: 12_000, budget: 100_000, samples: samples, now: at(120)), "Two minutes is not a rate")
        let enough = [RouteEstimate.UsageSample(at: at(0), tokens: 0), RouteEstimate.UsageSample(at: at(600), tokens: 60_000)]
        let range = try XCTUnwrap(RouteEstimate.budget(used: 60_000, budget: 120_000, samples: enough, now: at(600)))
        XCTAssertEqual(range.basis, .budget)
        XCTAssertEqual(range.low, at(1_200), "60,000 left at 100 tokens a second")
        XCTAssertNil(RouteEstimate.budget(used: 60_000, budget: nil, samples: enough, now: at(600)), "No provider budget, no projection")
        XCTAssertNil(RouteEstimate.budget(used: 130_000, budget: 120_000, samples: enough, now: at(600)))
        let flat = [RouteEstimate.UsageSample(at: at(0), tokens: 5), RouteEstimate.UsageSample(at: at(600), tokens: 5)]
        XCTAssertNil(RouteEstimate.budget(used: 5, budget: 100, samples: flat, now: at(600)), "No use, no projection")
    }

    // MARK: History of estimates

    private func range(_ low: Double, _ high: Double, _ basis: ArrivalRange.Basis = .planPace) -> ArrivalRange {
        ArrivalRange(basis: basis, low: at(low), high: at(high), samples: 3, explanation: "x")
    }

    func testEstimateHistoryRecordsMaterialMovesAndPlanChangesOnly() {
        var history = EstimateHistory()
        XCTAssertFalse(history.observe(nil, trigger: nil, at: at(0)))
        XCTAssertTrue(history.observe(range(600, 900), trigger: .declared, at: at(10)))
        XCTAssertFalse(history.observe(range(610, 910), trigger: nil, at: at(20)), "A ten-second drift is noise")
        XCTAssertTrue(history.observe(range(1_500, 1_800), trigger: .stepsAdded, at: at(30)))
        XCTAssertEqual(history.entries.last?.movedBy, 900)
        XCTAssertEqual(history.entries.last?.trigger, .stepsAdded)
        XCTAssertTrue(history.observe(range(1_500, 1_800), trigger: .stepsRemoved, at: at(40)), "A plan change is recorded even if the range did not move")
        XCTAssertTrue(history.observe(range(2_400, 2_700), trigger: nil, at: at(50)), "A large move with no trigger is still recorded, without a reason")
        XCTAssertNil(history.entries.last?.trigger)
        XCTAssertTrue(history.observe(nil, trigger: nil, at: at(60)), "An estimate that disappears is recorded")
        XCTAssertFalse(history.observe(nil, trigger: nil, at: at(70)))
    }

    func testChangingBasisIsRecordedEvenWhenTheMiddleIsClose() {
        var history = EstimateHistory()
        history.observe(range(600, 900, .planPace), trigger: nil, at: at(0))
        XCTAssertTrue(history.observe(range(620, 880, .history), trigger: nil, at: at(10)))
    }

    func testEstimateHistoryIsBounded() {
        var history = EstimateHistory()
        for index in 0..<(EstimateHistory.maximumEntries + 40) { history.observe(range(Double(index) * 1_000, Double(index) * 1_000 + 300), trigger: nil, at: at(Double(index))) }
        XCTAssertEqual(history.entries.count, EstimateHistory.maximumEntries)
    }
}

final class RouteStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func call(_ id: Int, ago: Double, _ outcome: LiveMoment.Outcome = .succeeded, kind: LiveMoment.Kind = .tool, category: String? = "tests") -> LiveMoment {
        LiveMoment(id: "m\(id)", provider: .codex, sessionID: "codex:s", kind: kind, category: category, startedAt: now.addingTimeInterval(-ago),
                   endedAt: outcome == .open ? nil : now.addingTimeInterval(-ago + 1), outcome: outcome)
    }

    private func lane(_ moments: [LiveMoment], plan: DeclaredPlan? = nil, goal: DeclaredGoal? = nil, written: Double = 5,
                      status: LiveTailLane.Status = .watching) -> LiveTailLane {
        LiveTailLane(sessionID: "codex:s", provider: .codex, status: status, moments: moments, plan: plan, goal: goal,
                     lastWrittenAt: now.addingTimeInterval(-written), lastCheckedAt: now, evicted: 0, skippedStretches: 0)
    }

    func testStatusPrefersWhatNeedsAPersonThenWhatLooksWrong() {
        let question = LiveMoment(id: "q", provider: .claude, sessionID: "claude:s", kind: .question, startedAt: now.addingTimeInterval(-90), outcome: .open)
        XCTAssertEqual(RouteStatus.status(lane: lane([question, call(1, ago: 30), call(2, ago: 20)]), now: now).kind, .waitingForYou)
        let failing = [call(1, ago: 60, .failed), call(2, ago: 30, .failed)]
        let status = RouteStatus.status(lane: lane(failing), now: now)
        XCTAssertEqual(status.kind, .repeatingFailures)
        XCTAssertEqual(status.evidence, .observed)
        XCTAssertEqual(RouteStatus.status(lane: lane([call(1, ago: 40, .denied)]), now: now).headline, "A request was denied")
    }

    func testAnOpenCallIsNamedNotCalledQuiet() {
        let open = LiveMoment(id: "o", provider: .claude, sessionID: "claude:s", kind: .tool, category: "execution",
                              startedAt: now.addingTimeInterval(-160), outcome: .open, toolName: "Bash")
        let status = RouteStatus.status(lane: lane([call(1, ago: 300), open], written: 160), now: now)
        XCTAssertEqual(status.kind, .callOpen)
        XCTAssertEqual(status.headline, "Bash call open for 2m 40s")
        XCTAssertEqual(status.detail, "Running, or waiting for approval")
        XCTAssertEqual(status.evidence, .observed)
    }

    func testCompleteMeansTheProviderOrTheAgentSaidSoNotThatItSucceeded() {
        var plan = DeclaredPlan(source: .codex)
        plan.replace(with: [("a", .done), ("b", .done)], at: now)
        let byPlan = RouteStatus.status(lane: lane([call(1, ago: 5)], plan: plan), now: now)
        XCTAssertEqual(byPlan.kind, .complete)
        XCTAssertEqual(byPlan.evidence, .declared)
        XCTAssertEqual(byPlan.headline, "Every step marked done")
        let goal = DeclaredGoal(status: "complete", tokensUsed: nil, timeUsedSeconds: nil, at: now)
        XCTAssertEqual(RouteStatus.status(lane: lane([], goal: goal), now: now).headline, "Goal reported complete")
    }

    func testUnderwayCitesThePlanAndLabelsItDeclared() {
        var plan = DeclaredPlan(source: .codex)
        plan.replace(with: [("a", .done), ("b", .active), ("c", .pending)], at: now)
        let status = RouteStatus.status(lane: lane([call(1, ago: 5)], plan: plan), now: now)
        XCTAssertEqual(status.headline, "Step 2 of 3")
        XCTAssertEqual(status.evidence, .declared)
        XCTAssertEqual(RouteStatus.status(lane: lane([call(1, ago: 5)]), now: now).headline, "Active")
    }

    func testQuietLongerThanUsualAndNotFollowed() {
        XCTAssertEqual(RouteStatus.status(lane: lane([call(1, ago: 400)], written: 400), now: now).kind, .quiet)
        let history = (1...10).map { Double($0) * 60 }
        let slow = RouteStatus.status(lane: lane([call(1, ago: 5)]), now: now, startedAt: now.addingTimeInterval(-900), historySamples: history)
        XCTAssertEqual(slow.kind, .longerThanUsual)
        XCTAssertEqual(slow.evidence, .estimated)
        XCTAssertEqual(RouteStatus.status(lane: lane([], status: .unavailable), now: now).kind, .notFollowed)
        let replied = LiveMoment(id: "r", provider: .claude, sessionID: "claude:s", kind: .reply, startedAt: now.addingTimeInterval(-10), endedAt: now.addingTimeInterval(-10), outcome: .succeeded)
        XCTAssertEqual(RouteStatus.status(lane: lane([call(1, ago: 30), replied]), now: now).headline, "Replied")
    }
}
