import XCTest
@testable import BridgeCore

final class AntigravityReportedUsageTests: XCTestCase {
    func testDatedRequestsAreCategorizedWithoutSavingNamesOrInferringResults() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var session = ActivitySession(id: "antigravity:demo", provider: .antigravity, nativeID: "demo",
            title: "Example", createdAt: now, updatedAt: now, observedAt: now, source: "fixture")
        let fixture = """
        {"step_index":0,"created_at":"2026-01-02T12:00:00Z","type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","output_tokens":4,"tool_calls":[{"name":"manage_task"},{"name":"update_focus"},{"name":"run_command"},{"name":"view_file"},{"name":"DO-NOT-SAVE"}]}
        {"step_index":1,"created_at":"2026-01-02T12:00:06Z","type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","tool_calls":[]}
        {"step_index":2,"created_at":"2026-01-02T12:00:10Z","type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","output_tokens":0}
        """ + "\n"
        AntigravityTranscript.hydrate(&session, bytes: Data(fixture.utf8), now: now)
        let encoded = try BridgeJSON.encoder.encode(session)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("DO-NOT-SAVE"))
        let saved = try BridgeJSON.decoder.decode(ActivitySession.self, from: encoded)
        let steps = try XCTUnwrap(saved.turns.first?.modelSteps)
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps.first?.antigravityToolRequests, ["coordination":2, "execution":1, "inspection":1, "other":1])
        XCTAssertEqual(steps.dropFirst().first?.antigravityToolRequests, [:])
        XCTAssertNil(steps.last?.antigravityToolRequests)
        let report = ActivityAccounting.build(overview: .init(generatedAt: now, sessions: [saved]), from: nil, to: now)
        let row = try XCTUnwrap(AntigravityReportedUsage.summarize(report: report, sessions: [saved]).first)
        XCTAssertEqual(row.toolRequests.total, 5)
        XCTAssertEqual(row.toolRequests.samples, 2)
        XCTAssertEqual(row.output.total, 4)
        XCTAssertEqual(row.output.samples, 2)
        XCTAssertNil(report.totals.tokensKnown)
        XCTAssertNil(report.totals.toolCalls)
    }

    func testProviderReadFindsOldSessionsWithoutChangingFastViewOrMixingRevisions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("activity.sqlite")
        let db = try ActivityDatabase(url: url)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let health = ActivitySourceHealth(id: "fixture", status: "ready", checkedAt: now, message: "Synthetic")
        let rows: [ActivitySession] = (0..<270).map { i in
            let provider: AgentName = i < 260 ? .codex : .antigravity
            return ActivitySession(id: "\(provider.rawValue):\(i)", provider: provider, nativeID: "\(i)", title: "Fixture",
                createdAt: now.addingTimeInterval(-500), updatedAt: now.addingTimeInterval(-Double(i)), observedAt: now, source: "fixture")
        }
        try db.merge([ActivityCollection(sessions: rows, health: health)], now: now)
        let recent = try db.overview()
        XCTAssertEqual(recent.sessions.count, 250)
        XCTAssertEqual(recent.savedAntigravityCount, 10)
        let loaded = try ActivityDatabase.antigravityRoster(at: url, extending: recent)
        XCTAssertEqual(loaded.sessions.filter { $0.provider == .antigravity }.count, 10)
        XCTAssertEqual(try db.overview().sessions, recent.sessions)
        XCTAssertEqual(try ActivityDatabase.antigravityRoster(at: url, extending: loaded).sessions.count, 260)
        try db.merge([], now: now.addingTimeInterval(2))
        XCTAssertEqual(try ActivityDatabase.antigravityRoster(at: url, extending: recent).sessions, recent.sessions)
    }

    func testSourceFieldsFollowOwnedStepsWithoutBecomingCombinedTokens() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let earlier = now.addingTimeInterval(-60)
        var step = ActivityModelStep(id: "response-a", timestamp: earlier, model: "gemini-4-hydrogen-high",
            usage: TokenUsage(output: 3, provenance: .providerReported), evidence: "antigravity-planner-response/1", usageIsPartial: true)
        step.antigravityCounters = .init(reportedInput: 40, reportedOutput: 3, reportedCacheRead: 30)
        step.antigravityToolRequests = ["coordination": 2]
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
        XCTAssertEqual(row.toolRequests.total, 4)
        XCTAssertEqual(row.output.samples, 2)
        XCTAssertEqual(row.cacheRead.total, 30)
        XCTAssertNil(report.totals.tokensKnown)
        let unrelated = ActivityAccounting.build(overview: overview, sessionIDs: [copy.id], from: nil, to: now)
        XCTAssertTrue(AntigravityReportedUsage.summarize(report: unrelated, sessions: overview.sessions).isEmpty)
    }
}
