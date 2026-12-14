import XCTest
@testable import BridgeCore

final class AntigravityReportedUsageTests: XCTestCase {
    func testSourceFieldsFollowOwnedStepsWithoutBecomingCombinedTokens() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let earlier = now.addingTimeInterval(-60)
        var step = ActivityModelStep(id: "response-a", timestamp: earlier, model: "gemini-4-hydrogen-high",
            usage: TokenUsage(output: 3, provenance: .providerReported), evidence: "antigravity-planner-response/1", usageIsPartial: true)
        step.antigravityCounters = .init(reportedInput: 40, reportedOutput: 3, reportedCacheRead: 30)
        var missing = step
        missing.id = "response-b"; missing.antigravityCounters = nil
        let turn = ActivityTurn(id: "a", startedAt: earlier, modelSteps: [step, missing])
        let host = ActivitySession(id: "antigravity:a", provider: .antigravity, nativeID: "a", title: "Synthetic",
            createdAt: earlier, updatedAt: earlier, observedAt: now, turns: [turn], source: "fixture")
        var copy = host
        copy.id = "antigravity:b"; copy.nativeID = "b"; copy.parentSessionID = host.id
        let overview = ActivityOverview(generatedAt: now, sessions: [host, copy])
        let report = ActivityAccounting.build(overview: overview, from: nil, to: now)
        let rows = AntigravityReportedUsage.summarize(report: report, sessions: overview.sessions, groupByModel: true)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(row.model, "gemini-4-hydrogen")
        XCTAssertEqual(row.steps, 2)
        XCTAssertEqual(row.input.total, 40)
        XCTAssertEqual(row.input.samples, 1)
        XCTAssertEqual(row.output.total, 6)
        XCTAssertEqual(row.output.samples, 2)
        XCTAssertEqual(row.cacheRead.total, 30)
        XCTAssertNil(report.totals.tokensKnown)
        let unrelated = ActivityAccounting.build(overview: overview, sessionIDs: [copy.id], from: nil, to: now)
        XCTAssertTrue(AntigravityReportedUsage.summarize(report: unrelated, sessions: overview.sessions).isEmpty)
    }
}
