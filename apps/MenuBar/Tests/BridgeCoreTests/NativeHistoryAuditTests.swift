import Foundation
import SQLite3
import XCTest
@testable import BridgeCore

final class NativeHistoryAuditTests: XCTestCase {
    private let session = "11111111-1111-4111-8111-111111111111"
    private let id = "22222222-2222-4222-8222-222222222222"
    private var home: URL!
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private var frozen: Date { start.addingTimeInterval(86_400) }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func write(_ path: String, _ body: String, recent: Bool = false) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: recent ? frozen : start], ofItemAtPath: url.path)
        return url
    }

    private func response(_ request: String, output: Int = 8, tool: String = "call", model: String = "example") -> String {
        """
        {"type":"assistant","sessionId":"\(session)","requestId":"\(request)","timestamp":"2023-11-14T22:13:21Z",
        "message":{"model":"\(model)","id":"msg-\(request)","content":[{"type":"tool_use","id":"\(tool)","name":"Read","input":{"secret":"NEVER-EXPORT"}}],
        "usage":{"input_tokens":1,"output_tokens":\(output),"cache_read_input_tokens":4,"cache_creation_input_tokens":2}}}
        """.replacingOccurrences(of: "\n", with: "") + "\n"
    }

    func testClaudeAuditCoalescesStreamingSnapshotsAndRejectsCopiesAndReversals() throws {
        let base = ".claude/projects/fiction/\(session)"
        try write(base + ".jsonl", response("a", output: 1) + response("a") + response("a", tool: "second")
                  + response("b") + response("c") + response("c", output: 2) + response("d") + response("d", model: "change"))
        try write(base + "/subagents/workflows/run/agent-x.jsonl", response("b") + response("child"))
        try write(base + "/subagents/workflows/run/journal.jsonl", "not a conversation")
        let audit = try NativeHistoryScanner.scan(provider: .claude, home: home, overview: .init(generatedAt: frozen)).report
        XCTAssertEqual(audit.files, 2)
        XCTAssertEqual(audit.repeatedInSources, 1)
        XCTAssertEqual(audit.newSessions, 2)
        XCTAssertEqual(audit.heldRows, 3)
        XCTAssertEqual(audit.tokens, 30)
        XCTAssertEqual(audit.tools, 3)
        let text = String(decoding: try JSONEncoder().encode(audit), as: UTF8.self)
        for value in ["NEVER-EXPORT", session, "msg-a", "agent-x", home.path] { XCTAssertFalse(text.contains(value)) }
    }

    func testClaudePendingSubmissionsAreNotMissingModelsAndSavedRequestIsNotRecounted() throws {
        let prefix = "claude:\(session)"
        let turns = [ActivityTurn(id: prefix + ":pending-prompts", status: "submission_observed"),
                     ActivityTurn(id: prefix + ":claude-request:a", toolCount: 1, model: "example")]
        let old = ActivitySession(id: prefix, provider: .claude, nativeID: session, title: "Fixture",
                                  createdAt: start, updatedAt: start, turns: turns, source: "fixture")
        try write(".claude/projects/demo/\(session).jsonl", response("a") + response("b"))
        let first = try NativeHistoryScanner.scan(provider: .claude, home: home,
                                                  overview: .init(generatedAt: frozen, sessions: [old])).report
        XCTAssertEqual(first.rows, 1)
        XCTAssertEqual(first.submissions, 1)
        XCTAssertEqual(first.missingModel, 0)
        XCTAssertEqual(first.existingSessionAdds, 1)
        XCTAssertEqual(first.tokens, 15)
    }

    func testIncompleteUnsafeAndRecentlyChangedFilesDoNotYieldCandidates() throws {
        let path = ".claude/projects/demo/\(session).jsonl"
        func audit() throws -> NativeHistoryAudit {
            try NativeHistoryScanner.scan(provider: .claude, home: home, overview: .init(generatedAt: frozen)).report
        }
        let file = try write(path, response("a"), recent: true)
        XCTAssertEqual(try audit().heldFiles, 1)
        try write(path, response("a") + "{")
        XCTAssertEqual(try audit().skipped, 1)
        try write(path, response("a"))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".claude/projects/demo/\(id).jsonl"),
                                                   withDestinationURL: file)
        XCTAssertEqual(try audit().proposed, 0)
    }

    private var rollout: String {
        """
        {"type":"session_meta","payload":{"id":"\(session)"}}
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"\(id)","started_at":1700000000}}
        {"type":"turn_context","payload":{"turn_id":"\(id)","model":"fixture"}}
        {"type":"event_msg","payload":{"type":"item_completed","turn_id":"\(id)","item":{"type":"CommandExecution","id":"one"}}}
        {"type":"event_msg","payload":{"type":"item_completed","turn_id":"\(id)","item":{"type":"CommandExecution","id":"one"}}}
        {"type":"event_msg","timestamp":"2023-11-14T22:13:21Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":20},"last_token_usage":{"total_tokens":20,"input_tokens":15,"output_tokens":5}}}}
        {"type":"event_msg","payload":{"type":"task_complete","turn_id":"\(id)","completed_at":1700000010}}
        """ + "\n"
    }

    private func index() throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(home.appendingPathComponent(".codex/thread_history_1.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE thread_turns(thread_id,turn_id,started_at,completed_at,status);
            CREATE TABLE thread_items(thread_id,turn_id,item_id,item_type);
            INSERT INTO thread_turns VALUES('\(session)','\(id)',1700000000,1700000010,'completed');
            INSERT INTO thread_items VALUES('\(session)','\(id)','one','commandExecution');
            """, nil,nil,nil), SQLITE_OK)
    }

    func testCodexRequiresExactToolIdentityAndWillNotReplaceZero() throws {
        let path = ".codex/archived_sessions/rollout-2023-11-14T22-13-20-\(session).jsonl"
        try write(path, rollout)
        func audit(tools: Int? = nil, end: TimeInterval = 10) throws -> NativeHistoryAudit {
            let old = ActivitySession(id: "codex:" + session, provider: .codex, nativeID: session,
                title: "Fixture", createdAt: start, updatedAt: start, turns: [
                    .init(id: "codex:turn:" + id, startedAt: start, completedAt: start.addingTimeInterval(end),
                          status: "completed", toolCount: tools)], source: "fixture")
            return try NativeHistoryScanner.scan(provider: .codex, home: home,
                                                  overview: .init(generatedAt: frozen, sessions: [old])).report
        }
        XCTAssertEqual(try audit().toolFills, 0)
        try index()
        XCTAssertEqual(try audit().toolFills, 1)
        XCTAssertEqual(try audit().tools, 1)
        XCTAssertEqual(try audit().tokens, 20)
        XCTAssertEqual(try audit().usageFills, 1)
        XCTAssertEqual(try audit().checkpointFills, 1)
        XCTAssertEqual(try audit(tools: 0).conflicts, 1)
        XCTAssertEqual(try audit(end: 11).toolFills, 0)
        try write(path, rollout.replacingOccurrences(of: "one", with: "two"))
        XCTAssertEqual(try audit().toolFills, 0)
        XCTAssertEqual(try audit().tokens, 20)
    }

    func testMissingClaudeParentAndChangedSessionAreHeld() throws {
        let path = ".claude/projects/fiction/\(session)"
        try write(path + "/subagents/agent-unattached.jsonl", response("child"))
        try write(path + ".jsonl", response("parent").replacingOccurrences(of: session, with: id))
        let report = try NativeHistoryScanner.scan(provider: .claude, home: home, overview: .init(generatedAt: frozen)).report
        XCTAssertEqual(report.parentHolds, 1)
        XCTAssertEqual(report.heldRows, 2)
        XCTAssertEqual(report.tokens, 0)
    }

    func testCodexPartialUsageCannotBeReplaced() throws {
        try write(".codex/archived_sessions/rollout-2023-11-14T22-13-20-\(session).jsonl", rollout)
        try index()
        let old = ActivitySession(id: "codex:" + session, provider: .codex, nativeID: session,
            title: "Fixture", createdAt: start, updatedAt: start, turns: [
                .init(id: "codex:turn:" + id, startedAt: start, completedAt: start.addingTimeInterval(10),
                      status: "completed", usage: TokenUsage(input: 10), usageIsPartial: true)], source: "fixture")
        let audit = try NativeHistoryScanner.scan(provider: .codex, home: home,
                                                  overview: .init(generatedAt: frozen, sessions: [old])).report
        XCTAssertEqual(audit.toolFills, 1)
        XCTAssertEqual(audit.usageFills, 0)
        XCTAssertEqual(audit.tokens, 0)
    }

    func testCodexArchivedEvidenceIsHeldOnSecondIdentity() throws {
        let path = ".codex/archived_sessions/rollout-2023-11-14T22-13-20-\(session).jsonl"
        try write(path, rollout)
        try index()
        func audit() throws -> NativeHistoryAudit {
            try NativeHistoryScanner.scan(provider: .codex, home: home, overview: .init(generatedAt: frozen)).report
        }
        XCTAssertEqual(try audit().newSessionAdds, 1)
        XCTAssertEqual(try audit().tokens, 20)
        try write(path, rollout + "{\"type\":\"session_meta\",\"payload\":{\"id\":\"another\"}}\n")
        XCTAssertEqual(try audit().tokens, 0)
        XCTAssertEqual(try audit().heldRows, 1)
    }

    private func ledger(_ sessions: [ActivitySession] = []) throws -> (ActivityDatabase, HistoryRecoveryService) {
        let url = home.appendingPathComponent("ledger.sqlite")
        let db = try ActivityDatabase(url: url)
        try db.merge([.init(sessions: sessions, health: .init(id: "test", status: "ready", message: ""))], now: frozen)
        return (db, HistoryRecoveryService(database: url, auditHome: home))
    }

    func testClaudeReversibleBatchPreservesOmittedRowsAndReturnsIdenticalReceipts() async throws {
        let prefix = ".claude/projects/fixture/\(session)"
        try write(prefix + ".jsonl", response("a") + response("b", tool: "other"))
        try write(prefix + "/subagents/agent-x.jsonl", response("child", tool: "read"))
        let (db, service) = try ledger()
        let plan = try await service.scanNative(.claude)
        XCTAssertEqual(plan.audit.proposed, 3)
        let preview = try await service.nativePreview(planID: plan.id)
        XCTAssertEqual(preview?.fingerprint, plan.fingerprint)
        do { _ = try await service.apply(planID: plan.id, confirmed: false); XCTFail() } catch {}
        let first = try await service.apply(planID: plan.id, confirmed: true)
        let again = try await service.apply(planID: plan.id, confirmed: true)
        XCTAssertEqual(first, again)
        XCTAssertEqual(first.native?.tokens, 45)
        let saved = try db.overview().sessions
        XCTAssertEqual(saved.flatMap(\.turns).count, 3)
        let refreshed = try await service.scanNative(.claude)
        XCTAssertFalse(refreshed.canApply)
        let undone = try await service.undo(receiptID: first.id, confirmed: true)
        let twice = try await service.undo(receiptID: first.id, confirmed: true)
        XCTAssertEqual(undone, twice)
        XCTAssertTrue(try db.overview().sessions.isEmpty)
        do { _ = try await service.apply(planID: plan.id, confirmed: true); XCTFail() } catch {}
    }

    func testNewDependencyOrChangedSourceBlocksRecovery() async throws {
        let path = ".claude/projects/fixture/\(session).jsonl"
        try write(path, response("a"))
        let (db, service) = try ledger()
        let old = try await service.scanNative(.claude)
        try write(path, response("substitute"))
        do { _ = try await service.apply(planID: old.id, confirmed: true); XCTFail() } catch {}
        XCTAssertTrue(try db.overview().sessions.isEmpty)
        let plan = try await service.scanNative(.claude)
        let receipt = try await service.apply(planID: plan.id, confirmed: true)
        var changed = try XCTUnwrap(db.overview().sessions.first)
        changed.observedAt = Date()
        changed.historyComplete = true
        changed.turns = [ActivityTurn(id: changed.id + ":claude-request:next", startedAt: Date())]
        try db.merge([.init(sessions: [changed], health: .init(id: "test", status: "ready", message: ""))], now: Date())
        XCTAssertEqual(try db.overview().sessions.first?.turns.count, 2)
        do { _ = try await service.undo(receiptID: receipt.id, confirmed: true); XCTFail() } catch {}
        XCTAssertEqual(try db.overview().sessions.first?.turns.count, 2)
    }

    func testCodexRestoresOriginalAndAllowsUnrelatedWrites() async throws {
        try write(".codex/archived_sessions/rollout-2023-11-14T22-13-20-\(session).jsonl", rollout)
        try index()
        let old = ActivitySession(id: "codex:" + session, provider: .codex, nativeID: session,
            title: "Fixture", createdAt: start, updatedAt: start, turns: [
                .init(id: "codex:turn:" + id, startedAt: start, completedAt: start.addingTimeInterval(10),
                      status: "completed", categories: ["inspection": 1])], source: "fixture")
        let (db, service) = try ledger([old])
        let plan = try await service.scanNative(.codex)
        let receipt = try await service.apply(planID: plan.id, confirmed: true)
        let after = try XCTUnwrap(db.overview().sessions.first?.turns.first)
        XCTAssertEqual(after.toolCount, 1)
        XCTAssertEqual(after.usage.total, 20)
        XCTAssertEqual(after.modelSteps?.count, 1)
        XCTAssertEqual(after.categories, old.turns[0].categories)
        let unrelated = ActivitySession(id: "codex:another", provider: .codex, nativeID: "another", title: "Unrelated",
                                        createdAt: start, updatedAt: start, source: "fixture")
        try db.merge([.init(sessions: [unrelated], health: .init(id: "test", status: "ready", message: ""))], now: Date())
        _ = try await service.undo(receiptID: receipt.id, confirmed: true)
        let rows = try db.overview().sessions
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first { $0.id == old.id }?.turns, old.turns)
    }
}
