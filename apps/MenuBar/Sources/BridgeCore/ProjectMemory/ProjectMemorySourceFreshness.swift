import Foundation
import CryptoKit
import Darwin

/// Fingerprint comparison for an explicitly approved decision source. A match
/// means only that bytes match the pinned digest, not that claims are true,
/// current, complete, or authorized. It never retains source bytes or writes.
public enum ProjectMemorySourceFreshness {
    public enum State: Equatable, Sendable { case matchingBytes, changed, missing, unreadable }
    public enum DateBasis: Equatable, Sendable { case profile, source }
    public struct Source: Sendable {
        public let decisionKey: String
        public let label: String
        public let path: String
        public let expectedDigest: String
        /// The profile's recorded date, not a date inferred from refresh.
        public let recordedAt: String?
        public let dateBasis: DateBasis
        public init(decisionKey: String, label: String, path: String, expectedDigest: String, recordedAt: String? = nil, dateBasis: DateBasis = .profile) {
            self.decisionKey = decisionKey; self.label = label; self.path = path; self.expectedDigest = expectedDigest; self.recordedAt = recordedAt; self.dateBasis = dateBasis
        }
    }
    public struct Review: Equatable, Sendable {
        public let decisionKey: String
        public let label: String
        public let expectedDigest: String
        public let state: State
        public let recordedAt: String?
        public let dateBasis: DateBasis
        /// Start of this individual descriptor/hash check, not a shared scan time.
        public let checkedAt: Date
    }
    public static func inspect(_ source: Source, checkedAt: Date = Date()) -> Review {
        func result(_ state: State) -> Review {
            Review(decisionKey: source.decisionKey, label: source.label, expectedDigest: source.expectedDigest, state: state,
                   recordedAt: source.dateBasis == .source && state != .matchingBytes ? nil : source.recordedAt,
                   dateBasis: source.dateBasis, checkedAt: checkedAt)
        }
        let pieces = source.path.split(separator: "/", omittingEmptySubsequences: false)
        guard !source.decisionKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !source.label.isEmpty, source.label.utf8.count <= 80, !source.label.contains("\n"), !source.label.contains("\r"),
              source.path.hasPrefix("/"), !source.path.contains("\0"), !source.path.contains("://"),
              !pieces.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              source.expectedDigest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              checkedAt.timeIntervalSince1970.isFinite else { return result(.unreadable) }
        let parent = (source.path as NSString).deletingLastPathComponent
        guard let canonical = realpath(parent, nil) else { return result(errno == ENOENT ? .missing : .unreadable) }
        defer { free(canonical) }
        guard parent == String(cString: canonical) else { return result(.unreadable) }
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return result(errno == ENOENT ? .missing : .unreadable) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat(), named = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size >= 0, before.st_size <= 4_194_304,
              let bytes = try? handle.read(upToCount: 4_194_305), bytes.count == Int(before.st_size),
              fstat(fd, &after) == 0, lstat(source.path, &named) == 0,
              before.st_dev == named.st_dev, before.st_ino == named.st_ino, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { return result(.unreadable) }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return result(digest == source.expectedDigest ? .matchingBytes : .changed)
    }
}
