import Foundation
import CryptoKit
import Darwin

/// Explicit local import only. Source bytes never enter the store or FTS.
/// The parent directories and source writers must be trusted: descriptor and
/// digest checks cannot prevent a malicious same-UID process changing a file
/// after the last check and before SQLite commits.
public enum ProjectMemorySeedImporter {
    public enum Failure: String, Error, LocalizedError, Equatable {
        case invalidArguments, invalidManifest, manifestUnavailable, manifestChanged
        case sourceMissing, sourceUnreadable, sourceChanged, invalidStoreDirectory
        public var errorDescription: String? { "Project Memory import: \(rawValue)" }
    }
    public struct Request {
        public let manifestPath: String
        public let manifestDigest: String
        public let storeDirectory: String
        public let apply: Bool
        public init(arguments: [String]) throws {
            guard arguments.first == "import" else { throw Failure.invalidArguments }
            var values: [String: String] = [:], apply = false, i = 1
            while i < arguments.count {
                let item = arguments[i]
                if item == "--apply" {
                    guard !apply else { throw Failure.invalidArguments }; apply = true; i += 1
                } else {
                    guard ["--manifest", "--manifest-sha256", "--store-dir"].contains(item), values[item] == nil,
                          i + 1 < arguments.count, !arguments[i + 1].hasPrefix("--") else { throw Failure.invalidArguments }
                    values[item] = arguments[i + 1]; i += 2
                }
            }
            guard let path = values["--manifest"], path.hasPrefix("/"),
                  let digest = values["--manifest-sha256"], Self.digestOK(digest),
                  let directory = values["--store-dir"], directory.hasPrefix("/") else { throw Failure.invalidArguments }
            manifestPath = path; manifestDigest = digest; storeDirectory = directory; self.apply = apply
        }
        private static func digestOK(_ value: String) -> Bool { value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
    }
    public struct Result: Encodable {
        public let status: String
        public let assumptions: Int
        public let evidence: Int
        public let dependencies: Int
        public let learnedAt: Date?
    }

    /// Dry-run validates the complete manifest and source descriptors without
    /// opening or creating any database. Apply always repeats all validation.
    public static func execute(_ request: Request) throws -> Result {
        try execute(request, storeFactory: { try ProjectMemoryStore(url: $0) })
    }
    static func execute(_ request: Request, storeFactory: (URL) throws -> ProjectMemoryStore) throws -> Result {
        let manifest = try PinnedFile(path: request.manifestPath, privateOwnerOnly: true, maximumBytes: 1_048_576, manifest: true)
        let bytes = try manifest.bytes()
        guard digest(bytes) == request.manifestDigest else { throw Failure.manifestChanged }
        try validateShape(bytes)
        guard let input = try? JSONDecoder().decode(Manifest.self, from: bytes), input.schema == "project-memory-seed/1",
              validInput(input) else { throw Failure.invalidManifest }
        var files: [String: PinnedFile] = [:]
        for item in input.evidence {
            let file = try PinnedFile(path: item.locator, privateOwnerOnly: false, maximumBytes: 8_388_608, manifest: false)
            guard digest(try file.bytes()) == item.digest else { throw Failure.sourceChanged }
            files[item.digest] = file
        }
        let assumptions = input.assumptions.map { item in
            ProjectMemoryStore.Assumption(id: item.id, project: item.project, key: item.key, version: item.version,
                valueType: item.valueType, value: item.value, scope: item.scope, owner: item.owner,
                evidenceRequirement: item.evidenceRequirement, evidenceDigest: item.evidenceDigest,
                sourceLocator: item.sourceLocator, recheckCondition: item.recheckCondition,
                validFrom: item.validFrom, validUntil: item.validUntil, learnedAt: Date(timeIntervalSince1970: 0),
                redactedSearchText: item.redactedSearchText)
        }
        let batch = ProjectMemoryStore.SeedBatch(id: input.batchID, evidence: input.evidence, assumptions: assumptions, dependencies: input.dependencies)
        guard request.apply else { return Result(status: "validated", assumptions: assumptions.count, evidence: files.count, dependencies: input.dependencies.count, learnedAt: nil) }
        // The store enforces canonical private directory and database identity.
        guard digest(try manifest.bytes()) == request.manifestDigest else { throw Failure.manifestChanged }
        let directory = URL(fileURLWithPath: request.storeDirectory, isDirectory: true)
        let store = try storeFactory(directory.appendingPathComponent("project-memory.sqlite"))
        let learned = try store.seed(batch) { evidence in
            guard let source = files[evidence.digest] else { throw Failure.sourceUnreadable }
            guard digest(try manifest.bytes()) == request.manifestDigest else { throw Failure.manifestChanged }
            guard digest(try source.bytes()) == evidence.digest else { throw Failure.sourceChanged }
            return true
        }
        return Result(status: "imported", assumptions: assumptions.count, evidence: files.count, dependencies: input.dependencies.count, learnedAt: learned)
    }

    private struct Manifest: Decodable {
        let schema: String, batchID: String
        let evidence: [ProjectMemoryStore.Evidence]
        let assumptions: [InputAssumption]
        let dependencies: [ProjectMemoryStore.SeedDependency]
    }
    private struct InputAssumption: Decodable {
        let id: String, project: String, key: String, valueType: String, value: String, scope: String, owner: String
        let evidenceRequirement: String, evidenceDigest: String, sourceLocator: String, recheckCondition: String
        let validFrom: String, validUntil: String?, redactedSearchText: String
        let version: Int
    }
    private static func validateShape(_ data: Data) throws {
        var scanner = JSONKeyScanner(bytes: Array(data))
        try scanner.check()
        guard let json = try? JSONSerialization.jsonObject(with: data), let root = json as? [String: Any],
              Set(root.keys) == Set(["schema", "batchID", "evidence", "assumptions", "dependencies"]),
              let evidence = root["evidence"] as? [[String: Any]], let assumptions = root["assumptions"] as? [[String: Any]],
              let links = root["dependencies"] as? [[String: Any]],
              evidence.allSatisfy({ Set($0.keys) == Set(["digest", "locator", "kind"]) }),
              assumptions.allSatisfy({ Set($0.keys) == Set(["id", "project", "key", "version", "valueType", "value", "scope", "owner", "evidenceRequirement", "evidenceDigest", "sourceLocator", "recheckCondition", "validFrom", "validUntil", "redactedSearchText"]) }),
              links.allSatisfy({ Set($0.keys) == Set(["project", "decisionKey", "assumptionKey"]) }) else { throw Failure.invalidManifest }
    }

    /// JSONDecoder discards duplicate members. Scan the original bytes first,
    /// decoding member names so e.g. "key" and "\u006bey" collide.
    private struct JSONKeyScanner {
        let bytes: [UInt8]
        var position = 0
        mutating func check() throws {
            // Use Foundation to validate complete JSON syntax before walking.
            guard (try? JSONSerialization.jsonObject(with: Data(bytes))) != nil else { throw Failure.invalidManifest }
            try value(depth: 0); space()
            guard position == bytes.count else { throw Failure.invalidManifest }
        }
        mutating func space() { while position < bytes.count && [9, 10, 13, 32].contains(bytes[position]) { position += 1 } }
        mutating func value(depth: Int) throws {
            guard depth <= 64 else { throw Failure.invalidManifest }
            space(); guard position < bytes.count else { throw Failure.invalidManifest }
            switch bytes[position] {
            case 123:
                position += 1; space(); var keys = Set<String>()
                if position < bytes.count && bytes[position] == 125 { position += 1; return }
                while true {
                    space(); let key = try string()
                    guard keys.insert(key).inserted else { throw Failure.invalidManifest }
                    space(); guard position < bytes.count && bytes[position] == 58 else { throw Failure.invalidManifest }
                    position += 1; try value(depth: depth + 1); space()
                    guard position < bytes.count else { throw Failure.invalidManifest }
                    if bytes[position] == 125 { position += 1; return }
                    guard bytes[position] == 44 else { throw Failure.invalidManifest }; position += 1
                }
            case 91:
                position += 1; space()
                if position < bytes.count && bytes[position] == 93 { position += 1; return }
                while true {
                    try value(depth: depth + 1); space()
                    guard position < bytes.count else { throw Failure.invalidManifest }
                    if bytes[position] == 93 { position += 1; return }
                    guard bytes[position] == 44 else { throw Failure.invalidManifest }; position += 1
                }
            case 34: _ = try string()
            default:
                let start = position
                while position < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[position]) { position += 1 }
                guard position > start else { throw Failure.invalidManifest }
            }
        }
        mutating func string() throws -> String {
            guard position < bytes.count, bytes[position] == 34 else { throw Failure.invalidManifest }
            let start = position; position += 1
            while position < bytes.count {
                let byte = bytes[position]; position += 1
                if byte == 92 { guard position < bytes.count else { throw Failure.invalidManifest }; position += 1; continue }
                if byte == 34 {
                    var encoded = Data([91]); encoded.append(contentsOf: bytes[start..<position]); encoded.append(93)
                    guard let array = try? JSONSerialization.jsonObject(with: encoded) as? [String], let value = array.first else { throw Failure.invalidManifest }
                    return value
                }
            }
            throw Failure.invalidManifest
        }
    }
    private static func validInput(_ input: Manifest) -> Bool {
        let words: Set<String> = ["production", "database", "authority", "schema", "manifest", "search", "acceptance", "demo", "promotion", "partner", "import", "confirmation", "rule", "editorial", "pilot", "direct", "cost", "cap", "practice-sweep", "practice", "discovery", "ranking", "recovery", "feed", "release"]
        func bounded(_ s: String) -> Bool { !s.isEmpty && s.utf8.count <= 4096 && !s.contains("\n") && !s.contains("\r") }
        func safe(_ s: String) -> Bool {
            bounded(s) && s.range(of: "(?i)(sk-[a-z0-9_-]{12,}|(api[_-]?key|access[_-]?token|password|secret)\\s*[:=]\\s*\\S+|-----begin [a-z ]*private key-----)", options: .regularExpression) == nil
        }
        func day(_ s: String) -> Bool {
            guard s.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { return false }
            let p = s.split(separator: "-").compactMap { Int($0) }
            guard p.count == 3, (1...9999).contains(p[0]), (1...12).contains(p[1]) else { return false }
            let leap = p[0] % 4 == 0 && (p[0] % 100 != 0 || p[0] % 400 == 0)
            return (1...[31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][p[1]-1]).contains(p[2])
        }
        guard safe(input.batchID), (1...1000).contains(input.evidence.count), (1...1000).contains(input.assumptions.count), input.dependencies.count <= 5000,
              Set(input.evidence.map(\.digest)).count == input.evidence.count,
              input.evidence.allSatisfy({ $0.locator.hasPrefix("/") && bounded($0.locator) && safe($0.kind) && $0.digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }),
              Set(input.assumptions.map(\.id)).count == input.assumptions.count,
              Set(input.assumptions.map { "\($0.project)\u{1f}\($0.key)\u{1f}\($0.version)" }).count == input.assumptions.count,
              Set(input.dependencies.map { "\($0.project)\u{1f}\($0.decisionKey)\u{1f}\($0.assumptionKey)" }).count == input.dependencies.count else { return false }
        for a in input.assumptions {
            guard [a.id,a.project,a.key,a.valueType,a.value,a.scope,a.owner,a.evidenceRequirement,a.recheckCondition].allSatisfy(safe),
                  a.version > 0, day(a.validFrom), a.validUntil.map(day) ?? true, a.validUntil.map({ $0 > a.validFrom }) ?? true,
                  input.evidence.contains(where: { $0.digest == a.evidenceDigest && $0.locator == a.sourceLocator }),
                  a.redactedSearchText.range(of: "^[a-z]+( [a-z]+)*$", options: .regularExpression) != nil,
                  a.redactedSearchText.utf8.count <= 1024,
                  a.redactedSearchText.split(separator: " ").allSatisfy({ words.contains(String($0)) }) else { return false }
        }
        return input.dependencies.allSatisfy { link in
            safe(link.project) && safe(link.decisionKey) && safe(link.assumptionKey) && input.assumptions.contains { $0.project == link.project && $0.key == link.assumptionKey }
        }
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private final class PinnedFile {
        let path: String, fd: Int32, maximumBytes: Int, isManifest: Bool
        let initial: stat
        init(path: String, privateOwnerOnly: Bool, maximumBytes: Int, manifest: Bool) throws {
            self.path = path; self.maximumBytes = maximumBytes; self.isManifest = manifest
            let bad: Failure = manifest ? .manifestUnavailable : .sourceUnreadable
            guard path.hasPrefix("/"), let canonical = realpath(path, nil) else {
                if !manifest && errno == ENOENT { throw Failure.sourceMissing }
                throw bad
            }
            defer { free(canonical) }
            guard path == String(cString: canonical) else { throw bad }
            let handle = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard handle >= 0 else { if !manifest && errno == ENOENT { throw Failure.sourceMissing }; throw bad }
            var info = stat()
            guard fstat(handle, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0,
                  info.st_size <= Int64(maximumBytes),
                  !privateOwnerOnly || (info.st_uid == getuid() && info.st_mode & 0o077 == 0 && info.st_nlink == 1) else { close(handle); throw bad }
            fd = handle; initial = info
        }
        deinit { close(fd) }
        func bytes() throws -> Data {
            let failure: Failure = isManifest ? .manifestChanged : .sourceChanged
            var before = stat(), named = stat()
            guard fstat(fd, &before) == 0, lstat(path, &named) == 0,
                  before.st_dev == initial.st_dev, before.st_ino == initial.st_ino,
                  named.st_dev == initial.st_dev, named.st_ino == initial.st_ino,
                  before.st_size == initial.st_size, before.st_size <= Int64(maximumBytes),
                  before.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
                  lseek(fd, 0, SEEK_SET) == 0 else { throw failure }
            var result = Data(), buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if count == 0 { break }
                guard count > 0, result.count + count <= maximumBytes else { throw failure }
                result.append(contentsOf: buffer.prefix(count))
            }
            var after = stat()
            guard fstat(fd, &after) == 0, result.count == Int(initial.st_size), after.st_size == initial.st_size,
                  after.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec else { throw failure }
            return result
        }
    }
}
