import Foundation
import Darwin
import SQLite3

/// An index-only association is not evidence that work ran in a directory.
public enum AntigravityProject: Codable, Equatable, Sendable {
    case outsideProject
    case reference(UUID)

    static func fallback(projectID: String?, workspaceURIs: String?) -> Self? {
        guard let id = projectID, let raw = workspaceURIs,
              raw.isEmpty || (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) == [] else { return nil }
        if id == "outside-of-project" { return .outsideProject }
        guard id.utf8.count == 36, let uuid = UUID(uuidString: id) else { return nil }
        return .reference(uuid)
    }
}

/// Native App summary index and projected metadata from recent exports.
/// Never opens the browser profile, trajectory DB, search index or credentials.
actor AntigravityRootCollector {
    private static let sliceBytes = 2 * 1024 * 1024
    private static let passBytes = 8 * 1024 * 1024
    private static let maximumFileBytes = 32 * 1024 * 1024
    private static let maximumStaged = 8
    private let indexURL: URL
    private var lastIndex: [ActivitySession] = []
    private var lastIndexAt: Date?
    private var rotation = 0
    private var pending: [String: Pending] = [:]
    private var committed: [String: Stamp] = [:]
    private var rejected: [String: Stamp] = [:]

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int
        init(_ info: stat) {
            device = info.st_dev; inode = info.st_ino; size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec; changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    private struct Pending {
        var projection: AntigravityTranscript.Projection
        let stamp: Stamp
        var offset: Int = 0
        var publishedAt: Date?
    }

    private enum ReadState { case complete, unchanged, deferred, invalid, unavailable }
    public init(indexURL: URL? = nil) {
        if let indexURL { self.indexURL = indexURL }
        else if TestIsolation.isRunning && ProcessInfo.processInfo.environment["BRIDGE_TEST_ANTIGRAVITY_INDEX"] != "1" {
            self.indexURL = TestIsolation.scratchRoot.appendingPathComponent("conversation_summaries.db")
        } else {
            self.indexURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
        }
    }

    /// The Hub can keep observing previously seen conversations after both
    /// apps restart, even when the provider has not checkpointed its index.
    /// This is explicitly stale index metadata, not a new index observation.
    func seedIfEmpty(_ saved: [ActivitySession], lastSuccess: Date?) {
        guard lastIndex.isEmpty, lastIndexAt == nil else { return }
        lastIndex = saved.compactMap { original in
            guard original.provider == .antigravity,
                  Self.identity(original.nativeID) == original.nativeID,
                  original.id == "antigravity:" + original.nativeID,
                  original.source == "antigravity-summary-index/1" || AntigravityTranscript.isTranscriptSource(original.source)
            else { return nil }
            var summary = original
            summary.source = "antigravity-summary-index/1"
            summary.turns = []
            summary.models = []
            summary.efforts = []
            summary.antigravityCounters = nil
            summary.antigravityDiagnostics = nil
            summary.antigravityFirstTranscriptStep = nil
            summary.antigravityLastTranscriptStep = nil
            summary.runtimeState = "summary-only"
            summary.historyComplete = false
            summary.warnings = ["Project metadata comes from the last readable Antigravity index."]
            return summary
        }
        lastIndexAt = lastSuccess
    }

    public func collect(now: Date = Date()) async -> ActivityCollection {
        var collection = Self.readIndex(indexURL, now: now)
        // Index rows come from the current validated snapshot or the last
        // trusted snapshot, never from crawling the native brain directory.
        if collection.health.status == "ready" {
            lastIndex = collection.sessions
            lastIndexAt = now
            let eligible = Set(lastIndex.lazy.filter { !$0.isChild }.map(\.nativeID))
            pending = pending.filter { eligible.contains($0.key) }
            committed = committed.filter { eligible.contains($0.key) }
            rejected = rejected.filter { eligible.contains($0.key) }
        } else if collection.sessions.isEmpty, collection.health.status == "partial" {
            collection.sessions = lastIndex
            collection.health.lastSuccessAt = lastIndexAt
            collection.health.message = "Antigravity's index changed or is busy. Only previously observed conversations can receive transcript detail."
        }
        var budget = Self.passBytes
        let eligible = collection.sessions.indices.filter { !collection.sessions[$0].isChild }
        let newest = Array(eligible.prefix(18))
        let older = Array(eligible.dropFirst(18))
        var selected = newest
        if !older.isEmpty {
            for index in 0..<min(6, older.count) { selected.append(older[(rotation + index) % older.count]) }
            rotation = (rotation + min(6, older.count)) % older.count
        }
        // Resume staged and older files before admitting hot/recent files.
        // At two MiB per file, most slots only need a stamp; the byte budget
        // is independent of the number of candidates inspected.
        let staged = eligible.filter { pending[collection.sessions[$0].nativeID] != nil }
        let ordered = staged + Array(selected.suffix(selected.count - newest.count)) + newest
        var seen = Set<Int>(), ready = 0, incomplete = 0
        for index in ordered where seen.insert(index).inserted {
            guard !Task.isCancelled else { break }
            var session = collection.sessions[index]
            switch inspect(&session, budget: &budget, now: now) {
            case .complete:
                if collection.health.lastSuccessAt != now {
                    // This timestamp is the transcript observation. Project
                    // and other fields still come from the older index.
                    session.warnings.append("Project metadata comes from the last readable Antigravity index.")
                }
                session.observedAt = now
                collection.sessions[index] = session
                ready += 1
            case .unchanged:
                ready += 1
                collection.unchangedAntigravityTranscripts.insert(session.id)
            case .deferred, .invalid: incomplete += 1
            case .unavailable: break
            }
        }
        if incomplete > 0, collection.health.status == "ready" { collection.health.status = "partial" }
        if !collection.sessions.isEmpty {
            collection.health.message += " \(collection.sessions.count) index rows; \(ready) transcripts confirmed this pass. Missing or deferred logs do not erase saved detail."
        }
        return collection
    }

    /// Skipping unchanged files is safe only after the caller committed
    /// the exact projection. A disk-full merge leaves the staged data retryable.
    func didCommit(_ sessions: [ActivitySession]) {
        for session in sessions where session.source == AntigravityTranscript.source {
            let id = session.nativeID
            guard let value = pending[id], value.publishedAt == session.observedAt else { continue }
            committed[id] = value.stamp
            pending.removeValue(forKey: id)
        }
    }

    func invalidate(_ id: String) {
        committed.removeValue(forKey: id)
    }

    private func inspect(_ session: inout ActivitySession, budget: inout Int, now: Date) -> ReadState {
        let id = session.nativeID
        guard Self.identity(id) == id,
              let directory = Self.openLogDirectory(root: indexURL.deletingLastPathComponent().path, id: id) else {
            pending.removeValue(forKey: id)
            return .unavailable
        }
        defer { close(directory) }
        let name = "transcript.jsonl"
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { pending.removeValue(forKey: id); return .unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= Self.maximumFileBytes else {
            pending.removeValue(forKey: id)
            return .invalid
        }
        let stamp = Stamp(info)
        func unchanged() -> Bool {
            var after = stat(), named = stat()
            return fstat(fd, &after) == 0 && fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0
                && after.st_mode & S_IFMT == S_IFREG && named.st_mode & S_IFMT == S_IFREG
                && Stamp(after) == stamp && Stamp(named) == stamp
        }
        if committed[id] == stamp { return unchanged() ? .unchanged : .deferred }
        if rejected[id] == stamp { return .invalid }
        if pending[id]?.stamp != stamp { pending.removeValue(forKey: id) }
        guard var staged = pending.removeValue(forKey: id) ??
            (pending.count < Self.maximumStaged ? Pending(projection: .init(nativeID: id), stamp: stamp) : nil)
        else { return .deferred }
        if staged.offset < stamp.size {
            let readSize = min(Int(stamp.size) - staged.offset, min(budget, Self.sliceBytes))
            let reachesEnd = staged.offset + readSize == stamp.size
            // A complete line can exceed a partially spent pass's remainder.
            guard readSize >= min(AntigravityTranscript.maximumLineBytes + 1, Int(stamp.size) - staged.offset) else {
                pending[id] = staged
                return .deferred
            }
            var bytes = Data(count: readSize)
            budget -= readSize
            let read = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, readSize, off_t(staged.offset)) }
            guard read == readSize, unchanged() else { return .deferred }
            guard let lastNewline = bytes.lastIndex(of: 10) else {
                rejected[id] = stamp
                return .invalid
            }
            // Process only complete rows, including a row spanning two slices.
            // The unconsumed partial suffix is re-read next pass.
            for line in bytes[..<lastNewline].split(separator: 10, omittingEmptySubsequences: false) {
                guard staged.projection.ingest(line, now: now) else {
                    rejected[id] = stamp
                    return .invalid
                }
            }
            staged.offset += lastNewline + 1
            if reachesEnd && lastNewline + 1 < readSize {
                // A trailing line is still being written. Preserve the
                // earlier generation rather than publish a partial replay.
                rejected[id] = stamp
                return .deferred
            }
        }
        guard unchanged() else { return .deferred }
        if staged.offset == stamp.size {
            staged.projection.apply(to: &session)
            staged.publishedAt = now
            pending[id] = staged
            return .complete
        }
        pending[id] = staged
        return .deferred
    }

    private static func openLogDirectory(root: String, id: String) -> Int32? {
        guard let physical = realpath(root, nil) else { return nil }
        defer { free(physical) }
        guard String(cString: physical) == root else { return nil }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(root, flags)
        guard fd >= 0 else { return nil }
        for component in ["brain", id, ".system_generated", "logs"] {
            let next = openat(fd, component, flags)
            close(fd)
            guard next >= 0 else { return nil }
            var info = stat()
            guard fstat(next, &info) == 0, info.st_uid == getuid() else { close(next); return nil }
            fd = next
        }
        return fd
    }

    static func readIndex(_ url: URL, now: Date) -> ActivityCollection {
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
        // Older index versions do not have project_id. Do not require it
        // or persist unvalidated strings from a provider-owned database.
        let projectColumn = sqlite3_table_column_metadata(db, "main", "conversation_summaries", "project_id",
            nil, nil, nil, nil, nil) == SQLITE_OK ? "substr(project_id,1,37)" : "NULL"
        let sql = """
            SELECT substr(conversation_id,1,37), substr(title,1,161), step_count,
                   substr(last_modified_time,1,65), substr(workspace_uris,1,8193),
                   substr(parent_conversation_id,1,37), substr(last_user_input_time,1,65), \(projectColumn)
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
            if workspace == nil {
                session.antigravityProject = AntigravityProject.fallback(projectID: string(7), workspaceURIs: string(4))
            }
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
        let message = "Local Antigravity index. Combined token totals are unavailable."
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

/// Collect both installations without adding observations from two exports of
/// the same native conversation. A shared index row is counted once.
public actor AntigravityActivityCollector {
    private let desktop: AntigravityRootCollector
    private let cli: AntigravityRootCollector?
    private var desktopPublished = Set<String>()
    private var cliPublished = Set<String>()

    static func readIndex(_ url: URL, now: Date) -> ActivityCollection {
        AntigravityRootCollector.readIndex(url, now: now)
    }

    public init(indexURL: URL? = nil, cliIndexURL: URL? = nil) {
        desktop = AntigravityRootCollector(indexURL: indexURL)
        if let cliIndexURL {
            cli = AntigravityRootCollector(indexURL: cliIndexURL)
        } else if indexURL == nil && !TestIsolation.isRunning {
            cli = AntigravityRootCollector(indexURL: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db"))
        } else {
            cli = nil
        }
    }

    func seedIfEmpty(_ saved: [ActivitySession], lastSuccess: Date?) async {
        await desktop.seedIfEmpty(saved, lastSuccess: lastSuccess)
    }

    func didCommit(_ sessions: [ActivitySession]) async {
        await desktop.didCommit(sessions.filter { desktopPublished.contains($0.id) })
        await cli?.didCommit(sessions.filter { cliPublished.contains($0.id) })
    }

    public func collect(now: Date = Date()) async -> ActivityCollection {
        var result = await desktop.collect(now: now)
        desktopPublished = Set(result.sessions.map(\.id))
        cliPublished = []
        guard let cli else { return result }
        var extra = await cli.collect(now: now)
        for index in extra.sessions.indices {
            extra.sessions[index].warnings.append("Observed in the Antigravity CLI installation.")
        }
        let desktopIDs = Set(result.sessions.map(\.id))
        let overlap = desktopIDs.intersection(extra.sessions.map(\.id))
        let cliByID = Dictionary(uniqueKeysWithValues: extra.sessions.map { ($0.id, $0) })
        var conflicts = false
        for index in result.sessions.indices {
            let session = result.sessions[index]
            if let candidate = cliByID[session.id],
               (result.unchangedAntigravityTranscripts.contains(session.id) && AntigravityTranscript.isTranscriptSource(candidate.source)) ||
               (extra.unchangedAntigravityTranscripts.contains(session.id) && AntigravityTranscript.isTranscriptSource(session.source)) {
                await desktop.invalidate(session.nativeID)
                await cli.invalidate(session.nativeID)
                var held = session
                held.source = "antigravity-summary-index/1"
                held.turns = []; held.models = []; held.efforts = []
                held.antigravityCounters = nil; held.antigravityDiagnostics = nil
                held.antigravityFirstTranscriptStep = nil; held.antigravityLastTranscriptStep = nil
                held.warnings = ["Cross-installation transcript comparison is pending; previous observations are retained."]
                result.sessions[index] = held
                desktopPublished.remove(session.id)
                result.unchangedAntigravityTranscripts.remove(session.id)
                conflicts = true
                continue
            }
            if let candidate = cliByID[session.id],
               AntigravityTranscript.isTranscriptSource(candidate.source),
               AntigravityTranscript.isTranscriptSource(session.source) {
                let desktopCovers = (session.antigravityFirstTranscriptStep ?? Int.max) <= (candidate.antigravityFirstTranscriptStep ?? Int.min)
                    && (session.antigravityLastTranscriptStep ?? Int.min) >= (candidate.antigravityLastTranscriptStep ?? Int.max)
                let cliCovers = (candidate.antigravityFirstTranscriptStep ?? Int.max) <= (session.antigravityFirstTranscriptStep ?? Int.min)
                    && (candidate.antigravityLastTranscriptStep ?? Int.min) >= (session.antigravityLastTranscriptStep ?? Int.max)
                if desktopCovers, (try? AntigravityRecovery.join(session, candidate, continuation: true)) != nil {
                    continue
                } else if cliCovers, (try? AntigravityRecovery.join(candidate, session, continuation: true)) != nil {
                    result.sessions[index] = candidate
                    desktopPublished.remove(session.id)
                    cliPublished.insert(session.id)
                    continue
                }
                var held = session
                held.source = "antigravity-summary-index/1"
                held.turns = []; held.models = []; held.efforts = []
                held.antigravityCounters = nil; held.antigravityDiagnostics = nil
                held.antigravityFirstTranscriptStep = nil; held.antigravityLastTranscriptStep = nil
                held.warnings = ["Conflicting or incomplete cross-installation transcripts require review; previous observations are retained."]
                result.sessions[index] = held
                desktopPublished.remove(session.id)
                conflicts = true
                continue
            }
            if let candidate = cliByID[session.id],
               AntigravityTranscript.isTranscriptSource(candidate.source),
               !AntigravityTranscript.isTranscriptSource(session.source),
               !result.unchangedAntigravityTranscripts.contains(session.id) {
                result.sessions[index] = candidate
                desktopPublished.remove(session.id)
                cliPublished.insert(session.id)
            }
        }
        let cliOnly = extra.sessions.filter { !desktopIDs.contains($0.id) }
        cliPublished.formUnion(cliOnly.map(\.id))
        result.sessions.append(contentsOf: cliOnly)
        result.sessions.sort { $0.updatedAt > $1.updatedAt }
        result.unchangedAntigravityTranscripts.formUnion(extra.unchangedAntigravityTranscripts.subtracting(overlap))
        if conflicts || extra.health.status == "partial" || result.health.status == "partial" {
            result.health.status = "partial"
        } else if result.health.status == "unavailable" && extra.health.status == "ready" {
            result.health.status = "ready"
            result.health.lastSuccessAt = extra.health.lastSuccessAt
        }
        result.health.message += " CLI: \(extra.health.message)"
        if !overlap.isEmpty { result.health.message += " Shared index IDs are counted once." }
        if conflicts { result.health.message += " Conflicting cross-installation transcripts were held." }
        return result
    }
}
