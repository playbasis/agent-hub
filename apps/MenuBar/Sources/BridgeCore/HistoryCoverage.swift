import Foundation

/// Coverage describes evidence, not execution, freshness or completeness.
public struct HistoryCoverage: Codable, Equatable, Sendable {
    public enum Level: String, Codable, Sendable {
        case indexOnly, archiveAvailable, errorHistory, partialTranscript, structuredActivity, measuredUsage
        public var label: String {
            switch self {
            case .indexOnly: return "Index only"
            case .archiveAvailable: return "Archive only"
            case .errorHistory: return "Errors only"
            case .partialTranscript: return "Partial transcript"
            case .structuredActivity: return "Response records"
            case .measuredUsage: return "Measured output"
            }
        }
    }
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var level: Level
        public var responses: Int
        public var measured: Int
        public var errors: Int
        public var recovered: Bool
        public var firstResponse: Date?
        public var lastResponse: Date?
    }
    public let schema: String
    public let provider: String
    public var entries: [Entry]
    public var totalSaved: Int
    public var asOf: Date

    public static func evidence(_ session: ActivitySession, archive: Bool = false) -> Entry {
        let steps = session.turns.flatMap { $0.modelSteps ?? [] }
        let errors = session.antigravityDiagnostics?.errorRows ?? 0
        let measured = steps.filter { $0.usage.hasAuthoritativeProvenance && $0.usage.output != nil }.count
        let level: Level
        if measured > 0 { level = .measuredUsage }
        else if !steps.isEmpty { level = .structuredActivity }
        else if errors > 0 { level = .errorHistory }
        else if !session.turns.isEmpty { level = .partialTranscript }
        else { level = archive ? .archiveAvailable : .indexOnly }
        let dates = steps.compactMap(\.timestamp)
        return Entry(id: session.id, level: level, responses: steps.count, measured: measured,
                     errors: errors, recovered: session.historyRecoveryID != nil,
                     firstResponse: dates.min(), lastResponse: dates.max())
    }
}
