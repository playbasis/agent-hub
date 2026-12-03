import XCTest
import SQLite3
import Darwin
@testable import BridgeCore

final class ProjectMemoryStoreTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)
    private func location() throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.path
        let canonical = try XCTUnwrap(realpath(temporary, nil))
        defer { free(canonical) }
        let directory = URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("memory.sqlite")
    }
    private func record(id: String = "one", version: Int = 1, learnedAt: Date = Date(timeIntervalSince1970: 200), value: String = "Region A") -> ProjectMemoryStore.Assumption {
        .init(id: id, project: "catalog", key: "production.database.authority", version: version,
              valueType: "text", value: value, scope: "production", owner: "operator",
              evidenceRequirement: "deployment receipt", evidenceDigest: digest,
              sourceLocator: "/receipt.json", recheckCondition: "new deployment",
              validFrom: "2026-11-21", learnedAt: learnedAt, redactedSearchText: "production database authority")
    }
    private func evidence() -> ProjectMemoryStore.Evidence { .init(digest: digest, locator: "/receipt.json", kind: "deployment") }

    private func batch(id: String = "seed-1") -> ProjectMemoryStore.SeedBatch {
        .init(id: id, evidence: [evidence()], assumptions: [record(id: "seed-a", version: 1), record(id: "seed-b", version: 2)],
              dependencies: [.init(project: "catalog", decisionKey: "promotion", assumptionKey: "production.database.authority")])
    }

    func testAtomicSeedPreservesActualLearningTimeAndDatedDependencies() throws {
        var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: location(), clock: { now })
        var verifications = 0
        let accepted = try store.seed(batch()) { _ in verifications += 1; return true }
        XCTAssertEqual(accepted, now)
        XCTAssertEqual(verifications, 2)
        let earlier = Date(timeIntervalSince1970: 199)
        XCTAssertTrue(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: earlier).isEmpty)
        XCTAssertTrue(try store.dependencies(project: "catalog", decisionKey: "promotion", knownAt: earlier).known.isEmpty)
        XCTAssertEqual(try store.dependencies(project: "catalog", decisionKey: "promotion", knownAt: now).known, ["production.database.authority"])
        XCTAssertEqual(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: now).map(\.assumption.learnedAt), [now, now])
        now = Date(timeIntervalSince1970: 300)
        XCTAssertEqual(try store.seed(batch()) { _ in true }, accepted, "Idempotent replay must retain the first learning time")
        var changed = batch()
        changed.assumptions[0].value = "different"
        XCTAssertThrowsError(try store.seed(changed) { _ in true })
        XCTAssertEqual(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: now).count, 2)
    }

    func testSeedRollsBackAllEntriesAndEdgesOnVerificationOrIdentityFailure() throws {
        let now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: location(), clock: { now })
        var verificationCount = 0
        XCTAssertThrowsError(try store.seed(batch()) { _ in
            verificationCount += 1
            return verificationCount == 1 // Source changes between preflight and recheck.
        })
        XCTAssertTrue(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: now).isEmpty)
        XCTAssertTrue(try store.dependencies(project: "catalog", decisionKey: "promotion").isEmpty)
        var conflicting = batch(id: "conflict")
        conflicting.assumptions[1].id = conflicting.assumptions[0].id
        conflicting.assumptions[1].value = "conflict"
        XCTAssertThrowsError(try store.seed(conflicting) { _ in true })
        XCTAssertTrue(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: now).isEmpty)
        XCTAssertTrue(try store.dependencies(project: "catalog", decisionKey: "promotion").isEmpty)
    }

    func testSeedRefusesClockRegressionWithoutPartialRecords() throws {
        var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: location(), clock: { now })
        _ = try store.seed(batch()) { _ in true }
        now = Date(timeIntervalSince1970: 199)
        var next = batch(id: "new-seed")
        next.assumptions = [record(id: "new", version: 3)]
        XCTAssertThrowsError(try store.seed(next) { _ in true }) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .clockRegression) }
        XCTAssertEqual(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300)).count, 2)
    }

    func testV2MigrationKeepsDependencyTimeUnknownRatherThanBackdating() throws {
        let url = try location()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let oldSchema = """
            PRAGMA application_id=1347241293; PRAGMA user_version=2;
            CREATE TABLE evidence (digest TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE assumptions (id TEXT PRIMARY KEY, project TEXT NOT NULL, key TEXT NOT NULL, version INTEGER NOT NULL, valid_from TEXT NOT NULL, valid_until TEXT, learned_at REAL NOT NULL, evidence_digest TEXT NOT NULL REFERENCES evidence(digest), search_text TEXT NOT NULL, payload BLOB NOT NULL, UNIQUE(project,key,version));
            CREATE TABLE dependencies (project TEXT NOT NULL, decision_key TEXT NOT NULL, assumption_key TEXT NOT NULL, PRIMARY KEY(project,decision_key,assumption_key));
            CREATE TABLE closures (id TEXT PRIMARY KEY, assumption_id TEXT NOT NULL REFERENCES assumptions(id), valid_until TEXT NOT NULL, learned_at REAL NOT NULL, evidence_digest TEXT NOT NULL REFERENCES evidence(digest));
            INSERT INTO dependencies VALUES ('catalog','promotion','legacy');
            """
        XCTAssertEqual(sqlite3_exec(db, oldSchema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let store = try ProjectMemoryStore(url: url, clock: { Date(timeIntervalSince1970: 200) }, migrateExisting: true)
        try store.addDependency(project: "catalog", decisionKey: "promotion", assumptionKey: "new")
        let prior = try store.dependencies(project: "catalog", decisionKey: "promotion", knownAt: Date(timeIntervalSince1970: 199))
        XCTAssertEqual(prior.known, [])
        XCTAssertEqual(prior.unknown, ["legacy"])
        let later = try store.dependencies(project: "catalog", decisionKey: "promotion", knownAt: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(later.known, ["new"])
        XCTAssertEqual(later.unknown, ["legacy"])
        XCTAssertEqual(try store.dependencies(project: "catalog", decisionKey: "promotion"), ["legacy", "new"])
    }

    func testEffectiveAndLearnedDatesAndConflictingEvidence() throws {
        var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: location(), clock: { now })
        try store.importEvidence(evidence())
        try store.append(record())
        XCTAssertTrue(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-21", knownAt: Date(timeIntervalSince1970: 199)).isEmpty)
        XCTAssertTrue(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-20", knownAt: Date(timeIntervalSince1970: 300)).isEmpty)
        XCTAssertEqual(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-21", knownAt: Date(timeIntervalSince1970: 300)).map(\.assumption.value), ["Region A"])
        now = Date(timeIntervalSince1970: 201)
        try store.append(record(id: "two", version: 2, value: "Region B"))
        XCTAssertEqual(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300)).map(\.assumption.value), ["Region A", "Region B"])
    }

    func testIdempotenceAndIdentityConflict() throws {
        let url = try location()
        let store = try ProjectMemoryStore(url: url, clock: { Date(timeIntervalSince1970: 200) })
        try store.importEvidence(evidence()); try store.importEvidence(evidence())
        try store.append(record()); try store.append(record())
        XCTAssertThrowsError(try store.append(record(value: "different"))) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .conflictingIdentity) }
        let reopened = try ProjectMemoryStore(url: url)
        XCTAssertEqual(try reopened.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300)).count, 1)
    }

    func testDependenciesAndRedactedSearch() throws {
        let store = try ProjectMemoryStore(url: location())
        try store.importEvidence(evidence()); try store.append(record())
        try store.addDependency(project: "catalog", decisionKey: "promotion", assumptionKey: "production.database.authority")
        try store.addDependency(project: "catalog", decisionKey: "promotion", assumptionKey: "production.database.authority")
        XCTAssertEqual(try store.dependencies(project: "catalog", decisionKey: "promotion"), ["production.database.authority"])
        if store.searchAvailable {
            XCTAssertEqual(try store.search("database", project: "catalog").map(\.id), ["one"])
            XCTAssertTrue(try store.search("Region A", project: "catalog").isEmpty)
        } else {
            XCTAssertThrowsError(try store.search("database", project: "catalog")) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .searchUnavailable) }
        }
    }

    func testRefusesUnrelatedSQLiteDatabaseWithoutChangingVersion() throws {
        let url = try location()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE other (id TEXT); PRAGMA user_version=7", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertThrowsError(try ProjectMemoryStore(url: url)) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .incompatibleDatabase) }
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o777, 0o644)
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(stmt, 0), 7)
    }

    func testClosureIsBitemporalAndRetryDoesNotBackdate() throws {
        var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: location(), clock: { now })
        try store.importEvidence(evidence()); try store.append(record(learnedAt: Date(timeIntervalSince1970: 1)))
        now = Date(timeIntervalSince1970: 300)
        try store.append(record(learnedAt: Date(timeIntervalSince1970: 1)))
        try store.closeAssumption(id: "end", assumptionID: "one", validUntil: "2026-11-25", evidenceDigest: digest)
        now = Date(timeIntervalSince1970: 400)
        try store.closeAssumption(id: "end", assumptionID: "one", validUntil: "2026-11-25", evidenceDigest: digest)
        XCTAssertTrue(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 199)).isEmpty)
        XCTAssertEqual(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 250)).count, 1)
        XCTAssertTrue(try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 350)).isEmpty)
    }

    func testSearchRebuildsAcrossConnectionsAndRejectsSecretText() throws {
        let url = try location()
        let first = try ProjectMemoryStore(url: url)
        let second = try ProjectMemoryStore(url: url)
        try second.importEvidence(evidence()); try second.append(record())
        if first.searchAvailable { XCTAssertEqual(try first.search("database", project: "catalog").map(\.id), ["one"]) }
        var unsafe = record(id: "secret", version: 2)
        unsafe.redactedSearchText = "production sk-secretkey"
        XCTAssertThrowsError(try second.append(unsafe)) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .invalidInput) }
    }

    func testRejectsSymlinkDatabase() throws {
        let url = try location()
        let target = url.deletingLastPathComponent().appendingPathComponent("target")
        XCTAssertTrue(FileManager.default.createFile(atPath: target.path, contents: Data("unchanged".utf8)))
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertThrowsError(try ProjectMemoryStore(url: url))
        XCTAssertEqual(try Data(contentsOf: target), Data("unchanged".utf8))
    }

    func testRejectsSymlinkedParent() throws {
        let url = try location()
        let parent = url.deletingLastPathComponent()
        let alias = parent.deletingLastPathComponent().appendingPathComponent("alias-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: parent)
        defer { try? FileManager.default.removeItem(at: alias) }
        XCTAssertThrowsError(try ProjectMemoryStore(url: alias.appendingPathComponent("memory.sqlite")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testConcurrentOperationsOnOneConnectionDoNotLoseDependencies() throws {
        let store = try ProjectMemoryStore(url: location())
        try store.importEvidence(evidence())
        let errorLock = NSLock()
        var errors: [Error] = []
        DispatchQueue.concurrentPerform(iterations: 60) { index in
            do {
                if index.isMultiple(of: 2) {
                    try store.append(record(id: "record-\(index)", version: index + 1))
                } else {
                    try store.addDependency(project: "catalog", decisionKey: "promotion", assumptionKey: "key-\(index)")
                }
            } catch { errorLock.lock(); errors.append(error); errorLock.unlock() }
        }
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(try store.dependencies(project: "catalog", decisionKey: "promotion").count, 30)
    }

    func testIncompatibleClosuresRemainVisible() throws {
        var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: location(), clock: { now })
        try store.importEvidence(evidence()); try store.append(record())
        now = Date(timeIntervalSince1970: 201)
        try store.closeAssumption(id: "end-a", assumptionID: "one", validUntil: "2026-11-25", evidenceDigest: digest)
        now = Date(timeIntervalSince1970: 202)
        try store.closeAssumption(id: "end-b", assumptionID: "one", validUntil: "2026-11-26", evidenceDigest: digest)
        XCTAssertEqual(try store.closureDates(assumptionID: "one", knownAt: Date(timeIntervalSince1970: 300)), ["2026-11-25", "2026-11-26"])
        let result = try store.lookup(project: "catalog", key: "production.database.authority", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 300))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.validity, .conflictingClosures(["2026-11-25", "2026-11-26"]))
    }

    func testRejectsExtensionPastFixedEndAndWallClockRegression() throws {
        var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: location(), clock: { now })
        try store.importEvidence(evidence())
        var bounded = record(); bounded.validUntil = "2026-11-26"
        try store.append(bounded)
        XCTAssertThrowsError(try store.closeAssumption(id: "bad", assumptionID: "one", validUntil: "2026-11-27", evidenceDigest: digest)) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .invalidInput) }
        now = Date(timeIntervalSince1970: 199)
        XCTAssertThrowsError(try store.append(record(id: "two", version: 2))) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .clockRegression) }
        try store.append(bounded) // Existing identities remain safely replayable.
    }

    func testExistingEmptyFileIsNotAdopted() throws {
        let url = try location()
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o644]))
        XCTAssertThrowsError(try ProjectMemoryStore(url: url)) { XCTAssertEqual($0 as? ProjectMemoryStore.Failure, .incompatibleDatabase) }
        XCTAssertEqual(try Data(contentsOf: url), Data())
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o777, 0o644)
    }
}
