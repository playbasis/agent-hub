import Foundation

/// One session's recorded work, for comparing like with like.
public struct SessionOutcomeStats: Codable, Equatable, Sendable {
    public var sessionID: String
    public var provider: AgentName
    public var model: String?
    public var project: String
    /// The dominant recorded kind of work ("implementation", "research", "tests"…).
    public var kind: String
    public var tokens: Int?
    public var turns: Int
    public var checkPasses: Int
    public var checkFailures: Int
    public var interruptedTurns: Int
    /// A helper (sub-agent) is only ever compared with helpers, a lead with leads.
    public var isHelper: Bool
    /// Summed recorded turn durations; nil when no turn has one.
    public var agentSeconds: Double?
    public init(sessionID: String, provider: AgentName, model: String?, project: String, kind: String, tokens: Int?, turns: Int, checkPasses: Int, checkFailures: Int, interruptedTurns: Int,
                isHelper: Bool = false, agentSeconds: Double? = nil) {
        self.sessionID = sessionID; self.provider = provider; self.model = model; self.project = project; self.kind = kind; self.tokens = tokens; self.turns = turns
        self.checkPasses = checkPasses; self.checkFailures = checkFailures; self.interruptedTurns = interruptedTurns; self.isHelper = isHelper; self.agentSeconds = agentSeconds
    }
}

/// Efficiency per recorded result, only between providers or models that did
/// comparable work: the same project and the same dominant kind of work, with
/// enough sessions on each side. It describes what was recorded; it is never a
/// ranking, because the work in a group still differs in difficulty. Provider
/// charges, token volume, time, waits and human time are separate measures and
/// are not combined here.
public enum MatchedComparison {
    public static let minimumSessionsPerSide = 5

    public struct Side: Codable, Equatable, Identifiable, Sendable {
        public var label: String
        public var sessions: Int
        public var medianTokens: Int?
        /// Tokens per passing check run, where there were any.
        public var tokensPerPass: Int?
        public var failedCheckShare: Double?
        public var interruptedShare: Double?
        /// Typical recorded agent time per session; nil when none was recorded.
        public var medianAgentSeconds: Double? = nil
        public var id: String { label }
    }

    public struct Group: Codable, Equatable, Identifiable, Sendable {
        public var project: String
        public var kind: String
        public var sides: [Side]
        public var helpers: Bool = false
        public var id: String { project + "|" + kind + (helpers ? "|helpers" : "") }
    }

    public struct Result: Codable, Equatable, Sendable {
        public var groups: [Group]
        /// Why nothing could be compared, when that is so.
        public var note: String?
    }

    public enum Dimension: Sendable { case provider, model }

    public static func build(_ stats: [SessionOutcomeStats], by dimension: Dimension = .provider) -> Result {
        func label(_ s: SessionOutcomeStats) -> String {
            switch dimension {
            case .provider: return TokenHistory.displayName(s.provider)
            case .model: return s.model.map(ModelNaming.display) ?? "Unknown model"
            }
        }
        var groups: [Group] = []
        // "mixed" sessions have no dominant kind, so they are never a comparable group.
        for (_, members) in Dictionary(grouping: stats.filter { $0.kind != "mixed" }, by: { "\($0.project)|\($0.kind)|\($0.isHelper)" }) {
            let sides = Dictionary(grouping: members, by: label).compactMap { name, sessions -> Side? in
                guard sessions.count >= minimumSessionsPerSide else { return nil }
                let tokens = sessions.compactMap(\.tokens).sorted()
                let passes = sessions.reduce(0) { $0 + $1.checkPasses }, fails = sessions.reduce(0) { $0 + $1.checkFailures }
                let known = sessions.filter { $0.tokens != nil }
                let turns = sessions.reduce(0) { $0 + $1.turns }
                return Side(label: name, sessions: sessions.count, medianTokens: tokens.isEmpty ? nil : tokens[tokens.count / 2],
                            tokensPerPass: passes > 0 && !known.isEmpty ? known.reduce(0) { $0 + ($1.tokens ?? 0) } / passes : nil,
                            failedCheckShare: passes + fails > 0 ? Double(fails) / Double(passes + fails) : nil,
                            interruptedShare: turns > 0 ? Double(sessions.reduce(0) { $0 + $1.interruptedTurns }) / Double(turns) : nil,
                            medianAgentSeconds: { let t = sessions.compactMap(\.agentSeconds).sorted(); return t.isEmpty ? nil : t[t.count / 2] }())
            }.sorted { $0.label < $1.label }
            guard sides.count >= 2, let first = members.first else { continue }
            groups.append(Group(project: first.project, kind: first.kind, sides: sides, helpers: first.isHelper))
        }
        groups.sort { ($0.sides.map(\.sessions).reduce(0, +), $0.id) > ($1.sides.map(\.sessions).reduce(0, +), $1.id) }
        return Result(groups: groups, note: groups.isEmpty
            ? "Not enough comparable work: it takes at least \(minimumSessionsPerSide) sessions of the same kind of work, in the same project and the same role (lead or helper), on each side."
            : nil)
    }

    /// The most common recorded kind of work in a session, or "mixed" when none dominates.
    public static func dominantKind(_ session: ActivitySession) -> String {
        let sums = session.turns.reduce(into: [String: Int]()) { acc, turn in for (k, v) in turn.categories where k != "other" && k != "other tools" { acc[k, default: 0] += v } }
        let total = sums.values.reduce(0, +)
        guard let top = sums.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), total > 0, Double(top.value) / Double(total) >= 0.4 else { return "mixed" }
        return top.key
    }
}
