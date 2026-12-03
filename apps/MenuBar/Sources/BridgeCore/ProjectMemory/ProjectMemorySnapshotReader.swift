import Foundation
import SQLite3
import Darwin

/// Reads an existing private v3 or v4 register without creating, migrating, changing
/// permissions, or rebuilding its index. Like the store, this assumes a
/// trusted private directory and does not defend against a hostile same-UID
/// process replacing files between pathname checks and SQLite's open.
public enum ProjectMemorySnapshotReader {
    public enum Unavailable: Equatable { case invalidRequest, missing, unsafePath, incompatible, busy, unreadable, readLimit }
    public enum Result {
        case available(Snapshot)
        case unavailable(Unavailable)
    }
    enum ResolutionHistory {
        /// v3 can provide assumptions but has no resolution ledger.
        case legacy
        case available([ProjectMemoryStore.ResolutionRecord])
        case unavailable(Unavailable)
    }
    public struct Snapshot {
        public let project: String
        public let decisionKey: String
        public let validAt: String
        public let knownAt: Date
        public let dependencies: [Dependency]
    }
    public enum Issue: Equatable { case missing, legacyUnknown, conflictingVersions, conflictingClosures }
    public struct Item {
        public let assumption: ProjectMemoryStore.Assumption
        public let evidence: ProjectMemoryStore.Evidence
        /// Distinct closure assertions known at the requested cutoff.
        public let closureDates: [String]
    }
    public struct Dependency {
        public let key: String
        public let issues: [Issue]
        /// Only versions applicable at validAt and known at knownAt.
        public let applicable: [Item]
        /// Latest-starting prior versions only, when no version is applicable.
        /// These are historical evidence, not current values.
        public let historical: [Item]
    }

    public static func read(url: URL, project: String, decisionKey: String, validAt: String, knownAt: Date) -> Result {
        guard !project.isEmpty, !decisionKey.isEmpty, dayIsValid(validAt), knownAt.timeIntervalSince1970.isFinite else { return .unavailable(.invalidRequest) }
        do { return .available(try Connection(url: url).snapshot(project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt)) }
        catch let error as ReadError { return .unavailable(error.reason) }
        catch { return .unavailable(.unreadable) }
    }

    static func readResolutionHistory(url: URL, project: String, decisionKey: String, validAt: String, knownAt: Date) -> ResolutionHistory {
        guard ProjectMemoryStore.validResolutionQuery(project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt) else {
            return .unavailable(.invalidRequest)
        }
        do { return try Connection(url: url).resolutionHistory(project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt) }
        catch let error as ReadError { return .unavailable(error.reason) }
        catch { return .unavailable(.unreadable) }
    }

    private struct ReadError: Error { let reason: Unavailable }
    private struct ValueIdentity: Hashable { let type: String, value: String, scope: String }
    private final class Connection {
        private var db: OpaquePointer?
        private var rowsRead = 0, bytesRead = 0
        private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()
        init(url: URL) throws {
            let parent = url.deletingLastPathComponent()
            guard let canonical = realpath(parent.path, nil) else { throw ReadError(reason: .missing) }
            defer { free(canonical) }
            guard parent.path == String(cString: canonical) else { throw ReadError(reason: .unsafePath) }
            let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard directory >= 0 else { throw ReadError(reason: .unsafePath) }
            defer { close(directory) }
            var directoryInfo = stat()
            guard fstat(directory, &directoryInfo) == 0, directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o077 == 0 else { throw ReadError(reason: .unsafePath) }
            let name = url.lastPathComponent
            guard !name.isEmpty, name != ".", name != ".." else { throw ReadError(reason: .unsafePath) }
            let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw ReadError(reason: errno == ENOENT ? .missing : .unsafePath) }
            defer { close(fd) }
            var info = stat(), named = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  info.st_mode & 0o077 == 0, info.st_nlink == 1,
                  lstat(url.path, &named) == 0, named.st_dev == info.st_dev, named.st_ino == info.st_ino else { throw ReadError(reason: .unsafePath) }
            // SQLite read-only connections to WAL databases may create -shm.
            // Refuse WAL and recovery sidecars instead of risking writes or
            // silently reading an incomplete immutable snapshot.
            var header = [UInt8](repeating: 0, count: 20)
            let headerBytes = header.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
            guard headerBytes == header.count,
                  Array(header[0..<16]) == Array("SQLite format 3\0".utf8), header[18] == 1, header[19] == 1 else { throw ReadError(reason: .incompatible) }
            for suffix in ["-wal", "-shm", "-journal"] {
                var sidecar = stat()
                if fstatat(directory, name + suffix, &sidecar, AT_SYMLINK_NOFOLLOW) == 0 { throw ReadError(reason: .busy) }
                if errno != ENOENT { throw ReadError(reason: .unreadable) }
            }
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX | 0x01000000, nil) == SQLITE_OK else {
                if let db { sqlite3_close(db) }; db = nil; throw ReadError(reason: .unreadable)
            }
            do {
                var current = stat()
                guard lstat(url.path, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino else { throw ReadError(reason: .unsafePath) }
                sqlite3_busy_timeout(db, 100)
                guard try scalar("PRAGMA application_id") == 0x504D454D, (3...4).contains(try scalar("PRAGMA user_version")) else { throw ReadError(reason: .incompatible) }
            } catch { if let db { sqlite3_close(db) }; db = nil; throw error }
        }
        deinit { if let db { sqlite3_close(db) } }

        func resolutionHistory(project: String, decisionKey: String, validAt: String, knownAt: Date) throws -> ResolutionHistory {
            try exec("BEGIN")
            do {
                let version = try scalar("PRAGMA user_version")
                let result: ResolutionHistory
                if version == 3 {
                    result = .legacy
                } else if version == 4 {
                    result = .available(try ProjectMemoryStore.readResolutionRecords(db, project: project, decisionKey: decisionKey,
                                                                                     validAt: validAt, knownAt: knownAt))
                } else {
                    throw ReadError(reason: .incompatible)
                }
                try exec("COMMIT")
                return result
            } catch {
                let sqlite = sqliteFailure()
                try? exec("ROLLBACK")
                switch error {
                case ProjectMemoryStore.Failure.invalidInput: throw ReadError(reason: .invalidRequest)
                case ProjectMemoryStore.Failure.incompatibleDatabase: throw ReadError(reason: .incompatible)
                case ProjectMemoryStore.Failure.readLimit: throw ReadError(reason: .readLimit)
                case ProjectMemoryStore.Failure.database: throw sqlite
                default: throw error
                }
            }
        }

        func snapshot(project: String, decisionKey: String, validAt: String, knownAt: Date) throws -> Snapshot {
            try exec("BEGIN")
            do {
                let dependencies = try rows("SELECT assumption_key, learned_at FROM dependencies WHERE project=? AND decision_key=? ORDER BY assumption_key", [.text(project), .text(decisionKey)])
                var output: [Dependency] = []
                for row in dependencies {
                    guard let key = row.text(0) else { throw ReadError(reason: .incompatible) }
                    if row.isNull(1) { output.append(Dependency(key: key, issues: [.legacyUnknown], applicable: [], historical: [])); continue }
                    let edgeTime = row.double(1)
                    guard edgeTime.isFinite else { throw ReadError(reason: .incompatible) }
                    guard edgeTime <= knownAt.timeIntervalSince1970 else { continue }
                    let versions = try rows("SELECT payload, evidence_digest, valid_from, valid_until, learned_at FROM assumptions WHERE project=? AND key=? AND valid_from<=? AND learned_at<=? ORDER BY valid_from DESC, version DESC, id", [.text(project), .text(key), .text(validAt), .number(knownAt.timeIntervalSince1970)])
                    var present: [Item] = [], prior: [Item] = []
                    for version in versions {
                        guard let payload = version.blob(0), let digest = version.text(1),
                              let assumption = try? decoder.decode(ProjectMemoryStore.Assumption.self, from: payload),
                              assumption.project == project, assumption.key == key, assumption.evidenceDigest == digest,
                              assumption.validFrom == version.text(2), assumption.validUntil == version.text(3),
                              assumption.learnedAt.timeIntervalSince1970 == version.double(4) else { throw ReadError(reason: .incompatible) }
                        let sources = try rows("SELECT payload FROM evidence WHERE digest=?", [.text(digest)])
                        guard sources.count == 1, let source = sources[0].blob(0),
                              let evidence = try? decoder.decode(ProjectMemoryStore.Evidence.self, from: source), evidence.digest == digest,
                              evidence.locator == assumption.sourceLocator else { throw ReadError(reason: .incompatible) }
                        let ends = try rows("SELECT DISTINCT valid_until FROM closures WHERE assumption_id=? AND learned_at<=? ORDER BY valid_until", [.text(assumption.id), .number(knownAt.timeIntervalSince1970)]).compactMap { $0.text(0) }
                        let item = Item(assumption: assumption, evidence: evidence, closureDates: ends)
                        let withinFixed = assumption.validUntil.map { validAt < $0 } ?? true
                        let withinClosure = ends.count != 1 || validAt < ends[0]
                        if withinFixed && withinClosure { present.append(item) } else { prior.append(item) }
                    }
                    var issues: [Issue] = []
                    if present.isEmpty { issues.append(.missing) }
                    if present.contains(where: { $0.closureDates.count > 1 }) { issues.append(.conflictingClosures) }
                    let values = Set(present.map { ValueIdentity(type: $0.assumption.valueType, value: $0.assumption.value, scope: $0.assumption.scope) })
                    if values.count > 1 { issues.append(.conflictingVersions) }
                    // Input sorted by valid-from descending; preserve ties.
                    let latest = prior.first?.assumption.validFrom
                    let history = present.isEmpty ? prior.filter { $0.assumption.validFrom == latest } : []
                    output.append(Dependency(key: key, issues: issues, applicable: present, historical: history))
                }
                try exec("COMMIT")
                return Snapshot(project: project, decisionKey: decisionKey, validAt: validAt, knownAt: knownAt, dependencies: output)
            } catch { try? exec("ROLLBACK"); throw error }
        }

        private enum Binding { case text(String), number(Double) }
        /// Copy cells before finalizing the SQLite statement.
        private struct Row {
            let cells: [Cell]
            enum Cell { case null, text(String), number(Double), blob(Data) }
            func isNull(_ i: Int) -> Bool { if case .null = cells[i] { return true }; return false }
            func text(_ i: Int) -> String? { if case let .text(v) = cells[i] { return v }; return nil }
            func double(_ i: Int) -> Double { if case let .number(v) = cells[i] { return v }; return .nan }
            func blob(_ i: Int) -> Data? { if case let .blob(v) = cells[i] { return v }; return nil }
        }
        private func statement(_ sql: String, _ bindings: [Binding]) throws -> OpaquePointer {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw sqliteFailure() }
            for (i, value) in bindings.enumerated() {
                let code: Int32
                switch value {
                case .text(let text): code = sqlite3_bind_text(stmt, Int32(i + 1), text, -1, transient)
                case .number(let number): code = sqlite3_bind_double(stmt, Int32(i + 1), number)
                }
                guard code == SQLITE_OK else { sqlite3_finalize(stmt); throw sqliteFailure() }
            }
            return stmt
        }
        private func rows(_ sql: String, _ bindings: [Binding]) throws -> [Row] {
            let stmt = try statement(sql, bindings); defer { sqlite3_finalize(stmt) }
            var result: [Row] = []
            while true {
                let code = sqlite3_step(stmt)
                if code == SQLITE_DONE { return result }
                guard code == SQLITE_ROW else { throw sqliteFailure() }
                rowsRead += 1
                guard rowsRead <= 4096 else { throw ReadError(reason: .readLimit) }
                var cells: [Row.Cell] = []
                for i in 0..<sqlite3_column_count(stmt) {
                    switch sqlite3_column_type(stmt, i) {
                    case SQLITE_NULL: cells.append(.null)
                    case SQLITE_INTEGER, SQLITE_FLOAT: cells.append(.number(sqlite3_column_double(stmt, i)))
                    case SQLITE_TEXT:
                        let count = Int(sqlite3_column_bytes(stmt, i))
                        guard count <= 65_536, bytesRead + count <= 4_194_304 else { throw ReadError(reason: .readLimit) }
                        guard let value = sqlite3_column_text(stmt, i) else { throw ReadError(reason: .incompatible) }
                        guard let decoded = String(data: Data(bytes: value, count: count), encoding: .utf8) else { throw ReadError(reason: .incompatible) }
                        bytesRead += count; cells.append(.text(decoded))
                    case SQLITE_BLOB:
                        let count = Int(sqlite3_column_bytes(stmt, i))
                        guard count <= 65_536, bytesRead + count <= 4_194_304 else { throw ReadError(reason: .readLimit) }
                        guard let value = sqlite3_column_blob(stmt, i) else { throw ReadError(reason: .incompatible) }
                        bytesRead += count; cells.append(.blob(Data(bytes: value, count: count)))
                    default: throw ReadError(reason: .incompatible)
                    }
                }
                result.append(Row(cells: cells))
            }
        }
        private func scalar(_ sql: String) throws -> Int64 {
            let stmt = try statement(sql, []); defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw sqliteFailure() }
            return sqlite3_column_int64(stmt, 0)
        }
        private func exec(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw sqliteFailure() } }
        private func sqliteFailure() -> ReadError {
            let code = sqlite3_errcode(db)
            return ReadError(reason: code == SQLITE_BUSY || code == SQLITE_LOCKED ? .busy : .unreadable)
        }
    }
    private static func dayIsValid(_ value: String) -> Bool {
        guard value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { return false }
        let p = value.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...9999).contains(p[0]), (1...12).contains(p[1]) else { return false }
        let leap = p[0] % 4 == 0 && (p[0] % 100 != 0 || p[0] % 400 == 0)
        return (1...[31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][p[1]-1]).contains(p[2])
    }
}
