import XCTest
@testable import BridgeCore

final class OutcomeInsightsTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: Double) -> Date { base.addingTimeInterval(s) }

    // MARK: Item 10: context

    func testAContextCurveShowsPeakMedianAndWhatACompactionDid() throws {
        var points = (0 ..< 30).map { ContextPoint(at: at(Double($0) * 10), tokens: 100_000 + $0 * 20_000) }   // grows to 680k
        points += (30 ..< 45).map { ContextPoint(at: at(Double($0) * 10), tokens: 80_000 + ($0 - 30) * 20_000) } // after a compaction
        let profile = try XCTUnwrap(ContextForensics.profile(sessionID: "s", requests: points, compactions: [at(295)]))
        XCTAssertEqual(profile.requests, 45)
        XCTAssertEqual(profile.peak, 680_000)
        XCTAssertEqual(profile.compactions.count, 1)
        XCTAssertGreaterThan(profile.compactions[0].before ?? 0, 500_000)
        XCTAssertLessThan(profile.compactions[0].after ?? Int.max, 200_000, "The records show the context dropped from over 500k to a fraction of that")
        XCTAssertGreaterThan(profile.heavyRequests, 0)
        XCTAssertEqual(profile.totalRead, points.reduce(0) { $0 + $1.tokens })
        XCTAssertNil(ContextForensics.profile(sessionID: "s", requests: Array(points.prefix(5)), compactions: []), "Five requests make no curve")
    }

    func testTheWhatIfIsAnEstimateWithItsAssumptionsAndNeverExceedsWhatWasRead() throws {
        let sizes = (0 ..< 60).map { 150_000 + $0 * 15_000 }          // keeps growing past 400k
        let whatIf = try XCTUnwrap(ContextForensics.whatIf(sizes))
        XCTAssertGreaterThan(whatIf.restarts, 0)
        XCTAssertGreaterThan(whatIf.estimatedTokensSaved, 0)
        XCTAssertLessThan(whatIf.estimatedTokensSaved, sizes.reduce(0, +))
        XCTAssertTrue(whatIf.assumption.hasPrefix("Estimate:"))
        XCTAssertTrue(whatIf.assumption.contains("ignores the cost of re-establishing"))
        XCTAssertNil(ContextForensics.whatIf((0 ..< 40).map { 100_000 + $0 * 1_000 }), "A session that never got big has nothing to restart")
    }

    func testDownsamplingKeepsThePeakAndTheEnds() {
        let points = (0 ..< 2_000).map { ContextPoint(at: at(Double($0)), tokens: $0 == 777 ? 900_000 : 100_000) }
        let small = ContextForensics.downsample(points)
        XCTAssertLessThanOrEqual(small.count, ContextForensics.maximumPoints + 1)
        XCTAssertEqual(small.first, points.first); XCTAssertEqual(small.last, points.last)
        XCTAssertTrue(small.contains { $0.tokens == 900_000 })
    }

    // MARK: Item 11: helpers

    private func helper(_ id: String, project: String = "/p", tokens: Int?, categories: [String: Int], artifacts: [String] = []) -> ActivitySession {
        let turn = ActivityTurn(id: id + "-t", startedAt: base, completedAt: base.addingTimeInterval(60), status: "completed",
                                usage: tokens.map { TokenUsage(input: $0, output: 0, total: $0, provenance: .providerReported) } ?? TokenUsage(), categories: categories,
                                artifacts: artifacts.map { ActivityArtifact(id: $0, path: $0, kind: "file", status: "observed") })
        return ActivitySession(id: "codex:" + id, provider: .codex, nativeID: id, title: id, projectPath: project, createdAt: base, updatedAt: base, observedAt: base,
                               runtimeState: "idle", parentSessionID: "codex:lead", turns: [turn], source: "test")
    }

    func testHelpersAreSortedByWhatTheirRecordsShowTheyLeftBehind() throws {
        let repository = ActivityRepository(id: "r", name: "p", root: "/p", commits: [ActivityCommit(id: "c1", subject: "Add feed", timestamp: base, paths: ["src/feed.ts"])], commitHistoryAvailable: true)
        let sessions = [
            helper("a", tokens: 1_000, categories: ["implementation": 2], artifacts: ["src/feed.ts"]),
            helper("b", tokens: 4_000, categories: ["implementation": 1], artifacts: ["src/other.ts"]),
            helper("c", tokens: 2_000, categories: ["tests": 3]),
            helper("d", tokens: 3_000, categories: ["inspection": 5, "research": 1]),
            helper("e", tokens: nil, categories: [:]),
            helper("f", project: "/other", tokens: 9_999, categories: ["tests": 1]),
        ]
        let tokens: [String: Int?] = ["codex:a": 1_000, "codex:b": 4_000, "codex:c": 2_000, "codex:d": 3_000, "codex:e": nil, "codex:f": 9_999]
        let result = try XCTUnwrap(HelperAccounting.build(project: "/p", sessions: sessions, repository: repository, tokensBySession: tokens))
        XCTAssertEqual(result.totalHelpers, 5, "A helper of another project isn't counted")
        XCTAssertEqual(result.totalTokens, 10_000)
        XCTAssertEqual(result.helpersWithoutTokenCount, 1, "A helper with no token count adds none and is counted separately")
        func row(_ o: HelperAccounting.Outcome) -> HelperAccounting.Row? { result.rows.first { $0.outcome == o } }
        XCTAssertEqual(row(.changedFilesInCommit)?.tokens, 1_000)
        XCTAssertEqual(row(.changedFilesNoCommit)?.tokens, 4_000)
        XCTAssertEqual(row(.ranChecks)?.helpers, 1)
        XCTAssertEqual(row(.readOnly)?.tokens, 3_000)
        XCTAssertEqual(row(.nothingRecorded)?.helpers, 1)
        XCTAssertEqual(try XCTUnwrap(row(.readOnly)).share, 0.3, accuracy: 1e-9)
        XCTAssertTrue(result.commitsAvailable)
        XCTAssertNil(HelperAccounting.build(project: "/none", sessions: sessions, repository: nil, tokensBySession: tokens))
    }

    // MARK: Item 12: forecasts

    func testAForecastIsFrozenScoredAgainstWhatHappenedAndSummarisedOnlyAfterThree() throws {
        let ledger = OutcomeLedger(url: nil)
        let a = try ledger.addForecast(project: "/p", title: "December trial", metric: .days, low: 3, high: 5, basis: "builder time if it runs cleanly", now: at(0))
        XCTAssertEqual(ForecastCalibration.score(a), .pending)
        XCTAssertThrowsError(try ledger.addForecast(project: "/p", title: "x", metric: .days, low: 5, high: 3, basis: nil), "A range runs low to high")
        XCTAssertThrowsError(try ledger.addForecast(project: "/p", title: "x", metric: .days, low: 0, high: 3, basis: nil))
        let closed = try ledger.closeForecast(id: a.id, actual: 9, now: at(10))
        XCTAssertEqual(closed.low, 3); XCTAssertEqual(closed.high, 5, "The range never moves")
        XCTAssertEqual(ForecastCalibration.score(closed), .above(ratio: 1.8))
        XCTAssertThrowsError(try ledger.closeForecast(id: a.id, actual: 4), "A closed forecast stays as it closed")
        XCTAssertNil(ForecastCalibration.summary(ledger.forecasts(project: "/p")), "One closed forecast says nothing about a habit")
        for (low, high, actual) in [(100.0, 200.0, 150.0), (10.0, 20.0, 4.0)] {
            let f = try ledger.addForecast(project: "/p", title: "t", metric: .tokens, low: low, high: high, basis: nil, now: at(20))
            try ledger.closeForecast(id: f.id, actual: actual, now: at(30))
        }
        XCTAssertEqual(ForecastCalibration.summary(ledger.forecasts(project: "/p")), "1 of 3 forecasts held their range; 1 ran above it and 1 below.")
    }

    func testForecastsSurviveARestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("l.jsonl")
        let first = OutcomeLedger(url: url)
        let f = try first.addForecast(project: "/p", title: "Roundup cost", metric: .costUSD, low: 100, high: 150, basis: "target", now: at(0))
        try first.closeForecast(id: f.id, actual: 126, now: at(5))
        let again = OutcomeLedger(url: url).forecasts(project: "/p")
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(again.first?.actual, 126)
    }

    // MARK: Item 13: matched comparison

    private func stats(_ n: Int, provider: AgentName, kind: String = "implementation", project: String = "/p", tokens: Int, passes: Int, fails: Int, interrupted: Int = 0) -> [SessionOutcomeStats] {
        (0 ..< n).map { SessionOutcomeStats(sessionID: "\(provider.rawValue)\($0)\(kind)", provider: provider, model: nil, project: project, kind: kind, tokens: tokens, turns: 10, checkPasses: passes, checkFailures: fails, interruptedTurns: interrupted) }
    }

    func testOnlyComparableWorkIsComparedAndNeverRanked() throws {
        let result = MatchedComparison.build(stats(6, provider: .claude, tokens: 1_000_000, passes: 4, fails: 1, interrupted: 1)
                                             + stats(7, provider: .codex, tokens: 3_000_000, passes: 6, fails: 6)
                                             + stats(9, provider: .codex, kind: "research", tokens: 500, passes: 0, fails: 0))
        XCTAssertEqual(result.groups.count, 1, "Research has no second provider, so it isn't compared")
        let group = try XCTUnwrap(result.groups.first)
        XCTAssertEqual(group.kind, "implementation")
        let claude = try XCTUnwrap(group.sides.first { $0.label == "Claude Code" }), codex = try XCTUnwrap(group.sides.first { $0.label == "Codex" })
        XCTAssertEqual(claude.tokensPerPass, 6 * 1_000_000 / 24, "Tokens over passing checks, kept apart from time and charges")
        XCTAssertEqual(try XCTUnwrap(codex.failedCheckShare), 0.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(claude.interruptedShare), 0.1, accuracy: 1e-9)
        XCTAssertNil(result.note)
    }

    func testTooFewSessionsOnASideMeansNoComparisonAndSaysWhy() {
        let result = MatchedComparison.build(stats(5, provider: .claude, tokens: 1, passes: 1, fails: 0) + stats(4, provider: .codex, tokens: 1, passes: 1, fails: 0))
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertEqual(result.note, "Not enough comparable work: it takes at least 5 sessions of the same kind of work, in the same project and the same role (lead or helper), on each side.")
    }

    func testLeadsAreComparedWithLeadsAndMixedWorkIsNeverAGroup() {
        func helpers(_ n: Int, provider: AgentName) -> [SessionOutcomeStats] {
            stats(n, provider: provider, tokens: 10, passes: 1, fails: 0).map { var s = $0; s.sessionID += "h"; s.isHelper = true; return s }
        }
        // Five Claude leads against five Codex helpers: not comparable.
        XCTAssertTrue(MatchedComparison.build(stats(5, provider: .claude, tokens: 10, passes: 1, fails: 0) + helpers(5, provider: .codex)).groups.isEmpty)
        // Helpers against helpers are, and are labelled so.
        let pair = MatchedComparison.build(helpers(5, provider: .claude) + helpers(5, provider: .codex))
        XCTAssertEqual(pair.groups.count, 1)
        XCTAssertEqual(pair.groups.first?.helpers, true)
        XCTAssertTrue(MatchedComparison.build(stats(6, provider: .claude, kind: "mixed", tokens: 1, passes: 1, fails: 0) + stats(6, provider: .codex, kind: "mixed", tokens: 1, passes: 1, fails: 0)).groups.isEmpty)
    }

    func testTheWhatIfFollowsARealCompactionInsteadOfRestartingAgain() throws {
        // A restart at 410k, then a real compaction to 20k and regrowth to 390k. Without
        // following the drop, the replay would sit at 60k + 330k = 420k and restart again.
        let sizes = [300_000, 410_000, 420_000, 430_000, 20_000, 120_000, 220_000, 320_000, 380_000, 390_000]
        let whatIf = try XCTUnwrap(ContextForensics.whatIf(sizes))
        XCTAssertEqual(whatIf.restarts, 1, "One restart where 400k was passed; the real compaction is followed, not restarted again")
    }

    func testDominantKindNeedsRealDominance() {
        func session(_ categories: [String: Int]) -> ActivitySession {
            ActivitySession(id: "s", provider: .codex, nativeID: "s", title: "s", createdAt: base, updatedAt: base, observedAt: base, runtimeState: "idle",
                            turns: [ActivityTurn(id: "t", status: "completed", categories: categories)], source: "test")
        }
        XCTAssertEqual(MatchedComparison.dominantKind(session(["tests": 8, "research": 2])), "tests")
        XCTAssertEqual(MatchedComparison.dominantKind(session(["tests": 3, "research": 3, "implementation": 3])), "mixed")
        XCTAssertEqual(MatchedComparison.dominantKind(session(["other tools": 9])), "mixed", "'Other' says nothing about the kind of work")
    }
}

final class ForecastRunwayTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAWindowUsedFasterThanEvenIsSaidToRunOutBeforeItsReset() throws {
        // A 7-day window, 2 days in, 60% used: even pace would be ~29%.
        let window = QuotaWindow(id: "w", label: "Weekly limit", usedRatio: 0.6, resetAt: now.addingTimeInterval(5 * 86_400), durationMinutes: 7 * 24 * 60)
        let reading = try XCTUnwrap(ForecastRunway.reading(for: window, now: now))
        XCTAssertEqual(reading.leftPercent, 40)
        XCTAssertEqual(try XCTUnwrap(reading.paceRatio), 0.6 / (2.0 / 7.0), accuracy: 0.01)
        XCTAssertTrue(reading.runsOutBeforeReset)
        XCTAssertEqual(try XCTUnwrap(reading.runsOutIn), 2 * 86_400 * 0.4 / 0.6, accuracy: 1)
        XCTAssertTrue(reading.sentence.contains("Estimate: at this pace it runs out in about"))
        XCTAssertTrue(reading.sentence.hasPrefix("Weekly limit: 40% left, resets in 5.0 days") || reading.sentence.hasPrefix("Weekly limit: 40% left, resets in 120.0 h"))
    }

    func testAPassedResetReadsAsStaleAndAFreshWindowIsNotProjected() throws {
        let stale = try XCTUnwrap(ForecastRunway.reading(for: QuotaWindow(id: "w", label: "5-hour limit", usedRatio: 0.9, resetAt: now.addingTimeInterval(-60), durationMinutes: 300), now: now))
        XCTAssertTrue(stale.stale)
        XCTAssertTrue(stale.sentence.contains("isn't known"))
        XCTAssertFalse(stale.sentence.contains("10% left"))
        // Two minutes into a 5-hour window with 10% used: too early to project.
        let early = try XCTUnwrap(ForecastRunway.reading(for: QuotaWindow(id: "w", label: "5-hour limit", usedRatio: 0.1, resetAt: now.addingTimeInterval(298 * 60), durationMinutes: 300), now: now))
        XCTAssertNil(early.runsOutIn)
        XCTAssertFalse(early.runsOutBeforeReset)
    }

    func testAnUnderusedWindowLastsToTheResetAndNothingIsConvertedToTokens() throws {
        let window = QuotaWindow(id: "w", label: "5-hour limit", usedRatio: 0.1, resetAt: now.addingTimeInterval(3 * 3_600), durationMinutes: 300)
        let reading = try XCTUnwrap(ForecastRunway.reading(for: window, now: now))
        XCTAssertFalse(reading.runsOutBeforeReset)
        XCTAssertTrue(reading.sentence.hasSuffix("At this pace it lasts to the reset"))
        XCTAssertFalse(reading.sentence.localizedCaseInsensitiveContains("token"))
        // QuotaWindow clamps an over-full ratio to 1, so it reads as fully used, never as a negative remainder.
        let over = try XCTUnwrap(ForecastRunway.reading(for: QuotaWindow(id: "w", label: "x", usedRatio: 1.7, resetAt: nil, durationMinutes: nil), now: now))
        XCTAssertEqual(over.leftPercent, 0)
        XCTAssertNil(over.runsOutIn)
    }
}
