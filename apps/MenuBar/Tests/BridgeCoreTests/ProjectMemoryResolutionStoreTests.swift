import XCTest
import CryptoKit
import Darwin
import SQLite3
@testable import BridgeCore

final class ProjectMemoryResolutionStoreTests: XCTestCase {
    private final class Clock { var now = Date(timeIntervalSince1970: 200) }
    private func digest(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
    private func fingerprint(_ issue: ProjectMemoryChangeEvaluator.Issue, project: String, decision: String) -> String {
        let parts = ["issue-v1", issue.kind.rawValue, project, decision] + issue.evidenceIDs.sorted().flatMap { [$0, issue.evidenceContentDigests[$0]!] }
        var result = SHA256()
        for part in parts {
            let bytes = Data(part.utf8); var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { result.update(data: Data($0)) }; result.update(data: bytes)
        }
        return result.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func location() throws -> URL {
        let canonical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(canonical) }
        let dir = URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("memory.sqlite")
    }
    private func evidence(_ id: String) -> ProjectMemoryStore.Evidence {
        .init(digest: digest(id), locator: "/synthetic/\(id)", kind: "synthetic")
    }
    private func issue() throws -> ProjectMemoryChangeEvaluator.Issue {
        typealias E = ProjectMemoryChangeEvaluator
        let scope = E.Scope(project: "synthetic", decision: "promotion", key: "manifest", component: "database", environment: "production", target: .authorizedSingleton(namespace: "database", identifier: "production"))
        func observation(_ id: String, _ value: String) -> E.Claim {
            .init(evidenceID: id, sourceDigest: digest(id), scope: scope, kind: .observation, value: value, authority: .receipt, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: Date(timeIntervalSince1970: 100))
        }
        return try XCTUnwrap(E.evaluate(claims: [observation("a", "one"), observation("b", "two")], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 150)).first)
    }
    private func setup(_ store: ProjectMemoryStore, _ issue: ProjectMemoryChangeEvaluator.Issue, clock: Clock) throws {
        for id in ["a", "b", "owner"] { try store.importEvidence(evidence(id)) }
        for identity in issue.evidenceIDs {
            let alias = try XCTUnwrap(issue.evidenceAliases[identity]?.first)
            let content = try XCTUnwrap(issue.evidenceContentDigests[identity])
            _ = try store.registerIssueTarget(.init(id: identity, project: "synthetic", decisionKey: "promotion", contentDigest: content, sourceDigest: digest(alias))) { _, source in source.kind == "synthetic" }
            clock.now.addTimeInterval(1)
        }
    }
    private func event(_ id: String, _ issue: ProjectMemoryChangeEvaluator.Issue, action: ProjectMemoryStore.IssueResolution.Action = .resolve, reopens: String? = nil) -> ProjectMemoryStore.IssueResolution {
        .init(id: id, project: "synthetic", decisionKey: "promotion", kind: issue.kind.rawValue, issueFingerprint: issue.fingerprint,
              targetIDs: issue.evidenceIDs, action: action, reopensEventID: reopens, ownerPrincipal: "synthetic-owner", ownerEvidenceDigest: digest("owner"), validFrom: "2026-11-20")
    }
    private func ownerOK(_ event: ProjectMemoryStore.IssueResolution, _ source: ProjectMemoryStore.Evidence) -> Bool {
        event.ownerPrincipal == "synthetic-owner" && source.digest == digest("owner")
    }
    private func targetOK(_ event: ProjectMemoryStore.IssueResolution, _ target: ProjectMemoryStore.IssueTarget, _ source: ProjectMemoryStore.Evidence) -> Bool {
        target.project == event.project && target.decisionKey == event.decisionKey && target.sourceDigest == source.digest
    }

    func testVerifiedEventsAreAppendOnlyCausalAndIdempotent() throws {
        let url = try location(); let clock = Clock()
        let store = try ProjectMemoryStore(url: url, clock: { clock.now }); let issue = try issue()
        try setup(store, issue, clock: clock)
        let brief = url.deletingLastPathComponent().appendingPathComponent("frozen-brief.txt")
        let frozen = Data("synthetic frozen brief".utf8); try frozen.write(to: brief)
        let resolve = event("resolve", issue)
        XCTAssertThrowsError(try store.recordIssueResolution(resolve, verifyOwner: { _,_ in false }, verifyTarget: targetOK))
        XCTAssertTrue(try store.issueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 999)).isEmpty)
        let stored = try store.recordIssueResolution(resolve, verifyOwner: ownerOK, verifyTarget: targetOK)
        XCTAssertEqual(stored.learnedAt, Date(timeIntervalSince1970: 202))
        XCTAssertTrue(try store.issueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 201)).isEmpty)
        XCTAssertEqual(try store.activeIssueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 202)).count, 1)
        clock.now = Date(timeIntervalSince1970: 203)
        let reopened = try store.recordIssueResolution(event("reopen", issue, action: .reopen, reopens: "resolve"), verifyOwner: ownerOK, verifyTarget: targetOK)
        XCTAssertEqual(reopened.learnedAt, clock.now)
        clock.now = Date(timeIntervalSince1970: 204)
        XCTAssertEqual(try store.recordIssueResolution(resolve, verifyOwner: ownerOK, verifyTarget: targetOK), stored)
        let events = try store.issueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: clock.now)
        XCTAssertEqual(events.map(\.event.action), [.resolve, .reopen])
        XCTAssertTrue(try store.activeIssueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: clock.now).isEmpty)
        XCTAssertTrue(try store.activeIssueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2030-01-01", knownAt: clock.now).isEmpty)
        XCTAssertTrue(try store.issueResolutions(project: "synthetic", decisionKey: "other", validAt: "2026-11-28", knownAt: clock.now).isEmpty)
        XCTAssertEqual(try Data(contentsOf: brief), frozen)
    }

    func testRejectsForgedBindingsStaleTimeAndWrongReopen() throws {
        let url = try location(); let clock = Clock()
        let store = try ProjectMemoryStore(url: url, clock: { clock.now }); let issue = try issue()
        try setup(store, issue, clock: clock)
        let first = try XCTUnwrap(issue.evidenceIDs.first), alias = try XCTUnwrap(issue.evidenceAliases[first]?.first)
        let bad = ProjectMemoryStore.IssueTarget(id: first, project: "synthetic", decisionKey: "promotion", contentDigest: digest("different"), sourceDigest: digest(alias))
        XCTAssertThrowsError(try store.registerIssueTarget(bad) { _,_ in true }) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .conflictingIdentity) }
        let forged = ProjectMemoryStore.IssueResolution(id: "forged", project: "synthetic", decisionKey: "promotion", kind: issue.kind.rawValue, issueFingerprint: digest("wrong"), targetIDs: issue.evidenceIDs, action: .resolve, ownerPrincipal: "synthetic-owner", ownerEvidenceDigest: digest("owner"), validFrom: "2026-11-20")
        XCTAssertThrowsError(try store.recordIssueResolution(forged, verifyOwner: ownerOK, verifyTarget: targetOK))
        clock.now = Date(timeIntervalSince1970: 201) // equal to the most recent target
        XCTAssertThrowsError(try store.recordIssueResolution(event("resolve", issue), verifyOwner: ownerOK, verifyTarget: targetOK)) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .clockRegression) }
        clock.now = Date(timeIntervalSince1970: 202)
        XCTAssertThrowsError(try store.recordIssueResolution(event("bad-reopen", issue, action: .reopen, reopens: "missing"), verifyOwner: ownerOK, verifyTarget: targetOK))
        XCTAssertThrowsError(try store.recordIssueResolution(event("resolve", issue), verifyOwner: ownerOK, verifyTarget: { _,_,_ in false }))
        XCTAssertTrue(try store.issueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 999)).isEmpty)
    }

    func testStoredResolutionDoesNotResolveNewSource() throws {
        typealias E = ProjectMemoryChangeEvaluator
        let url = try location(); let clock = Clock()
        let store = try ProjectMemoryStore(url: url, clock: { clock.now }); let baseline = try issue()
        try setup(store, baseline, clock: clock)
        let persisted = try store.recordIssueResolution(event("resolve", baseline), verifyOwner: ownerOK, verifyTarget: targetOK)
        let recorded = E.Resolution(evidenceID: persisted.event.id, sourceDigest: persisted.event.ownerEvidenceDigest, project: persisted.event.project, decision: persisted.event.decisionKey, kind: .unresolvedContradiction, targetEvidenceIDs: persisted.event.targetIDs, targetFingerprint: persisted.event.issueFingerprint, authority: .owner, period: .init(from: persisted.event.validFrom), learnedAt: persisted.learnedAt)
        let scope = E.Scope(project: "synthetic", decision: "promotion", key: "manifest", component: "database", environment: "production", target: .authorizedSingleton(namespace: "database", identifier: "production"))
        func observation(_ id: String, _ value: String, _ time: TimeInterval) -> E.Claim {
            .init(evidenceID: id, sourceDigest: digest(id), scope: scope, kind: .observation, value: value, authority: .receipt, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: Date(timeIntervalSince1970: time))
        }
        let result = try E.evaluate(claims: [observation("a", "one", 100), observation("b", "two", 100), observation("c", "two", 203)], resolutions: [recorded], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 203))
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.filter(\.isResolved).count, 1)
        XCTAssertEqual(result.filter { !$0.isResolved }.count, 1)
    }

    func testTargetInsertFailureRollsBackEventAndRejectsSecretMetadata() throws {
        let url = try location(); let clock = Clock()
        let store = try ProjectMemoryStore(url: url, clock: { clock.now }); let issue = try issue()
        try setup(store, issue, clock: clock)
        let secret = ProjectMemoryStore.IssueResolution(id: "secret-event", project: "synthetic", decisionKey: "promotion", kind: issue.kind.rawValue, issueFingerprint: issue.fingerprint, targetIDs: issue.evidenceIDs, action: .resolve, ownerPrincipal: ("sk-" + "syntheticsecretvalue"), ownerEvidenceDigest: digest("owner"), validFrom: "2026-11-20")
        XCTAssertThrowsError(try store.recordIssueResolution(secret, verifyOwner: { _,_ in true }, verifyTarget: targetOK))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TRIGGER reject_resolution_target BEFORE INSERT ON issue_resolution_targets BEGIN SELECT RAISE(ABORT,'synthetic'); END", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertThrowsError(try store.recordIssueResolution(event("resolve", issue), verifyOwner: ownerOK, verifyTarget: targetOK))
        XCTAssertTrue(try store.issueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 999)).isEmpty)
    }

    func testCrossScopeAndExpiringReopenAreRejected() throws {
        let url = try location(); let clock = Clock()
        let store = try ProjectMemoryStore(url: url, clock: { clock.now }); let issue = try issue()
        try setup(store, issue, clock: clock)
        let forged = ProjectMemoryStore.IssueResolution(id: "cross-project", project: "other", decisionKey: "promotion", kind: issue.kind.rawValue, issueFingerprint: fingerprint(issue, project: "other", decision: "promotion"), targetIDs: issue.evidenceIDs, action: .resolve, ownerPrincipal: "synthetic-owner", ownerEvidenceDigest: digest("owner"), validFrom: "2026-11-20")
        XCTAssertThrowsError(try store.recordIssueResolution(forged, verifyOwner: { _,_ in true }, verifyTarget: { _,_,_ in true }))
        _ = try store.recordIssueResolution(event("resolve", issue), verifyOwner: ownerOK, verifyTarget: targetOK)
        clock.now = Date(timeIntervalSince1970: 203)
        let bounded = ProjectMemoryStore.IssueResolution(id: "bounded-reopen", project: "synthetic", decisionKey: "promotion", kind: issue.kind.rawValue, issueFingerprint: issue.fingerprint, targetIDs: issue.evidenceIDs, action: .reopen, reopensEventID: "resolve", ownerPrincipal: "synthetic-owner", ownerEvidenceDigest: digest("owner"), validFrom: "2026-11-20", validUntil: "2026-12-01")
        XCTAssertThrowsError(try store.recordIssueResolution(bounded, verifyOwner: ownerOK, verifyTarget: targetOK))
        XCTAssertEqual(try store.activeIssueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2030-01-01", knownAt: clock.now).count, 1)
    }

    func testCorruptIndexesAndTargetsFailClosedBeforeFiltering() throws {
        let mutations = [
            "UPDATE issue_resolution_events SET project='other' WHERE id='resolve'",
            "UPDATE issue_resolution_events SET learned_at=999 WHERE id='resolve'",
            "UPDATE issue_resolution_events SET action='reopen' WHERE id='resolve'",
            "UPDATE issue_resolution_events SET fingerprint='bad' WHERE id='resolve'",
            "DELETE FROM issue_resolution_targets WHERE rowid=(SELECT min(rowid) FROM issue_resolution_targets)"
        ]
        for sql in mutations {
            let url = try location(); let clock = Clock()
            let store = try ProjectMemoryStore(url: url, clock: { clock.now }); let issue = try issue()
            try setup(store, issue, clock: clock)
            _ = try store.recordIssueResolution(event("resolve", issue), verifyOwner: ownerOK, verifyTarget: targetOK)
            var db: OpaquePointer?; XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK); sqlite3_close(db)
            XCTAssertThrowsError(try store.issueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300)))
        }
    }

    private func createV3(_ url: URL, conflictingTable: Bool = false) throws {
        var db: OpaquePointer?; XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK); defer { sqlite3_close(db) }
        let sql = """
        PRAGMA application_id=1347241293; PRAGMA user_version=3;
        CREATE TABLE evidence (digest TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE assumptions (id TEXT PRIMARY KEY, project TEXT NOT NULL, key TEXT NOT NULL, version INTEGER NOT NULL, valid_from TEXT NOT NULL, valid_until TEXT, learned_at REAL NOT NULL, evidence_digest TEXT NOT NULL REFERENCES evidence(digest), search_text TEXT NOT NULL, payload BLOB NOT NULL, UNIQUE(project,key,version));
        CREATE TABLE dependencies (project TEXT NOT NULL, decision_key TEXT NOT NULL, assumption_key TEXT NOT NULL, learned_at REAL, PRIMARY KEY(project,decision_key,assumption_key));
        CREATE TABLE closures (id TEXT PRIMARY KEY, assumption_id TEXT NOT NULL, valid_until TEXT NOT NULL, learned_at REAL NOT NULL, evidence_digest TEXT NOT NULL);
        CREATE TABLE seed_batches (id TEXT PRIMARY KEY, intent_digest TEXT NOT NULL, learned_at REAL NOT NULL);
        INSERT INTO dependencies VALUES ('synthetic','promotion','legacy',NULL);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        if conflictingTable { XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE issue_resolution_targets (sentinel TEXT)", nil, nil, nil), SQLITE_OK) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func testV3RequiresExplicitMigrationAndReaderRemainsCompatible() throws {
        let url = try location(); try createV3(url)
        let before = try Data(contentsOf: url), brief = url.deletingLastPathComponent().appendingPathComponent("brief.txt")
        let frozen = Data("saved brief".utf8); try frozen.write(to: brief)
        XCTAssertThrowsError(try ProjectMemoryStore(url: url)) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .migrationRequired) }
        XCTAssertEqual(try Data(contentsOf: url), before)
        let reader = ProjectMemorySnapshotReader.read(url: url, project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300))
        guard case .available = reader else { return XCTFail("v3 reader must remain available") }
        guard case .legacy = ProjectMemorySnapshotReader.readResolutionHistory(url: url, project: "synthetic",
            decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300)) else {
            return XCTFail("v3 has no ledger and must not be migrated on read")
        }
        XCTAssertEqual(try Data(contentsOf: url), before)
        let migrated = try ProjectMemoryStore(url: url, migrateExisting: true)
        XCTAssertTrue(try migrated.issueResolutions(project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300)).isEmpty)
        guard case .available = ProjectMemorySnapshotReader.read(url: url, project: "synthetic", decisionKey: "promotion", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300)) else { return XCTFail("v4 reader must remain available") }
        XCTAssertEqual(try Data(contentsOf: brief), frozen)
    }

    func testFailedMigrationRollsBackSchemaVersion() throws {
        let url = try location(); try createV3(url, conflictingTable: true)
        XCTAssertThrowsError(try ProjectMemoryStore(url: url, migrateExisting: true))
        var db: OpaquePointer?; XCTAssertEqual(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK); defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil), SQLITE_OK); defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW); XCTAssertEqual(sqlite3_column_int(stmt, 0), 3)
        var check: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master WHERE name IN ('issue_targets','issue_resolution_events')", -1, &check, nil), SQLITE_OK); defer { sqlite3_finalize(check) }
        XCTAssertEqual(sqlite3_step(check), SQLITE_ROW); XCTAssertEqual(sqlite3_column_int(check, 0), 0)
    }

    func testNonPrivateV3MigrationDoesNotChangeModeOrBytes() throws {
        let url = try location(); try createV3(url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try ProjectMemoryStore(url: url, migrateExisting: true))
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o777, 0o644)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    func testOwnerExecutableV3MigrationDoesNotChangeModeOrBytes() throws {
        let url = try location(); try createV3(url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        let before = try Data(contentsOf: url)
        XCTAssertThrowsError(try ProjectMemoryStore(url: url, migrateExisting: true))
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o7777, 0o700)
        XCTAssertEqual(try Data(contentsOf: url), before)
        var db: OpaquePointer?; XCTAssertEqual(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK); defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil), SQLITE_OK); defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW); XCTAssertEqual(sqlite3_column_int(stmt, 0), 3)
    }
}
