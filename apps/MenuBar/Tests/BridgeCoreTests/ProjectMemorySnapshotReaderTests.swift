import XCTest
import Darwin
import SQLite3
@testable import BridgeCore

final class ProjectMemorySnapshotReaderTests: XCTestCase {
    private typealias Reader = ProjectMemorySnapshotReader
    private let digest = String(repeating: "a", count: 64)
    private func location() throws -> URL {
        let canonical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(canonical) }
        let dir = URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("memory.sqlite")
    }
    private func assumption(_ id: String, key: String, value: String, version: Int = 1, end: String? = nil) -> ProjectMemoryStore.Assumption {
        .init(id: id, project: "synthetic", key: key, version: version, valueType: "observation", value: value,
              scope: "local", owner: "reviewer", evidenceRequirement: "receipt", evidenceDigest: digest,
              sourceLocator: "/synthetic/receipt", recheckCondition: "new receipt", validFrom: "2026-11-21", validUntil: end,
              learnedAt: Date(timeIntervalSince1970: 0), redactedSearchText: "search acceptance")
    }
    private func read(_ url: URL, known: TimeInterval = 350) -> Reader.Result {
        Reader.read(url: url, project: "synthetic", decisionKey: "demo", validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: known))
    }
    func testScopedHistoryAndCutoffWithoutMutation() throws {
        let url = try location(); var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: url, clock: { now })
        let evidence = ProjectMemoryStore.Evidence(digest: digest, locator: "/synthetic/receipt", kind: "synthetic")
        let items = [assumption("a", key: "search", value: "demo"), assumption("b", key: "historic", value: "old", end: "2026-11-22"), assumption("c", key: "editorial", value: "private budget")]
        let links = [ProjectMemoryStore.SeedDependency(project: "synthetic", decisionKey: "demo", assumptionKey: "search"),
                     .init(project: "synthetic", decisionKey: "demo", assumptionKey: "historic"),
                     .init(project: "synthetic", decisionKey: "editorial", assumptionKey: "editorial")]
        try store.seed(.init(id: "seed", evidence: [evidence], assumptions: items, dependencies: links)) { _ in true }
        now = Date(timeIntervalSince1970: 300)
        try store.addDependency(project: "synthetic", decisionKey: "demo", assumptionKey: "missing")
        let before = try Data(contentsOf: url)
        guard case let .available(snapshot) = read(url) else { return XCTFail("expected available snapshot") }
        XCTAssertEqual(snapshot.dependencies.map(\.key), ["historic", "missing", "search"])
        XCTAssertEqual(snapshot.dependencies[0].issues, [.missing])
        XCTAssertTrue(snapshot.dependencies[0].applicable.isEmpty)
        XCTAssertEqual(snapshot.dependencies[0].historical.map(\.assumption.value), ["old"])
        XCTAssertEqual(snapshot.dependencies[1].issues, [.missing])
        XCTAssertTrue(snapshot.dependencies[1].historical.isEmpty)
        XCTAssertEqual(snapshot.dependencies[2].applicable.map(\.assumption.value), ["demo"])
        XCTAssertEqual(snapshot.dependencies[2].applicable.first?.evidence.digest, digest)
        guard case let .available(earlier) = read(url, known: 250) else { return XCTFail("expected earlier snapshot") }
        XCTAssertEqual(earlier.dependencies.map(\.key), ["historic", "search"])
        guard case let .available(beforeSeed) = read(url, known: 199) else { return XCTFail("expected empty snapshot") }
        XCTAssertTrue(beforeSeed.dependencies.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), before)
    }
    func testConflictingVersionsAndClosureAreExplicit() throws {
        let url = try location(); var now = Date(timeIntervalSince1970: 200)
        let store = try ProjectMemoryStore(url: url, clock: { now })
        let evidence = ProjectMemoryStore.Evidence(digest: digest, locator: "/synthetic/receipt", kind: "synthetic")
        try store.seed(.init(id: "seed", evidence: [evidence], assumptions: [assumption("a", key: "search", value: "one"), assumption("b", key: "search", value: "two", version: 2)], dependencies: [.init(project: "synthetic", decisionKey: "demo", assumptionKey: "search")])) { _ in true }
        now = Date(timeIntervalSince1970: 201); try store.closeAssumption(id: "c1", assumptionID: "a", validUntil: "2026-11-23", evidenceDigest: digest)
        now = Date(timeIntervalSince1970: 202); try store.closeAssumption(id: "c2", assumptionID: "a", validUntil: "2026-11-24", evidenceDigest: digest)
        guard case let .available(snapshot) = read(url) else { return XCTFail("expected available snapshot") }
        XCTAssertTrue(snapshot.dependencies[0].issues.contains(.conflictingVersions))
        XCTAssertTrue(snapshot.dependencies[0].issues.contains(.conflictingClosures))
        XCTAssertEqual(snapshot.dependencies[0].applicable.count, 2)
    }
    func testAbsentSymlinkAndIncompatibleNeverCreateOrModify() throws {
        let url = try location(), directory = url.deletingLastPathComponent()
        guard case .unavailable(.missing) = read(url) else { return XCTFail("missing must be unavailable") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let target = directory.appendingPathComponent("target")
        let bytes = Data("not sqlite".utf8)
        XCTAssertTrue(FileManager.default.createFile(atPath: target.path, contents: bytes, attributes: [.posixPermissions: 0o600]))
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        guard case .unavailable(.unsafePath) = read(url) else { return XCTFail("symlink must be unavailable") }
        guard case .unavailable(.incompatible) = read(target) else { return XCTFail("invalid database must be unavailable") }
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), Set(["memory.sqlite", "target"]))
    }
    func testLegacyDependencyIsUnknownNotHistoricallyKnown() throws {
        let url = try location(); var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let sql = """
        PRAGMA application_id=1347241293; PRAGMA user_version=2;
        CREATE TABLE dependencies (project TEXT NOT NULL, decision_key TEXT NOT NULL, assumption_key TEXT NOT NULL, PRIMARY KEY(project,decision_key,assumption_key));
        CREATE TABLE assumptions (id TEXT PRIMARY KEY, project TEXT, key TEXT, version INTEGER, valid_from TEXT, valid_until TEXT, learned_at REAL, evidence_digest TEXT, search_text TEXT, payload BLOB);
        CREATE TABLE evidence (digest TEXT PRIMARY KEY, payload BLOB);
        CREATE TABLE closures (id TEXT PRIMARY KEY, assumption_id TEXT, valid_until TEXT, learned_at REAL, evidence_digest TEXT);
        INSERT INTO dependencies VALUES ('synthetic','demo','legacy');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK); sqlite3_close(db)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let store = try ProjectMemoryStore(url: url, migrateExisting: true)
        _ = store
        guard case let .available(snapshot) = read(url, known: 100) else { return XCTFail("expected v3 snapshot") }
        XCTAssertEqual(snapshot.dependencies.map(\.key), ["legacy"])
        XCTAssertEqual(snapshot.dependencies[0].issues, [.legacyUnknown])
        XCTAssertTrue(snapshot.dependencies[0].applicable.isEmpty)
    }

    func testExcessiveRowsAndOversizedBlobReturnReadLimit() throws {
        let rowsURL = try location(); let rowsStore = try ProjectMemoryStore(url: rowsURL)
        var db: OpaquePointer?; XCTAssertEqual(sqlite3_open(rowsURL.path, &db), SQLITE_OK)
        let sql = "WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<4097) INSERT INTO dependencies(project,decision_key,assumption_key,learned_at) SELECT 'synthetic','demo',printf('key-%04d',x),1 FROM n"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK); sqlite3_close(db)
        guard case .unavailable(.readLimit) = read(rowsURL) else { return XCTFail("row cap must fail closed") }
        _ = rowsStore

        let blobURL = try location(); let store = try ProjectMemoryStore(url: blobURL, clock: { Date(timeIntervalSince1970: 200) })
        let evidence = ProjectMemoryStore.Evidence(digest: digest, locator: "/synthetic/receipt", kind: "synthetic")
        try store.seed(.init(id: "seed", evidence: [evidence], assumptions: [assumption("a", key: "search", value: "demo")], dependencies: [.init(project: "synthetic", decisionKey: "demo", assumptionKey: "search")])) { _ in true }
        XCTAssertEqual(sqlite3_open(blobURL.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "UPDATE assumptions SET payload=zeroblob(65537)", nil, nil, nil), SQLITE_OK); sqlite3_close(db)
        guard case .unavailable(.readLimit) = read(blobURL) else { return XCTFail("blob cap must fail closed") }
    }
}
