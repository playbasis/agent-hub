import Foundation
import SQLite3

/// Owned exclusively by ActivityReportingService's actor. Independent CLI
/// readers/writers use separate connections with WAL and bounded busy waits.
final class ActivityDatabase {
    private var db: OpaquePointer?
    private let encoder = BridgeJSON.compactEncoder
    private let decoder = BridgeJSON.decoder
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// Decoded sessions with their display turns, reused by `overview()` while
    /// their rows are unchanged. Decoding every turn of every session was the
    /// app's largest steady cost; most refreshes change a handful of sessions,
    /// and most of those only the session row (`observedAt`), so the turns are
    /// tracked separately (`changed_turn_sessions`) and reused.
    private var sessionCache: [String: CachedSession] = [:]
    /// Sessions this connection wrote since the cache was filled.
    private var staleSessionIDs: Set<String> = []
    /// One shared copy of each model step's evidence label.
    private var evidenceLabels: Set<String> = []
    /// SQLite's count of other connections' commits (the CLI shares the file).
    private var cachedDataVersion: Int64?

    /// An independent snapshot for full-history reports. Never initialize,
    /// migrate, change permissions, or take a writer lock on the user's file.
    init(readOnly url: URL) throws {
        // Foundation can collapse /private/var to /var. Resolve the directory
        // once; the final database file itself must never be a symlink.
        guard url.isFileURL, let dir = realpath(url.deletingLastPathComponent().path, nil) else {
            throw BridgeError.configuration("Saved activity is unavailable.")
        }
        defer { free(dir) }
        let path = String(cString: dir) + "/" + url.lastPathComponent
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; db = nil
            throw BridgeError.configuration("Saved activity is unavailable.")
        }
        sqlite3_busy_timeout(db, 3_000)
    }

    static func savedTokenOverview(at url: URL) throws -> ActivityOverview {
        let reader = try ActivityDatabase(readOnly: url)
        return try reader.readSavedSnapshot(for: .tokenHistory)
    }

    /// Extend the selected provider only. Keep the surrounding ownership
    /// context and never splice a newer ledger into a stale dashboard.
    static func antigravityRoster(at url: URL, extending snapshot: ActivityOverview) throws -> ActivityOverview {
        let reader = try ActivityDatabase(readOnly: url)
        try reader.exec("BEGIN DEFERRED")
        defer { try? reader.exec("ROLLBACK") }
        let date: Date? = try reader.metadata("last-refresh")
        guard let date, ActivityAccountingPrecision.date(date) == ActivityAccountingPrecision.date(snapshot.generatedAt)
        else { return snapshot }
        let ids = try reader.ids("""
            SELECT id FROM activity_sessions WHERE id >= 'antigravity:' AND id < 'antigravity;'
            ORDER BY updated DESC, id LIMIT 512
            """)
        var value = snapshot
        let included = Set(snapshot.sessions.map(\.id))
        for id in ids where !included.contains(id) {
            try Task.checkCancellation()
            guard let session = try reader.loadSession(id), session.provider == .antigravity else { continue }
            value.sessions.append(session)
        }
        return value
    }

    /// Build or reuse each provider in a single SQLite read snapshot. The
    /// callback keeps only the compact projection of one partition at a time.
    static func readHistoricalModels(at url: URL, using previous: HistoricalModelIndex.Cache?) throws -> HistoricalModelIndex.Cache {
        let reader = try ActivityDatabase(readOnly: url)
        try reader.exec("BEGIN DEFERRED")
        defer { try? reader.exec("ROLLBACK") }
        let date: Date? = try reader.metadata("last-refresh")
        guard let date, let asOf = ActivityAccountingPrecision.date(date), asOf > .distantPast else {
            throw BridgeError.configuration("No saved activity has been collected yet.")
        }
        let world = try reader.ids("SELECT generation FROM activity_model_epoch WHERE id=1").first
        guard let world else { throw BridgeError.configuration("The saved activity index has not been initialized. Refresh activity first.") }
        // The canonical resolver treats an exact ID in another provider as
        // blocking a same-provider native-ID fallback. Refuse this anomalous
        // input rather than change ownership by reading separate partitions.
        let conflicts = try reader.ids("""
            SELECT s.id FROM activity_sessions s JOIN activity_sessions p ON p.id=json_extract(CAST(s.payload AS TEXT),'$.parentSessionID')
            WHERE json_extract(CAST(s.payload AS TEXT),'$.provider') != json_extract(CAST(p.payload AS TEXT),'$.provider') LIMIT 1
            """)
        guard conflicts.isEmpty else { throw BridgeError.configuration("Saved history has a cross-provider parent conflict. Use the canonical metrics report to inspect it.") }
        let providers = try reader.ids("SELECT DISTINCT COALESCE(json_extract(CAST(payload AS TEXT),'$.provider'),'') FROM activity_sessions ORDER BY 1")
        var partitions: [HistoricalModelIndex.Partition] = []
        var rebuilt = 0
        for key in providers {
            try Task.checkCancellation()
            guard let provider = AgentName(rawValue: key) else { throw BridgeError.configuration("Unknown provider in saved history.") }
            // Before the first write to a provider, its initial state is
            // identified by the database's random migration epoch.
            let revision = try reader.ids("SELECT revision FROM activity_model_revisions WHERE provider=?", strings: [key]).first ?? world
            if previous?.epoch == world,
               let hit = previous?.partitions.first(where: { $0.provider == provider && $0.revision == revision && $0.isReusable(at: asOf) }) {
                partitions.append(hit)
            } else {
                let entries: [ActivitySession] = try reader.read("""
                    SELECT payload FROM activity_sessions WHERE json_extract(CAST(payload AS TEXT),'$.provider')=? ORDER BY id
                    """, strings: [key])
                partitions.append(try reader.historicalPartition(entries, for: provider, revision: revision, asOf: asOf))
                rebuilt += 1
            }
        }
        return HistoricalModelIndex.Cache(epoch: world, asOf: asOf, partitions: partitions, rebuilt: rebuilt)
    }

    private func historicalPartition(_ entries: [ActivitySession], for provider: AgentName,
                                     revision: String, asOf: Date) throws -> HistoricalModelIndex.Partition {
        var sessions = entries
        for i in sessions.indices {
            try Task.checkCancellation()
            let id = sessions[i].id
            sessions[i].title = ""; sessions[i].warnings = []; sessions[i].startContext = nil
            sessions[i].goal = nil
            sessions[i].turns = try autoreleasepool {
                var turns: [ActivityTurn] = try read("SELECT payload FROM activity_turns WHERE session_id=? ORDER BY event_time, id", strings: [id])
                for j in turns.indices {
                    turns[j].skills = nil; turns[j].artifacts = []; turns[j].categories = [:]
                }
                return turns
            }
        }
        return try HistoricalModelIndex.Partition.build(provider: provider, revision: revision, sessions: sessions, asOf: asOf)
    }

    /// On-demand outcome review needs session labels, never turns or chats.
    /// Decode only the columns in the projection; do not use the dashboard cap.
    static func savedReviewSessions(at url: URL) throws -> (sessions: [CommitReview.Session], folders: [ProjectFolderRecord]) {
        let reader = try ActivityDatabase(readOnly: url)
        try reader.exec("BEGIN DEFERRED")
        defer { try? reader.exec("ROLLBACK") }
        let sessions: [CommitReview.Session] = try reader.read("SELECT payload FROM activity_sessions ORDER BY updated DESC, id")
        return (sessions, try reader.projectFolders())
    }

    static func savedAccountingOverview(at url: URL) throws -> ActivityOverview {
        // The API distinguishes a fresh installation from a failed read.
        // Don't create an empty database for a reporting request.
        var info = stat()
        if url.isFileURL, lstat(url.path, &info) != 0, errno == ENOENT { return .empty }
        let reader = try ActivityDatabase(readOnly: url)
        return try reader.readSavedSnapshot(for: .accounting)
    }

    private enum Projection { case tokenHistory, accounting }

    /// Keep lineage and every receipt together: independent per-page sums
    /// double count turns inherited across pages. Discard unrelated detail
    /// before retaining each row. The normal Overview stays windowed.
    private func readSavedSnapshot(for projection: Projection) throws -> ActivityOverview {
        try exec("BEGIN DEFERRED")
        defer { try? exec("ROLLBACK") }
        let date: Date? = try metadata("last-refresh")
        let sources: [ActivitySourceHealth] = try read("SELECT payload FROM activity_meta WHERE key LIKE 'source:%' ORDER BY key")
        // Accounting also links work across folders, revisions and goals.
        // Freeze these with the turns, never in a second read after a refresh.
        let repositories: [ActivityRepository] = projection == .accounting ? try metadata("repositories") ?? [] : []
        let folders = projection == .accounting ? try projectFolders() : nil
        var sessions: [ActivitySession] = try read("SELECT payload FROM activity_sessions ORDER BY id")
        for index in sessions.indices {
            try Task.checkCancellation()
            let id = sessions[index].id
            sessions[index].title = ""
            sessions[index].warnings = []
            sessions[index].startContext = nil
            if projection == .tokenHistory {
                sessions[index].goal = nil
                sessions[index].projectPath = nil
            } else {
                sessions[index].goal?.objective = ""
            }
            sessions[index].turns = try autoreleasepool {
                var turns: [ActivityTurn] = try read("SELECT payload FROM activity_turns WHERE session_id=? ORDER BY event_time, id", strings: [id])
                for i in turns.indices {
                    turns[i].skills = nil
                    if projection == .tokenHistory {
                        turns[i].artifacts = []; turns[i].categories = [:]
                    }
                }
                return turns
            }
        }
        return ActivityOverview(generatedAt: date ?? (projection == .accounting ? .distantPast : Date()),
                                sessions: sessions, sources: sources, repositories: repositories, projectFolders: folders)
    }

    init(url: URL, recoveryOnly: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (recoveryOnly ? SQLITE_OPEN_NOFOLLOW : SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open activity database"
            if let db { sqlite3_close(db) }; db = nil
            throw BridgeError.configuration(message)
        }
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            sqlite3_busy_timeout(db, 3_000)
            try exec("PRAGMA journal_mode=WAL")
            try exec("PRAGMA foreign_keys=ON")
            // Serialize schema discovery and migration across app/CLI connections.
            // Checking the old schema outside this transaction races another opener.
            try exec("BEGIN IMMEDIATE")
            try exec("CREATE TABLE IF NOT EXISTS activity_meta (key TEXT PRIMARY KEY, payload BLOB NOT NULL)")
            try exec("CREATE TABLE IF NOT EXISTS activity_sessions (id TEXT PRIMARY KEY, updated REAL NOT NULL, payload BLOB NOT NULL)")
            try exec("CREATE TABLE IF NOT EXISTS activity_turns (session_id TEXT NOT NULL REFERENCES activity_sessions(id), id TEXT NOT NULL, event_time REAL NOT NULL DEFAULT 0, payload BLOB NOT NULL, PRIMARY KEY(session_id,id))")
            if !hasColumn(table: "activity_turns", name: "event_time") {
                try exec("ALTER TABLE activity_turns ADD COLUMN event_time REAL NOT NULL DEFAULT 0")
                try exec("UPDATE activity_turns SET event_time=COALESCE(CAST(strftime('%s',json_extract(CAST(payload AS TEXT),'$.completedAt')) AS REAL),CAST(strftime('%s',json_extract(CAST(payload AS TEXT),'$.startedAt')) AS REAL),0)")
            }
            try exec("CREATE INDEX IF NOT EXISTS activity_turns_time ON activity_turns(session_id,event_time DESC)")
            try exec("CREATE TABLE IF NOT EXISTS activity_recovery_rows(session_id TEXT NOT NULL, turn_id TEXT NOT NULL, receipt TEXT NOT NULL, PRIMARY KEY(session_id,turn_id))")
            try exec("CREATE INDEX IF NOT EXISTS activity_sessions_updated ON activity_sessions(updated DESC)")
            try exec("CREATE TABLE IF NOT EXISTS activity_goals (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, payload BLOB NOT NULL)")
            try exec("CREATE TABLE IF NOT EXISTS activity_goal_focus (session_id TEXT PRIMARY KEY, goal_id TEXT NOT NULL)")
            try exec("CREATE TABLE IF NOT EXISTS activity_journal (id TEXT PRIMARY KEY, day TEXT NOT NULL, revision INTEGER NOT NULL, payload BLOB NOT NULL, UNIQUE(day,revision))")
            try exec("CREATE TABLE IF NOT EXISTS activity_report_evidence (id TEXT PRIMARY KEY REFERENCES activity_journal(id), payload BLOB NOT NULL)")
            try installModelIndexRevisions()
            try exec("PRAGMA user_version=1")
            try exec("COMMIT")
            try installTurnChangeTracking()
        } catch {
            try? exec("ROLLBACK")
            if let db { sqlite3_close(db) }; db = nil
            throw error
        }
    }

    deinit { if let db { sqlite3_close(db) } }

    /// Triggers invalidate on any writer, in the same transaction as evidence.
    /// Random revisions do not recur after restoring a database backup and
    /// writing a different successor. A refresh of source health alone is cheap.
    private func installModelIndexRevisions() throws {
        try exec("CREATE TABLE IF NOT EXISTS activity_model_epoch (id INTEGER PRIMARY KEY CHECK(id=1), generation TEXT NOT NULL)")
        try exec("INSERT OR IGNORE INTO activity_model_epoch VALUES (1,lower(hex(randomblob(16))))")
        try exec("CREATE TABLE IF NOT EXISTS activity_model_revisions (provider TEXT PRIMARY KEY NOT NULL, revision TEXT NOT NULL)")
        for (table, prefix) in [("activity_sessions", "session"), ("activity_turns", "turn")] {
            for (op, values) in [("INSERT", ["NEW"]), ("UPDATE", ["OLD", "NEW"]), ("DELETE", ["OLD"])] {
                let invalidations = values.map { ref -> String in
                    let source = prefix == "session" ? "\(ref).payload" : "(SELECT payload FROM activity_sessions WHERE id=\(ref).session_id)"
                    let provider = "json_extract(CAST(\(source) AS TEXT),'$.provider')"
                    return """
                    INSERT INTO activity_model_revisions(provider, revision)
                    SELECT \(provider), lower(hex(randomblob(16))) WHERE \(provider) IS NOT NULL
                    ON CONFLICT(provider) DO UPDATE SET revision=excluded.revision;
                    """
                }.joined(separator: "\n")
                try exec("""
                    CREATE TRIGGER IF NOT EXISTS activity_models_\(prefix)_\(op.lowercased())
                    AFTER \(op) ON \(table) BEGIN \(invalidations) END
                    """)
            }
        }
    }

    /// Temporary triggers note the sessions whose turns this connection
    /// changes, whichever statement does it; a rollback discards the note.
    /// Other connections' commits are seen through `data_version`.
    private func installTurnChangeTracking() throws {
        try exec("CREATE TEMP TABLE changed_turn_sessions (session_id TEXT PRIMARY KEY)")
        for (op, values) in [("INSERT", ["NEW"]), ("UPDATE", ["OLD", "NEW"]), ("DELETE", ["OLD"])] {
            let notes = values.map { ref in
                """
                INSERT INTO changed_turn_sessions SELECT \(ref).session_id
                WHERE NOT EXISTS (SELECT 1 FROM changed_turn_sessions WHERE session_id=\(ref).session_id);
                """
            }.joined(separator: "\n")
            try exec("CREATE TEMP TRIGGER changed_turns_\(op.lowercased()) AFTER \(op) ON main.activity_turns BEGIN \(notes) END")
        }
    }

    /// Bound the cold-start Antigravity fallback independently of the shared
    /// 250-session display window. Only archived metadata, never turns.
    func antigravitySummarySeeds() throws -> [ActivitySession] {
        try read("SELECT payload FROM activity_sessions WHERE id >= 'antigravity:' AND id < 'antigravity;' ORDER BY updated DESC,id LIMIT 512")
    }

    func codexSessionIDs() throws -> Set<String> {
        Set(try ids("SELECT id FROM activity_sessions WHERE id >= 'codex:' AND id < 'codex;'"))
    }

    // A single snapshot, never the 250-entry dashboard or its truncated turns.
    func recoveryRecords() throws -> (sessions: [ActivitySession], count: Int, date: Date) {
        try exec("BEGIN DEFERRED")
        defer { try? exec("ROLLBACK") }
        let total = try ids("SELECT CAST(COUNT(*) AS TEXT) FROM activity_sessions WHERE id >= 'antigravity:' AND id < 'antigravity;'")
        let date: Date? = try metadata("last-refresh")
        var rows = try antigravitySummarySeeds()
        for i in rows.indices {
            try Task.checkCancellation()
            let id = rows[i].id
            guard rows[i].provider == .antigravity, id == "antigravity:" + rows[i].nativeID else { throw RecoveryFailure.conflict }
            rows[i].turns = try recoveryTurns(id)
        }
        return (rows, total.first.flatMap(Int.init) ?? rows.count, date ?? .distantPast)
    }

    private func recoveryTurns(_ id: String) throws -> [ActivityTurn] {
        try read("SELECT payload FROM activity_turns WHERE session_id=? ORDER BY event_time,id", strings: [id])
    }

    func recoveryCount() throws -> Int {
        let stmt = try prepare("SELECT count(*) FROM activity_meta WHERE key GLOB 'history-receipt:*'", strings: [])
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    func recoveryReceipts() throws -> [HistoryRecoveryReceipt] {
        let values: [HistoryRecoveryReceipt] = try read("SELECT payload FROM activity_meta WHERE key LIKE 'history-receipt:%' ORDER BY key")
        return values.sorted { $0.date > $1.date }
    }

    func merge(_ collections: [ActivityCollection], now: Date) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            for collection in collections {
                var health = collection.health
                let old: ActivitySourceHealth? = try metadata("source:" + health.id)
                if health.lastSuccessAt == nil {
                    health.lastSuccessAt = old?.lastSuccessAt
                }
                if let success = old?.lastSuccessAt {
                    health.lastSuccessAt = max(success, health.lastSuccessAt ?? success)
                }
                if try !isOlder(health.checkedAt, than: old?.checkedAt) { try setMetadata("source:" + health.id, health) }
                if let usage = collection.accountUsage {
                    let oldUsage: ActivityAccountUsage? = try metadata("codex-account-usage")
                    if try !isOlder(usage.observedAt, than: oldUsage?.observedAt) { try setMetadata("codex-account-usage", usage) }
                }
                for var session in collection.sessions {
                    let changesBeforeSession = sqlite3_total_changes64(db)
                    let stored: [ActivitySession] = try read("SELECT payload FROM activity_sessions WHERE id=?", strings: [session.id])
                    // An older CLI scan can finish after the app's newer scan.
                    // Never replay it over newer metadata, goal state, or turns
                    // (including turns that a complete newer snapshot removed).
                    if try isOlder(session.observedAt, than: stored.first?.observedAt) { continue }
                    // A whole validated Antigravity export replaces one
                    // projection, not the claim that a native history is
                    // complete. Don't combine counters or response IDs across
                    // rewrites. A shorter export does not justify removing
                    // previously observed evidence.
                    let transcript = session.provider == .antigravity && session.source == AntigravityTranscript.source
                    let previousTranscript = stored.first.map { AntigravityTranscript.isTranscriptSource($0.source) } == true
                    // A later export can omit a recovered prefix while adding a
                    // new tail. Do not let ordinary replacement erase that prefix.
                    if transcript, previousTranscript, var prior = stored.first,
                       prior.historyRecoveryID != nil ||
                       ((prior.antigravityFirstTranscriptStep ?? 0) < (session.antigravityFirstTranscriptStep ?? 0)
                        && (session.antigravityLastTranscriptStep ?? 0) > (prior.antigravityLastTranscriptStep ?? 0)) {
                        prior.turns = try recoveryTurns(prior.id)
                        guard var union = try? AntigravityRecovery.join(prior, session, continuation: true) else { continue }
                        union.observedAt = session.observedAt
                        union.updatedAt = max(prior.updatedAt, session.updatedAt)
                        session = union
                    }
                    let shorterExport = transcript && previousTranscript && (
                        (stored.first?.antigravityLastTranscriptStep ?? 0) > (session.antigravityLastTranscriptStep ?? 0) ||
                        (stored.first?.antigravityFirstTranscriptStep ?? 0) < (session.antigravityFirstTranscriptStep ?? 0)
                    )
                    // A copy of a Claude transcript read later can be older than
                    // what is saved. It adds turns but never removes or restates.
                    let olderCopy = session.provider == .claude && stored.first.map { session.updatedAt < $0.updatedAt } == true
                    let complete = !olderCopy && (session.historyComplete || (transcript && !shorterExport))
                    let incomingTurns = shorterExport ? [] : try reconcilePendingClaudeSubmissions(session)
                    let previousTurns: [ActivityTurn] = complete ? try read("SELECT payload FROM activity_turns WHERE session_id=?", strings: [session.id]) : []
                    let previousByID = Dictionary(previousTurns.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                    // Also tracks repeated IDs in one incoming snapshot, matching
                    // the old sequential merge without querying each stored row.
                    var mergedByID = previousByID
                    var metadata = session
                    metadata.turns = []
                    if metadata.provider == .codex, metadata.codexBackend == nil {
                        metadata.codexBackend = stored.first?.codexBackend
                    }
                    if session.provider == .antigravity, session.source == "antigravity-summary-index/1" || shorterExport,
                       let prior = stored.first, AntigravityTranscript.isTranscriptSource(prior.source) {
                        metadata.createdAt = prior.createdAt
                        metadata.historyRecoveryID = prior.historyRecoveryID
                        metadata.updatedAt = max(prior.updatedAt, metadata.updatedAt)
                        metadata.models = prior.models
                        metadata.efforts = prior.efforts
                        metadata.antigravityCounters = prior.antigravityCounters
                        metadata.antigravityDiagnostics = prior.antigravityDiagnostics
                        metadata.antigravityFirstTranscriptStep = prior.antigravityFirstTranscriptStep
                        metadata.antigravityLastTranscriptStep = prior.antigravityLastTranscriptStep
                        metadata.source = prior.source
                        if collection.unchangedAntigravityTranscripts.contains(session.id) {
                            metadata.warnings = prior.warnings
                        } else {
                            let reason = shorterExport ? "The newer export has a shorter observed range." : "Newer transcript detail was unavailable."
                            metadata.warnings = ["Previous transcript observations retained. " + reason]
                        }
                    }
                    // A pass that read only part of a thread may not carry its repository.
                    if metadata.repositoryOrigin == nil { metadata.repositoryOrigin = stored.first?.repositoryOrigin }
                    // A moving transcript window can miss the session's start.
                    if let prior = stored.first?.startContext {
                        metadata.startContext = session.startContext.map { prior.merging($0) } ?? prior
                    }
                    if olderCopy, let prior = stored.first { metadata = prior; metadata.turns = [] }
                    try write("INSERT INTO activity_sessions(id,updated,payload) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET updated=excluded.updated,payload=excluded.payload WHERE activity_sessions.updated IS NOT excluded.updated OR activity_sessions.payload IS NOT excluded.payload", strings: [session.id], numbers: [metadata.updatedAt.timeIntervalSince1970], data: encoder.encode(metadata))
                    // A complete provider snapshot supersedes removed turns;
                    // bounded tails merge without losing previously collected history.
                    for turn in incomingTurns {
                        let prior: ActivityTurn?
                        if complete {
                            prior = mergedByID[turn.id]
                        } else {
                            let previous: [ActivityTurn] = try read("SELECT payload FROM activity_turns WHERE session_id=? AND id=?", strings: [session.id, turn.id])
                            prior = previous.first
                        }
                        var reconciled = transcript ? turn : (prior?.merging(turn) ?? turn)
                        if isPartialClaudeTranscript(session), let prior {
                            // A moving tail can start after the submission for
                            // an otherwise identical response. Its zero means
                            // "not in this window", not a correction to the
                            // previously observed count. Complete snapshots
                            // can still make authoritative downward corrections.
                            reconciled.promptCount = maximum(prior.promptCount, reconciled.promptCount)
                            reconciled.humanPromptCount = maximum(prior.humanPromptCount, reconciled.humanPromptCount)
                            // The first response snapshot in a moving tail
                            // must not move a known request start forward.
                            reconciled.startedAt = [prior.startedAt, reconciled.startedAt].compactMap { $0 }.min()
                        }
                        let time = (reconciled.completedAt ?? reconciled.startedAt ?? .distantPast).timeIntervalSince1970
                        if prior == reconciled {
                            // Preserve repair of legacy/mismatched index timestamps
                            // without serializing an otherwise unchanged payload.
                            try write("UPDATE activity_turns SET event_time=?3 WHERE session_id=?1 AND id=?2 AND event_time IS NOT ?3", strings: [session.id, turn.id], numbers: [time])
                        } else {
                            try write("INSERT INTO activity_turns(session_id,id,event_time,payload) VALUES(?,?,?,?) ON CONFLICT(session_id,id) DO UPDATE SET event_time=excluded.event_time,payload=excluded.payload WHERE activity_turns.event_time IS NOT excluded.event_time OR activity_turns.payload IS NOT excluded.payload", strings: [session.id, turn.id], numbers: [time], data: encoder.encode(reconciled))
                        }
                        if complete { mergedByID[turn.id] = reconciled }
                    }
                    if complete {
                        let retainedIDs = Set(incomingTurns.map(\.id))
                        for id in previousByID.keys where !retainedIDs.contains(id) {
                            try write("DELETE FROM activity_turns WHERE session_id=?1 AND id=?2 AND NOT EXISTS (SELECT 1 FROM activity_recovery_rows WHERE session_id=?1 AND turn_id=?2)", strings: [session.id, id])
                        }
                    }
                    if let goal = session.goal {
                        try write("INSERT INTO activity_goals(id,session_id,payload) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload WHERE activity_goals.payload IS NOT excluded.payload", strings: [goal.id, session.id], data: encoder.encode(goal))
                        if goal.isOpen { try write("INSERT INTO activity_goal_focus(session_id,goal_id) VALUES(?,?) ON CONFLICT(session_id) DO UPDATE SET goal_id=excluded.goal_id WHERE activity_goal_focus.goal_id IS NOT excluded.goal_id", strings: [session.id, goal.id]) }
                        else { try write("DELETE FROM activity_goal_focus WHERE session_id=?", strings: [session.id]) }
                    } else {
                        try write("DELETE FROM activity_goal_focus WHERE session_id=?", strings: [session.id])
                    }
                    if sqlite3_total_changes64(db) != changesBeforeSession { staleSessionIDs.insert(session.id) }
                }
            }
            let priorRefresh: Date? = try metadata("last-refresh")
            try setMetadata("last-refresh", max(now, priorRefresh ?? now))
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
    }

    private func isPartialClaudeTranscript(_ session: ActivitySession) -> Bool {
        session.provider == .claude && session.source == "claude-local-transcript/1" && !session.historyComplete
    }

    private func maximum(_ lhs: Int?, _ rhs: Int?) -> Int? {
        [lhs, rhs].compactMap { $0 }.max()
    }

    /// Pending submissions are synthetic cache rows, not native turn records.
    /// A bounded refresh may observe their response after the original prompt
    /// has left the transcript tail. Resolve that placeholder only when a
    /// later, timestamped native response establishes progress past it; retain
    /// its known prompt count as a lower bound on that response. Never sum two
    /// overlapping observations or discard an unresolved/undated submission.
    private func reconcilePendingClaudeSubmissions(_ session: ActivitySession) throws -> [ActivityTurn] {
        guard isPartialClaudeTranscript(session) else { return session.turns }
        // The first adapter version double-namespaced this synthetic ID.
        // Recognize both spellings without broad suffix-based row deletion.
        let pendingIDs = ["\(session.id):pending-prompts", "\(session.id):\(session.id):pending-prompts"]
        guard !session.turns.contains(where: { pendingIDs.contains($0.id) }) else { return session.turns }
        let pending: [ActivityTurn] = try read("SELECT payload FROM activity_turns WHERE session_id=? AND id IN (?,?)",
            strings: [session.id] + pendingIDs)
        var turns = session.turns
        for submission in pending {
            guard submission.status == "submission_observed", let count = submission.promptCount, count > 0,
                  submission.usage.total == nil, let submittedAt = submission.startedAt else { continue }
            let candidates = turns.indices.filter { index in
                let response = turns[index]
                guard response.id.hasPrefix("\(session.id):claude-request:"), let started = response.startedAt,
                      started > submittedAt, started <= session.updatedAt, started <= session.observedAt else { return false }
                // A start marker alone cannot establish an actual response.
                return response.status == "completed" || response.usage.output != nil
            }
            let ordered = candidates.sorted(by: {
                let lhs = turns[$0], rhs = turns[$1]
                return lhs.startedAt == rhs.startedAt ? lhs.id < rhs.id : lhs.startedAt! < rhs.startedAt!
            })
            var responseIndex: Int?
            for index in ordered {
                let prior: [ActivityTurn] = try read("SELECT payload FROM activity_turns WHERE session_id=? AND id=?",
                    strings: [session.id, turns[index].id])
                // Continuing snapshots of a request that began before the
                // submission do not establish that it received that prompt.
                if let knownStart = prior.first?.startedAt, knownStart <= submittedAt { continue }
                responseIndex = index
                break
            }
            guard let responseIndex else { continue }
            turns[responseIndex].promptCount = maximum(turns[responseIndex].promptCount, count)
            turns[responseIndex].humanPromptCount = maximum(turns[responseIndex].humanPromptCount, submission.humanPromptCount)
            try write("DELETE FROM activity_turns WHERE session_id=? AND id=?", strings: [session.id, submission.id])
        }
        return turns
    }

    func overview() throws -> ActivityOverview {
        // All component reads must see the same WAL snapshot when a second
        // app/CLI connection commits in parallel.
        try exec("BEGIN DEFERRED")
        do {
            let value = try readOverview()
            try exec("COMMIT")
            return value
        } catch { try? exec("ROLLBACK"); throw error }
    }

    private func readOverview() throws -> ActivityOverview {
        // Another connection's commit can change any row; this connection's
        // own writes mark exactly the sessions and turns they touched.
        let version = try dataVersion()
        if version != cachedDataVersion { sessionCache.removeAll(); cachedDataVersion = version }
        for id in try ids("SELECT session_id FROM changed_turn_sessions") { sessionCache.removeValue(forKey: id) }
        try exec("DELETE FROM changed_turn_sessions")
        // Sessions whose row alone changed keep their turns. Taken out of the
        // cache first, so a failed read cannot leave an old row behind.
        var unchangedTurns: [String: TurnEvidence] = [:]
        for id in staleSessionIDs { unchangedTurns[id] = sessionCache.removeValue(forKey: id)?.evidence }
        staleSessionIDs.removeAll()
        let pinned: String? = try metadata("pinned-session")
        var order = try ids("SELECT id FROM activity_sessions ORDER BY updated DESC,id LIMIT 250")
        var included = Set(order)
        for id in try ids("SELECT s.id FROM activity_sessions s JOIN activity_goal_focus g ON s.id=g.session_id ORDER BY s.updated DESC,s.id")
            + ids("SELECT id FROM activity_sessions WHERE id=?", strings: [pinned ?? ""]) where included.insert(id).inserted { order.append(id) }
        var sessions: [ActivitySession] = []
        sessions.reserveCapacity(order.count)
        for id in order {
            if let cached = sessionCache[id] { sessions.append(cached.session); continue }
            guard let loaded = try loadCachedSession(id, reusing: unchangedTurns[id]) else { continue }
            sessionCache[id] = loaded
            sessions.append(loaded.session)
        }
        sessionCache = sessionCache.filter { included.contains($0.key) }
        let sources: [ActivitySourceHealth] = try read("SELECT payload FROM activity_meta WHERE key LIKE 'source:%' ORDER BY key")
        let date: Date? = try metadata("last-refresh")
        let account: ActivityAccountUsage? = try metadata("codex-account-usage")
        let repos: [ActivityRepository]? = try metadata("repositories")
        // Optional sidecar corruption/schema drift cannot hide native work.
        // Keep the stored bytes intact; the observer will fail soft on writes.
        let connection: ActivityConnectionHistory? = try? metadata("connection-history")
        return ActivityOverview(generatedAt: date ?? .distantPast, sessions: sessions, sources: sources, accountUsage: account, repositories: repos ?? [], pinnedSessionID: pinned, connectionHistory: connection,
                                projectFolders: try? projectFolders())
    }

    /// Every folder sessions ran in, over the whole saved history. One pass over
    /// the session rows, grouped by the database, so the project list does not
    /// move with the recent-sessions window. A failure here leaves the list as
    /// the recent sessions alone would give it: it never hides native work.
    func projectFolders() throws -> [ProjectFolderRecord] {
        let statement = try prepare("""
            SELECT json_extract(CAST(payload AS TEXT),'$.projectPath'), json_extract(CAST(payload AS TEXT),'$.provider'),
                   json_extract(CAST(payload AS TEXT),'$.repositoryOrigin'), COUNT(*), MAX(updated)
            FROM activity_sessions GROUP BY 1,2,3
            """, strings: [])
        defer { sqlite3_finalize(statement) }
        func text(_ column: Int32) -> String? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL, let value = sqlite3_column_text(statement, column) else { return nil }
            return String(decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, column))), as: UTF8.self)
        }
        var byFolder: [String?: ProjectFolderRecord] = [:]
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw failure() }
            let path = text(0).flatMap { $0.isEmpty ? nil : $0 }
            let count = Int(sqlite3_column_int64(statement, 3))
            let updated = Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
            var record = byFolder[path] ?? ProjectFolderRecord(path: path, sessions: 0, lastUpdatedAt: updated)
            record.sessions += count
            record.lastUpdatedAt = max(record.lastUpdatedAt, updated)
            if let provider = text(1) { record.providers[provider, default: 0] += count }
            if let origin = text(2) { record.origins[origin, default: 0] += count }
            byFolder[path] = record
        }
        return byFolder.values.sorted { ($0.path ?? "") < ($1.path ?? "") }
    }

    func recordConnection(_ state: ActivityConnectionHistory.State, at date: Date, monitorID: String) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            var history: ActivityConnectionHistory = try metadata("connection-history") ?? .init()
            let before = history
            history.observe(state, at: date, monitorID: monitorID)
            if history != before { try setMetadata("connection-history", history) }
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
    }

    /// What a session takes from its turns alone.
    private struct TurnEvidence {
        var turns: [ActivityTurn]
        var models: Set<String>
        var efforts: Set<String>
        var truncated: Bool
    }

    private struct CachedSession {
        var session: ActivitySession
        var evidence: TurnEvidence
    }

    /// One session with its newest 3,000 turns and identities derived from them.
    private func loadSession(_ id: String) throws -> ActivitySession? {
        try loadCachedSession(id, reusing: nil)?.session
    }

    /// The row is always read afresh and combined with the turns, so reused
    /// turns give the same session as a full load. Nothing is derived from an
    /// earlier derived session.
    private func loadCachedSession(_ id: String, reusing known: TurnEvidence?) throws -> CachedSession? {
        guard var session: ActivitySession = try read("SELECT payload FROM activity_sessions WHERE id=?", strings: [id]).first else { return nil }
        let evidence = try known ?? turnEvidence(id)
        session.turns = evidence.turns
        // Bounded enrichment may omit model/effort metadata on the next
        // refresh. Retained receipts still establish observed identities.
        // Derive on read so a complete provider history removal can also
        // remove identities that no longer have supporting evidence.
        session.models = evidence.models.union(session.models)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted()
        session.efforts = evidence.efforts.union(session.efforts)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted()
        if evidence.truncated { session.historyComplete = false; session.warnings.append("Display is limited to 3,000 retained turns.") }
        return CachedSession(session: session, evidence: evidence)
    }

    private func turnEvidence(_ id: String) throws -> TurnEvidence {
        let newest: [ActivityTurn] = try read("SELECT payload FROM activity_turns WHERE session_id=? ORDER BY event_time DESC,rowid DESC LIMIT 3001", strings: [id])
        var turns = Array(newest.prefix(3000)).sorted {
            $0.startedAt == $1.startedAt ? $0.id < $1.id : ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast)
        }
        var models = Set<String>(), efforts = Set<String>()
        for i in turns.indices {
            if let model = turns[i].model { models.insert(model) }
            if let effort = turns[i].effort { efforts.insert(effort) }
            for j in (turns[i].modelSteps ?? []).indices {
                guard let step = turns[i].modelSteps?[j] else { continue }
                if let model = step.model { models.insert(model) }
                if let effort = step.effort { efforts.insert(effort) }
                // Every step decodes its own copy of one of a few labels.
                turns[i].modelSteps?[j].evidence = evidenceLabels.insert(step.evidence).memberAfterInsert
            }
        }
        return TurnEvidence(turns: turns, models: models, efforts: efforts, truncated: newest.count > 3000)
    }

    private func ids(_ sql: String, strings: [String] = []) throws -> [String] {
        let statement = try prepare(sql, strings: strings)
        defer { sqlite3_finalize(statement) }
        var values: [String] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return values }
            guard code == SQLITE_ROW else { throw failure() }
            // Use the stored length: IDs may contain NUL characters.
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            let count = Int(sqlite3_column_bytes(statement, 0))
            values.append(String(decoding: UnsafeBufferPointer(start: text, count: count), as: UTF8.self))
        }
    }

    private func dataVersion() throws -> Int64 {
        let statement = try prepare("PRAGMA data_version", strings: [])
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
        return sqlite3_column_int64(statement, 0)
    }

    func pin(_ sessionID: String?) throws {
        if let sessionID { try setMetadata("pinned-session", sessionID) }
        else { try write("DELETE FROM activity_meta WHERE key=?", strings: ["pinned-session"]) }
    }

    func repositories(_ values: [ActivityRepository]) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            let previous: [ActivityRepository] = try metadata("repositories") ?? []
            var retained = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            for value in values {
                let prior = retained[value.id] ?? retained.values.first { $0.root == value.root }
                if try isOlder(value.observedAt, than: prior?.observedAt) { continue }
                var result = value
                // Only when there was something to retain: a folder that was never readable has no
                // "last successful observation".
                if value.commitHistoryAvailable == false, let prior, prior.commitHistoryAvailable == true || !prior.commits.isEmpty {
                    // Preserve the last known evidence without re-dating it as
                    // a successful fresh read. Unknown remains visibly unknown.
                    result.id = prior.id
                    result.commits = prior.commits
                    if result.worktrees.isEmpty { result.worktrees = prior.worktrees }
                    result.observedAt = prior.observedAt
                    result.warning = "Latest inspection failed; retained evidence is from the last successful observation. " + (value.warning ?? "Git history unavailable.")
                }
                // A formerly inaccessible path acquires its canonical common
                // directory identity once Git becomes readable. Replace the
                // placeholder instead of showing one repository twice.
                if let prior, prior.id != result.id { retained.removeValue(forKey: prior.id) }
                retained[result.id] = result
            }
            try setMetadata("repositories", retained.values.sorted { $0.id < $1.id })
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
    }
    func journal() throws -> [ActivityJournalEntry] {
        try read("SELECT payload FROM activity_journal ORDER BY day DESC, revision DESC LIMIT 180")
    }

    func publish(_ proposed: ActivityJournalEntry, snapshot: ActivityOverview? = nil) throws -> ActivityJournalEntry {
        try exec("BEGIN IMMEDIATE")
        do {
            let previous: [ActivityJournalEntry] = try read("SELECT payload FROM activity_journal WHERE day=? ORDER BY revision DESC LIMIT 1", strings: [proposed.date])
            if let last = previous.first, last.snapshotDigest == proposed.snapshotDigest {
                try exec("COMMIT"); return last
            }
            let preceding: [ActivityJournalEntry] = try read("SELECT payload FROM activity_journal WHERE day<? ORDER BY day DESC, revision DESC LIMIT 1", strings: [proposed.date])
            var entry = proposed
            entry.revision = (previous.first?.revision ?? 0) + 1
            entry.id = entry.date + ":" + String(entry.revision)
            entry.previousID = preceding.first?.id
            entry.supersedesID = previous.first?.id
            // Keep unresolved follow-ups from the previous published snapshot
            // when its source disappears; absence is not a completion signal.
            if let prior = previous.first ?? preceding.first, let snapshot {
                let terminal = Set(snapshot.goals.filter { !$0.isOpen }.map(\.id))
                let current = Set(entry.continuingGoalIDs)
                let unobserved = prior.continuingGoalIDs.filter { !current.contains($0) && !terminal.contains($0) }
                if !unobserved.isEmpty {
                    entry.continuingGoalIDs.append(contentsOf: unobserved)
                    entry.markdown += "\n## Unresolved carry-forward\n\n"
                    entry.markdown += unobserved.map { "- \(ActivityJournalBuilder.escapedText($0)): no current state in this snapshot; completion has not been established." }.joined(separator: "\n") + "\n"
                }
            }
            entry.markdown += "\n## Report continuity\n\nRevision: \(entry.revision)."
            if let previousID = entry.previousID { entry.markdown += " Previous day report: \(previousID)." }
            if let supersedesID = entry.supersedesID { entry.markdown += " Updates snapshot \(supersedesID); the earlier snapshot is retained." }
            entry.markdown += "\n"
            try write("INSERT INTO activity_journal(id,day,revision,payload) VALUES(?,?,?,?)", strings: [entry.id, entry.date], numbers: [Double(entry.revision)], data: encoder.encode(entry))
            if let snapshot { try write("INSERT INTO activity_report_evidence(id,payload) VALUES(?,?)", strings: [entry.id], data: encoder.encode(snapshot)) }
            try exec("COMMIT")
            return entry
        } catch { try? exec("ROLLBACK"); throw error }
    }

    func reportEvidence(id: String) throws -> ActivityOverview? {
        try read("SELECT payload FROM activity_report_evidence WHERE id=?", strings: [id]).first
    }

    private func metadata<T: Decodable>(_ key: String) throws -> T? { try read("SELECT payload FROM activity_meta WHERE key=?", strings: [key]).first }
    /// ISO-8601 persistence has millisecond precision. Comparing an incoming
    /// sub-millisecond value with an already-rounded stored value can reject
    /// a newer observation. Equal serialized timestamps use last arrival.
    private func isOlder(_ incoming: Date, than stored: Date?) throws -> Bool {
        guard let stored else { return false }
        let normalized = try decoder.decode(Date.self, from: encoder.encode(incoming))
        return normalized < stored
    }
    private func setMetadata<T: Encodable>(_ key: String, _ value: T) throws {
        try write("INSERT INTO activity_meta(key,payload) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET payload=excluded.payload WHERE activity_meta.payload IS NOT excluded.payload", strings: [key], data: encoder.encode(value))
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func hasColumn(table: String, name: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let column = sqlite3_column_text(statement, 1), String(cString: column) == name { return true }
        }
        return false
    }
    private func prepare(_ sql: String, strings: [String], numbers: [Double] = [], data: Data? = nil) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        var index: Int32 = 1
        do {
            func checked(_ result: Int32) throws { guard result == SQLITE_OK else { throw failure() } }
            for string in strings {
                guard let size = Int32(exactly: string.utf8.count) else { throw BridgeError.configuration("Activity database: text value is too large") }
                try checked(sqlite3_bind_text(statement, index, string, size, transient)); index += 1
            }
            for number in numbers { try checked(sqlite3_bind_double(statement, index, number)); index += 1 }
            if let data {
                guard let size = Int32(exactly: data.count) else { throw BridgeError.configuration("Activity database: payload is too large") }
                try checked(data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, size, transient) })
            }
            return statement
        } catch { sqlite3_finalize(statement); throw error }
    }
    private func write(_ sql: String, strings: [String], numbers: [Double] = [], data: Data? = nil) throws {
        let statement = try prepare(sql, strings: strings, numbers: numbers, data: data)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
    }
    private func read<T: Decodable>(_ sql: String, strings: [String] = []) throws -> [T] {
        let statement = try prepare(sql, strings: strings)
        defer { sqlite3_finalize(statement) }
        var values: [T] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return values }
            guard code == SQLITE_ROW else { throw failure() }
            guard let bytes = sqlite3_column_blob(statement, 0) else {
                throw BridgeError.configuration("Activity database: a saved record has an empty payload.")
            }
            let count = Int(sqlite3_column_bytes(statement, 0))
            // Release each row's decoding temporaries before the next row.
            try autoreleasepool { values.append(try decoder.decode(T.self, from: Data(bytes: bytes, count: count))) }
        }
    }

    private struct RecoveryUndo: Codable {
        var original: Data
        var updated: Double
        var expectedDigest: String
        var addedIDs: [String]
    }

    // Preserve the bytes, including sentinel dates which need not round-trip
    // through Foundation's calendar, and fields from newer ledger versions.
    private func recoveryOriginal(_ id: String) throws -> (Data, Double) {
        let stmt = try prepare("SELECT payload,updated FROM activity_sessions WHERE id=?", strings: [id])
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw RecoveryFailure.stale }
        return (Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))), sqlite3_column_double(stmt, 1))
    }

    private func checkedRecoverySession(_ id: String, matching digest: String) throws -> ActivitySession {
        guard id.hasPrefix("antigravity:"), var row: ActivitySession = try read(
            "SELECT payload FROM activity_sessions WHERE id=?", strings: [id]).first,
              row.id == id, row.provider == .antigravity, row.goal == nil else { throw RecoveryFailure.stale }
        row.turns = try recoveryTurns(id)
        guard try AntigravityRecovery.fingerprint(row) == digest else { throw RecoveryFailure.stale }
        return row
    }

    private func saveRecoveryMetadata(_ session: ActivitySession) throws {
        var metadata = session
        metadata.turns = []
        try write("UPDATE activity_sessions SET updated=?2,payload=?3 WHERE id=?1", strings: [metadata.id],
                  numbers: [metadata.updatedAt.timeIntervalSince1970], data: encoder.encode(metadata))
    }

    private func appendRecovery(_ key: String, _ value: some Encodable) throws {
        // Kept in the same owner-only SQLite transaction as the additions.
        try write("INSERT INTO activity_meta(key,payload) VALUES(?,?)", strings: [key], data: encoder.encode(value))
    }

    func applyRecovery(plan: HistoryRecoveryPlan, edits: [RecoveryEdit]) throws -> HistoryRecoveryReceipt {
        sessionCache.removeAll() // Bulk rewrite: reload everything.
        try exec("BEGIN IMMEDIATE")
        defer { if let db, sqlite3_get_autocommit(db) == 0 { try? exec("ROLLBACK") } }
        let history = try recoveryReceipts()
        if let prior = history.first(where: { $0.planID == plan.id && $0.undoOf == nil }) {
            guard !history.contains(where: { $0.undoOf == prior.id }) else { throw RecoveryFailure.stale }
            return prior
        }
        let id = UUID().uuidString.lowercased()
        let receipt = HistoryRecoveryReceipt(schema: "history-recovery-receipt/1", id: id, planID: plan.id, date: Date(),
                                             undoOf: nil, changes: plan.eligible, counts: plan.additions)
        var snapshots: [RecoveryUndo] = []
        for edit in edits {
            try Task.checkCancellation()
            let old = try checkedRecoverySession(edit.before.id, matching: AntigravityRecovery.fingerprint(edit.before))
            let (original, updated) = try recoveryOriginal(old.id)
            var after = edit.after
            after.historyRecoveryID = id
            snapshots.append(.init(original: original, updated: updated, expectedDigest: try AntigravityRecovery.fingerprint(after),
                                   addedIDs: edit.additions.map(\.id)))
        }
        try appendRecovery("history-backup:" + id, snapshots)
        for (edit, snapshot) in zip(edits, snapshots) {
            var after = edit.after
            after.historyRecoveryID = id
            for turn in edit.additions {
                try Task.checkCancellation()
                try write("INSERT INTO activity_turns(session_id,id,event_time,payload) VALUES(?,?,?,?)",
                          strings: [after.id, turn.id], numbers: [(turn.completedAt ?? turn.startedAt ?? .distantPast).timeIntervalSince1970],
                          data: encoder.encode(turn))
            }
            try saveRecoveryMetadata(after)
            _ = try checkedRecoverySession(after.id, matching: snapshot.expectedDigest)
        }
        try appendRecovery("history-receipt:" + id, receipt)
        try Task.checkCancellation()
        try exec("COMMIT")
        return receipt
    }

    func undoRecovery(id: String) throws -> HistoryRecoveryReceipt {
        sessionCache.removeAll() // Also covers native undo, which deletes sessions.
        try exec("BEGIN IMMEDIATE")
        defer { if let db, sqlite3_get_autocommit(db) == 0 { try? exec("ROLLBACK") } }
        let receipts = try recoveryReceipts()
        if let reverted = receipts.first(where: { $0.undoOf == id }) { return reverted }
        if let original = receipts.first(where: { $0.id == id && $0.undoOf == nil && $0.native != nil }) {
            return try undoNative(original)
        }
        guard let original = receipts.first(where: { $0.id == id && $0.undoOf == nil }),
              let backups: [RecoveryUndo] = try metadata("history-backup:" + id),
              backups.count == original.changes.count else { throw RecoveryFailure.invalid }
        for snapshot in backups {
            try Task.checkCancellation()
            var prior = try decoder.decode(ActivitySession.self, from: snapshot.original)
            var current = try checkedRecoverySession(prior.id, matching: snapshot.expectedDigest)
            guard current.historyRecoveryID == id,
                  let item = original.changes.first(where: { $0.id == current.id }),
                  snapshot.addedIDs.count == item.additions.turns else { throw RecoveryFailure.conflict }
            let remove = Set(snapshot.addedIDs)
            current.turns.removeAll { remove.contains($0.id) }
            prior.turns = current.turns
            guard try AntigravityRecovery.fingerprint(prior) == item.ledgerDigest else { throw RecoveryFailure.conflict }
            for turn in remove {
                try write("DELETE FROM activity_turns WHERE session_id=? AND id=?", strings: [current.id, turn])
            }
            try write("UPDATE activity_sessions SET updated=?2,payload=?3 WHERE id=?1", strings: [prior.id],
                      numbers: [snapshot.updated], data: snapshot.original)
            _ = try checkedRecoverySession(prior.id, matching: item.ledgerDigest)
        }
        let receipt = HistoryRecoveryReceipt(schema: original.schema, id: UUID().uuidString.lowercased(),
            planID: original.planID, date: Date(), undoOf: id, changes: original.changes, counts: original.counts)
        try appendRecovery("history-receipt:" + receipt.id, receipt)
        try Task.checkCancellation()
        try exec("COMMIT")
        return receipt
    }

    private func failure() -> BridgeError { .configuration("Activity database: " + (db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed")) }
}

// MARK: Native recovery

extension ActivityDatabase {
    private struct NativeUndo: Codable {
        struct Row: Codable {
            let session: String
            let turn: String
            let before: Data?
            let afterHash: String
            let eventTime: Double
        }
        var created = [String: String]()
        var rows = [Row]()
    }

    private func nativeTurn(_ session: String, _ turn: String) throws -> (Data, Double)? {
        let stmt = try prepare("SELECT payload,event_time FROM activity_turns WHERE session_id=? AND id=?", strings: [session, turn])
        defer { sqlite3_finalize(stmt) }
        let step = sqlite3_step(stmt)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw failure() }
        return (Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))), sqlite3_column_double(stmt, 1))
    }

    /// Read the covering key index under the write lock. A simultaneous
    /// refresh can claim a native ID in a different folder after the scan.
    private func nativeOwners(_ provider: NativeHistoryAudit.Provider) throws -> [String:Int] {
        let stmt = try prepare("SELECT session_id,id FROM activity_turns WHERE session_id LIKE ?", strings: [provider.rawValue + ":%"])
        defer { sqlite3_finalize(stmt) }
        var owners = [String: Int]()
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { return owners }
            guard code == SQLITE_ROW, let s = sqlite3_column_text(stmt, 0), let t = sqlite3_column_text(stmt, 1) else { throw failure() }
            let id = String(cString: t)
            let prefix = provider == .codex ? "codex:turn:" : String(cString: s) + ":claude-request:"
            if id.hasPrefix(prefix) { owners[String(id.dropFirst(prefix.count)), default: 0] += 1 }
        }
    }

    private func nativePayload(_ row: AuditObservation, review: NativeHistoryReview,
                               previous: Data?) throws -> Data {
        let provider = review.report.provider
        let id = row.key.turnID(provider)
        if let old = review.saved[row.key] {
            guard provider == .codex, let previous else { throw RecoveryFailure.stale }
            var existing = try decoder.decode(ActivityTurn.self, from: previous)
            // Match the savedTokenOverview projection, not a payload with
            // missing artifacts. Patch only the proven empty fields in the raw record.
            existing.skills = nil; existing.categories = [:]; existing.artifacts = []
            guard existing == old, existing.id == id,
                  var object = try JSONSerialization.jsonObject(with: previous) as? [String: Any] else { throw RecoveryFailure.stale }
            if let count = row.tools {
                guard old.toolCount == nil, count > 0 else { throw RecoveryFailure.conflict }
                object["toolCount"] = count
            }
            if let model = row.model {
                guard old.model == nil, old.modelSteps == nil, old.usage == TokenUsage(), old.usageIsPartial != true,
                      let steps = row.steps, !steps.isEmpty else { throw RecoveryFailure.conflict }
                object["usage"] = try JSONSerialization.jsonObject(with: encoder.encode(row.usage))
                object["modelSteps"] = try JSONSerialization.jsonObject(with: encoder.encode(steps))
                object["modelStepsComplete"] = true
                object["usageIsPartial"] = false
                object["model"] = model
            }
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        guard previous == nil, row.usage.total != nil, row.model != nil else { throw RecoveryFailure.stale }
        let turn = ActivityTurn(id: id, startedAt: row.at, completedAt: provider == .codex ? row.end : nil,
                                status: provider == .codex ? "completed" : "observed",
                                toolCount: row.tools, model: row.model, usage: row.usage,
                                modelSteps: row.steps, modelStepsComplete: row.steps == nil ? nil : true)
        return try encoder.encode(turn)
    }

    func applyNative(_ plan: NativeRecoveryPlan, review: NativeHistoryReview) throws -> HistoryRecoveryReceipt {
        let audit = review.report
        let provider = audit.provider
        let id = UUID().uuidString.lowercased()
        var backup = NativeUndo()
        var writes = [Data]()
        let ordered = review.sortedProposals
        // Decode and encode large turns before taking the SQLite writer lock.
        for row in ordered {
            try Task.checkCancellation()
            let sid = row.key.sessionID(provider), tid = row.key.turnID(provider)
            let old = review.saved[row.key] == nil ? nil : try nativeTurn(sid, tid)
            let bytes = try autoreleasepool { try nativePayload(row, review: review, previous: old?.0) }
            guard let time = old?.1 ?? (provider == .codex ? row.end : row.at)?.timeIntervalSince1970 else { throw RecoveryFailure.invalid }
            writes.append(bytes)
            backup.rows.append(.init(session: sid, turn: tid, before: old?.0, afterHash: TraceCrypto.digest(bytes), eventTime: time))
        }

        var newSessions = [ActivitySession]()
        let groups = Dictionary(grouping: ordered, by: { $0.key.session })
        for (key, rows) in groups where !review.sessions.contains(key) {
            guard let start = rows.compactMap(\.at).min(), let end = rows.compactMap(\.end).max(),
                  let first = rows.first else { throw RecoveryFailure.invalid }
            let sid = first.key.sessionID(provider)
            let parent = key.firstIndex(of: "/").map { "claude:" + key[..<$0] }
            var session = ActivitySession(id: sid, provider: provider == .codex ? .codex : .claude, nativeID: key,
                title: "Recovered \(provider.label) · \(key.suffix(8))", createdAt: start, updatedAt: end,
                observedAt: audit.asOf, runtimeState: "unknown", parentSessionID: parent,
                models: Set(rows.compactMap(\.model)).sorted(), source: "native-history-recovery/1",
                warnings: ["Recovered observations only. Transcript and project coverage may be partial."])
            session.historyRecoveryID = id
            backup.created[sid] = TraceCrypto.digest(try encoder.encode(session))
            newSessions.append(session)
        }
        guard backup.created.count == audit.newSessions else { throw RecoveryFailure.invalid }
        let undo = try encoder.encode(backup)
        try review.verifySources()
        sessionCache.removeAll() // Bulk rewrite: reload everything.
        try exec("BEGIN IMMEDIATE")
        defer { if let db, sqlite3_get_autocommit(db) == 0 { try? exec("ROLLBACK") } }
        let receipts = try recoveryReceipts()
        if let prior = receipts.first(where: { $0.planID == plan.id && $0.undoOf == nil }) {
            guard !receipts.contains(where: { $0.undoOf == prior.id }) else { throw RecoveryFailure.stale }
            return prior
        }
        let owners = try nativeOwners(provider)
        for row in ordered {
            guard owners[row.key.row, default: 0] == (review.saved[row.key] == nil ? 0 : 1) else { throw RecoveryFailure.stale }
        }
        for session in newSessions {
            try write("INSERT INTO activity_sessions(id,updated,payload) VALUES(?,?,?)", strings: [session.id],
                      numbers: [session.updatedAt.timeIntervalSince1970], data: encoder.encode(session))
        }
        for key in groups.keys {
            let sid = provider.rawValue + ":" + key
            let session: ActivitySession? = try read("SELECT payload FROM activity_sessions WHERE id=?", strings: [sid]).first
            guard session?.nativeID == key, session?.provider.rawValue == provider.rawValue, session?.id == sid else { throw RecoveryFailure.stale }
            if let slash = key.firstIndex(of: "/") {
                let parent = "claude:" + key[..<slash]
                _ = try recoveryOriginal(parent)
                guard session?.parentSessionID == parent else { throw RecoveryFailure.conflict }
            }
        }

        try write("INSERT INTO activity_meta(key,payload) VALUES(?,?)", strings: ["native-backup:" + id], data: undo)
        for (row, payload) in zip(backup.rows, writes) {
            try Task.checkCancellation()
            if let prior = row.before {
                guard let current = try nativeTurn(row.session, row.turn), current.0 == prior, current.1 == row.eventTime else {
                    throw RecoveryFailure.stale
                }
                try write("UPDATE activity_turns SET payload=?3 WHERE session_id=?1 AND id=?2",
                          strings: [row.session, row.turn], data: payload)
            } else {
                try write("INSERT INTO activity_turns(session_id,id,event_time,payload) VALUES(?,?,?,?)",
                          strings: [row.session, row.turn], numbers: [row.eventTime], data: payload)
            }
            try write("INSERT INTO activity_recovery_rows(session_id,turn_id,receipt) VALUES(?,?,?)",
                      strings: [row.session, row.turn, id])
            guard try nativeTurn(row.session, row.turn)?.0 == payload else { throw RecoveryFailure.conflict }
        }
        var counts = HistoryRecoveryPlan.Counts()
        counts.turns = ordered.count
        counts.responses = audit.provider == .claude ? audit.proposed : ordered.reduce(0) { $0 + ($1.steps?.count ?? 0) }
        counts.requests = audit.tools
        let receipt = HistoryRecoveryReceipt(schema: "native-recovery-receipt/1", id: id, planID: plan.id, date: try receiptDate(),
            undoOf: nil, changes: [], counts: counts, native: plan.audit)
        try appendRecovery("history-receipt:" + id, receipt)
        try review.verifySources()
        try Task.checkCancellation()
        try exec("COMMIT")
        return receipt
    }

    // Called inside undoRecovery's transaction. New turns in existing sessions
    // survive. A changed row, or a new dependent of a created session, blocks undo.
    private func undoNative(_ original: HistoryRecoveryReceipt) throws -> HistoryRecoveryReceipt {
        guard let audit = original.native,
              let backup: NativeUndo = try metadata("native-backup:" + original.id),
              backup.created.count == audit.newSessions, backup.rows.count == original.counts.turns else {
            throw RecoveryFailure.invalid
        }
        let provider = audit.provider.rawValue + ":"
        let sessions: [ActivitySession] = try read("SELECT payload FROM activity_sessions WHERE id LIKE ?", strings: [provider + "%"])
        for session in sessions {
            if let expected = backup.created[session.id] {
                let (raw, updated) = try recoveryOriginal(session.id)
                guard TraceCrypto.digest(raw) == expected, session.historyRecoveryID == original.id,
                      abs(session.updatedAt.timeIntervalSince1970 - updated) < 0.001 else { throw RecoveryFailure.stale }
            } else if let parent = session.parentSessionID, backup.created[parent] != nil {
                throw RecoveryFailure.stale
            }
        }
        for row in backup.rows {
            try Task.checkCancellation()
            guard row.session.hasPrefix(provider), let current = try nativeTurn(row.session, row.turn),
                  TraceCrypto.digest(current.0) == row.afterHash, current.1 == row.eventTime else { throw RecoveryFailure.stale }
            try write("DELETE FROM activity_recovery_rows WHERE session_id=? AND turn_id=? AND receipt=?",
                      strings: [row.session, row.turn, original.id])
            guard sqlite3_changes(db) == 1 else { throw RecoveryFailure.stale }
            if let bytes = row.before {
                let prior = try decoder.decode(ActivityTurn.self, from: bytes)
                guard audit.provider == .codex, prior.id == row.turn else { throw RecoveryFailure.conflict }
                try write("UPDATE activity_turns SET payload=?3 WHERE session_id=?1 AND id=?2",
                          strings: [row.session, row.turn], data: bytes)
            } else {
                try write("DELETE FROM activity_turns WHERE session_id=? AND id=?", strings: [row.session, row.turn])
            }
        }

        for sid in backup.created.keys {
            guard sid.hasPrefix(provider) else { throw RecoveryFailure.conflict }
            try write("""
                DELETE FROM activity_sessions WHERE id=?1 AND NOT EXISTS
                (SELECT 1 FROM activity_turns WHERE session_id=?1) AND NOT EXISTS
                (SELECT 1 FROM activity_goals WHERE session_id=?1)
                """, strings: [sid])
            guard sqlite3_changes(db) == 1 else { throw RecoveryFailure.stale }
        }
        let receipt = HistoryRecoveryReceipt(schema: original.schema, id: UUID().uuidString.lowercased(),
            planID: original.planID, date: try receiptDate(), undoOf: original.id, changes: [], counts: original.counts, native: audit)
        try appendRecovery("history-receipt:" + receipt.id, receipt)
        try Task.checkCancellation()
        try exec("COMMIT")
        return receipt
    }

    private func receiptDate() throws -> Date {
        // Return the same precision that a subsequent receipt read will see.
        try decoder.decode(Date.self, from: encoder.encode(Date()))
    }
}
