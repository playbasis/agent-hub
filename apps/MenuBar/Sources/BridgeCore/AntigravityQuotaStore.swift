import Darwin
import Foundation

/// Local, user-entered readings only. Not a provider balance or routing input.
/// New records are immutable; the legacy single JSON file is never rewritten.
public struct AntigravityQuotaStore: Sendable {
    private static let recordLimit = 4_096
    private static let maximumBytes = 4_096
    private let support: URL

    public init(applicationSupport: URL = BridgePaths.applicationSupport) {
        support = applicationSupport
    }

    private var directory: URL { support.appendingPathComponent("AntigravityQuota", isDirectory: true) }
    private var legacyFile: URL { support.appendingPathComponent("antigravity-quota-observation.json") }

    public func history(now: Date = Date()) throws -> [AntigravityQuotaObservation] {
        let legacy = AntigravityQuotaObservation.read(url: legacyFile.standardizedFileURL.resolvingParent, now: now)
        var info = stat()
        if lstat(directory.path, &info) == -1, errno == ENOENT { return legacy.map { [$0] } ?? [] }
        let folder = try openPrivateDirectory()
        defer { close(folder) }
        var records: [String: AntigravityQuotaObservation] = [:]
        for name in try names(in: directory, verify: folder) {
            let data = try readRecord(named: name, from: folder)
            guard name == Self.fileName(data), let reading = AntigravityQuotaObservation.decode(data, now: now) else {
                throw BridgeError.configuration("A saved Antigravity reading is damaged or dated in the future.")
            }
            records[name] = reading
        }
        if let legacy { records[Self.fileName(try BridgeJSON.compactEncoder.encode(legacy))] = legacy }
        return records.sorted {
            let lhs = $0.value.date ?? .distantPast, rhs = $1.value.date ?? .distantPast
            return lhs == rhs ? $0.key > $1.key : lhs > rhs
        }.map(\.value)
    }

    public func save(_ reading: AntigravityQuotaObservation, now: Date = Date()) throws {
        guard reading.isValid(now: now) else { throw BridgeError.invalidRequest("This Antigravity reading is invalid.") }
        let data = try BridgeJSON.compactEncoder.encode(reading)
        guard data.count <= Self.maximumBytes else { throw BridgeError.invalidRequest("The quota reading is too large.") }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if mkdir(directory.path, mode_t(0o700)) == -1, errno != EEXIST { throw failure() }
        let folder = try openPrivateDirectory()
        defer { close(folder) }
        let lock = openat(folder, ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
        guard lock >= 0 else { throw failure() }
        defer { close(lock) }
        var info = stat()
        guard fstat(lock, &info) == 0, Self.privateRegular(info),
              flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw failure() }
        defer { flock(lock, LOCK_UN) }
        let name = Self.fileName(data), known = try names(in: directory, verify: folder)
        if known.contains(name) {
            guard try readRecord(named: name, from: folder) == data else { throw failure() }
            return
        }
        guard known.count < Self.recordLimit else { throw BridgeError.configuration("Antigravity quota history is full.") }
        let staged = ".pending-" + UUID().uuidString
        let file = openat(folder, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard file >= 0 else { throw failure() }
        defer { close(file); unlinkat(folder, staged, 0) }
        guard fchmod(file, mode_t(0o600)) == 0 else { throw failure() }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(file, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if written == -1, errno == EINTR { continue }
                guard written > 0 else { throw failure() }
                offset += written
            }
        }
        // Exclusive rename publishes only complete owner-only records.
        guard fsync(file) == 0, renameatx_np(folder, staged, folder, name, UInt32(RENAME_EXCL)) == 0 else { throw failure() }
        _ = fsync(folder)
    }

    private func openPrivateDirectory() throws -> Int32 {
        let path = directory.path
        guard directory.isFileURL, directory.resolvingSymlinksInPath().path == directory.resolvingParent.path else { throw failure() }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw failure() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw failure()
        }
        return fd
    }

    private func names(in directory: URL, verify folder: Int32) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".json") }
        var opened = stat(), named = stat()
        guard names.count <= Self.recordLimit, fstat(folder, &opened) == 0, lstat(directory.path, &named) == 0,
              opened.st_dev == named.st_dev, opened.st_ino == named.st_ino else { throw failure() }
        return names
    }

    private func readRecord(named name: String, from directory: Int32) throws -> Data {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw failure() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, Self.privateRegular(info), info.st_size > 0, info.st_size <= Self.maximumBytes else { throw failure() }
        // Read the full bounded file. FileHandle may return a short read.
        var data = Data()
        while data.count < info.st_size {
            guard let part = try handle.read(upToCount: Int(info.st_size) - data.count), !part.isEmpty else { throw failure() }
            data.append(part)
        }
        return data
    }

    private static func privateRegular(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() && info.st_mode & 0o077 == 0 && info.st_nlink == 1
    }

    private static func fileName(_ bytes: Data) -> String { TraceCrypto.digest(bytes) + ".json" }

    private func failure() -> BridgeError {
        .configuration("Private Antigravity quota history couldn’t be accessed. Check folder permissions, available space, or try again.")
    }
}

private extension URL {
    /// Resolve aliases such as /var to /private/var without following the
    /// record itself; the leaf is required to be a regular non-linked file.
    var resolvingParent: URL { deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(lastPathComponent) }
}
