import Foundation
import CryptoKit
import Darwin

/// Narrow local observation only. Hashes establish byte identity, not source
/// authority or consumer authentication. `partner-import-ack/1` below is a
/// conservative candidate contract; no retained real consumer ACK schema has
/// been verified for it. Even complete reported acknowledgements remain unconfirmed
/// until a separate authorized importer verification establishes their origin.
public enum PartnerImportEvidence {
    public struct ApprovedSource: Sendable {
        public let path: String
        public let expectedDigest: String
        public init(path: String, expectedDigest: String) { self.path = path; self.expectedDigest = expectedDigest }
    }
    public struct Revision: Hashable, Sendable {
        public let syncID: String
        public let revision: Int
        public let fingerprint: String
    }
    public enum State: Equatable, Sendable {
        case invalidConfiguration, feedMissing, feedUnreadable, feedChanged, feedFuture
        case noExpectedACKSource, ackMissing, ackUnreadable, ackChanged, ackFuture
        case partialReported, allTargetsReported, conflicting
    }
    public struct ACKObservation: Equatable, Sendable {
        public let digest: String
        public let recordedAt: Date
    }
    public struct Review: Sendable {
        public let state: State
        public let feedObservedAt: Date?
        public let feedDigest: String?
        /// IDs and versions are the receipt author's aggregate report; the
        /// adapter does not independently fetch or verify each feed page.
        public let sourceReportedTargetRevisions: [Revision]
        /// Counts are present only when every expected ACK file was readable,
        /// pinned and structurally valid. They count reports, not imports.
        public let reportedAccepted: Int?
        public let reportedRejected: Int?
        public let ignoredNonTargetEntries: Int?
        public let ackObservations: [ACKObservation]
        public var ackDigests: [String] { ackObservations.map(\.digest) }
        public var ackRecordedAt: [Date] { ackObservations.map(\.recordedAt) }
        public var independentlyConfirmed: Bool { false }
    }
    public static func review(feed: ApprovedSource, expectedFeedStatus: String, consumer: String, environment: String, ackSources: [ApprovedSource]?, asOf: Date = Date()) -> Review {
        func result(_ state: State, feedAt: Date? = nil, targets: [Revision] = [], accepted: Int? = nil, rejected: Int? = nil, ignored: Int? = nil, acknowledgements: [ACKObservation] = []) -> Review {
            Review(state: state, feedObservedAt: feedAt, feedDigest: feedAt == nil ? nil : feed.expectedDigest,
                   sourceReportedTargetRevisions: targets, reportedAccepted: accepted, reportedRejected: rejected,
                   ignoredNonTargetEntries: ignored, ackObservations: acknowledgements)
        }
        // This adapter is only for the inspected hosted production receipt;
        // practice ACKs cannot be joined to its production revision set.
        guard token(consumer), token(expectedFeedStatus), environment == "production", (ackSources?.count ?? 0) <= 8,
              asOf.timeIntervalSince1970.isFinite else { return result(.invalidConfiguration) }
        let feedBytes: Data
        switch read(feed) {
        case .missing: return result(.feedMissing)
        case .unreadable: return result(.feedUnreadable)
        case .changed: return result(.feedChanged)
        case .bytes(let bytes): feedBytes = bytes
        }
        guard let raw = try? JSONDecoder().decode(Feed.self, from: feedBytes),
              ProjectRecoveryRehearsal.hasDistinctJSONKeys(feedBytes),
              raw.status == expectedFeedStatus,
              raw.hostedReview.data == "live",
              raw.partnerWireReceipt.methods == ["GET"],
              (1...100).contains(raw.publishedVerifiedRevisions.count),
              raw.partnerWireReceipt.exactPublishedRevisions == raw.publishedVerifiedRevisions.count,
              raw.partnerWireReceipt.pending.status == 200, raw.partnerWireReceipt.catalog.status == 200,
              let feedAt = timestamp(raw.partnerWireReceipt.observedAtUtc) else { return result(.feedUnreadable) }
        guard feedAt <= asOf else { return result(.feedFuture, feedAt: feedAt) }
        var targets: [Revision] = []
        for record in raw.publishedVerifiedRevisions {
            guard let id = uuid(record.sync_id), record.revision > 0, record.current_revision == record.revision, digestValid(record.record_fingerprint) else { return result(.feedUnreadable) }
            targets.append(Revision(syncID: id, revision: record.revision, fingerprint: record.record_fingerprint))
        }
        let targetIDs = Set(targets.map(\.syncID))
        guard targetIDs.count == targets.count,
              let pendingIDs = normalizedIDs(raw.partnerWireReceipt.pending.matchingSyncIds), pendingIDs == targetIDs,
              let catalogIDs = normalizedIDs(raw.partnerWireReceipt.catalog.matchingSyncIds), catalogIDs == targetIDs else { return result(.feedUnreadable) }
        targets.sort { ($0.syncID, $0.revision, $0.fingerprint) < ($1.syncID, $1.revision, $1.fingerprint) }
        guard let ackSources, !ackSources.isEmpty else { return result(.noExpectedACKSource, feedAt: feedAt, targets: targets) }
        var outcomes: [Revision: Set<String>] = [:], seenReceipts: [String: String] = [:], seenDigests = Set<String>()
        var observations: [ACKObservation] = [], ignored = 0, conflict = false
        let byRevision = Dictionary(uniqueKeysWithValues: targets.map { ("\($0.syncID):\($0.revision)", $0) })
        for source in ackSources {
            let bytes: Data
            switch read(source) {
            case .missing: return result(.ackMissing, feedAt: feedAt, targets: targets)
            case .unreadable: return result(.ackUnreadable, feedAt: feedAt, targets: targets)
            case .changed: return result(.ackChanged, feedAt: feedAt, targets: targets)
            case .bytes(let data): bytes = data
            }
            guard let ack = try? JSONDecoder().decode(Ack.self, from: bytes), ack.schema == "partner-import-ack/1",
                  ProjectRecoveryRehearsal.hasDistinctJSONKeys(bytes),
                  let receiptID = uuid(ack.receiptID), ack.consumer == consumer, ack.environment == environment,
                  token(ack.issuer), let observed = timestamp(ack.recordedAt), ack.entries.count <= 100 else { return result(.ackUnreadable, feedAt: feedAt, targets: targets) }
            guard observed <= asOf else { return result(.ackFuture, feedAt: feedAt, targets: targets, acknowledgements: [.init(digest: source.expectedDigest, recordedAt: observed)]) }
            if let prior = seenReceipts[receiptID], prior != source.expectedDigest { conflict = true }
            seenReceipts[receiptID] = source.expectedDigest
            guard seenDigests.insert(source.expectedDigest).inserted else { continue }
            observations.append(ACKObservation(digest: source.expectedDigest, recordedAt: observed))
            for entry in ack.entries {
                guard let id = uuid(entry.syncID), entry.revision > 0, digestValid(entry.fingerprint), ["accepted", "rejected"].contains(entry.outcome) else { return result(.ackUnreadable, feedAt: feedAt, targets: targets) }
                guard let target = byRevision["\(id):\(entry.revision)"] else { ignored += 1; continue }
                guard target.fingerprint == entry.fingerprint else { conflict = true; continue }
                outcomes[target, default: []].insert(entry.outcome)
            }
        }
        if outcomes.values.contains(where: { $0.count > 1 }) { conflict = true }
        if conflict { return result(.conflicting, feedAt: feedAt, targets: targets, acknowledgements: observations.sorted { $0.digest < $1.digest }) }
        let accepted = outcomes.values.filter { $0.contains("accepted") }.count
        let rejected = outcomes.values.filter { $0.contains("rejected") }.count
        let state: State = accepted == targets.count && rejected == 0 ? .allTargetsReported : .partialReported
        return result(state, feedAt: feedAt, targets: targets, accepted: accepted, rejected: rejected, ignored: ignored, acknowledgements: observations.sorted { $0.digest < $1.digest })
    }

    private struct Feed: Decodable {
        struct HostedReview: Decodable { let data: String }
        struct Wire: Decodable {
            struct Page: Decodable { let status: Int; let matchingSyncIds: [String] }
            let observedAtUtc: String; let methods: [String]; let exactPublishedRevisions: Int; let pending: Page; let catalog: Page
        }
        struct Record: Decodable { let sync_id: String; let revision: Int; let current_revision: Int; let record_fingerprint: String }
        let status: String; let hostedReview: HostedReview; let partnerWireReceipt: Wire; let publishedVerifiedRevisions: [Record]
    }
    /// Candidate metadata only; this format is not an authenticated ACK protocol.
    private struct Ack: Decodable {
        struct Entry: Decodable { let syncID: String; let revision: Int; let fingerprint: String; let outcome: String }
        let schema: String, receiptID: String, consumer: String, environment: String, issuer: String, recordedAt: String
        let entries: [Entry]
    }
    private enum Read { case bytes(Data), missing, unreadable, changed }
    private static func read(_ source: ApprovedSource) -> Read {
        let parts = source.path.split(separator: "/", omittingEmptySubsequences: false)
        guard source.path.hasPrefix("/"), !source.path.contains("\0"), !source.path.contains("://"),
              !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              digestValid(source.expectedDigest) else { return .unreadable }
        let parent = (source.path as NSString).deletingLastPathComponent
        guard let resolved = realpath(parent, nil) else { return errno == ENOENT ? .missing : .unreadable }
        defer { free(resolved) }
        guard parent == String(cString: resolved) else { return .unreadable }
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? handle.close() }
        var before = stat(), after = stat(), named = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size >= 0, before.st_size <= 1_048_576,
              let data = try? handle.read(upToCount: 1_048_577), data.count == Int(before.st_size),
              fstat(fd, &after) == 0, lstat(source.path, &named) == 0, before.st_dev == named.st_dev, before.st_ino == named.st_ino,
              after.st_size == before.st_size, after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { return .unreadable }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == source.expectedDigest ? .bytes(data) : .changed
    }
    private static func digestValid(_ value: String) -> Bool { value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
    private static func token(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 128 && value == value.trimmingCharacters(in: .whitespacesAndNewlines) && !value.contains("\n") && !value.contains("\r") }
    private static func uuid(_ value: String) -> String? { guard value.count == 36, let id = UUID(uuidString: value) else { return nil }; return id.uuidString.lowercased() }
    private static func normalizedIDs(_ ids: [String]) -> Set<String>? {
        let values = ids.compactMap(uuid)
        guard (1...100).contains(ids.count), values.count == ids.count, Set(values).count == ids.count else { return nil }
        return Set(values)
    }
    private static func timestamp(_ value: String) -> Date? {
        guard let parsed = ProjectSourceObservation.ObservedDate.parse(value), case let .timestamp(date) = parsed else { return nil }
        return date
    }
}
