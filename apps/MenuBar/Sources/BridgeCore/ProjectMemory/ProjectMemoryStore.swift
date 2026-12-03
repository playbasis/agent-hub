import Foundation
import SQLite3
import Darwin
import CryptoKit

/// A local, append-only register. It never reads project files or promotes an
/// observation to authority; adapters must perform those checks before import.
/// Filesystem boundary: the canonical parent must be private and controlled by
/// the current user. SQLite reopens by pathname, not through our descriptor;
/// this does not defend against a malicious process running as that same user
/// concurrently replacing names in the directory. Use a trusted private parent.
public final class ProjectMemoryStore {
    public struct Evidence: Codable, Equatable {
        /// SHA-256 of the underlying evidence bytes, not a transcript quotation.
        public var digest: String
        public var locator: String
        public var kind: String
        public init(digest: String, locator: String, kind: String) {
            self.digest = digest; self.locator = locator; self.kind = kind
        }
    }

    public struct Assumption: Codable, Equatable {
        public var id: String
        public var project: String
        public var key: String
        public var version: Int
        public var valueType: String
        public var value: String
        public var scope: String
        public var owner: String
        public var evidenceRequirement: String
        public var evidenceDigest: String
        public var sourceLocator: String
        public var recheckCondition: String
        /// Calendar days, with an exclusive end. No timezone is invented.
        public var validFrom: String
        public var validUntil: String?
        /// Output of first ingestion; input is ignored in favor of the store clock.
        public var learnedAt: Date
        /// A space-separated list from the store's fixed non-sensitive vocabulary.
        public var redactedSearchText: String

        public init(id: String, project: String, key: String, version: Int, valueType: String, value: String,
                    scope: String, owner: String, evidenceRequirement: String, evidenceDigest: String,
                    sourceLocator: String, recheckCondition: String, validFrom: String, validUntil: String? = nil,
                    learnedAt: Date, redactedSearchText: String) {
            self.id = id; self.project = project; self.key = key; self.version = version
            self.valueType = valueType; self.value = value; self.scope = scope; self.owner = owner
            self.evidenceRequirement = evidenceRequirement; self.evidenceDigest = evidenceDigest
            self.sourceLocator = sourceLocator; self.recheckCondition = recheckCondition
            self.validFrom = validFrom; self.validUntil = validUntil; self.learnedAt = learnedAt
            self.redactedSearchText = redactedSearchText
        }
    }

    public struct SeedDependency: Codable, Equatable {
        public var project: String
        public var decisionKey: String
        public var assumptionKey: String
        public init(project: String, decisionKey: String, assumptionKey: String) {
            self.project = project; self.decisionKey = decisionKey; self.assumptionKey = assumptionKey
        }
    }

    public struct SeedBatch: Codable, Equatable {
        public var id: String
        public var evidence: [Evidence]
        public var assumptions: [Assumption]
        public var dependencies: [SeedDependency]
        public init(id: String, evidence: [Evidence], assumptions: [Assumption], dependencies: [SeedDependency]) {
            self.id = id; self.evidence = evidence; self.assumptions = assumptions; self.dependencies = dependencies
        }
    }

    public struct DependencySnapshot: Equatable {
        public var known: [String]
        /// Pre-v3 links have no reliable insertion date; they are never
        /// presented as known at a historical cutoff.
        public var unknown: [String]
    }

    /// An immutable normalized evaluator input backed by retained evidence.
    /// `contentDigest` is the evaluator's exact target fingerprint component.
    public struct IssueTarget: Codable, Equatable {
        public let id: String, project: String, decisionKey: String, contentDigest: String, sourceDigest: String
        public init(id: String, project: String, decisionKey: String, contentDigest: String, sourceDigest: String) {
            self.id = id; self.project = project; self.decisionKey = decisionKey; self.contentDigest = contentDigest; self.sourceDigest = sourceDigest
        }
    }
    public struct StoredIssueTarget: Codable, Equatable {
        public let target: IssueTarget
        public let learnedAt: Date
    }
    public struct IssueResolution: Codable, Equatable {
        /// A reopen permanently revokes its named resolution from validFrom;
        /// it cannot have validUntil. A new resolve is a separate event.
        public enum Action: String, Codable, Sendable { case resolve, reopen }
        public let id: String, project: String, decisionKey: String, kind: String, issueFingerprint: String
        public let targetIDs: [String]
        public let action: Action
        public let reopensEventID: String?
        public let ownerPrincipal: String, ownerEvidenceDigest: String
        public let validFrom: String, validUntil: String?
        public init(id: String, project: String, decisionKey: String, kind: String, issueFingerprint: String, targetIDs: [String], action: Action, reopensEventID: String? = nil, ownerPrincipal: String, ownerEvidenceDigest: String, validFrom: String, validUntil: String? = nil) {
            self.id = id; self.project = project; self.decisionKey = decisionKey; self.kind = kind; self.issueFingerprint = issueFingerprint
            self.targetIDs = targetIDs.sorted(); self.action = action; self.reopensEventID = reopensEventID
            self.ownerPrincipal = ownerPrincipal; self.ownerEvidenceDigest = ownerEvidenceDigest; self.validFrom = validFrom; self.validUntil = validUntil
        }
    }
    public struct StoredIssueResolution: Codable, Equatable {
        public let event: IssueResolution
        public let learnedAt: Date
    }

    struct ResolutionRecord {
        let stored: StoredIssueResolution
        let owner: Evidence
        let targets: [StoredIssueTarget]
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case invalidInput, incompatibleDatabase, migrationRequired, conflictingIdentity, clockRegression, searchUnavailable, readLimit, database(String)
        public var errorDescription: String? {
            switch self {
            case .migrationRequired: return "Project Memory requires an explicit controlled migration. Back up the database and upgrade older readers first."
            case .invalidInput: return "Project Memory rejected an invalid or unverified input."
            case .incompatibleDatabase: return "This is not a compatible Project Memory database."
            case .conflictingIdentity: return "A Project Memory identity already has different content."
            case .clockRegression: return "Project Memory could not establish a later ingestion time."
            case .searchUnavailable: return "Project Memory search is unavailable."
            case .readLimit: return "Project Memory history exceeds safe read limits."
            case .database: return "Project Memory database operation failed."
            }
        }
    }
    public struct LookupResult: Equatable {
        public enum Validity: Equatable { case established, conflictingClosures([String]) }
        public var assumption: Assumption
        public var validity: Validity
    }
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let clock: () -> Date
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    // Numeric dates avoid losing sub-millisecond precision on re-import.
    private let encoder: JSONEncoder = {
        let value = JSONEncoder(); value.outputFormatting = [.sortedKeys]; value.dateEncodingStrategy = .secondsSince1970; return value
    }()
    private let decoder: JSONDecoder = {
        let value = JSONDecoder(); value.dateDecodingStrategy = .secondsSince1970; return value
    }()
    private var searchState = false
    public var searchAvailable: Bool { lock.lock(); defer { lock.unlock() }; return searchState }
    // Distinguishes this file from the independently versioned activity database.
    private static let applicationID: Int64 = 0x504D454D

    /// Existing v1–v3 files are never migrated unless the caller explicitly
    /// opts in. Back up the database and stop older Hub processes first: the
    /// installed v3 reader cannot read v4 until it is upgraded.
    public convenience init(url: URL, migrateExisting: Bool = false) throws { try self.init(url: url, clock: Date.init, migrateExisting: migrateExisting) }

    /// Internal for deterministic tests only; production always uses wall time.
    init(url: URL, clock: @escaping () -> Date, migrateExisting: Bool = false) throws {
        self.clock = clock
        // Do not use standardizedFileURL: for existing directories on macOS
        // it may rewrite /private/var to the symlink /var.
        let parent = url.deletingLastPathComponent()
        // Foundation may preserve system aliases such as /var on macOS;
        // SQLite's NOFOLLOW rejects those. Compare against POSIX realpath so
        // our validation and SQLite agree on every parent path component.
        guard let resolvedParent = realpath(parent.path, nil) else { throw Failure.invalidInput }
        defer { free(resolvedParent) }
        guard parent.path == String(cString: resolvedParent) else { throw Failure.invalidInput }
        let directoryFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directoryFD >= 0 else { throw Failure.invalidInput }
        defer { close(directoryFD) }
        var directoryInfo = stat()
        guard fstat(directoryFD, &directoryInfo) == 0, directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o077 == 0 else { throw Failure.invalidInput }
        let name = url.lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw Failure.invalidInput }
        let createdFD = migrateExisting ? -1 : openat(directoryFD, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, 0o600)
        let isNew = createdFD >= 0
        guard isNew || migrateExisting || errno == EEXIST else { throw Failure.invalidInput }
        let fd = isNew ? createdFD : openat(directoryFD, name, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.invalidInput }
        defer { close(fd) }
        var openedInfo = stat()
        guard fstat(fd, &openedInfo) == 0, openedInfo.st_mode & S_IFMT == S_IFREG, openedInfo.st_uid == getuid(), openedInfo.st_nlink == 1 else { throw Failure.invalidInput }
        // A failed migration must not silently change any existing mode bit,
        // including owner execute or special bits that fchmod would remove.
        if migrateExisting && openedInfo.st_mode & 0o7777 != 0o600 { throw Failure.invalidInput }
        // SQLITE_OPEN_NOFOLLOW (0x01000000) prevents SQLite following the final component.
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | 0x01000000, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
            if let db { sqlite3_close(db) }; db = nil
            throw Failure.database(message)
        }
        do {
            var pathInfo = stat()
            guard lstat(url.path, &pathInfo) == 0, pathInfo.st_ino == openedInfo.st_ino, pathInfo.st_dev == openedInfo.st_dev else { throw Failure.invalidInput }
            sqlite3_busy_timeout(db, 3_000)
            try execute("PRAGMA foreign_keys=ON")
            try execute("BEGIN IMMEDIATE")
            let appID = try scalar("PRAGMA application_id")
            let version = try scalar("PRAGMA user_version")
            if isNew {
                guard appID == 0, version == 0, try scalar("SELECT count(*) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'") == 0 else { throw Failure.incompatibleDatabase }
            } else {
                guard appID == Self.applicationID, (1...4).contains(version) else { throw Failure.incompatibleDatabase }
                if version < 4 && !migrateExisting { throw Failure.migrationRequired }
            }
            if version == 1 {
                guard try strings("SELECT search_text FROM assumptions", []).allSatisfy(Self.safeSearchText) else { throw Failure.incompatibleDatabase }
            }
            // Only a recognized database is chmodded, before any schema writes.
            guard fchmod(fd, 0o600) == 0 else { throw Failure.invalidInput }
            if appID == 0 && version == 0 {
                try execute("PRAGMA application_id=1347241293")
                try execute("CREATE TABLE evidence (digest TEXT PRIMARY KEY, payload BLOB NOT NULL)")
                try execute("CREATE TABLE assumptions (id TEXT PRIMARY KEY, project TEXT NOT NULL, key TEXT NOT NULL, version INTEGER NOT NULL, valid_from TEXT NOT NULL, valid_until TEXT, learned_at REAL NOT NULL, evidence_digest TEXT NOT NULL REFERENCES evidence(digest), search_text TEXT NOT NULL, payload BLOB NOT NULL, UNIQUE(project,key,version))")
                try execute("CREATE INDEX assumption_lookup ON assumptions(project,key,valid_from,learned_at)")
                try execute("CREATE TABLE dependencies (project TEXT NOT NULL, decision_key TEXT NOT NULL, assumption_key TEXT NOT NULL, learned_at REAL, PRIMARY KEY(project,decision_key,assumption_key))")
                try execute("CREATE TABLE closures (id TEXT PRIMARY KEY, assumption_id TEXT NOT NULL REFERENCES assumptions(id), valid_until TEXT NOT NULL, learned_at REAL NOT NULL, evidence_digest TEXT NOT NULL REFERENCES evidence(digest))")
                try execute("CREATE TABLE seed_batches (id TEXT PRIMARY KEY, intent_digest TEXT NOT NULL, learned_at REAL NOT NULL)")
            } else if appID == Self.applicationID && (version == 1 || version == 2) {
                if version == 1 {
                    try execute("CREATE TABLE closures (id TEXT PRIMARY KEY, assumption_id TEXT NOT NULL REFERENCES assumptions(id), valid_until TEXT NOT NULL, learned_at REAL NOT NULL, evidence_digest TEXT NOT NULL REFERENCES evidence(digest))")
                }
                try execute("ALTER TABLE dependencies ADD COLUMN learned_at REAL")
                try execute("CREATE TABLE seed_batches (id TEXT PRIMARY KEY, intent_digest TEXT NOT NULL, learned_at REAL NOT NULL)")
            }
            if isNew || version < 4 {
                try execute("CREATE TABLE issue_targets (id TEXT PRIMARY KEY, content_digest TEXT NOT NULL, source_digest TEXT NOT NULL REFERENCES evidence(digest), learned_at REAL NOT NULL, payload BLOB NOT NULL)")
                try execute("CREATE TABLE issue_resolution_events (id TEXT PRIMARY KEY, project TEXT NOT NULL, decision_key TEXT NOT NULL, action TEXT NOT NULL, reopens TEXT REFERENCES issue_resolution_events(id), fingerprint TEXT NOT NULL, owner_evidence_digest TEXT NOT NULL REFERENCES evidence(digest), valid_from TEXT NOT NULL, valid_until TEXT, learned_at REAL NOT NULL, payload BLOB NOT NULL)")
                try execute("CREATE TABLE issue_resolution_targets (event_id TEXT NOT NULL REFERENCES issue_resolution_events(id), target_id TEXT NOT NULL REFERENCES issue_targets(id), PRIMARY KEY(event_id,target_id))")
                try execute("CREATE INDEX issue_resolution_scope ON issue_resolution_events(project,decision_key,learned_at)")
                try execute("PRAGMA user_version=4")
            }
            try execute("COMMIT")
            // FTS is an optional, rebuildable index, never the source of truth.
            try? prepareSearch()
        } catch {
            try? execute("ROLLBACK")
            if let db { sqlite3_close(db) }; db = nil
            throw error
        }
    }
    deinit { if let db { sqlite3_close(db) } }

    private func prepareSearch() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS assumption_search USING fts5(id UNINDEXED, text)")
            // Rebuild if a previous run lacked FTS or failed while indexing.
            try execute("DELETE FROM assumption_search")
            try execute("INSERT INTO assumption_search(id,text) SELECT id,search_text FROM assumptions")
            try execute("COMMIT")
            searchState = true
        } catch { try? execute("ROLLBACK"); searchState = false; throw error }
    }

    /// Reimporting identical evidence is a no-op; conflicting metadata never
    /// silently overwrites a previously recorded identity.
    public func importEvidence(_ evidence: Evidence) throws {
        lock.lock(); defer { lock.unlock() }
        guard evidence.digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              !evidence.locator.isEmpty, !evidence.kind.isEmpty else { throw Failure.invalidInput }
        try execute("BEGIN IMMEDIATE")
        do {
            let existing: [Evidence] = try read("SELECT payload FROM evidence WHERE digest=?", [evidence.digest])
            if let old = existing.first {
                guard old == evidence else { throw Failure.conflictingIdentity }
            } else {
                try run("INSERT INTO evidence(digest,payload) VALUES(?,?)", [evidence.digest], data: encoder.encode(evidence))
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// The verifier must independently confirm the exact approved source and
    /// digest. It is called twice, outside SQLite's write transaction; this
    /// records what was checked, not a guarantee that a source cannot change
    /// later or during an untrusted same-user race.
    @discardableResult
    public func seed(_ batch: SeedBatch, verify: (Evidence) throws -> Bool) throws -> Date {
        guard !batch.id.isEmpty, !batch.evidence.isEmpty, !batch.assumptions.isEmpty,
              batch.evidence.count <= 1_000, batch.assumptions.count <= 1_000, batch.dependencies.count <= 5_000,
              batch.evidence.allSatisfy({ $0.digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil && !$0.locator.isEmpty && !$0.kind.isEmpty }),
              Set(batch.evidence.map(\.digest)).count == batch.evidence.count,
              batch.assumptions.allSatisfy(Self.validAssumption),
              batch.assumptions.allSatisfy({ record in batch.evidence.contains { $0.digest == record.evidenceDigest && $0.locator == record.sourceLocator } }),
              batch.dependencies.allSatisfy({ !$0.project.isEmpty && !$0.decisionKey.isEmpty && !$0.assumptionKey.isEmpty })
        else { throw Failure.invalidInput }
        for evidence in batch.evidence { guard try verify(evidence) else { throw Failure.invalidInput } }
        for evidence in batch.evidence { guard try verify(evidence) else { throw Failure.invalidInput } }
        lock.lock(); defer { lock.unlock() }
        var normalized = batch
        for index in normalized.assumptions.indices { normalized.assumptions[index].learnedAt = Date(timeIntervalSince1970: 0) }
        let intent = try encoder.encode(normalized)
        let fingerprint = SHA256.hash(data: intent).map { String(format: "%02x", $0) }.joined()
        try execute("BEGIN IMMEDIATE")
        do {
            let previous = try statement("SELECT intent_digest, learned_at FROM seed_batches WHERE id=?", [batch.id])
            let code = sqlite3_step(previous)
            if code == SQLITE_ROW {
                let digest = sqlite3_column_text(previous, 0).map { String(cString: $0) }
                let accepted = Date(timeIntervalSince1970: sqlite3_column_double(previous, 1))
                sqlite3_finalize(previous)
                guard digest == fingerprint else { throw Failure.conflictingIdentity }
                try execute("COMMIT")
                return accepted
            }
            sqlite3_finalize(previous)
            guard code == SQLITE_DONE else { throw error() }
            let accepted = try ingestionTime()
            for evidence in batch.evidence {
                let prior: [Evidence] = try read("SELECT payload FROM evidence WHERE digest=?", [evidence.digest])
                if let old = prior.first { guard old == evidence else { throw Failure.conflictingIdentity } }
                else { try run("INSERT INTO evidence(digest,payload) VALUES(?,?)", [evidence.digest], data: encoder.encode(evidence)) }
            }
            for record in batch.assumptions {
                let prior: [Assumption] = try read("SELECT payload FROM assumptions WHERE id=? OR (project=? AND key=? AND version=?)", [record.id, record.project, record.key, String(record.version)])
                if !prior.isEmpty {
                    var candidate = record
                    if let old = prior.first { candidate.learnedAt = old.learnedAt }
                    guard prior.count == 1 && prior[0] == candidate else { throw Failure.conflictingIdentity }
                } else {
                    var value = record; value.learnedAt = accepted
                    try run("INSERT INTO assumptions(id,project,key,version,valid_from,valid_until,learned_at,evidence_digest,search_text,payload) VALUES(?,?,?,?,?,?,?,?,?,?)", [value.id, value.project, value.key, String(value.version), value.validFrom, value.validUntil, String(accepted.timeIntervalSince1970), value.evidenceDigest, value.redactedSearchText], data: encoder.encode(value))
                }
            }
            for link in batch.dependencies {
                let exists = try strings("SELECT id FROM assumptions WHERE project=? AND key=? LIMIT 1", [link.project, link.assumptionKey])
                guard !exists.isEmpty else { throw Failure.invalidInput }
                try run("INSERT OR IGNORE INTO dependencies(project,decision_key,assumption_key,learned_at) VALUES(?,?,?,?)", [link.project, link.decisionKey, link.assumptionKey, String(accepted.timeIntervalSince1970)])
            }
            try run("INSERT INTO seed_batches(id,intent_digest,learned_at) VALUES(?,?,?)", [batch.id, fingerprint, String(accepted.timeIntervalSince1970)])
            try execute("COMMIT")
            return accepted
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func append(_ record: Assumption) throws {
        lock.lock(); defer { lock.unlock() }
        guard Self.validAssumption(record) else { throw Failure.invalidInput }
        try execute("BEGIN IMMEDIATE")
        do {
            let prior: [Assumption] = try read("SELECT payload FROM assumptions WHERE id=? OR (project=? AND key=? AND version=?)", [record.id, record.project, record.key, String(record.version)])
            if !prior.isEmpty {
                var candidate = record
                if let old = prior.first { candidate.learnedAt = old.learnedAt }
                guard prior.count == 1 && prior[0] == candidate else { throw Failure.conflictingIdentity }
            } else {
                var accepted = record
                accepted.learnedAt = try ingestionTime()
                try run("INSERT INTO assumptions(id,project,key,version,valid_from,valid_until,learned_at,evidence_digest,search_text,payload) VALUES(?,?,?,?,?,?,?,?,?,?)", [accepted.id, accepted.project, accepted.key, String(accepted.version), accepted.validFrom, accepted.validUntil, String(accepted.learnedAt.timeIntervalSince1970), accepted.evidenceDigest, accepted.redactedSearchText], data: encoder.encode(accepted))
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Returns all applicable versions, including incompatible overlaps. No
    /// newest-file-wins rule is applied. knownAt is independent of validAt.
    public func lookup(project: String, key: String, validAt: String, knownAt: Date) throws -> [LookupResult] {
        lock.lock(); defer { lock.unlock() }
        guard Self.validDay(validAt), knownAt.timeIntervalSince1970.isFinite else { throw Failure.invalidInput }
        try execute("BEGIN")
        do {
            let rows: [Assumption] = try read("SELECT payload FROM assumptions WHERE project=? AND key=? AND valid_from<=? AND (valid_until IS NULL OR valid_until>?) AND learned_at<=? ORDER BY version,id", [project, key, validAt, validAt, String(knownAt.timeIntervalSince1970)])
            let result: [LookupResult] = try rows.compactMap { row in
                let ends = try strings("SELECT DISTINCT valid_until FROM closures WHERE assumption_id=? AND learned_at<=?", [row.id, String(knownAt.timeIntervalSince1970)])
                if ends.count > 1 { return LookupResult(assumption: row, validity: .conflictingClosures(ends.sorted())) }
                if let end = ends.first, validAt >= end { return nil }
                return LookupResult(assumption: row, validity: .established)
            }
            try execute("COMMIT")
            return result
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func addDependency(project: String, decisionKey: String, assumptionKey: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard !project.isEmpty, !decisionKey.isEmpty, !assumptionKey.isEmpty else { throw Failure.invalidInput }
        try execute("BEGIN IMMEDIATE")
        do {
            let existing = try strings("SELECT assumption_key FROM dependencies WHERE project=? AND decision_key=? AND assumption_key=?", [project, decisionKey, assumptionKey])
            if existing.isEmpty {
                let time = try ingestionTime()
                try run("INSERT INTO dependencies(project,decision_key,assumption_key,learned_at) VALUES(?,?,?,?)", [project, decisionKey, assumptionKey, String(time.timeIntervalSince1970)])
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func dependencies(project: String, decisionKey: String) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        return try strings("SELECT assumption_key FROM dependencies WHERE project=? AND decision_key=? ORDER BY assumption_key", [project, decisionKey])
    }

    public func dependencies(project: String, decisionKey: String, knownAt: Date) throws -> DependencySnapshot {
        lock.lock(); defer { lock.unlock() }
        guard !project.isEmpty, !decisionKey.isEmpty, knownAt.timeIntervalSince1970.isFinite else { throw Failure.invalidInput }
        try execute("BEGIN")
        do {
            let known = try strings("SELECT assumption_key FROM dependencies WHERE project=? AND decision_key=? AND learned_at IS NOT NULL AND learned_at<=? ORDER BY assumption_key", [project, decisionKey, String(knownAt.timeIntervalSince1970)])
            let unknown = try strings("SELECT assumption_key FROM dependencies WHERE project=? AND decision_key=? AND learned_at IS NULL ORDER BY assumption_key", [project, decisionKey])
            try execute("COMMIT")
            return DependencySnapshot(known: known, unknown: unknown)
        } catch { try? execute("ROLLBACK"); throw error }
    }
    public func search(_ text: String, project: String) throws -> [Assumption] {
        lock.lock(); defer { lock.unlock() }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 200 else { throw Failure.invalidInput }
        // Treat user input as a phrase, not FTS operators.
        let phrase = "\"" + query.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        do {
            try execute("BEGIN IMMEDIATE")
            do {
                try execute("CREATE VIRTUAL TABLE IF NOT EXISTS assumption_search USING fts5(id UNINDEXED, text)")
                try execute("DELETE FROM assumption_search")
                try execute("INSERT INTO assumption_search(id,text) SELECT id,search_text FROM assumptions")
                let result: [Assumption] = try read("SELECT a.payload FROM assumption_search s JOIN assumptions a ON a.id=s.id WHERE assumption_search MATCH ? AND a.project=? ORDER BY a.key,a.version", [phrase, project])
                try execute("COMMIT")
                searchState = true
                return result
            } catch { try? execute("ROLLBACK"); throw error }
        } catch { searchState = false; throw Failure.searchUnavailable }
    }

    /// Explicitly close one assertion without rewriting it or other receipts.
    /// Replaying the same closure preserves its first ingestion time.
    public func closeAssumption(id: String, assumptionID: String, validUntil: String, evidenceDigest: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard !id.isEmpty, Self.validDay(validUntil) else { throw Failure.invalidInput }
        try execute("BEGIN IMMEDIATE")
        do {
            let existing = try strings("SELECT assumption_id || char(31) || valid_until || char(31) || evidence_digest FROM closures WHERE id=?", [id])
            let identity = assumptionID + "\u{1f}" + validUntil + "\u{1f}" + evidenceDigest
            if let old = existing.first { guard old == identity else { throw Failure.conflictingIdentity } }
            else {
                let rows: [Assumption] = try read("SELECT payload FROM assumptions WHERE id=?", [assumptionID])
                guard let row = rows.first, validUntil > row.validFrom,
                      row.validUntil.map({ validUntil <= $0 }) ?? true else { throw Failure.invalidInput }
                let now = try ingestionTime().timeIntervalSince1970
                try run("INSERT INTO closures(id,assumption_id,valid_until,learned_at,evidence_digest) VALUES(?,?,?,?,?)", [id, assumptionID, validUntil, String(now), evidenceDigest])
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Distinct closure dates expose incompatible assertions instead of hiding one.
    public func closureDates(assumptionID: String, knownAt: Date) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard knownAt.timeIntervalSince1970.isFinite else { throw Failure.invalidInput }
        return try strings("SELECT DISTINCT valid_until FROM closures WHERE assumption_id=? AND learned_at<=? ORDER BY valid_until", [assumptionID, String(knownAt.timeIntervalSince1970)])
    }

    /// Verify and retain an exact evaluator input before it can be targeted by
    /// a resolution. Verification must authenticate the source bytes AND bind
    /// the supplied normalized content; a digest by itself is not authority.
    /// Verification happens outside SQLite's write transaction and cannot
    /// defeat a hostile same-user source replacement after the last check.
    @discardableResult
    public func registerIssueTarget(_ target: IssueTarget, verify: (IssueTarget, Evidence) throws -> Bool) throws -> StoredIssueTarget {
        lock.lock(); defer { lock.unlock() }
        guard Self.safeToken(target.id), Self.safeToken(target.project), Self.safeToken(target.decisionKey), Self.digestValid(target.contentDigest), Self.digestValid(target.sourceDigest) else { throw Failure.invalidInput }
        let sources: [Evidence] = try read("SELECT payload FROM evidence WHERE digest=?", [target.sourceDigest])
        guard let source = sources.first, source.digest == target.sourceDigest else { throw Failure.invalidInput }
        guard try verify(target, source), try verify(target, source) else { throw Failure.invalidInput }
        try execute("BEGIN IMMEDIATE")
        do {
            let existing: [StoredIssueTarget] = try read("SELECT payload FROM issue_targets WHERE id=?", [target.id])
            if let old = existing.first {
                guard old.target == target else { throw Failure.conflictingIdentity }
                try execute("COMMIT"); return old
            }
            let stored = StoredIssueTarget(target: target, learnedAt: try ingestionTime())
            try run("INSERT INTO issue_targets(id,content_digest,source_digest,learned_at,payload) VALUES(?,?,?,?,?)", [target.id, target.contentDigest, target.sourceDigest, String(stored.learnedAt.timeIntervalSince1970)], data: encoder.encode(stored))
            try execute("COMMIT"); return stored
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Append a scoped owner resolution or a later explicit reopening. The
    /// callbacks are mandatory: verifyOwner must authenticate the principal's
    /// actual authorization, while verifyTarget must revalidate each exact
    /// content/source binding. UI or callers must not substitute a digest match
    /// or an unchecked authority enum for either callback.
    @discardableResult
    public func recordIssueResolution(_ event: IssueResolution,
                                      verifyOwner: (IssueResolution, Evidence) throws -> Bool,
                                      verifyTarget: (IssueResolution, IssueTarget, Evidence) throws -> Bool) throws -> StoredIssueResolution {
        lock.lock(); defer { lock.unlock() }
        guard Self.safeToken(event.id), Self.safeToken(event.project), Self.safeToken(event.decisionKey),
              ProjectMemoryChangeEvaluator.Kind.allCases.map(\.rawValue).contains(event.kind),
              Self.digestValid(event.issueFingerprint), Self.digestValid(event.ownerEvidenceDigest), Self.safeToken(event.ownerPrincipal),
              (1...3).contains(event.targetIDs.count), event.targetIDs.allSatisfy(Self.safeToken), Set(event.targetIDs).count == event.targetIDs.count,
              event.targetIDs == event.targetIDs.sorted(), Self.validDay(event.validFrom), event.validUntil.map(Self.validDay) ?? true,
              event.validUntil.map({ $0 > event.validFrom }) ?? true,
              (event.action == .resolve && event.reopensEventID == nil) || (event.action == .reopen && event.validUntil == nil && (event.reopensEventID.map(Self.safeToken) ?? false)) else { throw Failure.invalidInput }
        let owners: [Evidence] = try read("SELECT payload FROM evidence WHERE digest=?", [event.ownerEvidenceDigest])
        guard let owner = owners.first, owner.digest == event.ownerEvidenceDigest else { throw Failure.invalidInput }
        var targets: [StoredIssueTarget] = [], sources: [Evidence] = []
        for id in event.targetIDs {
            let records: [StoredIssueTarget] = try read("SELECT payload FROM issue_targets WHERE id=?", [id])
            guard let target = records.first, target.target.project == event.project, target.target.decisionKey == event.decisionKey else { throw Failure.invalidInput }
            let evidence: [Evidence] = try read("SELECT payload FROM evidence WHERE digest=?", [target.target.sourceDigest])
            guard let source = evidence.first, source.digest == target.target.sourceDigest else { throw Failure.invalidInput }
            targets.append(target); sources.append(source)
        }
        let components = zip(event.targetIDs, targets).flatMap { [$0.0, $0.1.target.contentDigest] }
        guard Self.issueDigest(["issue-v1", event.kind, event.project, event.decisionKey] + components) == event.issueFingerprint else { throw Failure.invalidInput }
        for _ in 0..<2 {
            guard try verifyOwner(event, owner) else { throw Failure.invalidInput }
            for (target, source) in zip(targets, sources) { guard try verifyTarget(event, target.target, source) else { throw Failure.invalidInput } }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            let prior: [StoredIssueResolution] = try read("SELECT payload FROM issue_resolution_events WHERE id=?", [event.id])
            if let old = prior.first {
                guard old.event == event else { throw Failure.conflictingIdentity }
                try execute("COMMIT"); return old
            }
            // Re-read target bindings inside the write transaction.
            for (id, expected) in zip(event.targetIDs, targets) {
                let current: [StoredIssueTarget] = try read("SELECT payload FROM issue_targets WHERE id=?", [id])
                guard current.first == expected else { throw Failure.conflictingIdentity }
            }
            if let priorID = event.reopensEventID {
                let originals: [StoredIssueResolution] = try read("SELECT payload FROM issue_resolution_events WHERE id=?", [priorID])
                guard let original = originals.first, original.event.action == .resolve,
                      original.event.project == event.project, original.event.decisionKey == event.decisionKey,
                      original.event.kind == event.kind, original.event.issueFingerprint == event.issueFingerprint,
                      original.event.targetIDs == event.targetIDs, event.validFrom >= original.event.validFrom else { throw Failure.invalidInput }
            }
            let now = try ingestionTime()
            guard targets.allSatisfy({ $0.learnedAt < now }) else { throw Failure.clockRegression }
            let stored = StoredIssueResolution(event: event, learnedAt: now)
            try run("INSERT INTO issue_resolution_events(id,project,decision_key,action,reopens,fingerprint,owner_evidence_digest,valid_from,valid_until,learned_at,payload) VALUES(?,?,?,?,?,?,?,?,?,?,?)", [event.id,event.project,event.decisionKey,event.action.rawValue,event.reopensEventID,event.issueFingerprint,event.ownerEvidenceDigest,event.validFrom,event.validUntil,String(now.timeIntervalSince1970)], data: encoder.encode(stored))
            for id in event.targetIDs { try run("INSERT INTO issue_resolution_targets(event_id,target_id) VALUES(?,?)", [event.id,id]) }
            try execute("COMMIT"); return stored
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Retained events as known at the cutoff; callers replay resolve/reopen
    /// events for the exact fingerprint and never silently erase history.
    public func issueResolutions(project: String, decisionKey: String, validAt: String, knownAt: Date) throws -> [StoredIssueResolution] {
        lock.lock(); defer { lock.unlock() }
        guard Self.validResolutionQuery(project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt) else { throw Failure.invalidInput }
        try execute("BEGIN")
        do {
            let records = try Self.readResolutionRecords(db, project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt)
            try execute("COMMIT")
            return records.map(\.stored).filter { $0.event.validUntil.map { validAt < $0 } ?? true }
        } catch { try? execute("ROLLBACK"); throw error }
    }

    static func validResolutionQuery(project: String, decisionKey: String, validAt: String, knownAt: Date) -> Bool {
        safeToken(project) && safeToken(decisionKey) && validDay(validAt) && knownAt.timeIntervalSince1970.isFinite
    }

    /// Common reader for writable callers and the existing read-only
    /// snapshot connection. The caller owns the SQLite transaction.
    static func readResolutionRecords(_ db: OpaquePointer?, project: String, decisionKey: String,
                                      validAt: String, knownAt: Date) throws -> [ResolutionRecord] {
        guard validResolutionQuery(project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt) else { throw Failure.invalidInput }
        // Do not filter indexed columns before validating them against payload:
        // a corrupted scope/time index could otherwise hide a matching event.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let stmt = try historyStatement(db, "SELECT id,project,decision_key,action,reopens,fingerprint,owner_evidence_digest,valid_from,valid_until,learned_at,payload FROM issue_resolution_events ORDER BY learned_at,id", [])
        defer { sqlite3_finalize(stmt) }
        var budget = 0, count = 0, result: [ResolutionRecord] = [], validated: [String: StoredIssueResolution] = [:]
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw databaseError(db) }
            count += 1; guard count <= 1000 else { throw Failure.readLimit }
            let stored: StoredIssueResolution = try boundedDecode(stmt, 10, decoder: decoder, budget: &budget)
            let event = stored.event
            guard try boundedText(stmt, 0) == event.id, try boundedText(stmt, 1) == event.project,
                  try boundedText(stmt, 2) == event.decisionKey, try boundedText(stmt, 3) == event.action.rawValue,
                  try boundedText(stmt, 4) == event.reopensEventID, try boundedText(stmt, 5) == event.issueFingerprint,
                  try boundedText(stmt, 6) == event.ownerEvidenceDigest, try boundedText(stmt, 7) == event.validFrom,
                  try boundedText(stmt, 8) == event.validUntil, [SQLITE_FLOAT, SQLITE_INTEGER].contains(sqlite3_column_type(stmt, 9)),
                  sqlite3_column_double(stmt, 9).isFinite, sqlite3_column_double(stmt, 9) == stored.learnedAt.timeIntervalSince1970,
                  Self.safeToken(event.id), Self.safeToken(event.project), Self.safeToken(event.decisionKey), Self.safeToken(event.ownerPrincipal),
                  Self.digestValid(event.ownerEvidenceDigest), Self.digestValid(event.issueFingerprint), Self.validDay(event.validFrom),
                  event.validUntil.map(Self.validDay) ?? true, event.validUntil.map({ $0 > event.validFrom }) ?? true,
                  ProjectMemoryChangeEvaluator.Kind.allCases.map(\.rawValue).contains(event.kind),
                  (1...3).contains(event.targetIDs.count), event.targetIDs == event.targetIDs.sorted(),
                  Set(event.targetIDs).count == event.targetIDs.count, event.targetIDs.allSatisfy(Self.safeToken),
                  (event.action == .resolve && event.reopensEventID == nil) || (event.action == .reopen && event.validUntil == nil && (event.reopensEventID.map(Self.safeToken) ?? false)) else { throw Failure.incompatibleDatabase }
            let owner: [Evidence] = try boundedRead(db, "SELECT payload FROM evidence WHERE digest=?", [event.ownerEvidenceDigest], decoder: decoder, budget: &budget)
            guard owner.count == 1, owner[0].digest == event.ownerEvidenceDigest else { throw Failure.incompatibleDatabase }
            let targetStmt = try historyStatement(db, "SELECT target_id FROM issue_resolution_targets WHERE event_id=? ORDER BY target_id", [event.id])
            var ids: [String] = []
            do {
                while true {
                    let targetCode = sqlite3_step(targetStmt)
                    if targetCode == SQLITE_DONE { break }
                    guard targetCode == SQLITE_ROW, ids.count < 3, let id = try boundedText(targetStmt, 0) else { throw Failure.incompatibleDatabase }
                    ids.append(id)
                }
                sqlite3_finalize(targetStmt)
            } catch { sqlite3_finalize(targetStmt); throw error }
            guard ids == event.targetIDs else { throw Failure.incompatibleDatabase }
            var components: [String] = []
            var targets: [StoredIssueTarget] = []
            for id in ids {
                let targetStmt = try historyStatement(db, "SELECT id,content_digest,source_digest,learned_at,payload FROM issue_targets WHERE id=?", [id])
                do {
                    guard sqlite3_step(targetStmt) == SQLITE_ROW else { throw Failure.incompatibleDatabase }
                    let target: StoredIssueTarget = try boundedDecode(targetStmt, 4, decoder: decoder, budget: &budget)
                    guard try boundedText(targetStmt, 0) == target.target.id, try boundedText(targetStmt, 1) == target.target.contentDigest,
                          try boundedText(targetStmt, 2) == target.target.sourceDigest, [SQLITE_FLOAT, SQLITE_INTEGER].contains(sqlite3_column_type(targetStmt, 3)),
                          sqlite3_column_double(targetStmt, 3).isFinite, sqlite3_column_double(targetStmt, 3) == target.learnedAt.timeIntervalSince1970,
                          target.target.id == id, target.target.project == event.project, target.target.decisionKey == event.decisionKey,
                          Self.digestValid(target.target.contentDigest), Self.digestValid(target.target.sourceDigest), target.learnedAt < stored.learnedAt else { throw Failure.incompatibleDatabase }
                    let source: [Evidence] = try boundedRead(db, "SELECT payload FROM evidence WHERE digest=?", [target.target.sourceDigest], decoder: decoder, budget: &budget)
                    guard source.count == 1, source[0].digest == target.target.sourceDigest else { throw Failure.incompatibleDatabase }
                    components += [id, target.target.contentDigest]
                    targets.append(target)
                    sqlite3_finalize(targetStmt)
                } catch { sqlite3_finalize(targetStmt); throw error }
            }
            guard Self.issueDigest(["issue-v1",event.kind,event.project,event.decisionKey] + components) == event.issueFingerprint else { throw Failure.incompatibleDatabase }
            if event.action == .reopen {
                guard let id = event.reopensEventID, let original = validated[id], original.event.action == .resolve,
                      original.event.project == event.project, original.event.decisionKey == event.decisionKey,
                      original.event.kind == event.kind, original.event.issueFingerprint == event.issueFingerprint,
                      original.event.targetIDs == event.targetIDs, original.event.validFrom <= event.validFrom,
                      original.learnedAt < stored.learnedAt else { throw Failure.incompatibleDatabase }
            }
            validated[event.id] = stored
            if event.project == project && event.decisionKey == decisionKey && event.validFrom <= validAt && stored.learnedAt <= knownAt {
                result.append(ResolutionRecord(stored: stored, owner: owner[0], targets: targets))
            }
        }
        return result
    }

    /// Replay immutable events at the cutoff; reopening revokes only its
    /// specifically named resolution, not other resolutions or source facts.
    public func activeIssueResolutions(project: String, decisionKey: String, validAt: String, knownAt: Date) throws -> [StoredIssueResolution] {
        let events = try issueResolutions(project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt)
        return Self.replayResolutions(events)
    }

    static func replayResolutions(_ events: [StoredIssueResolution]) -> [StoredIssueResolution] {
        var active: [String: StoredIssueResolution] = [:]
        for item in events {
            switch item.event.action {
            case .resolve: active[item.event.id] = item
            case .reopen: if let id = item.event.reopensEventID { active.removeValue(forKey: id) }
            }
        }
        return active.values.sorted { $0.learnedAt == $1.learnedAt ? $0.event.id < $1.event.id : $0.learnedAt < $1.learnedAt }
    }

    private static func safeToken(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9:._-]{1,256}$", options: .regularExpression) != nil &&
        value.range(of: "(?i)^(sk-|bearer|token|password|secret|api[_-]?key)", options: .regularExpression) == nil
    }
    private static func digestValid(_ value: String) -> Bool { value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
    private static func issueDigest(_ parts: [String]) -> String {
        var digest = SHA256()
        for part in parts {
            let data = Data(part.utf8); var length = UInt64(data.count).bigEndian
            withUnsafeBytes(of: &length) { digest.update(data: Data($0)) }; digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private static func boundedText(_ stmt: OpaquePointer, _ index: Int32) throws -> String? {
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        guard sqlite3_column_type(stmt, index) == SQLITE_TEXT, let raw = sqlite3_column_text(stmt, index) else { throw Failure.incompatibleDatabase }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count <= 4096, let value = String(data: Data(bytes: raw, count: count), encoding: .utf8) else { throw Failure.readLimit }
        return value
    }
    private static func boundedDecode<T: Decodable>(_ stmt: OpaquePointer, _ index: Int32, decoder: JSONDecoder, budget: inout Int) throws -> T {
        guard sqlite3_column_type(stmt, index) == SQLITE_BLOB, let raw = sqlite3_column_blob(stmt, index) else { throw Failure.incompatibleDatabase }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count <= 65_536, budget + count <= 4_194_304 else { throw Failure.readLimit }
        budget += count
        guard let value = try? decoder.decode(T.self, from: Data(bytes: raw, count: count)) else { throw Failure.incompatibleDatabase }
        return value
    }
    private static func boundedRead<T: Decodable>(_ db: OpaquePointer?, _ sql: String, _ values: [String?],
                                                   decoder: JSONDecoder, budget: inout Int) throws -> [T] {
        let stmt = try historyStatement(db, sql, values); defer { sqlite3_finalize(stmt) }
        var result: [T] = []
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW else { throw databaseError(db) }
            guard result.count < 1 else { throw Failure.incompatibleDatabase }
            let item: T = try boundedDecode(stmt, 0, decoder: decoder, budget: &budget); result.append(item)
        }
    }

    private static func databaseError(_ db: OpaquePointer?) -> Failure {
        .database(db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed")
    }

    // Restricted vocabulary is intentionally not a general free-text channel:
    // credentials, paths, names and document excerpts cannot enter FTS.
    private static func safeSearchText(_ text: String) -> Bool {
        let allowed: Set<String> = ["production", "database", "authority", "schema", "manifest", "search", "acceptance", "demo", "promotion", "partner", "import", "confirmation", "rule", "editorial", "pilot", "direct", "cost", "cap", "practice-sweep", "practice", "discovery", "ranking", "recovery", "feed", "release"]
        guard text.utf8.count <= 1024, text.range(of: "^[a-z]+( [a-z]+)*$", options: .regularExpression) != nil else { return false }
        return text.split(separator: " ").allSatisfy { allowed.contains(String($0)) }
    }
    /// Refuse new records when wall time falls behind the durable latest
    /// ingestion. Retrying an existing identity does not consult the clock.
    private func ingestionTime() throws -> Date {
        let now = clock()
        guard now.timeIntervalSince1970.isFinite else { throw Failure.invalidInput }
        let stmt = try statement("SELECT MAX(t) FROM (SELECT MAX(learned_at) AS t FROM assumptions UNION ALL SELECT MAX(learned_at) AS t FROM closures UNION ALL SELECT MAX(learned_at) AS t FROM dependencies UNION ALL SELECT MAX(learned_at) AS t FROM seed_batches UNION ALL SELECT MAX(learned_at) AS t FROM issue_targets UNION ALL SELECT MAX(learned_at) AS t FROM issue_resolution_events)", [])
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw error() }
        // Equal readings are also ambiguous at an as-known cutoff: never let a
        // later ingestion appear in a previously captured instant.
        if sqlite3_column_type(stmt, 0) != SQLITE_NULL, now.timeIntervalSince1970 <= sqlite3_column_double(stmt, 0) { throw Failure.clockRegression }
        return now
    }

    private static func validDay(_ value: String) -> Bool {
        guard value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { return false }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...9999).contains(parts[0]), (1...12).contains(parts[1]) else { return false }
        let leap = parts[0] % 4 == 0 && (parts[0] % 100 != 0 || parts[0] % 400 == 0)
        return (1...[31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][parts[1]-1]).contains(parts[2])
    }
    private static func validAssumption(_ record: Assumption) -> Bool {
        !record.id.isEmpty && !record.project.isEmpty && !record.key.isEmpty && record.version > 0 &&
        !record.valueType.isEmpty && !record.scope.isEmpty && !record.owner.isEmpty &&
        !record.evidenceRequirement.isEmpty && !record.sourceLocator.isEmpty && !record.recheckCondition.isEmpty &&
        validDay(record.validFrom) && (record.validUntil.map(validDay) ?? true) &&
        (record.validUntil.map { $0 > record.validFrom } ?? true) && safeSearchText(record.redactedSearchText)
    }
    private func execute(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() } }
    private func error() -> Failure { .database(db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed") }
    private func statement(_ sql: String, _ values: [String?]) throws -> OpaquePointer {
        try Self.historyStatement(db, sql, values)
    }
    private static func historyStatement(_ db: OpaquePointer?, _ sql: String, _ values: [String?]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw databaseError(db) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let result = value.map { sqlite3_bind_text(stmt, Int32(index + 1), $0, -1, transient) } ?? sqlite3_bind_null(stmt, Int32(index + 1))
            if result != SQLITE_OK { sqlite3_finalize(stmt); throw databaseError(db) }
        }
        return stmt
    }
    private func run(_ sql: String, _ values: [String?], data: Data? = nil) throws {
        let stmt = try statement(sql, values); defer { sqlite3_finalize(stmt) }
        if let data {
            let result = data.withUnsafeBytes { sqlite3_bind_blob(stmt, Int32(values.count + 1), $0.baseAddress, Int32($0.count), transient) }
            guard result == SQLITE_OK else { throw error() }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw error() }
    }
    private func read<T: Decodable>(_ sql: String, _ values: [String?]) throws -> [T] {
        let stmt = try statement(sql, values); defer { sqlite3_finalize(stmt) }
        var result: [T] = []
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw error() }
            result.append(try decoder.decode(T.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))))
        }
    }
    private func strings(_ sql: String, _ values: [String?]) throws -> [String] {
        let stmt = try statement(sql, values); defer { sqlite3_finalize(stmt) }
        var result: [String] = []
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW, let value = sqlite3_column_text(stmt, 0) else { throw error() }
            result.append(String(cString: value))
        }
    }
    private func scalar(_ sql: String) throws -> Int64 {
        let stmt = try statement(sql, []); defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw error() }
        return sqlite3_column_int64(stmt, 0)
    }
}
