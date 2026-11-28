import Foundation

/// Local build/review scaffold. The host owns admission, subprocesses,
/// snapshot capture and durable writes. Agent replies never mutate this state.
public struct NativeReviewLoop: Sendable {
    public enum Provider: String, Codable, Sendable { case codex, claude }
    public enum Phase: String, Codable, CaseIterable, Sendable {
        case build, review, revise, recheck
        public var provider: Provider { self == .build || self == .revise ? .codex : .claude }
        public var mayWrite: Bool { provider == .codex }
    }
    /// Observed by the native adapter, not inferred from a configured model.
    public enum Authentication: String, Codable, Sendable { case nativeSubscription, other, unknown }
    public enum Stop: String, Codable, Sendable {
        case deadline, quota, denied, interrupted, failed, workspaceChanged, sessionMismatch, authentication, duplicateNativeTurn
    }
    public enum Rejection: Error, Equatable { case notReady, wrongTicket, unboundCheck }

    public struct Target: Equatable, Codable, Sendable {
        public let worktreeID: UUID
        public let head: String
        /// Host-calculated identity of the reviewed tree, including uncommitted changes.
        public let contentDigest: String
        public init(worktreeID: UUID, head: String, contentDigest: String) {
            self.worktreeID = worktreeID
            self.head = head
            self.contentDigest = contentDigest
        }
    }
    public struct Ticket: Equatable, Codable, Sendable {
        public let id: UUID
        public let runID: UUID
        public let phase: Phase
        public let input: Target
        public let resumeSessionID: String?
        public let previousReceiptID: UUID?
    }
    public struct Check: Codable, Equatable, Sendable {
        public enum Result: String, Codable, Sendable { case passed, failed, unknown }
        public let criterionID: String
        public let evidenceID: String
        public let target: Target
        public let result: Result
        public init(criterionID: String, evidenceID: String, target: Target, result: Result) {
            self.criterionID = criterionID
            self.evidenceID = evidenceID
            self.target = target
            self.result = result
        }
    }
    public struct Receipt: Codable, Equatable, Identifiable, Sendable {
        public static let schema = "native-review-receipt/1"
        public let schemaVersion: String
        public var id: UUID { ticket.id }
        public let ticket: Ticket
        public let recordedAt: Date
        public let output: Target
        public let nativeSessionID: String?
        public let nativeTurnID: String?
        public let authentication: Authentication
        public let reportedModel: String?
        public let reportedEffort: String?
        public let reportedTokens: Int?
        public let checks: [Check]
        public let stopped: Stop?

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, ticket, recordedAt, output, nativeSessionID, nativeTurnID, authentication
            case reportedModel, reportedEffort, reportedTokens, checks, stopped
        }
    }

    public let id: UUID
    public let deadline: Date
    public private(set) var receipts: [Receipt] = []
    public private(set) var pending: Ticket?
    public private(set) var stopped: Stop?
    /// A completed exchange is not acceptance of the patch.
    public var exchangeFinished: Bool { stopped == nil && receipts.count == Phase.allCases.count }
    public var nextPhase: Phase? {
        guard pending == nil, stopped == nil, !exchangeFinished else { return nil }
        return Phase.allCases[receipts.count]
    }

    private var target: Target
    private var sessions: [Provider: String] = [:]
    public init(id: UUID = UUID(), target: Target, deadline: Date) {
        self.id = id
        self.target = target
        self.deadline = deadline
    }

    /// No side effects. Before any launch, the host must record the resulting
    /// ticket durably. No implicit retries or new sessions on a resumed phase.
    public mutating func admit(now: Date, observed: Target, authentication: Authentication) -> Ticket? {
        guard let phase = nextPhase else { return nil }
        guard now < deadline else { stopped = .deadline; return nil }
        guard observed == target else { stopped = .workspaceChanged; return nil }
        guard authentication == .nativeSubscription else { stopped = .authentication; return nil }
        let ticket = Ticket(id: UUID(), runID: id, phase: phase, input: target, resumeSessionID: sessions[phase.provider],
                            previousReceiptID: receipts.last?.id)
        pending = ticket
        return ticket
    }

    /// Attach observed metadata, never the full prompt, tool payload or credentials.
    /// Checks describe the exact output snapshot; an unresolved turn is terminal
    /// for this scaffold and requires a human to reconcile before any new run.
    @discardableResult
    public mutating func record(ticket: Ticket, now: Date, observed: Target,
                                nativeSessionID: String?, nativeTurnID: String? = nil,
                                authentication: Authentication, reportedModel: String? = nil,
                                reportedEffort: String? = nil, reportedTokens: Int? = nil,
                                checks: [Check] = [], failure: Stop? = nil) throws -> Receipt {
        guard let pending else { throw Rejection.notReady }
        guard pending == ticket else { throw Rejection.wrongTicket }
        guard checks.allSatisfy({ $0.target == observed && !$0.evidenceID.isEmpty && !$0.criterionID.isEmpty }) else {
            throw Rejection.unboundCheck
        }
        let session = nativeSessionID.flatMap { $0.isEmpty ? nil : $0 }
        let nativeTurn = nativeTurnID.flatMap { $0.isEmpty ? nil : $0 }
        let stop: Stop?
        if observed.worktreeID != target.worktreeID || observed.head != target.head ||
            (!ticket.phase.mayWrite && observed != target) { stop = .workspaceChanged }
        else if let failure { stop = failure }
        else if now >= deadline { stop = .deadline }
        else if authentication != .nativeSubscription { stop = .authentication }
        else if session == nil || (ticket.resumeSessionID != nil && ticket.resumeSessionID != session) { stop = .sessionMismatch }
        else if let nativeTurn, receipts.contains(where: {
            $0.ticket.phase.provider == ticket.phase.provider && $0.nativeSessionID == session && $0.nativeTurnID == nativeTurn
        }) { stop = .duplicateNativeTurn }
        else { stop = nil }

        let receipt = Receipt(schemaVersion: Receipt.schema, ticket: ticket, recordedAt: now, output: observed, nativeSessionID: session,
                              nativeTurnID: nativeTurn, authentication: authentication, reportedModel: reportedModel,
                              reportedEffort: reportedEffort,
                              reportedTokens: stop == .duplicateNativeTurn ? nil : reportedTokens.flatMap { $0 >= 0 ? $0 : nil },
                              checks: checks, stopped: stop)
        receipts.append(receipt)
        self.pending = nil
        stopped = stop
        if stop == nil {
            sessions[ticket.phase.provider] = session
            target = observed
        }
        return receipt
    }
}
