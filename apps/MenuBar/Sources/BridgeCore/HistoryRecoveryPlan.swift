import Foundation

public struct HistoryRecoveryPlan: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case ready, retained, unsupported, conflict, unavailable
    }
    public struct Item: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let status: Status
        public let reason: String
        public let sources: [String: String]
        public let ledgerDigest: String
        public let coverage: HistoryCoverage.Entry
        public let proposed: HistoryCoverage.Entry
        public let additions: Counts
    }
    public struct Counts: Codable, Equatable, Sendable {
        public var turns = 0
        public var responses = 0
        public var requests = 0
        public var errors = 0
        public var output = 0
        mutating func add(_ other: Self) {
            turns += other.turns; responses += other.responses; requests += other.requests
            errors += other.errors; output += other.output
        }
    }
    public var schema: String
    public var id: String
    public var scannedAt: Date
    public var coverage: HistoryCoverage
    public var items: [Item]
    public var additions: Counts
    public var eligible: [Item] { items.filter { $0.status == .ready } }
}

public struct HistoryRecoveryReceipt: Codable, Equatable, Identifiable, Sendable {
    public let schema: String
    public let id: String
    public let planID: String
    public let date: Date
    public let undoOf: String?
    public let changes: [HistoryRecoveryPlan.Item]
    public let counts: HistoryRecoveryPlan.Counts
    /// Present only for a native audit. Older Antigravity receipts decode unchanged.
    public internal(set) var native: NativeHistoryAudit? = nil
}

struct RecoveryEdit: Codable, Sendable {
    let before: ActivitySession
    var after: ActivitySession
    let additions: [ActivityTurn]
}

enum RecoveryFailure: String, Error, LocalizedError {
    case stale = "The sources or saved history changed. Scan again before applying."
    case conflict = "The saved evidence conflicts with this recovery. Nothing was changed."
    case unavailable = "No readable activity ledger. Refresh Activity first."
    case unsafe = "The source is unsafe, incomplete or over the recovery limits."
    case invalid = "Invalid recovery identifier or record."
    case busy = "Antigravity’s index is busy or unavailable. Try again after it settles."
    case noChanges = "No verified additions. There is nothing to apply."
    case denied = "Explicit confirmation is required."
    var errorDescription: String? { rawValue }
}
