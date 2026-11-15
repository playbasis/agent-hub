import XCTest
@testable import BridgeCore

/// Invented numbers. A range is saved once, never revised, compared honestly
/// with what happened, and set aside when the comparison would be unfair.
final class EstimateLedgerTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: Double) -> Date { base.addingTimeInterval(s) }

    private func plan(done times: [Double], total: Int) -> DeclaredPlan {
        var plan = DeclaredPlan(source: .codex)
        var steps: [(title: String, status: DeclaredPlan.Status)] = (0..<total).map { ("step \($0)", .pending) }
        plan.replace(with: steps, at: at(0))
        for (index, time) in times.enumerated() {
            steps[index].status = .done
            if index + 1 < total { steps[index + 1].status = .active }
            plan.replace(with: steps, at: at(time))
        }
        return plan
    }

    private func lane(plan: DeclaredPlan? = nil, moments: [LiveMoment] = []) -> LiveTailLane {
        LiveTailLane(sessionID: "codex:s", provider: .codex, status: .watching, moments: moments, plan: plan, goal: nil,
                     lastWrittenAt: base, lastCheckedAt: base, evicted: 0, skippedStretches: 0)
    }

    private func moment(_ id: String, _ kind: LiveMoment.Kind, at time: Double, _ outcome: LiveMoment.Outcome = .succeeded) -> LiveMoment {
        LiveMoment(id: id, provider: .codex, sessionID: "codex:s", kind: kind, startedAt: at(time), endedAt: at(time), outcome: outcome)
    }

    func testAPlanPaceRangeIsSavedOnceAndNotRevisedAsThePlanProgresses() throws {
        let first = EstimateLedger.update([], lane: lane(plan: plan(done: [300, 600], total: 5)), startedAt: nil, samples: [], now: at(610))
        let saved = try XCTUnwrap(first.first)
        XCTAssertEqual(saved.basis, .planPace)
        XCTAssertEqual(saved.low, at(600 + 3 * 300))
        // The plan moves on at a different pace; the saved range must not change.
        let later = EstimateLedger.update(first, lane: lane(plan: plan(done: [300, 600, 2_000], total: 5)), startedAt: nil, samples: [], now: at(2_010))
        XCTAssertEqual(later.count, 1)
        XCTAssertEqual(later.first?.low, saved.low)
        XCTAssertEqual(later.first?.high, saved.high)
    }

    func testCompletionIsComparedWithTheSavedRangeAndALateFinishCountsAsLate() throws {
        var list = EstimateLedger.update([], lane: lane(plan: plan(done: [300, 600], total: 4)), startedAt: nil, samples: [], now: at(610))
        // Range: 2 remaining at 300 s each, from 600 s → arrives at 1200 s.
        list = EstimateLedger.update(list, lane: lane(plan: plan(done: [300, 600, 3_000, 5_000], total: 4)), startedAt: nil, samples: [], now: at(5_010))
        XCTAssertEqual(list.first?.resolution, .arrived)
        XCTAssertEqual(list.first?.arrivedAt, at(5_000))
        XCTAssertEqual(list.first?.result, .late)
    }

    func testAPlanThatChangedAfterTheRangeWasShownIsSetAsideNotCounted() {
        var list = EstimateLedger.update([], lane: lane(plan: plan(done: [300, 600], total: 4)), startedAt: nil, samples: [], now: at(610))
        list = EstimateLedger.update(list, lane: lane(plan: plan(done: [300, 600], total: 6)), startedAt: nil, samples: [], now: at(700))
        XCTAssertEqual(list.first?.resolution, .rerouted)
        XCTAssertNil(list.first?.result)
    }

    func testAHistoryRangeResolvesWhenTheTurnFinishesAndNotWhenItIsInterrupted() throws {
        let samples: [TimeInterval] = [100, 110, 120, 130, 140, 150, 160, 170]
        let running = [moment("start", .turnStarted, at: 0)]
        var list = EstimateLedger.update([], lane: lane(moments: running), startedAt: at(0), samples: samples, now: at(20))
        XCTAssertEqual(list.first?.basis, .history)
        let finished = EstimateLedger.update(list, lane: lane(moments: running + [moment("end", .turnFinished, at: 140)]), startedAt: nil, samples: samples, now: at(150))
        XCTAssertEqual(finished.first?.result, .inside)
        let interrupted = EstimateLedger.update(list, lane: lane(moments: running + [moment("end", .turnFinished, at: 140, .interrupted)]), startedAt: nil, samples: samples, now: at(150))
        XCTAssertEqual(interrupted.first?.resolution, .endedWithoutArriving)
        XCTAssertNil(interrupted.first?.result)
        list = finished
        XCTAssertEqual(list.count, 1)
    }

    func testAForecastThatNeverResolvedExpiresInsteadOfCountingAsAMiss() {
        let samples: [TimeInterval] = [100, 110, 120, 130, 140, 150, 160, 170]
        let running = [moment("start", .turnStarted, at: 0)]
        var list = EstimateLedger.update([], lane: lane(moments: running), startedAt: at(0), samples: samples, now: at(20))
        XCTAssertEqual(list.count, 1)
        list = EstimateLedger.update(list, lane: lane(), startedAt: nil, samples: samples, now: at(20 + EstimateLedger.expireAfter + 1))
        XCTAssertTrue(list.isEmpty)
    }

    func testAccuracySpeaksOnlyAfterEnoughComparisonsAndStatesItsDenominator() {
        func forecast(_ index: Int, arrived: Double) -> EstimateForecast {
            EstimateForecast(id: "i\(index)", sessionID: "codex:s", provider: "codex", basis: .history, madeAt: at(0), low: at(100), high: at(200),
                             samples: 8, resolution: .arrived, arrivedAt: at(arrived))
        }
        let four = (0..<4).map { forecast($0, arrived: 150) }
        XCTAssertNil(EstimateAccuracy.summarize(four, basis: .history))
        let six = (0..<4).map { forecast($0, arrived: 150) } + [forecast(4, arrived: 400), forecast(5, arrived: 50)]
        let summary = EstimateAccuracy.summarize(six + [EstimateForecast(id: "x", sessionID: "s", provider: "codex", basis: .history, madeAt: at(0), low: at(1), high: at(2), samples: 8, resolution: .rerouted)], basis: .history)
        XCTAssertEqual(summary?.sentence, "Usual-duration ranges held 4 of 6 times (1 finished later, 1 earlier); 1 set aside")
        XCTAssertNil(EstimateAccuracy.summarize(six, basis: .planPace), "Another kind of range is a different record")
    }

    func testTheStoreRoundTripsAndKeepsOnlyTimesAndOpaqueIDs() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("estimate-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = EstimateStore(url: url)
        let result = store.observe(lanes: [lane(plan: plan(done: [300, 600], total: 5))], projectPath: { _ in nil }, history: .empty, now: at(610))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(store.all(), result)
        let text = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        XCTAssertFalse(text.contains("step 0"), "No plan step names are stored")
    }
}
