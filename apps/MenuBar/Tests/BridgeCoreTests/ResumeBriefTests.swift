import XCTest
@testable import BridgeCore

final class ResumeBriefTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ days: Double) -> Date { now.addingTimeInterval(days * 86_400) }

    func testDecisionsAreDeclaredReplacedNeverEditedAndSurviveARestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.jsonl")
        let ledger = OutcomeLedger(url: url)
        let first = try ledger.addDecision(project: "/p", title: "Ship the release separately from the database move", rationale: "The move overran its window twice", reopenIf: "A restore fits the window in rehearsal", now: at(-3))
        XCTAssertEqual(ledger.decisions(project: "/p").map(\.title), ["Ship the release separately from the database move"])
        let second = try ledger.addDecision(project: "/p", title: "Revisit the move after weekly roundups run", rationale: nil, reopenIf: nil, replacing: first.id, now: at(-1))
        XCTAssertEqual(ledger.decisions(project: "/p").map(\.id), [second.id], "Only the standing decision is listed")
        XCTAssertEqual(ledger.decisions(project: "/p", includeSuperseded: true).count, 2, "The replaced one stays readable")
        XCTAssertEqual(ledger.decisions(project: "/p", includeSuperseded: true).first { $0.id == first.id }?.supersededBy, second.id)
        XCTAssertEqual(OutcomeLedger(url: url).decisions(project: "/p").map(\.id), [second.id])
        XCTAssertThrowsError(try ledger.addDecision(project: "/p", title: "  ", rationale: nil, reopenIf: nil))
    }

    func testTheBriefSaysWhatIsVerifiedWhatMovedAndWhereTheEvidenceStops() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "Draft events reach Northwind", criterion: "Appear in the feed; Northwind imports them", now: at(-5))
        try ledger.addEvidence(claimID: claim.id, rung: .deployed, kind: .deploy, result: .pass, provenance: .declared, summary: "Release live", at: at(-4))
        try ledger.changeCriterion(claimID: claim.id, to: "Appear in both feeds; Northwind acknowledges the import", rationale: "the feed alone doesn't show the partner got them", at: at(-3))
        try ledger.addDecision(project: "/p", title: "Ship the release separately from the server move", rationale: "two bundled jobs held each other up", reopenIf: nil, now: at(-6))
        let analysis = ProjectAnalysis(project: "/p", findings: [], checks: [
            CheckSummary(key: "file:tools/laps-test.mjs", runs: 9, failed: 3, passed: 6, lastRunAt: at(-2), lastFailed: true, medianSeconds: 28),
            CheckSummary(key: "cmd:swift test", runs: 20, failed: 1, passed: 19, lastRunAt: at(-1), lastFailed: false, medianSeconds: 40),
        ], sessionsConsidered: 5, sessionsAnalysed: 4, sessionsWithoutTranscript: 1, codexSessions: 12, isPartial: false, analysedAt: now)
        let brief = ResumeBrief.build(project: "/p", name: "acme-web", claims: ledger.statuses(project: "/p"), decisions: ledger.decisions(project: "/p"), analysis: analysis, repository: nil, now: now)
        XCTAssertTrue(brief.markdown.contains("# Project brief: acme-web"))
        XCTAssertTrue(brief.verified.isEmpty, "The deployment was measured against criterion 1; nothing yet stands at version 2")
        XCTAssertTrue(brief.open.contains("Draft events reach Northwind: claimed, no passing evidence yet (criterion revised 1×)"))
        // The deployment evidence was gathered against criterion 1, so after the change nothing stands at version 2.
        XCTAssertTrue(brief.changedCourse.contains { $0.contains("criterion changed to version 2, because the feed alone doesn't show the partner got them") })
        XCTAssertTrue(brief.changedCourse.contains { $0.contains("1 earlier result was measured against the previous criterion") })
        XCTAssertTrue(brief.decisions.first!.contains("Ship the release separately from the server move"))
        XCTAssertEqual(brief.nextCheck?.hasPrefix("Rerun tools/laps-test.mjs: its last recorded run failed"), true, "A failing check is the first thing to recheck")
        XCTAssertTrue(brief.nextCheck?.contains("about 28 s") ?? false)
        XCTAssertTrue(brief.coverage.contains("4 of 5 Claude Code sessions analyzed"))
        XCTAssertTrue(brief.coverage.contains("0 of 12 Codex sessions analyzed"), "What isn't covered is said, not hidden")
        XCTAssertTrue(brief.markdown.contains("Evidence here is what the records show, not a verdict"))
    }

    func testWithNoFailingCheckTheFastestPassingOneIsSuggested() {
        let analysis = ProjectAnalysis(project: "/p", findings: [], checks: [
            CheckSummary(key: "cmd:swift test", runs: 20, failed: 1, passed: 19, lastRunAt: now, lastFailed: false, medianSeconds: 40),
            CheckSummary(key: "file:tools/i18n-test.mjs", runs: 5, failed: 0, passed: 5, lastRunAt: now, lastFailed: false, medianSeconds: 3),
        ], sessionsConsidered: 1, sessionsAnalysed: 1, sessionsWithoutTranscript: 0, codexSessions: 0, isPartial: false, analysedAt: now)
        let brief = ResumeBrief.build(project: "/p", name: "p", claims: [], decisions: [], analysis: analysis, repository: nil, now: now)
        XCTAssertEqual(brief.nextCheck, "Run tools/i18n-test.mjs: it has passed 5 of 5 recorded runs and takes about 3 s")
        XCTAssertTrue(brief.markdown.contains("_Not recorded yet: nothing is recorded as verified; no decisions are recorded._"))
        XCTAssertFalse(brief.markdown.contains("## Verified"), "An empty section is left out of the copy, as on the page")
        XCTAssertFalse(brief.markdown.contains("## Open"))
        XCTAssertFalse(brief.isEmpty)
    }

    func testPatternsAreListedWithTheirNumbersAndNoCause() {
        let finding = SessionFinding(id: "f", kind: .passedAfterCheckChanged, sessionID: "claude:s", at: at(-2), subject: "tools/laps-test.mjs",
                                     summary: "Passed after the check itself was edited: 8 → 16. No other file changed in between", numberChanges: [.init(from: "8", to: "16")],
                                     count: 1, elapsedSeconds: 96, modelRequests: 1, tokens: 254_057, evidence: [])
        let repeated = SessionFinding(id: "g", kind: .repeatedFailureUnchanged, sessionID: "claude:s", at: at(-1), subject: "cmd:npm run test:physics",
                                      summary: "Failed 4 times in a row with no file edited between runs", numberChanges: [], count: 4, elapsedSeconds: 300, modelRequests: 4, tokens: 90_000, evidence: [])
        let analysis = ProjectAnalysis(project: "/p", findings: ProjectAnalyzer.ranked([repeated, finding]), checks: [], sessionsConsidered: 1, sessionsAnalysed: 1,
                                       sessionsWithoutTranscript: 0, codexSessions: 0, isPartial: false, analysedAt: now)
        XCTAssertEqual(analysis.findings.first?.id, "f", "A changed number ranks above the rest")
        let brief = ResumeBrief.build(project: "/p", name: "p", claims: [], decisions: [], analysis: analysis, repository: nil, now: now)
        XCTAssertTrue(brief.changedCourse.contains { $0.contains("tools/laps-test.mjs: Passed after the check itself was edited: 8 → 16") })
        XCTAssertTrue(brief.open.contains { $0.contains("Failed 4 times in a row") && $0.contains("5 min") && $0.contains("4 model requests") })
        XCTAssertFalse(brief.markdown.localizedCaseInsensitiveContains("because the agent"))
    }

    func testCommitsAfterTheLastPassingEvidenceAreNamedAsChangesSinceTheCheck() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: at(-9))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "ok", at: at(-5))
        let repository = ActivityRepository(id: "r", name: "p", root: "/p", commits: [
            ActivityCommit(id: "a", subject: "Old work", timestamp: at(-8)),
            ActivityCommit(id: "b", subject: "Change the feed cursor", timestamp: at(-2)),
            ActivityCommit(id: "c", subject: "Drop the category rule", timestamp: at(-1)),
        ])
        let brief = ResumeBrief.build(project: "/p", name: "p", claims: ledger.statuses(), decisions: [], analysis: nil, repository: repository, now: now)
        XCTAssertEqual(brief.changedSinceLastCheck.count, 1)
        XCTAssertTrue(brief.changedSinceLastCheck[0].hasPrefix("T: 2 commits since its last passing evidence"))
        XCTAssertTrue(brief.changedSinceLastCheck[0].contains("Drop the category rule"))
        XCTAssertFalse(brief.changedSinceLastCheck[0].contains("Old work"))
    }

    func testTheAnalyzerFindsTranscriptsBySessionIDAndSaysWhatItCouldNotRead() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("an-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("-Users-me-app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func line(_ object: [String: Any]) -> Data { (try! JSONSerialization.data(withJSONObject: object)) + Data([10]) }
        let f = ISO8601DateFormatter()
        func stamp(_ s: Double) -> String { f.string(from: now.addingTimeInterval(s)) }
        var data = Data()
        data += line(["type": "assistant", "timestamp": stamp(0), "message": ["id": "m1", "role": "assistant", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "swift test"]]],
                                                                              "usage": ["input_tokens": 1, "output_tokens": 1]]])
        data += line(["type": "user", "timestamp": stamp(40), "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "Executed 5 tests, with 0 failures"]]]])
        try data.write(to: folder.appendingPathComponent("native-1.jsonl"))
        func session(_ id: String, native: String, provider: AgentName = .claude, parent: String? = nil) -> ActivitySession {
            ActivitySession(id: "\(provider.rawValue):\(id)", provider: provider, nativeID: native, title: id, projectPath: "/Users/me/app", createdAt: now, updatedAt: now, observedAt: now,
                            runtimeState: "idle", parentSessionID: parent, turns: [], source: "test")
        }
        let analysis = ProjectAnalyzer.analyze(sessions: [session("one", native: "native-1"), session("two", native: "no-transcript"), session("codex", native: "c", provider: .codex),
                                                          session("child", native: "native-1", parent: "claude:one")],
                                               project: "/Users/me/app", claudeRoot: root, now: now)
        XCTAssertEqual(analysis.sessionsConsidered, 2, "Sub-agent sessions belong to their parent")
        XCTAssertEqual(analysis.sessionsAnalysed, 1)
        XCTAssertEqual(analysis.sessionsWithoutTranscript, 1)
        XCTAssertEqual(analysis.codexSessions, 1)
        XCTAssertEqual(analysis.checks.map(\.name), ["swift test"])
        XCTAssertEqual(analysis.checks.first?.passed, 1)
        XCTAssertEqual(analysis.checks.first?.medianSeconds, 40)
        XCTAssertEqual(analysis.coverage, "1 of 2 Claude Code sessions analyzed · 0 of 1 Codex sessions analyzed · 1 without a transcript on this Mac")
    }
}
