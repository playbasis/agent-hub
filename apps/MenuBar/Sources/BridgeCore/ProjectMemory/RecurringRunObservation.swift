import Foundation
import CryptoKit
import Darwin

/// Read-only adapter for an explicitly approved local recurring-run receipt.
/// Its results are observations for review, not proof of production deployment,
/// editorial approval, partner import, or an instruction to execute a run.
public enum RecurringRunObservation {
    public enum Environment: String, Codable, Equatable, Sendable { case practice, production, branch, historical }
    public enum Coverage: String, Codable, Equatable, Sendable { case complete, partial, unknown }

    /// Narrow synthetic adapter contract; this does not claim compatibility with
    /// any other receipt format until that format has its own explicit adapter.
    public struct Receipt: Codable, Equatable, Sendable {
        public var schema: String
        public var runID: String
        public var environment: Environment
        public var observedAt: String
        public var succeeded: Bool
        public var coverage: Coverage
        public var listingIDs: [String]?
        public var newCandidateIDs: [String]?
        public var holds: Int?
        public init(schema: String = "recurring-run/1", runID: String, environment: Environment, observedAt: String,
                    succeeded: Bool, coverage: Coverage, listingIDs: [String]?, newCandidateIDs: [String]?, holds: Int?) {
            self.schema = schema; self.runID = runID; self.environment = environment; self.observedAt = observedAt
            self.succeeded = succeeded; self.coverage = coverage; self.listingIDs = listingIDs
            self.newCandidateIDs = newCandidateIDs; self.holds = holds
        }
    }
    public struct Observation: Equatable, Sendable {
        public let path: String
        public let digest: String
        public let runID: String
        public let environment: Environment
        /// Time in the receipt, never the UI refresh or file modification time.
        public let observedAt: Date
        public let succeeded: Bool
        public let coverage: Coverage
        public let listingIDs: [String]?
        public let newCandidateIDs: [String]?
        public let holds: Int?
        /// Exact only for a complete receipt; nil means unknown or partial.
        public var uniqueAdditions: Int? { coverage == .complete ? newCandidateIDs.map { Set($0).count } : nil }
    }
    public struct Expectation: Equatable, Sendable {
        public let path: String
        public let environment: Environment
        public let runID: String
        public let dueAt: Date
        public let nextExpectedAt: Date?
        public init(path: String, environment: Environment, runID: String, dueAt: Date, nextExpectedAt: Date? = nil) {
            self.path = path; self.environment = environment; self.runID = runID; self.dueAt = dueAt; self.nextExpectedAt = nextExpectedAt
        }
    }
    public enum State: Equatable, Sendable {
        case observedSuccessZero, observedSuccess, observedIncomplete, observedFailure
        case missedExpected, awaitingExpected, unreadable, changed
    }
    public struct Review: Equatable, Sendable {
        public let expectation: Expectation
        public let state: State
        /// Parsed current bytes, when valid. A changed candidate is not accepted.
        public let candidate: Observation?
        /// An explicitly supplied prior accepted observation, never rewritten.
        public let lastAccepted: Observation?
    }
    public struct UniqueListings: Equatable, Sendable {
        public let environment: Environment
        public let coverage: Coverage
        /// Nil unless all selected receipts have complete known IDs.
        public let exactCount: Int?
        /// Distinct known IDs, a lower bound when coverage is incomplete.
        public let knownUniqueCount: Int
    }

    public static func review(_ expectation: Expectation, lastAccepted: Observation? = nil, now: Date = Date()) -> Review {
        func result(_ state: State, _ candidate: Observation? = nil) -> Review {
            Review(expectation: expectation, state: state, candidate: candidate, lastAccepted: lastAccepted)
        }
        guard expectation.path.hasPrefix("/"), URL(fileURLWithPath: expectation.path).pathExtension.lowercased() == "json",
              !expectation.runID.isEmpty, expectation.runID.utf8.count <= 256,
              expectation.dueAt.timeIntervalSince1970.isFinite, now.timeIntervalSince1970.isFinite,
              expectation.nextExpectedAt.map({ $0.timeIntervalSince1970.isFinite }) ?? true,
              lastAccepted.map({ $0.environment == expectation.environment && $0.path == expectation.path }) ?? true else { return result(.unreadable) }
        let fd = open(expectation.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return result(now >= expectation.dueAt ? .missedExpected : .awaitingExpected) }
            return result(.unreadable)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0, info.st_size <= 1_048_576,
              let data = try? handle.read(upToCount: 1_048_577), data.count <= 1_048_576,
              data.count == Int(info.st_size) else { return result(.unreadable) }
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_size == info.st_size,
              after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.schema == "recurring-run/1", !receipt.runID.isEmpty, receipt.runID.utf8.count <= 256,
              receipt.environment == expectation.environment,
              let timestamp = ProjectSourceObservation.ObservedDate.parse(receipt.observedAt),
              case let .timestamp(observedAt) = timestamp,
              receipt.holds.map({ $0 >= 0 }) ?? true,
              validIDs(receipt.listingIDs), validIDs(receipt.newCandidateIDs),
              receipt.coverage != .complete || receipt.listingIDs != nil else { return result(.unreadable) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let current = Observation(path: expectation.path, digest: digest, runID: receipt.runID, environment: receipt.environment,
                                  observedAt: observedAt, succeeded: receipt.succeeded, coverage: receipt.coverage,
                                  listingIDs: receipt.listingIDs, newCandidateIDs: receipt.newCandidateIDs, holds: receipt.holds)
        guard receipt.runID == expectation.runID else { return result(now >= expectation.dueAt ? .missedExpected : .awaitingExpected, current) }
        if let previous = lastAccepted, previous.runID == current.runID, previous.digest != current.digest { return result(.changed, current) }
        guard receipt.succeeded else { return result(.observedFailure, current) }
        guard current.coverage == .complete, let additions = current.uniqueAdditions else { return result(.observedIncomplete, current) }
        return result(additions == 0 ? .observedSuccessZero : .observedSuccess, current)
    }

    /// Aggregates only explicitly supplied same-environment observations. A
    /// missing/partial ID set cannot turn into an exact zero or exact total.
    public static func uniqueListings(_ observations: [Observation], environment: Environment) -> UniqueListings {
        let selected = observations.filter { $0.environment == environment }
        let known = Set(selected.flatMap { $0.listingIDs ?? [] }).count
        let allComplete = !selected.isEmpty && selected.allSatisfy { $0.succeeded && $0.coverage == .complete && $0.listingIDs != nil }
        let allUnknown = selected.isEmpty || selected.allSatisfy { $0.listingIDs == nil }
        let coverage: Coverage = allComplete ? .complete : (allUnknown ? .unknown : .partial)
        return UniqueListings(environment: environment, coverage: coverage, exactCount: allComplete ? known : nil, knownUniqueCount: known)
    }
    private static func validIDs(_ ids: [String]?) -> Bool {
        guard let ids else { return true }
        return ids.count <= 10_000 && ids.allSatisfy { !$0.isEmpty && $0.utf8.count <= 256 && $0.trimmingCharacters(in: .whitespacesAndNewlines) == $0 }
    }
}
