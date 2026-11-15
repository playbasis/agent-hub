import Foundation

/// The route an agent says it will take: its own plan or task list, as
/// recorded in the provider's session file. Claude Code and Codex write this in
/// different shapes (Codex `update_plan`, Claude `TaskCreate`/`TaskUpdate` and
/// the desktop app's plan items); both are folded into this one model so the
/// same view can trace either.
///
/// A plan is a *declaration*, not an observation: the agent decides when a step
/// is done. It is shown that way, and never converted into a percentage.
public struct DeclaredPlan: Equatable, Sendable {
    public enum Status: String, Sendable { case pending, active, done }

    public struct Step: Equatable, Identifiable, Sendable {
        public var id: String
        /// Agent-written text, redacted and shortened. Shown only when the
        /// reader has opted in to text; never stored.
        public var title: String
        public var status: Status
        /// When the status last changed in the records we followed.
        public var changedAt: Date?
        /// False for a step first seen as an update to a task created before
        /// the part of the history that was followed.
        public var titleKnown: Bool
    }

    public enum RevisionKind: String, Sendable {
        case declared, stepsAdded, stepsRemoved, stepStarted, stepDone
    }

    /// A change to the route, as a fact about the records.
    public struct Revision: Equatable, Identifiable, Sendable {
        public var id: Int
        public var at: Date
        public var kind: RevisionKind
        public var count: Int
        /// Total and completed steps right after this change.
        public var total: Int
        public var done: Int
    }

    public var source: AgentName
    public private(set) var steps: [Step] = []
    public private(set) var revisions: [Revision] = []
    public private(set) var declaredAt: Date?
    public private(set) var updatedAt: Date?
    /// Steps were seen only partly (a task update with no recorded creation).
    public private(set) var isPartial = false

    public static let maximumSteps = 200
    public static let maximumRevisions = 200

    public init(source: AgentName) { self.source = source }

    public var total: Int { steps.count }
    public var done: Int { steps.filter { $0.status == .done }.count }
    public var active: Step? { steps.first { $0.status == .active } }
    public var isComplete: Bool { !steps.isEmpty && done == total }

    /// The index (1-based) of the step in progress, else of the next pending one.
    public var currentPosition: Int? {
        if let index = steps.firstIndex(where: { $0.status == .active }) { return index + 1 }
        return steps.firstIndex(where: { $0.status == .pending }).map { $0 + 1 }
    }

    // MARK: Applying updates

    /// A full list, as Codex `update_plan` and the desktop plan tool write it.
    public mutating func replace(with listed: [(title: String, status: Status)], at date: Date) {
        let previousTitles = steps.map(\.title)
        let previousByTitle = Dictionary(steps.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [Step] = []
        for (index, item) in listed.prefix(Self.maximumSteps).enumerated() {
            let title = Self.clean(item.title)
            var changed = date
            if let old = previousByTitle[title], old.status == item.status { changed = old.changedAt ?? date }
            next.append(Step(id: "\(index):\(title)", title: title, status: item.status, changedAt: changed, titleKnown: true))
        }
        let wasEmpty = steps.isEmpty
        let added = next.filter { !previousTitles.contains($0.title) }.count
        let removed = previousTitles.filter { title in !next.contains { $0.title == title } }.count
        let startedBefore = Set(steps.filter { $0.status != .pending }.map(\.title))
        let newlyDone = next.filter { $0.status == .done && previousByTitle[$0.title]?.status != .done }.count
        let newlyActive = next.filter { $0.status == .active && previousByTitle[$0.title]?.status != .active && !startedBefore.contains($0.title) }.count
        steps = next
        isPartial = false
        stamp(date)
        if wasEmpty { record(.declared, count: next.count, at: date); return }
        if added > 0 { record(.stepsAdded, count: added, at: date) }
        if removed > 0 { record(.stepsRemoved, count: removed, at: date) }
        if newlyDone > 0 { record(.stepDone, count: newlyDone, at: date) }
        else if newlyActive > 0 { record(.stepStarted, count: newlyActive, at: date) }
    }

    /// A single task appearing, as Claude `TaskCreate` writes it.
    public mutating func add(id: String, title: String, at date: Date) {
        guard !steps.contains(where: { $0.id == id }), steps.count < Self.maximumSteps else { return }
        let first = steps.isEmpty
        steps.append(Step(id: id, title: Self.clean(title), status: .pending, changedAt: date, titleKnown: true))
        stamp(date)
        record(first ? .declared : .stepsAdded, count: 1, at: date)
    }

    /// A task changing state, as Claude `TaskUpdate` writes it. `removed` drops
    /// the step. An update for an unseen task becomes a partial step.
    public mutating func update(id: String, status: Status?, removed: Bool, at date: Date) {
        if removed {
            guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
            steps.remove(at: index)
            stamp(date)
            record(.stepsRemoved, count: 1, at: date)
            return
        }
        guard let status else { return }
        if let index = steps.firstIndex(where: { $0.id == id }) {
            guard steps[index].status != status else { return }
            steps[index].status = status
            steps[index].changedAt = date
            stamp(date)
            if status == .done { record(.stepDone, count: 1, at: date) }
            else if status == .active { record(.stepStarted, count: 1, at: date) }
        } else if steps.count < Self.maximumSteps {
            steps.append(Step(id: id, title: "", status: status, changedAt: date, titleKnown: false))
            isPartial = true
            stamp(date)
        }
    }

    /// Claude names a task by an ID that is only known after its creation
    /// result; the parser uses this to re-key a step.
    public mutating func rekey(from oldID: String, to newID: String) {
        guard let index = steps.firstIndex(where: { $0.id == oldID }), !steps.contains(where: { $0.id == newID }) else { return }
        steps[index].id = newID
    }

    // MARK: Private

    private mutating func stamp(_ date: Date) {
        declaredAt = declaredAt ?? date
        updatedAt = max(updatedAt ?? date, date)
    }

    private mutating func record(_ kind: RevisionKind, count: Int, at date: Date) {
        let next = (revisions.last?.id ?? 0) + 1
        revisions.append(Revision(id: next, at: date, kind: kind, count: count, total: total, done: done))
        if revisions.count > Self.maximumRevisions { revisions.removeFirst(revisions.count - Self.maximumRevisions) }
    }

    static func clean(_ text: String) -> String {
        let single = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return TraceRedactor.redact(String(single.prefix(160)), maximumCharacters: 120)
    }

    /// Maps the providers' status words onto the shared three.
    public static func status(_ word: String?) -> Status? {
        switch word?.lowercased() {
        case "pending", "todo", "not_started": return .pending
        case "in_progress", "inprogress", "active", "running": return .active
        case "completed", "complete", "done": return .done
        default: return nil
        }
    }
}

/// What a parsed record says about the plan. Several records are needed to
/// build one `DeclaredPlan`, so the parsers hand these on rather than a plan.
public enum PlanUpdate: Equatable, Sendable {
    case replace(at: Date, steps: [Step])
    case create(at: Date, key: String, title: String)
    /// Claude's creation result names the task: `key` becomes `taskID`.
    case bind(key: String, taskID: String)
    case status(at: Date, taskID: String, status: DeclaredPlan.Status?, removed: Bool)

    public struct Step: Equatable, Sendable {
        public var title: String
        public var status: DeclaredPlan.Status
        public init(title: String, status: DeclaredPlan.Status) { self.title = title; self.status = status }
    }
}

extension DeclaredPlan {
    public mutating func apply(_ change: PlanUpdate) {
        switch change {
        case .replace(let date, let listed): replace(with: listed.map { ($0.title, $0.status) }, at: date)
        case .create(let date, let key, let title): add(id: key, title: title, at: date)
        case .bind(let key, let taskID): rekey(from: key, to: taskID)
        case .status(let date, let taskID, let status, let removed): update(id: taskID, status: status, removed: removed, at: date)
        }
    }
}
