import Foundation

/// What a project brief's analysis was built from: which project (as grouped
/// then), which of its session records, and how many of its newest sessions
/// were read. A result is shown for a project only when the project, grouping
/// and window still match; a newer set of records marks it as earlier, never
/// as current.
public struct ProjectBriefKey: Hashable, Sendable {
    public var project: String
    /// `ProjectIdentity` revision plus any local grouping edits.
    public var grouping: Int
    /// A fingerprint of this project's own session records.
    public var source: String
    /// The newest sessions an analysis reads.
    public var window: Int

    public init(project: String, grouping: Int, source: String, window: Int = ProjectAnalyzer.maximumSessions) {
        self.project = project; self.grouping = grouping; self.source = source; self.window = window
    }

    /// The key for a project in a snapshot. Only the project's own sessions
    /// count, so a refresh that touches another project leaves it current.
    public static func make(project: String, sessions: [ActivitySession], grouping: Int, window: Int = ProjectAnalyzer.maximumSessions,
                            canonical: (String?) -> String? = { ProjectIdentity.shared.canonical($0) }) -> ProjectBriefKey {
        let mine = sessions.filter { canonical($0.projectPath) == project }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ text: String) { for byte in text.utf8 { hash ^= UInt64(byte); hash = hash &* 0x0000_0100_0000_01b3 } }
        for session in mine.sorted(by: { $0.id < $1.id }) {
            mix(session.id); mix("|\(session.turns.count)|\(session.updatedAt.timeIntervalSinceReferenceDate)|")
        }
        return ProjectBriefKey(project: project, grouping: grouping, source: "\(mine.count)-\(String(hash, radix: 16))", window: window)
    }

    /// Same project, grouping and window; the records may have moved on.
    public func sameScope(as other: ProjectBriefKey) -> Bool {
        project == other.project && grouping == other.grouping && window == other.window
    }
}

/// Analysis results kept per project, so a slow run for one project can never
/// land on another, and an older run can't replace a newer one.
public struct ProjectBriefResults<Value: Sendable>: Sendable {
    public struct Entry: Sendable {
        public var key: ProjectBriefKey
        public var value: Value
        public var run: Int
    }
    public enum Lookup {
        /// Built from the records shown now.
        case current(Value)
        /// Built from an earlier set of this project's records.
        case earlier(Value, ProjectBriefKey)
    }

    public private(set) var entries: [String: Entry] = [:]
    private var nextRun = 0
    private var started: [String: (key: ProjectBriefKey, run: Int)] = [:]

    public init() {}

    /// Starts a run and returns its ticket; pass it back with the result.
    public mutating func begin(_ key: ProjectBriefKey) -> Int {
        nextRun += 1
        started[key.project] = (key, nextRun)
        return nextRun
    }

    /// Only the outstanding ticket for this exact key may publish, once.
    /// Clearing the store revokes outstanding tickets; completion arriving
    /// after a reset must not restore an entry.
    @discardableResult
    public mutating func publish(_ value: Value, builtFrom key: ProjectBriefKey, run: Int) -> Bool {
        guard let ticket = started[key.project], ticket.run == run, ticket.key == key else { return false }
        entries[key.project] = Entry(key: key, value: value, run: run)
        started[key.project] = nil
        return true
    }

    public func isRunning(_ project: String) -> Bool { started[project] != nil }

    /// The result to show for the current key: nil when none was built for
    /// this project, grouping and window.
    public func lookup(_ current: ProjectBriefKey) -> Lookup? {
        guard let entry = entries[current.project], entry.key.sameScope(as: current) else { return nil }
        return entry.key.source == current.source ? .current(entry.value) : .earlier(entry.value, entry.key)
    }

    public mutating func removeAll() { entries = [:]; started = [:] }
}

/// The one honest line a project brief opens with before there is anything to
/// brief: how much is recorded, what hasn't been done yet, and what to do first.
public struct ProjectBriefStart: Equatable, Sendable {
    public enum Action: String, CaseIterable, Sendable {
        case analyze, readCommits, reviewCommits, addClaim
        public var title: String {
            switch self {
            case .analyze: return "Analyze recent sessions"
            case .readCommits: return "Read commits"
            case .reviewCommits: return "Review commits"
            case .addClaim: return "Add a claim"
            }
        }
    }

    public var headline: String
    public var detail: String
    public var actions: [Action]
    /// Nothing is recorded and nothing has been analysed: the page shows this
    /// in place of the brief and its empty cards.
    public var isStarting: Bool
    /// What isn't recorded yet, in one sentence, for a brief that has some evidence.
    public var missing: String?

    public static func build(name: String, sessionCount: Int, repository: ActivityRepository?, analysed: Bool, claims: Int, decisions: Int) -> ProjectBriefStart {
        let records = "\(sessionCount.formatted()) session \(sessionCount == 1 ? "record" : "records")"
        var parts: [String] = []
        var actions: [Action] = []
        switch repository?.commitHistoryAvailable {
        case true?:
            let count = repository?.commits.count ?? 0
            parts.append(count > 0 ? "Git history is available" : "Git history was read and has no recent commits")
            if count > 0 { actions.append(.reviewCommits) }
        case false?:
            parts.append(repository?.warning?.hasPrefix("Not a Git repository") == true ? "This folder isn't a Git repository" : "Git couldn't read this folder")
        case nil:
            parts.append("Commits haven't been read")
            actions.append(.readCommits)
        }
        var gaps: [String] = []
        if !analysed { gaps.append("recent sessions haven't been analyzed"); actions.insert(.analyze, at: 0) }
        if claims == 0 { gaps.append(decisions == 0 ? "no acceptance claims or decisions have been recorded" : "no acceptance claims have been recorded"); actions.append(.addClaim) }
        else if decisions == 0 { gaps.append("no decisions have been recorded") }
        var detail = parts.joined(separator: ". ")
        if !gaps.isEmpty {
            let joined = gaps.count == 1 ? gaps[0] : gaps.dropLast().joined(separator: ", ") + ", and " + gaps.last!
            detail += ". " + joined.prefix(1).uppercased() + joined.dropFirst()
        }
        detail += "."
        let missing: String? = {
            var items: [String] = []
            if claims == 0 { items.append("acceptance claims") }
            if decisions == 0 { items.append("decisions") }
            return items.isEmpty ? nil : "No " + items.joined(separator: " or ") + " recorded yet."
        }()
        return ProjectBriefStart(headline: "\(name) · \(records)", detail: detail, actions: actions,
                                 isStarting: !analysed && claims == 0 && decisions == 0, missing: missing)
    }
}

/// Where a finding's evidence sits in the saved turns, so it opens the exact
/// turn and tool call it came from.
public enum FindingLocator {
    public struct Location: Equatable, Sendable {
        public var sessionID: String
        public var turnID: String
        /// The provider's own ID of the tool call, when the record has one.
        public var itemID: String?
        public init(sessionID: String, turnID: String, itemID: String? = nil) { self.sessionID = sessionID; self.turnID = turnID; self.itemID = itemID }
    }

    /// The turn holding the reference: the last turn that started at or
    /// before it and hadn't ended more than two minutes earlier. Nil when the
    /// session isn't in the snapshot or no turn covers that moment.
    public static func locate(_ ref: SessionFinding.Ref, in sessions: [ActivitySession]) -> Location? {
        guard let session = sessions.first(where: { $0.id == ref.sessionID }) else { return nil }
        return locate(ref, in: session)
    }

    /// The turn of `session` holding the reference: among turns that started by
    /// then and hadn't ended more than two minutes before it (a turn with no
    /// recorded end holds what came after its start), the latest to start. A
    /// short turn nested in a longer one doesn't hide the longer one.
    public static func locate(_ ref: SessionFinding.Ref, in session: ActivitySession) -> Location? {
        guard session.id == ref.sessionID else { return nil }
        let holding = session.turns.filter { !$0.id.hasSuffix(":pending-prompts") }.compactMap { turn -> (ActivityTurn, Date)? in
            guard let start = turn.startedAt, start <= ref.at.addingTimeInterval(1) else { return nil }
            if let end = turn.completedAt, ref.at > end.addingTimeInterval(120) { return nil }
            return (turn, start)
        }
        guard let match = holding.max(by: { ($0.1, $0.0.id) < ($1.1, $1.0.id) }) else { return nil }
        return Location(sessionID: session.id, turnID: match.0.id, itemID: ref.recordID)
    }

    /// The finding's most telling reference: the last one, where the check
    /// passed or the pattern ended.
    public static func locate(_ finding: SessionFinding, in sessions: [ActivitySession]) -> Location? {
        for ref in finding.evidence.reversed() { if let location = locate(ref, in: sessions) { return location } }
        return nil
    }

    /// The same, looking sessions up in an index built once per snapshot.
    public static func locate(_ ref: SessionFinding.Ref, index: [String: ActivitySession]) -> Location? {
        index[ref.sessionID].flatMap { locate(ref, in: $0) }
    }
}

extension FindingLocator {
    /// The turn behind a proof-diff or route entry that came from a finding
    /// ("check|", "bar|", "repeat|", "reread|" followed by the finding's ID).
    public static func locate(entryID: String, findings: [SessionFinding], sessions: [ActivitySession]) -> Location? {
        guard let bar = entryID.firstIndex(of: "|") else { return nil }
        let prefix = entryID[..<bar], rest = String(entryID[entryID.index(after: bar)...])
        guard ["check", "bar", "repeat", "reread"].contains(prefix), let finding = findings.first(where: { $0.id == rest }) else { return nil }
        return locate(finding, in: sessions)
    }
}
