import Foundation

/// The Bridge: where one project stands, where it is heading, what changed and
/// what needs the captain, assembled from what is recorded (the profile, Git
/// and the ship's log) and never inferred.
///
/// Three rules keep it honest. A log entry is its author's account, so it is
/// worded as one ("wrote", "says"), never as a verified outcome. A note is
/// shown with its age and with the commits that landed after it, because the
/// newest note is not necessarily the current state. And what the records
/// can't say is said: no forecast is guessed, and a note without a usable
/// revision is flagged rather than trusted.
public struct ProjectBridge: Sendable, Equatable {
    /// How far the work has moved since an agent wrote its last end-of-watch note.
    public enum Currency: Sendable, Equatable {
        case unchanged
        case moved(commits: Int)
        /// Why nothing can be said, in plain words.
        case unknown(String)
    }

    public struct Heading: Sendable, Equatable {
        /// What one agent's latest note says comes next, with how current that note is.
        public struct AgentNext: Sendable, Equatable, Identifiable {
            public var agent: String
            /// How long ago the note was written.
            public var age: String
            public var items: [String]
            /// "3 commits since this note", or why nothing can be said; nil when the work hasn't moved.
            public var caveat: String?
            /// True when commits have landed since the note.
            public var mayBeOutOfDate: Bool
            public var id: String { agent }
        }
        /// "Dec 20 · a date someone chose, not a forecast"
        public var target: String?
        public var targetPassed: Bool
        public var summary: String?
        /// Dated decision targets tied to the plan, soonest first.
        public var targets: [String]
        /// What the agents' latest notes say comes next, newest note first. A
        /// step two agents both list appears once, under the newer note.
        public var agentsSay: [AgentNext]

        public var isEmpty: Bool { target == nil && summary == nil && targets.isEmpty && agentsSay.isEmpty }
    }

    public struct Change: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable { case handedOver = "Handed over", decided = "Decided", proposed = "Proposed" }
        public var id: String
        public var kind: Kind
        public var agent: String
        public var when: String
        public var summary: String
        /// "Chose: …" for a decision.
        public var detail: String?
        /// What the author says it checked, with how, as written.
        public var checked: [String]
    }

    public struct Changes: Sendable, Equatable {
        public var days: Int
        public var entries: [Change]
        /// Entries in the window, including any not listed.
        public var total: Int
        public var handovers: Int
        public var decisions: Int
    }

    public struct Forecast: Sendable, Equatable {
        public var headline: String
        /// Why no forecast is offered; shown behind an ⓘ.
        public var why: String
    }

    public struct Ask: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable { case proposal, needsLook, gate }
        public var id: String
        public var kind: Kind
        public var title: String
        public var detail: String
        public var from: String
        public var options: [String]
        /// Nil for a gate, where undoing doesn't apply.
        public var canBeUndone: Bool?
        public var howToAnswer: String?
    }

    public struct Watch: Sendable, Equatable, Identifiable {
        public var id: String
        public var agent: String
        public var worktrees: [String]
        public var written: String
        public var age: String
        public var summary: String
        public var currency: Currency
        public var currencyText: String
        public var halfDone: [String]
        public var next: [String]
        public var unsure: [String]

        public var mayBeOutOfDate: Bool {
            if case .moved = currency { return true }
            return false
        }
    }

    public struct Active: Sendable, Equatable, Identifiable {
        public var id: String
        public var agent: String
        public var title: String
        public var age: String
    }

    public struct Reading: Sendable, Equatable {
        public var entries: Int
        public var worktrees: Int
        public var notes: [String]
        public var hiddenNotes: Int
        /// Set when nothing has been logged, so the page can say how to start.
        public var howToStart: String?
    }

    public var name: String
    public var zone: TimeZone
    public var position: PositionFix?
    public var heading: Heading
    public var changes: Changes
    public var forecast: Forecast
    public var asks: [Ask]
    public var watches: [Watch]
    public var active: [Active]
    public var reading: Reading

    public static let changeWindowDays = 7
    public static let listedChanges = 8
    public static let activeWithin: TimeInterval = 30 * 60

    public static func build(name: String, zone: TimeZone, position: PositionFix?, log: ShipLog?, handover: ProjectOverview.Handover?,
                             currency: [String: Currency] = [:], sessions: [ActivitySession] = [], paths: [String] = [], now: Date) -> ProjectBridge {
        let entries = log?.entries ?? []
        let watches = Self.watches(log: log, currency: currency, zone: zone, now: now)
        return ProjectBridge(
            name: name, zone: zone, position: position,
            heading: heading(handover: handover, watches: watches, zone: zone),
            changes: changes(entries: entries, zone: zone, now: now),
            forecast: Forecast(
                headline: "Not forecast yet",
                why: "A forecast needs a size for the work that is left and how fast it has been going. The ship’s log records what happened, not how much remains, so the Hub doesn’t guess a date. A target date, where there is one, is a date someone chose."),
            asks: asks(log: log, handover: handover, zone: zone, now: now),
            watches: watches,
            active: active(sessions: sessions, paths: paths, now: now),
            reading: reading(log: log))
    }

    // MARK: Heading

    private static func heading(handover: ProjectOverview.Handover?, watches: [Watch], zone: TimeZone) -> Heading {
        var groups: [Heading.AgentNext] = []
        var seen = Set<String>()
        for watch in watches {
            let items = watch.next.filter { seen.insert($0).inserted }
            guard !items.isEmpty else { continue }
            let caveat: String?
            switch watch.currency {
            case .unchanged: caveat = nil
            case .moved(let commits): caveat = "\(PositionFix.commits(commits)) since this note"
            case .unknown(let why): caveat = why
            }
            groups.append(Heading.AgentNext(agent: watch.agent, age: watch.age, items: items, caveat: caveat, mayBeOutOfDate: watch.mayBeOutOfDate))
        }
        guard let handover else {
            return Heading(target: nil, targetPassed: false, summary: nil, targets: [], agentsSay: groups)
        }
        let targets = handover.targets.map { "\(PositionFix.when($0.due, zone: zone)) · \($0.milestone.title)" }
        return Heading(target: "\(PositionFix.when(handover.target, zone: zone)) · a date someone chose, not a forecast",
                       targetPassed: handover.targetDatePassed, summary: handover.plan.summary, targets: targets, agentsSay: groups)
    }

    // MARK: What changed

    private static func changes(entries: [ShipLog.Placed], zone: TimeZone, now: Date) -> Changes {
        let since = now.addingTimeInterval(-Double(changeWindowDays) * 86_400)
        let recent = entries.reversed().filter { item in item.entry.date.map { $0 >= since && $0 <= now.addingTimeInterval(3_600) } ?? false }
        let listed = recent.prefix(listedChanges).map { item -> Change in
            let entry = item.entry
            switch entry.body {
            case .endOfWatch(let watch):
                return Change(id: entry.id, kind: .handedOver, agent: entry.author.agent, when: stamp(entry.date, zone: zone), summary: entry.summary, detail: nil,
                              checked: watch.verified.prefix(3).map { "\($0.what) — \($0.how)" })
            case .decision(let decision):
                let by = decision.decidedBy == .captain ? "captain" : entry.author.agent
                return Change(id: entry.id, kind: decision.status == .made ? .decided : .proposed, agent: by, when: stamp(entry.date, zone: zone),
                              summary: entry.summary, detail: "\(decision.status == .made ? "Chose" : "Recommends"): \(decision.choice)", checked: [])
            }
        }
        return Changes(days: changeWindowDays, entries: Array(listed), total: recent.count,
                       handovers: recent.filter { $0.entry.kind == .endOfWatch }.count, decisions: recent.filter { $0.entry.kind == .decision }.count)
    }

    // MARK: What needs the captain

    private static func asks(log: ShipLog?, handover: ProjectOverview.Handover?, zone: TimeZone, now: Date) -> [Ask] {
        var result: [Ask] = []
        if let log {
            for id in log.openProposals {
                guard let item = log.placed(id), let decision = item.entry.decision else { continue }
                result.append(Ask(id: id, kind: .proposal, title: item.entry.summary,
                                  detail: "Recommends: \(decision.choice). \(decision.reasoning)",
                                  from: "\(item.entry.author.agent) · \(age(item.entry.date, now: now))",
                                  options: decision.options.map(\.name), canBeUndone: decision.reversible,
                                  howToAnswer: "Tell an agent your ruling and ask it to log a decision that resolves \(id)."))
            }
            for id in log.irreversibleWithoutRuling {
                guard let item = log.placed(id), let decision = item.entry.decision else { continue }
                result.append(Ask(id: id, kind: .needsLook, title: item.entry.summary,
                                  detail: "Chose: \(decision.choice). This can’t be undone, and no one has ruled on it.",
                                  from: "\(item.entry.author.agent) · \(age(item.entry.date, now: now))",
                                  options: decision.options.map(\.name), canBeUndone: false, howToAnswer: nil))
            }
        }
        for gate in handover?.plan.openGates ?? [] {
            result.append(Ask(id: "gate:" + gate.title, kind: .gate, title: gate.title, detail: "Next proof: \(gate.nextProof)",
                              from: "Owner: \(gate.owner)", options: [], canBeUndone: nil, howToAnswer: nil))
        }
        return result
    }

    // MARK: Who is on watch

    private static func watches(log: ShipLog?, currency: [String: Currency], zone: TimeZone, now: Date) -> [Watch] {
        guard let log else { return [] }
        let latest = log.latestWatchByAgent.compactMap { _, id in log.placed(id) }
            .sorted { ($0.entry.date ?? .distantPast, $0.entry.id) > ($1.entry.date ?? .distantPast, $1.entry.id) }
        return latest.compactMap { item in
            guard let watch = item.entry.watch else { return nil }
            let state = currency[item.entry.id] ?? .unknown("Not read yet")
            let text: String
            switch state {
            case .unchanged: text = "No commits since this note"
            case .moved(let commits): text = "\(PositionFix.commits(commits)) since this note"
            case .unknown(let why): text = why
            }
            return Watch(id: item.entry.id, agent: item.entry.author.agent, worktrees: item.worktrees, written: stamp(item.entry.date, zone: zone),
                         age: age(item.entry.date, now: now), summary: item.entry.summary, currency: state, currencyText: text,
                         halfDone: watch.halfDone, next: watch.next, unsure: watch.unsure)
        }
    }

    /// Sessions the Hub last saw working in this project's folders. They come
    /// from a collected snapshot, so this says "active", never "live".
    private static func active(sessions: [ActivitySession], paths: [String], now: Date) -> [Active] {
        let roots = paths.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.filter { !$0.isEmpty }
        func inside(_ path: String?) -> Bool {
            guard let path else { return false }
            return roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        return recent(sessions: sessions, now: now, includes: inside)
    }

    /// Project identity is independent from ship's-log discovery. A real
    /// linked checkout can have recent activity without any handoff notes.
    public static func recentlyObserved(sessions: [ActivitySession], project: String, now: Date,
                                        identity: ProjectIdentity = .shared) -> [Active] {
        guard let root = identity.canonical(project) else { return [] }
        return recent(sessions: sessions, now: now) { identity.canonical($0) == root }
    }

    private static func recent(sessions: [ActivitySession], now: Date, includes: (String?) -> Bool) -> [Active] {
        sessions
            .filter { !$0.isChild && now.timeIntervalSince($0.updatedAt) <= activeWithin && $0.updatedAt <= now.addingTimeInterval(60) && includes($0.projectPath) }
            .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
            .prefix(6)
            .map { Active(id: $0.id, agent: $0.provider.rawValue, title: $0.title, age: age($0.updatedAt, now: now)) }
    }

    private static func reading(log: ShipLog?) -> Reading {
        guard let log else { return Reading(entries: 0, worktrees: 0, notes: [], hiddenNotes: 0, howToStart: nil) }
        let notes = log.findings.map { finding -> String in
            let place = finding.file.map { "\($0)\(finding.worktree.map { " in \($0)" } ?? ""): " } ?? ""
            return place + (finding.message ?? finding.code)
        }
        return Reading(entries: log.entries.count, worktrees: log.worktrees.count, notes: Array(notes.prefix(8)), hiddenNotes: max(0, notes.count - 8),
                       howToStart: log.entries.isEmpty ? "To start, run bridge shiplog init in this project. It prints the instruction that tells an agent how to keep a log." : nil)
    }

    // MARK: Wording

    /// "just now", "12 min ago", "3 hours ago", "yesterday", "5 days ago", "3 weeks ago".
    public static func age(_ date: Date?, now: Date) -> String {
        guard let date else { return "time unknown" }
        let seconds = now.timeIntervalSince(date)
        if seconds < 90 { return "just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 {
            let hours = Int(seconds / 3_600)
            return hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        }
        let days = Int(seconds / 86_400)
        if days == 1 { return "yesterday" }
        if days < 14 { return "\(days) days ago" }
        return "\(days / 7) weeks ago"
    }

    /// "Dec 8, 14:30" in the project's zone; never a year or a locale calendar.
    public static func stamp(_ date: Date?, zone: TimeZone) -> String {
        guard let date else { return "time unknown" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "MMM d, HH:mm"
        return formatter.string(from: date)
    }
}

/// Reads the ship's log across a project's worktrees and, for each agent's
/// latest end-of-watch note, how many commits landed after the revision the
/// note records. Read-only Git: no fetch, no hooks, no optional locks.
public struct ProjectBridgeReader: Sendable {
    public typealias Git = WorktreeReader.Git
    private let git: Git

    public init(git: Git? = nil) { self.git = git ?? WorktreeReader.runGit }

    public struct Result: Sendable, Equatable {
        public var log: ShipLog
        /// Entry id → how far the work has moved since that note.
        public var currency: [String: ProjectBridge.Currency]
    }

    public func read(_ worktrees: [ShipLogWorktree], maximumFiles: Int = ShipLogReader.defaultMaximumFiles) async -> Result {
        let log = await Task.detached(priority: .utility) { ShipLogReader.read(worktrees, maximumFiles: maximumFiles) }.value
        var states: [String: ProjectBridge.Currency] = [:]
        for id in log.latestWatchByAgent.values.sorted() {
            if Task.isCancelled { break }
            guard let item = log.placed(id) else { continue }
            states[id] = await currency(of: item, worktrees: worktrees)
        }
        return Result(log: log, currency: states)
    }

    func currency(of item: ShipLog.Placed, worktrees: [ShipLogWorktree]) async -> ProjectBridge.Currency {
        guard let revision = item.entry.watch?.state?.revision, PositionFix.isRevision(revision) else {
            return .unknown("This note records no usable revision, so there is no telling whether work has moved since.")
        }
        var answered = false
        var otherBranch = false
        for label in item.worktrees {
            guard let path = worktrees.first(where: { $0.label == label })?.path else { continue }
            guard let exists = await git(path, ["cat-file", "-e", "\(revision)^{commit}"]) else { continue }
            answered = true
            guard exists.status == 0 else { continue }
            guard let ancestor = await git(path, ["merge-base", "--is-ancestor", revision, "HEAD"]) else { continue }
            if ancestor.status == 1 { otherBranch = true; continue }
            guard ancestor.status == 0,
                  let count = await git(path, ["rev-list", "--count", "\(revision)..HEAD"]), count.status == 0,
                  let commits = Int(count.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            return commits == 0 ? .unchanged : .moved(commits: commits)
        }
        if otherBranch { return .unknown("This note was written on a different branch from the one checked out, so its revision can’t be compared.") }
        if answered { return .unknown("The revision this note records isn’t in this repository.") }
        return .unknown("Git didn’t answer, so there is no telling whether work has moved since.")
    }
}
