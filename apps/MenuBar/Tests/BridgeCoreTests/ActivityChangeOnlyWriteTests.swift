@testable import BridgeCore
import Foundation
import SQLite3
import XCTest

final class ActivityChangeOnlyWriteTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func session(_ id: String, count: Int, observed: Double, complete: Bool = true,
                         provider: AgentName = .codex) -> ActivitySession {
        let turns = (0..<count).map { index in
            ActivityTurn(id: "\(id):\(index)", startedAt: base.addingTimeInterval(Double(index)),
                         status: "completed", usage: TokenUsage(total: 10, provenance: .providerReported))
        }
        return ActivitySession(id: id, provider: provider, nativeID: id, title: id, projectPath: "/p",
                               createdAt: base, updatedAt: base, observedAt: base.addingTimeInterval(observed),
                               turns: turns, historyComplete: complete, source: "fixture")
    }

    func testAdvancingPollWritesFreshMetadataButNoUnchangedTurns() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("activity-poll-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("activity.sqlite")
        let db = try ActivityDatabase(url: url)
        func collection(_ t: Double) -> ActivityCollection {
            ActivityCollection(sessions: [session("poll", count: 200, observed: t)],
                health: ActivitySourceHealth(id: "codex", status: "ready", checkedAt: base.addingTimeInterval(t), lastSuccessAt: base.addingTimeInterval(t), message: "Fixture"))
        }
        try db.merge([collection(1)], now: base.addingTimeInterval(1))
        var audit: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &audit), SQLITE_OK)
        defer { sqlite3_close(audit) }
        func sql(_ statement: String) throws {
            guard sqlite3_exec(audit, statement, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "SQLite", code: Int(sqlite3_errcode(audit)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(audit))])
            }
        }
        try sql("CREATE TABLE poll_audit (kind TEXT NOT NULL)")
        for table in ["activity_turns", "activity_sessions", "activity_meta"] {
            for operation in ["INSERT", "UPDATE", "DELETE"] {
                try sql("CREATE TRIGGER poll_\(table)_\(operation) AFTER \(operation) ON \(table) BEGIN INSERT INTO poll_audit VALUES ('\(table)'); END")
            }
        }
        XCTAssertEqual(sqlite3_wal_checkpoint_v2(audit, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
        try db.merge([collection(2)], now: base.addingTimeInterval(2))
        func count(_ kind: String) throws -> Int32 {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(audit, "SELECT count(*) FROM poll_audit WHERE kind=?", -1, &statement, nil) == SQLITE_OK else { throw NSError(domain: "SQLite", code: 1) }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, kind, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard sqlite3_step(statement) == SQLITE_ROW else { throw NSError(domain: "SQLite", code: 2) }
            return sqlite3_column_int(statement, 0)
        }
        let turnWrites = try count("activity_turns")
        let sessionWrites = try count("activity_sessions")
        let metaWrites = try count("activity_meta")
        let walPath = url.path + "-wal"
        let walBytes = (try? FileManager.default.attributesOfItem(atPath: walPath)[.size] as? NSNumber)?.intValue ?? 0
        print("advancing poll, 200 unchanged turns: \(turnWrites) turn, \(sessionWrites) session, \(metaWrites) metadata row writes; instrumented WAL \(walBytes) bytes; former turn replacement: 400 logical row writes")
        XCTAssertEqual(turnWrites, 0)
        XCTAssertEqual(sessionWrites, 1)
        XCTAssertEqual(metaWrites, 2)
        let current = try db.overview()
        XCTAssertEqual(current.sessions.first?.observedAt, base.addingTimeInterval(2))
        XCTAssertEqual(current.sources.first?.checkedAt, base.addingTimeInterval(2))
        XCTAssertEqual(current.generatedAt, base.addingTimeInterval(2))
        // Older observations must not roll back source health or session state.
        try db.merge([collection(1)], now: base.addingTimeInterval(1))
        let afterStale = try db.overview()
        XCTAssertEqual(afterStale.sessions.first?.observedAt, base.addingTimeInterval(2))
        XCTAssertEqual(afterStale.sources.first?.checkedAt, base.addingTimeInterval(2))
        XCTAssertEqual(afterStale.generatedAt, base.addingTimeInterval(2))
    }

    func testUnchangedCompleteSnapshotHasZeroLogicalWritesAndReconcilesChanges() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("activity-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("activity.sqlite")
        let app = try ActivityDatabase(url: url)
        let health = ActivitySourceHealth(id: "fixture", status: "ready", message: "Fixture")
        let sessions = [session("a", count: 100, observed: 1), session("b", count: 2, observed: 1, provider: .claude)]
        let input = [ActivityCollection(sessions: sessions, health: health)]
        try app.merge(input, now: base)
        _ = try app.overview() // populate the display cache

        var audit: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &audit), SQLITE_OK)
        defer { sqlite3_close(audit) }
        func sql(_ statement: String) throws {
            guard sqlite3_exec(audit, statement, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "SQLite", code: Int(sqlite3_errcode(audit)),
                              userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(audit))])
            }
        }
        try sql("CREATE TABLE write_audit (operation TEXT NOT NULL)")
        for table in ["activity_meta", "activity_sessions", "activity_turns", "activity_goals", "activity_goal_focus"] {
            for operation in ["INSERT", "UPDATE", "DELETE"] {
                try sql("CREATE TRIGGER audit_\(table)_\(operation) AFTER \(operation) ON \(table) BEGIN INSERT INTO write_audit VALUES ('\(operation)'); END")
            }
        }
        try app.merge(input, now: base)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(audit, "SELECT count(*) FROM write_audit", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        let writes = sqlite3_column_int(statement, 0)
        sqlite3_finalize(statement)
        // The previous full-replacement algorithm issued 102 turn deletes,
        // 102 inserts, 2 session upserts, and 2 metadata upserts.
        print("unchanged complete snapshot: \(writes) logical row writes; previous algorithm: 208")
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(try app.overview().sessions.first { $0.id == "a" }?.turns.count, 100)

        // A partial snapshot does not remove absent turns, and a later complete
        // one does. An older complete scan cannot restore the removed rows.
        try app.merge([ActivityCollection(sessions: [session("a", count: 1, observed: 2, complete: false)], health: health)], now: base)
        XCTAssertEqual(try app.overview().sessions.first { $0.id == "a" }?.turns.count, 100)
        try app.merge([ActivityCollection(sessions: [session("a", count: 3, observed: 3)], health: health)], now: base)
        let reduced = try app.overview()
        XCTAssertEqual(reduced.sessions.first { $0.id == "a" }?.turns.count, 3)
        XCTAssertEqual(reduced.sessions.first { $0.id == "b" }?.turns.count, 2)
        try app.merge([ActivityCollection(sessions: [session("a", count: 100, observed: 1)], health: health)], now: base)
        XCTAssertEqual(try app.overview().sessions.first { $0.id == "a" }?.turns.count, 3)

        let other = try ActivityDatabase(url: url)
        try other.merge([ActivityCollection(sessions: [session("b", count: 4, observed: 4, provider: .claude)], health: health)], now: base)
        XCTAssertEqual(try app.overview().sessions.first { $0.id == "b" }?.turns.count, 4)
    }
}
