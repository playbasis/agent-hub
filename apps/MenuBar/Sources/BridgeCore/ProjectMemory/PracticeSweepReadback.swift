import Foundation
import CryptoKit
import Darwin

/// Narrow adapter for the retained two-fresh Practice sweep readback shape. It does not
/// execute work, establish independent verification, or infer future schedules.
public enum PracticeSweepReadback {
    public enum State: Equatable, Sendable { case observed, changed, missing, awaitingExpected, missedExpected, unreadable }
    public struct Run: Equatable, Sendable {
        public let operationID: String
        /// The recorded historical slot, not a prediction of the next run.
        public let dueAt: Date
        public let observedAt: Date
        public let observedShowCount: Int
        /// Nil means the firing did not supply a hold array.
        public let holds: Int?
    }
    public struct Observation: Equatable, Sendable {
        public let path: String
        public let digest: String
        public let runs: [Run]
        public let uniqueShowCount: Int
        public let candidateIDs: [String]
        public let taskIDs: [String]
        /// Count of explicit firing holds, nil if any firing omitted them.
        public let holds: Int?
        public var lastObservedAt: Date? { runs.map(\.observedAt).max() }
    }
    public struct Expectation: Equatable, Sendable {
        public let path: String
        /// Optional exact identity and independently supplied deadline; the
        /// readback's historical nextDue is deliberately never used here.
        public let operationID: String?
        public let dueAt: Date?
        public init(path: String, operationID: String? = nil, dueAt: Date? = nil) {
            self.path = path; self.operationID = operationID; self.dueAt = dueAt
        }
    }
    public struct Review: Equatable, Sendable {
        public let state: State
        public let candidate: Observation?
        public let lastAccepted: Observation?
    }

    public static func review(_ expected: Expectation, lastAccepted: Observation? = nil, now: Date = Date()) -> Review {
        func result(_ state: State, _ value: Observation? = nil) -> Review { .init(state: state, candidate: value, lastAccepted: lastAccepted) }
        func missing() -> State {
            guard let due = expected.dueAt else { return .missing }
            return now >= due ? .missedExpected : .awaitingExpected
        }
        guard expected.path.hasPrefix("/"), URL(fileURLWithPath: expected.path).pathExtension.lowercased() == "json",
              expected.operationID.map(validID) ?? true, expected.dueAt.map({ $0.timeIntervalSince1970.isFinite }) ?? true,
              now.timeIntervalSince1970.isFinite, lastAccepted.map({ $0.path == expected.path }) ?? true else { return result(.unreadable) }
        let fd = open(expected.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return result(errno == ENOENT ? missing() : .unreadable) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size >= 0, before.st_size <= 1_048_576,
              let data = try? handle.read(upToCount: 1_048_577), data.count == Int(before.st_size) else { return result(.unreadable) }
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.environment == "synthetic Practice PostgreSQL", !receipt.runs.isEmpty, receipt.runs.count <= 20,
              receipt.firings.count == receipt.runs.count,
              validIDList(receipt.candidateIds), validIDList(receipt.taskIds) else { return result(.unreadable) }

        var runs: [Run] = [], observedIDs = Set<String>(), seenOperations = Set<String>()
        for run in receipt.runs {
            guard validID(run.operationId), seenOperations.insert(run.operationId).inserted,
                  run.status == "observed", run.refresh.status == "succeeded",
                  run.refresh.operation_id == run.operationId, run.decision.operationId == run.operationId,
                  let due = timestamp(run.dueAt), let observed = timestamp(run.capture.observedAt),
                  run.decision.count >= 0, run.decision.count <= 10_000,
                  run.decision.count == run.decision.decisions.count,
                  validDigest(run.capture.bodySha256),
                  let firing = receipt.firings.first(where: { $0.operationId == run.operationId }),
                  receipt.firings.filter({ $0.operationId == run.operationId }).count == 1,
                  firing.status == "observed", timestamp(firing.observedAt) == observed,
                  firing.bodySha256 == run.capture.bodySha256 else { return result(.unreadable) }
            let ids = run.decision.decisions.map(\.showId)
            guard validIDList(ids) else { return result(.unreadable) }
            observedIDs.formUnion(ids)
            let holds = firing.showOutcome?.receipt?.holds?.count
            runs.append(Run(operationID: run.operationId, dueAt: due, observedAt: observed, observedShowCount: ids.count, holds: holds))
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let holds = runs.allSatisfy { $0.holds != nil } ? runs.reduce(0) { $0 + ($1.holds ?? 0) } : nil
        let observation = Observation(path: expected.path, digest: digest, runs: runs, uniqueShowCount: observedIDs.count,
                                      candidateIDs: receipt.candidateIds, taskIDs: receipt.taskIds, holds: holds)
        if let operation = expected.operationID, !seenOperations.contains(operation) { return result(missing(), observation) }
        if let prior = lastAccepted, prior.digest != observation.digest { return result(.changed, observation) }
        return result(.observed, observation)
    }
    private static func timestamp(_ value: String) -> Date? {
        guard let parsed = ProjectSourceObservation.ObservedDate.parse(value), case let .timestamp(date) = parsed else { return nil }
        return date
    }
    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && id.trimmingCharacters(in: .whitespacesAndNewlines) == id
    }
    private static func validIDList(_ ids: [String]) -> Bool {
        ids.count <= 10_000 && ids.allSatisfy(validID) && Set(ids).count == ids.count
    }
    private static func validDigest(_ digest: String) -> Bool { digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }

    private struct Receipt: Decodable {
        let environment: String
        let runs: [RawRun]
        let firings: [Firing]
        let candidateIds: [String]
        let taskIds: [String]
    }
    private struct RawRun: Decodable {
        let operationId: String, status: String, dueAt: String
        let capture: Capture
        let decision: Decision
        let refresh: Refresh
    }
    private struct Capture: Decodable { let observedAt: String, bodySha256: String }
    private struct Decision: Decodable { let operationId: String; let count: Int; let decisions: [Show] }
    private struct Show: Decodable { let showId: String }
    private struct Refresh: Decodable { let operation_id: String, status: String }
    private struct Firing: Decodable {
        let operationId: String, status: String, observedAt: String, bodySha256: String
        let showOutcome: Outcome?
    }
    private struct Outcome: Decodable { let receipt: HoldReceipt? }
    private struct HoldReceipt: Decodable { let holds: [Hold]? }
    private struct Hold: Decodable {}
}
