import Foundation
import Darwin
import SQLite3

/// Native App summary index and projected metadata from recent exports.
/// Never opens the browser profile, trajectory DB, search index or credentials.
public struct AntigravityActivityCollector: Sendable {
    private let indexURL: URL
    public init(indexURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/antigravity/conversation_summaries.db")) {
        self.indexURL = indexURL
    }

    public func collect(now: Date = Date()) async -> ActivityCollection {
        Self.read(indexURL, now: now)
    }

    private static func read(_ url: URL, now: Date) -> ActivityCollection {
        func health(_ state: String, _ message: String, sessions: [ActivitySession] = []) -> ActivityCollection {
            .init(sessions: sessions, health: .init(id: "antigravity", status: state, checkedAt: now,
                lastSuccessAt: state == "ready" ? now : nil, message: message))
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return health("unavailable", "No readable Antigravity conversation index on this Mac.")
        }
        guard let physicalPath = realpath(url.path, nil) else {
            return health("unavailable", "Antigravity index could not be resolved.")
        }
        defer { free(physicalPath) }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size > 0, info.st_size <= 512 * 1024 * 1024,
              String(cString: physicalPath) == url.path else {
            return health("unavailable", "Antigravity index is not an owned, bounded regular file.")
        }
        // Opening a live WAL database can need writeable shared-memory files.
        // Read a checkpointed snapshot without creating sidecars and refuse
        // a changed snapshot rather than silently adopting stale rows.
        func quiet() -> Bool {
            var journal = stat()
            for suffix in ["-wal", "-journal"] {
                if lstat(url.path + suffix, &journal) == 0 {
                    if journal.st_mode & S_IFMT != S_IFREG || journal.st_size > 0 { return false }
                } else if errno != ENOENT { return false }
            }
            return true
        }
        guard quiet() else { return health("partial", "Antigravity index is still writing; the Hub kept the previous snapshot.") }
        var uri = URLComponents(url: url, resolvingAgainstBaseURL: false)
        uri?.queryItems = [.init(name: "mode", value: "ro"), .init(name: "immutable", value: "1")]
        guard let sqliteURI = uri?.string else { return health("unavailable", "Antigravity index path could not be opened.") }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        guard sqlite3_open_v2(sqliteURI, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              let db else { return health("unavailable", "Antigravity index could not be opened read-only.") }
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil)
        var stmt: OpaquePointer?
        let sql = """
            SELECT substr(conversation_id,1,37), substr(title,1,161), step_count,
                   substr(last_modified_time,1,65), substr(workspace_uris,1,8193),
                   substr(parent_conversation_id,1,37), substr(last_user_input_time,1,65)
            FROM conversation_summaries
            ORDER BY last_modified_time DESC LIMIT 513
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return health("unavailable", "Antigravity index schema is not recognized.")
        }
        defer { sqlite3_finalize(stmt) }
        func string(_ col: Int32) -> String? {
            guard sqlite3_column_type(stmt, col) == SQLITE_TEXT,
                  let raw = sqlite3_column_text(stmt, col) else { return nil }
            return String(bytes: UnsafeBufferPointer(start: raw, count: Int(sqlite3_column_bytes(stmt, col))), encoding: .utf8)
        }
        var sessions: [ActivitySession] = [], identities = Set<String>(), duplicates = Set<String>(), inspected = 0
        var skipped = 0, status = sqlite3_step(stmt)
        while status == SQLITE_ROW, inspected < 512 {
            inspected += 1
            defer { status = sqlite3_step(stmt) }
            guard let native = identity(string(0)), let modified = instant(string(3)), modified <= now else { skipped += 1; continue }
            if !identities.insert(native).inserted { duplicates.insert(native); continue }
            let entered = instant(string(6)).flatMap { $0 <= modified ? $0 : nil }
            let parent = identity(string(5)).flatMap { $0 == native ? nil : "antigravity:" + $0 }
            let workspace = workspace(string(4))
            let title = TraceRedactor.redact(string(1) ?? "", maximumCharacters: 160)
                .components(separatedBy: .controlCharacters).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var session = ActivitySession(id: "antigravity:" + native, provider: .antigravity, nativeID: native,
                title: title.isEmpty ? "Antigravity · " + (workspace.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Untitled") : title,
                projectPath: workspace, createdAt: entered ?? modified, updatedAt: modified, observedAt: now,
                runtimeState: "summary-only", parentSessionID: parent, source: "antigravity-summary-index/1",
                warnings: ["Native summary only; session start, models, turns, tools, duration and tokens are not measured."])
            let steps = sqlite3_column_int64(stmt, 2)
            if sqlite3_column_type(stmt, 2) == SQLITE_INTEGER, (0...10_000_000).contains(steps) {
                session.nativeTrajectorySteps = Int(steps)
            }
            sessions.append(session)
        }
        var after = stat()
        guard status == SQLITE_DONE || status == SQLITE_ROW,
              quiet(), lstat(url.path, &after) == 0, info.st_ino == after.st_ino, info.st_dev == after.st_dev,
              info.st_size == after.st_size, info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              info.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            return health("partial", "Antigravity index changed or could not be read; the Hub kept prior observations.")
        }
        sessions.removeAll { duplicates.contains($0.nativeID) }
        let brain = url.deletingLastPathComponent().appendingPathComponent("brain")
        var readBudget = 8 * 1024 * 1024
        for index in sessions.indices.prefix(24) {
            guard readBudget > 0 else { break }
            // A child export may carry copied parent history; the format
            // does not establish the original owner of each row.
            guard !sessions[index].isChild else { continue }
            let log = brain.appendingPathComponent(sessions[index].nativeID)
                .appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if let bytes = ProjectMemoryReviewedChanges.stableBytes(path: log.path, limit: min(readBudget, 2 * 1024 * 1024)) {
                readBudget -= bytes.count
                AntigravityTranscript.hydrate(&sessions[index], bytes: bytes, now: now)
            }
        }
        let message = "Local index and up to 24 recent transcripts. Input and cache counters stay separate; combined token totals are unavailable."
        return health(status == SQLITE_ROW || skipped > 0 || !duplicates.isEmpty ? "partial" : "ready", message, sessions: sessions)
    }

    private static func identity(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count == 36, let id = UUID(uuidString: raw) else { return nil }
        return id.uuidString.lowercased()
    }
    private static func instant(_ raw: String?) -> Date? {
        guard let raw,
              raw.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-][0-9]{2}:[0-9]{2})\z"#,
                        options: .regularExpression) != nil else { return nil }
        return ISO8601.date(raw.replacingOccurrences(of: " ", with: "T"))
    }

    private static func workspace(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 8192,
              let entries = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
              !entries.isEmpty, entries.count <= 16 else { return nil }
        let paths = entries.compactMap { entry -> String? in
            guard let uri = URLComponents(string: entry), uri.scheme == "file",
                  uri.host?.isEmpty != false, uri.query == nil, uri.fragment == nil,
                  uri.user == nil, uri.password == nil, uri.port == nil else { return nil }
            let path = uri.path
            guard path.hasPrefix("/"), path != "/", path.utf8.count <= 4096,
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
                    .contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else { return nil }
            return path
        }
        let distinct = Set(paths)
        return paths.count == entries.count && distinct.count == 1 ? distinct.first : nil
    }
}
