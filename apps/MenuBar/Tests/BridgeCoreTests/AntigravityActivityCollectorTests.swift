import XCTest
import SQLite3
import Darwin
@testable import BridgeCore

final class AntigravityActivityCollectorTests: XCTestCase {
    private let id = "817f27a7-7c08-4084-9064-f38f701b15e5"
    private let other = "9b10db9b-f8a0-417c-a8b3-2be98c655acc"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testSeparateRootsAndAmbiguousSharedIdentity() async throws {
        let desktop = try index("INSERT INTO conversation_summaries VALUES ('\(id)', 'Desktop', 1, '2026-12-02T11:07:00Z', '[]', '', NULL);")
        let cli = try index("INSERT INTO conversation_summaries VALUES ('\(other)', 'CLI', 1, '2026-12-02T11:07:00Z', '[]', '', NULL);")
        let result = await AntigravityActivityCollector(indexURL: desktop, cliIndexURL: cli).collect(now: now)
        XCTAssertEqual(Set(result.sessions.map(\.nativeID)), [id, other])
        let collision = await AntigravityActivityCollector(indexURL: desktop, cliIndexURL: desktop).collect(now: now)
        XCTAssertEqual(collision.sessions.map(\.nativeID), [id])
    }

    func testConflictingSharedTranscriptsAreHeld() async throws {
        let desktop = try indexWithTranscript(), cli = try indexWithTranscript()
        try Data(response(0, extras: #", "output_tokens":1"#).utf8).write(to: transcriptContext(desktop))
        try Data(response(0, extras: #", "output_tokens":2"#).utf8).write(to: transcriptContext(cli))
        let result = await AntigravityActivityCollector(indexURL: desktop, cliIndexURL: cli).collect(now: now)
        XCTAssertEqual(result.health.status, "partial")
        XCTAssertEqual(result.sessions.first?.source, "antigravity-summary-index/1")
        XCTAssertTrue(result.sessions.first?.turns.isEmpty == true)
    }

    func testChangedPeerRechecksPreviouslyCommittedTranscript() async throws {
        let desktop = try indexWithTranscript(), cli = try indexWithTranscript()
        let desktopLog = try transcriptContext(desktop), cliLog = try transcriptContext(cli)
        let row = response(0, extras: #", "output_tokens":1"#)
        try Data(row.utf8).write(to: desktopLog)
        try Data(row.utf8).write(to: cliLog)
        let collector = AntigravityActivityCollector(indexURL: desktop, cliIndexURL: cli)
        let initial = await collector.collect(now: now)
        await collector.didCommit(initial.sessions)
        try Data(response(0, extras: #", "output_tokens":2"#).utf8).write(to: cliLog)
        let pending = await collector.collect(now: now.addingTimeInterval(1))
        XCTAssertEqual(pending.health.status, "partial")
        let conflict = await collector.collect(now: now.addingTimeInterval(2))
        XCTAssertEqual(conflict.health.status, "partial")
        XCTAssertEqual(conflict.sessions.first?.source, "antigravity-summary-index/1")
    }

    func testCompatibleSharedTranscriptsStayUnchangedAfterCommit() async throws {
        for cliIsLarger in [false, true] {
            let desktop = try indexWithTranscript(), cli = try indexWithTranscript()
            let first = response(0), both = first + response(1)
            try Data((cliIsLarger ? first : both).utf8).write(to: transcriptContext(desktop))
            try Data((cliIsLarger ? both : first).utf8).write(to: transcriptContext(cli))
            let collector = AntigravityActivityCollector(indexURL: desktop, cliIndexURL: cli)
            let initial = await collector.collect(now: now)
            XCTAssertEqual(initial.sessions.first?.turns.flatMap { $0.modelSteps ?? [] }.count, 2)
            await collector.didCommit(initial.sessions)
            for offset in 1...3 {
                let next = await collector.collect(now: now.addingTimeInterval(Double(offset)))
                XCTAssertEqual(next.health.status, "ready")
                XCTAssertTrue(next.unchangedAntigravityTranscripts.contains("antigravity:" + id))
                await collector.didCommit(next.sessions)
            }
        }
    }

    private func index(_ rows: String) throws -> URL {
        let real = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(real) }
        let dir = URL(fileURLWithPath: String(cString: real)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("conversation_summaries.db")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE conversation_summaries(conversation_id TEXT, title TEXT, step_count INTEGER,
                  last_modified_time TEXT, workspace_uris TEXT, parent_conversation_id TEXT, last_user_input_time TEXT);
            """ + rows, nil, nil, nil), SQLITE_OK)
        return url
    }

    func testOutsideAndUnmappedReferencesAreLabelsNotWorkspacePaths() async throws {
        let url = try index("""
            ALTER TABLE conversation_summaries ADD COLUMN project_id TEXT;
            INSERT INTO conversation_summaries VALUES
            ('\(id)', 'One', 3, '2026-12-02T12:00:00Z', '', '', NULL, 'outside-of-project'),
            ('\(other)', 'Two', 5, '2026-12-02T11:00:00Z', '[]', '', NULL, '\(id)');
            """)
        let result = await AntigravityActivityCollector(indexURL: url).collect(now: now)
        XCTAssertEqual(result.sessions.first?.antigravityProject, .outsideProject)
        XCTAssertEqual(result.sessions.last?.antigravityProject, .reference(try XCTUnwrap(UUID(uuidString: id))))
        XCTAssertTrue(result.sessions.allSatisfy { $0.projectPath == nil })
        XCTAssertNil(AntigravityProject.fallback(projectID: "secret/path", workspaceURIs: ""))
        XCTAssertNil(AntigravityProject.fallback(projectID: "outside-of-project", workspaceURIs: #"["file:///fixture/a","file:///fixture/b"]"#))
    }

    func testNativeIdentityWorkspaceAndStepsDoNotBecomeUsage() async throws {
        let url = try index("""
            INSERT INTO conversation_summaries VALUES
            ('\(id)', '', 19, '2026-12-02 11:09:00.802156+00:00',
             '["file:///Users/synthetic/Field%20Notes"]', '', '2026-12-02 11:06:10.840115+00:00'),
            ('\(other)', 'Child', 6, '2026-12-02 11:08:00+00:00',
             '["file:///Users/synthetic/Field%20Notes","file:///Users/synthetic/Other"]', '\(id)', NULL);
            """)
        let collector = AntigravityActivityCollector(indexURL: url)
        let result = await collector.collect(now: now)
        XCTAssertEqual(result.health.status, "ready")
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.id, "antigravity:" + id)
        XCTAssertEqual(session.provider, .antigravity)
        XCTAssertEqual(session.projectPath, "/Users/synthetic/Field Notes")
        XCTAssertEqual(session.nativeTrajectorySteps, 19)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertTrue(session.models.isEmpty)
        XCTAssertFalse(session.historyComplete)
        XCTAssertEqual(result.sessions.last?.parentSessionID, session.id)
        XCTAssertNil(result.sessions.last?.projectPath)
        XCTAssertEqual(try JSONDecoder().decode(ActivitySession.self, from: JSONEncoder().encode(session)), session)
    }

    func testRejectsDuplicateIdentitiesFutureRowsAndRemoteWorkspace() async throws {
        let url = try index("""
            INSERT INTO conversation_summaries VALUES
            ('\(id)', 'First', 12, '2026-12-02 11:09:42+00:00','["file:///tmp/a"]','',NULL),
            ('\(id.uppercased())', 'Ambiguous', 14, '2026-12-02 11:08:00+00:00','["file:///tmp/b"]','',NULL),
            ('\(other)', '', -1, '2026-12-02 11:07:00Z','["file://somehost/tmp/b"]','',NULL),
            ('16fd01b0-7913-40b7-9091-dfc6cb9950ee', 'Future', 14, '2099-01-01 00:00:00Z','[]','',NULL);
            """)
        let result = await AntigravityActivityCollector(indexURL: url).collect(now: now)
        XCTAssertEqual(result.health.status, "partial")
        XCTAssertEqual(result.sessions.map(\.nativeID), [other])
        XCTAssertNil(result.sessions.first?.projectPath)
        XCTAssertNil(result.sessions.first?.nativeTrajectorySteps)
    }

    func testDoesNotConsumeUncheckpointedWAL() async throws {
        let url = try index("")
        try Data("not a checkpoint".utf8).write(to: URL(fileURLWithPath: url.path + "-wal"))
        let result = await AntigravityActivityCollector(indexURL: url).collect(now: now)
        XCTAssertEqual(result.health.status, "partial")
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertNil(result.health.lastSuccessAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-shm"))
    }

    private func indexWithTranscript() throws -> URL {
        try index("""
            INSERT INTO conversation_summaries VALUES
            ('\(id)', 'Synthetic', 1700, '2026-12-02 11:07:00Z', '["file:///tmp/field"]', '', NULL);
            """)
    }

    private func transcriptContext(_ index: URL) throws -> URL {
        let folder = index.deletingLastPathComponent().appendingPathComponent("brain/\(id)/.system_generated/logs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("transcript.jsonl")
    }

    private func response(_ index: Int, at: String = "2026-12-02T11:09:00Z", extras: String = "") -> String {
        #"{"step_index":\#(index),"created_at":"\#(at)","type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE"\#(extras)}"# + "\n"
    }

    func testLargeExportPublishesOnlyOnceItIsValidatedUnderBusyIndex() async throws {
        let index = try indexWithTranscript(), file = try transcriptContext(index)
        let pad = String(repeating: "PRIVATE-PAYLOAD-", count: 211)
        let rows = (290..<(290 + 1625)).map { response($0, extras: #","thinking":"\#(pad)""#) }
        try Data(rows.joined().utf8).write(to: file)
        let collector = AntigravityActivityCollector(indexURL: index)
        let first = await collector.collect(now: now)
        XCTAssertEqual(first.sessions.first?.source, "antigravity-summary-index/1")
        XCTAssertEqual(first.health.status, "partial")
        let wal = URL(fileURLWithPath: index.path + "-wal")
        try Data("active".utf8).write(to: wal)
        let second = await collector.collect(now: now.addingTimeInterval(1))
        XCTAssertEqual(second.sessions.first?.source, "antigravity-summary-index/1")
        let third = await collector.collect(now: now.addingTimeInterval(2))
        let session = try XCTUnwrap(third.sessions.first)
        XCTAssertEqual(third.health.status, "partial")
        XCTAssertEqual(session.source, AntigravityTranscript.source)
        XCTAssertEqual(session.turns.first?.modelSteps?.count, 1625)
        XCTAssertNil(session.turns.first?.promptCount)
        XCTAssertEqual(session.antigravityFirstTranscriptStep, 290)
        XCTAssertEqual(session.turns.first?.modelSteps?.first?.model, nil)
        XCTAssertEqual(session.turns.first?.modelSteps?.first?.usage.total, nil)
        XCTAssertFalse(String(decoding: try BridgeJSON.compactEncoder.encode(session), as: UTF8.self).contains("PRIVATE-PAYLOAD"))
        XCTAssertEqual(try Data(contentsOf: wal), Data("active".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path + "-shm"))
        let retry = await collector.collect(now: now.addingTimeInterval(3))
        XCTAssertEqual(retry.sessions.first?.turns.first?.modelSteps?.count, 1625, "Failed persistence must not abandon completed work")
        await collector.didCommit(retry.sessions)
        let after = await collector.collect(now: now.addingTimeInterval(4))
        XCTAssertTrue(after.unchangedAntigravityTranscripts.contains(session.id))
        XCTAssertEqual(after.sessions.first?.source, "antigravity-summary-index/1")
    }

    func testReplayReplacesChangedStepIDsAndKeepsLastGoodOnPartialOrShortenedExport() async throws {
        let index = try indexWithTranscript(), file = try transcriptContext(index)
        let database = try ActivityDatabase(url: index.deletingLastPathComponent().appendingPathComponent("activity.sqlite"))
        let collector = AntigravityActivityCollector(indexURL: index)
        let input = response(0) + response(1, extras: #","output_tokens":7"#)
        try Data(input.utf8).write(to: file)
        let first = await collector.collect(now: now)
        try database.merge([first], now: now)
        await collector.didCommit(first.sessions)
        func readSteps() throws -> [ActivityModelStep] {
            try XCTUnwrap(database.overview().sessions.first?.turns.first?.modelSteps)
        }
        let original = try readSteps()
        XCTAssertEqual(original.count, 2)
        let incomplete = String((response(0) + response(1)).dropLast())
        try Data(incomplete.utf8).write(to: file)
        let second = await collector.collect(now: now.addingTimeInterval(5))
        try database.merge([second], now: now.addingTimeInterval(5))
        XCTAssertEqual(try readSteps(), original)
        try Data(response(0).utf8).write(to: file)
        let third = await collector.collect(now: now.addingTimeInterval(6))
        try database.merge([third], now: now.addingTimeInterval(6))
        XCTAssertEqual(try readSteps(), original)
        try Data((response(0) + response(1, at: "2026-12-02T11:10:00Z", extras: #","output_tokens":9"#)).utf8).write(to: file)
        let fourth = await collector.collect(now: now.addingTimeInterval(7))
        try database.merge([fourth], now: now.addingTimeInterval(7))
        let final = try readSteps()
        XCTAssertEqual(final.count, 2)
        XCTAssertNotEqual(final.last?.id, original.last?.id)
        XCTAssertEqual(final.last?.usage.output, 9)
    }

    func testColdFallbackUsesPreviouslyIndexedRootButNotChildOrUnregisteredLog() async throws {
        let index = try index("""
            INSERT INTO conversation_summaries VALUES
            ('\(id)', 'Lead', 10, '2026-12-02 11:07:00Z','[]','',NULL),
            ('\(other)', 'Child', 2, '2026-12-02 11:07:00Z','[]','\(id)',NULL);
            """)
        let reader = AntigravityActivityCollector(indexURL: index)
        let warm = await reader.collect(now: now)
        let file = try transcriptContext(index)
        try Data(response(0).utf8).write(to: file)
        let brain = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let unregistered = "00000000-0000-4000-8000-000000000029"
        for conversation in [other, unregistered] {
            let folder = brain.appendingPathComponent("\(conversation)/.system_generated/logs")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(response(0).utf8).write(to: folder.appendingPathComponent("transcript.jsonl"))
        }
        try Data("active WAL".utf8).write(to: URL(fileURLWithPath: index.path + "-wal"))
        let restarted = AntigravityActivityCollector(indexURL: index)
        await restarted.seedIfEmpty(warm.sessions, lastSuccess: warm.health.lastSuccessAt)
        let result = await restarted.collect(now: now.addingTimeInterval(1))
        XCTAssertEqual(Set(result.sessions.map(\.nativeID)), [id, other])
        XCTAssertEqual(result.sessions.first { $0.nativeID == id }?.source, AntigravityTranscript.source)
        XCTAssertEqual(result.sessions.first { $0.nativeID == other }?.source, "antigravity-summary-index/1")
        XCTAssertEqual(result.health.status, "partial")
        XCTAssertEqual(result.health.lastSuccessAt, now)
    }

    func testCollectorJoinsOnlyTheIndexedConversationToItsTranscript() async throws {
        let url = try index("""
            INSERT INTO conversation_summaries VALUES
            ('\(id)', 'Example catalog changes', 4, '2026-01-12 12:04:00Z',
             '["file:///Users/synthetic/catalog"]', '', NULL);
            """)
        let brain = url.deletingLastPathComponent().appendingPathComponent("brain")
        for native in [id, other] {
            let dir = brain.appendingPathComponent(native + "/.system_generated/logs")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let line = #"{"step_index":0,"created_at":"2026-01-12T12:03:00Z","type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","model":"example-model-low","output_tokens":7}"#
            try Data((line + "\n").utf8).write(to: dir.appendingPathComponent("transcript.jsonl"))
        }
        let result = await AntigravityActivityCollector(indexURL: url).collect(now: now)
        XCTAssertEqual(result.sessions.map(\.nativeID), [id])
        XCTAssertEqual(result.sessions.first?.projectPath, "/Users/synthetic/catalog")
        XCTAssertEqual(result.sessions.first?.source, "antigravity-transcript/2")
        XCTAssertEqual(result.sessions.first?.turns.first?.modelSteps?.first?.usage.output, 7)
    }

    func testAbsentAntigravityDoesNotChangeClaudeOrCodexAccounting() async throws {
        let url = try index("").deletingLastPathComponent().appendingPathComponent("absent.db")
        let observation = await AntigravityActivityCollector(indexURL: url).collect(now: now)
        XCTAssertTrue(observation.sessions.isEmpty)
        XCTAssertEqual(observation.health.status, "unavailable")
        let stamp = now.addingTimeInterval(-60)
        let sessions = [AgentName.claude, .codex].map { provider in
            let usage = TokenUsage(input: 18, output: 6, total: 24, provenance: .providerReported)
            let modelStep = ActivityModelStep(id: "example-step", timestamp: stamp, model: "example-model", usage: usage)
            let turn = ActivityTurn(id: "example-turn", startedAt: stamp, completedAt: stamp, status: "completed",
                                    usage: usage, modelSteps: [modelStep], modelStepsComplete: true)
            return ActivitySession(id: provider.rawValue + ":example", provider: provider, nativeID: "example", title: "Example",
                                   createdAt: stamp, updatedAt: stamp, observedAt: stamp, turns: [turn], historyComplete: true, source: "synthetic")
        }
        let sources = sessions.map { ActivitySourceHealth(id: $0.provider.rawValue, status: "ok", checkedAt: stamp, message: "") }
        let baseline = ActivityAccounting.build(overview: .init(generatedAt: now, sessions: sessions, sources: sources), from: nil, to: now)
        let withAbsent = ActivityAccounting.build(overview: .init(generatedAt: now, sessions: sessions, sources: sources + [observation.health]), from: nil, to: now)
        XCTAssertEqual(baseline.totals.tokensKnown, 48)
        XCTAssertEqual(withAbsent.totals.tokensKnown, baseline.totals.tokensKnown)
        XCTAssertEqual(withAbsent.summary.totalObservedSteps, baseline.summary.totalObservedSteps)
        XCTAssertFalse(withAbsent.sourceCoverageIsPartial)
    }

    func testQuotaSnapshotIsBoundedAndNeverReadsAsFuture() throws {
        let bytes = Data(#"{"schema":"antigravity-quota-observation/1","observedAt":"2026-01-12T13:00:00Z","plan":"Example plan","modelGroup":"Example group","remainingPercent":12,"period":"weekly","selectedModel":"Example model","selectedEffort":"High","resetShown":"2d 4h"}"#.utf8)
        let reading = try XCTUnwrap(AntigravityQuotaObservation.decode(bytes, now: now))
        XCTAssertEqual(reading.remainingPercent, 12)
        XCTAssertEqual(reading.selectedEffort, "High")
        XCTAssertNil(AntigravityQuotaObservation.decode(bytes, now: .distantPast))
        let invalid = Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "Percent\":12", with: "Percent\":101").utf8)
        XCTAssertNil(AntigravityQuotaObservation.decode(invalid, now: now))
    }

    func testAntigravityIsNotAnExecutableBridgeTarget() {
        XCTAssertFalse(AgentName.antigravity.canExecuteBridgeTurns)
        XCTAssertThrowsError(try SessionRequest(projectPath: NSTemporaryDirectory(), goal: "Synthetic", startingAgent: .antigravity))
        XCTAssertThrowsError(try Decision(label: .implementation, confidence: 1, nextAgent: .antigravity,
                                          action: .handoff, refinedPrompt: "Synthetic", summaryForLog: "", reason: ""))
    }

    func testTranscriptMetricsIgnorePayloadAndDoNotInventATotal() throws {
        var session = ActivitySession(id: "antigravity:" + id, provider: .antigravity, nativeID: id, title: "Synthetic",
            createdAt: now, updatedAt: now, source: "fixture")
        let fixture = """
        {"step_index":0,"created_at":"2026-01-02T12:00:00Z","type":"USER_INPUT","source":"USER_EXPLICIT","status":"DONE","content":"DO-NOT-SAVE"}
        {"step_index":2,"created_at":"2026-01-02T12:01:00Z","type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","model":"example-model-high","input_tokens":20,"output_tokens":3,"cache_read_tokens":800,"thinking":"DO-NOT-SAVE","tool_calls":[{"name":"edit_file","args":{"value":"DO-NOT-SAVE"}}]}
        {"step_index":3,"created_at":"2026-01-02T12:01:05Z","type":"GENERIC","source":"MODEL","status":"ERROR","content":"DO-NOT-SAVE"}
        {"step_index":4,"created_at":"2026-01-02T12:01:06Z","type":"ERROR_MESSAGE","source":"SYSTEM","status":"DONE","error":"transport error (Unavailable, HTTP 503): No capacity available for model fixture DO-NOT-SAVE"}
        """ + "\n"
        AntigravityTranscript.hydrate(&session, bytes: Data(fixture.utf8), now: now)
        XCTAssertEqual(session.turns.first?.promptCount, 1)
        XCTAssertEqual(session.turns.first?.toolCount, 1)
        XCTAssertEqual(session.turns.first?.categories["implementation"], 1)
        XCTAssertEqual(session.models, ["example-model-high"])
        XCTAssertTrue(session.efforts.isEmpty, "Unknown model suffixes are not evidence of effort.")
        XCTAssertEqual(session.antigravityCounters?.reportedCacheRead, 800)
        let step = session.turns.first?.modelSteps?.first
        XCTAssertEqual(step?.usage.output, 3)
        XCTAssertEqual(step?.antigravityCounters?.reportedInput, 20)
        XCTAssertEqual(step?.antigravityToolRequests, ["implementation": 1])
        XCTAssertEqual(step?.antigravityCounters?.reportedCacheRead, 800)
        XCTAssertEqual(session.antigravityDiagnostics?.errorRows, 1)
        XCTAssertEqual(session.antigravityDiagnostics?.capacityErrorRows, 1)
        XCTAssertEqual(session.antigravityDiagnostics?.recent.first?.kind, .capacity)
        XCTAssertNil(step?.usage.total)
        XCTAssertNil(session.turns.first?.completedAt)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(session), as: UTF8.self).contains("DO-NOT-SAVE"))
        let report = ActivityModelAccounting.inspect(sessions: [session], from: nil, to: now)
        XCTAssertEqual(report.summary.totalObservedSteps, 1)
        XCTAssertNil(report.rows.first?.tokens)
        XCTAssertEqual(report.rows.first?.output, 3)
        let near = try XCTUnwrap(step?.timestamp).addingTimeInterval(1)
        session.observedAt = near
        session.updatedAt = near
        XCTAssertNil(LiveWork.agent(session, now: near), "Saved transcript doesn't establish an agent is working.")
        var liveControl = session
        liveControl.provider = .codex
        liveControl.id = "codex:" + id
        XCTAssertEqual(LiveWork.agent(liveControl, now: near)?.state, .working)
        let lanes = ActivityAnalytics.lanes(for: session, in: [session], from: near.addingTimeInterval(-120), to: near)
        XCTAssertTrue(lanes.allSatisfy { $0.openStarts.isEmpty })
    }

    func testObservedAntigravityProviderIsAdmittedByThePublicAccountingContract() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let raw = try Data(contentsOf: root.appendingPathComponent("schemas/accounting-v1.schema.json"))
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let definitions = try XCTUnwrap(schema["$defs"] as? [String: Any])
        for key in ["nativeID", "modelKey", "receipt", "nativeObservation"] {
            let definition = try XCTUnwrap(definitions[key] as? [String: Any])
            let props = try XCTUnwrap(definition["properties"] as? [String: Any])
            let provider = try XCTUnwrap(props["provider"] as? [String: Any])
            let values = try XCTUnwrap(provider["enum"] as? [String])
            XCTAssertTrue(values.contains(AgentName.antigravity.rawValue), key)
        }
    }
}
