import Foundation

/// How long this history's finished turns took, by provider and project. Feeds
/// "similar turns took …" arrival ranges and the "longer than usual" reading.
/// Built once per snapshot from recorded start and end times only; a turn
/// without both, one that did not finish, and one with an impossible span are
/// not used.
public struct TurnHistory: Equatable, Sendable {
    public static let empty = TurnHistory(byProject: [:], byProvider: [:])
    /// Most recent finished turns kept per group.
    public static let maximumPerGroup = 300
    /// Turns shorter than this are bookkeeping, not work.
    public static let shortestTurn: TimeInterval = 5
    public static let longestTurn: TimeInterval = 12 * 3600

    private var byProject: [String: [TimeInterval]]
    private var byProvider: [AgentName: [TimeInterval]]

    private static func key(_ provider: AgentName, _ project: String?) -> String { provider.rawValue + "|" + (project ?? "") }

    public static func build(sessions: [ActivitySession], now: Date) -> TurnHistory {
        struct Sample { var at: Date; var seconds: TimeInterval }
        var project: [String: [Sample]] = [:], provider: [AgentName: [Sample]] = [:]
        var seen = Set<String>()
        for session in sessions {
            for turn in session.turns {
                guard seen.insert(session.provider.rawValue + ":" + turn.id).inserted,
                      TurnStatus(turn) == .finished,
                      let start = turn.startedAt, let end = turn.completedAt,
                      start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite,
                      end <= now, end > start else { continue }
                let seconds = end.timeIntervalSince(start)
                guard seconds >= shortestTurn, seconds <= longestTurn else { continue }
                let sample = Sample(at: end, seconds: seconds)
                provider[session.provider, default: []].append(sample)
                project[key(session.provider, session.projectPath), default: []].append(sample)
            }
        }
        func newest(_ values: [Sample]) -> [TimeInterval] {
            values.sorted { $0.at > $1.at }.prefix(maximumPerGroup).map(\.seconds)
        }
        return TurnHistory(byProject: project.mapValues(newest), byProvider: provider.mapValues(newest))
    }

    /// The project's own turns when there are enough of them to read a range
    /// from; otherwise every finished turn of that provider.
    public func samples(provider: AgentName, project: String?) -> [TimeInterval] {
        if let own = byProject[Self.key(provider, project)], own.count >= RouteEstimate.minimumHistory { return own }
        return byProvider[provider] ?? []
    }

    /// Which set `samples` would draw on, for the explanation.
    public func scope(provider: AgentName, project: String?) -> String {
        if let own = byProject[Self.key(provider, project)], own.count >= RouteEstimate.minimumHistory { return "in this project" }
        return "for this tool"
    }
}

extension RouteStatus {
    /// When the turn now in progress began, if the records say one is open:
    /// Codex marks turn start and finish; Claude Code marks a request, and a
    /// reply after it ends it. Nil when nothing says a turn is underway.
    public static func openTurnStart(moments: [LiveMoment]) -> Date? {
        var start: Date?
        for moment in moments.sorted(by: { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }) {
            switch moment.kind {
            case .turnStarted: start = moment.startedAt
            case .request where moment.provider == .claude: start = moment.startedAt
            case .turnFinished: start = nil
            case .reply where moment.provider == .claude: start = nil
            default: break
            }
        }
        return start
    }
}
