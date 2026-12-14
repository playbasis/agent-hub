import Foundation
import SQLite3

/// A second witness, not a source of per-turn token usage. Never select
/// item_json (which can contain prompts, arguments or tool responses).
struct CodexAuditIndex {
    struct Turn {
        var start: Int64
        var end: Int64
        var tools = [String: String]()
    }
    static let toolTypes: Set<String> = ["commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall",
                                        "collabAgentToolCall", "webSearch", "imageView", "imageGeneration", "sleep"]
    var turns: [AuditKey: Turn] = [:]
    var owners: [String: Int] = [:]

    init(path: String) throws {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            var s = stat()
            if lstat(path + suffix, &s) != 0 && errno == ENOENT && !suffix.isEmpty { continue }
            guard s.st_mode & S_IFMT == S_IFREG, s.st_uid == geteuid(), s.st_nlink == 1 else { throw RecoveryFailure.unsafe }
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN DEFERRED", nil,nil,nil) == SQLITE_OK
        else { throw RecoveryFailure.busy }
        defer { sqlite3_exec(db, "ROLLBACK", nil,nil,nil) }
        sqlite3_progress_handler(db, 10000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        func read(_ sql: String, _ add: (AuditKey, OpaquePointer) throws -> Void) throws {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw RecoveryFailure.invalid }
            var n = 0
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return }
                n += 1
                guard code == SQLITE_ROW, n <= 2_000_000 else { throw RecoveryFailure.invalid }
                try add(AuditKey(session: text(statement, 0), row: text(statement, 1)), statement)
            }
        }
        func text(_ stmt: OpaquePointer, _ i: Int32) throws -> String {
            guard let p = sqlite3_column_text(stmt, i), (1...512).contains(sqlite3_column_bytes(stmt, i)) else {
                throw RecoveryFailure.invalid
            }
            return String(cString: p)
        }

        try read("SELECT thread_id,turn_id,started_at,completed_at,status FROM thread_turns") { key, stmt in
            owners[key.row, default: 0] += 1
            guard try text(stmt, 4) == "completed", sqlite3_column_type(stmt, 2) == SQLITE_INTEGER,
                  sqlite3_column_type(stmt, 3) == SQLITE_INTEGER else { return }
            turns[key] = Turn(start: sqlite3_column_int64(stmt, 2), end: sqlite3_column_int64(stmt, 3))
        }
        let types = Self.toolTypes.sorted().map { "'\($0)'" }.joined(separator: ",")
        try read("SELECT thread_id,turn_id,item_id,item_type FROM thread_items WHERE item_type IN (\(types))") { key, stmt in
            guard turns[key] != nil else { return }
            let id = try text(stmt, 2)
            guard turns[key]?.tools[id] == nil else { throw RecoveryFailure.conflict }
            turns[key]?.tools[id] = try text(stmt, 3)
        }
    }
}
