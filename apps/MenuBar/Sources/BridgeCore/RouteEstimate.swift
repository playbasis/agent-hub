import Foundation

/// A range of times a piece of work might arrive, and what it is based on.
///
/// Estimates are arithmetic on things the records say, shown as a range with
/// their basis, and stated as a condition ("at the pace of the first 4 steps"),
/// never as a prediction of success. They are returned only when there is enough
/// evidence; otherwise there is no estimate rather than a vague one.
public struct ArrivalRange: Equatable, Sendable {
    public enum Basis: String, Sendable {
        /// Remaining declared steps at the pace of the steps already finished.
        case planPace
        /// How long similar finished turns took in this history.
        case history
        /// The goal's token budget at the recent rate of use.
        case budget
    }

    public var basis: Basis
    public var low: Date
    public var high: Date
    /// How many measurements the range rests on.
    public var samples: Int
    /// The plain-language basis, written as a condition.
    public var explanation: String

    /// The range has passed without the work arriving.
    public func isOverdue(at now: Date) -> Bool { now > high }
    public func midpoint() -> Date { low.addingTimeInterval(high.timeIntervalSince(low) / 2) }
}

public enum RouteEstimate {
    /// Fewest similar finished turns before "usually takes" is shown.
    public static let minimumHistory = 8
    /// Fewest finished steps (with times) before plan pace is shown.
    public static let minimumFinishedSteps = 2

    // MARK: Plan pace

    /// Remaining steps at the pace of the finished ones.
    ///
    /// The pace is how long each finished step took, measured between
    /// recorded status changes. The range runs from the quickest to the
    /// slowest observed step (quartiles once there are four or more), and is
    /// anchored at the last finished step, not at "now", so an agent that has
    /// been stuck does not look newly on track.
    public static func planPace(_ plan: DeclaredPlan?) -> ArrivalRange? {
        guard let plan, !plan.isComplete, !plan.isPartial, let declaredAt = plan.declaredAt else { return nil }
        let finished = plan.steps.filter { $0.status == .done && $0.titleKnown }.compactMap(\.changedAt).sorted()
        guard finished.count >= minimumFinishedSteps, let anchor = finished.last else { return nil }
        var previous = declaredAt
        var intervals: [Double] = []
        for time in finished {
            let seconds = time.timeIntervalSince(previous)
            if seconds > 0 { intervals.append(seconds) }
            previous = time
        }
        guard intervals.count >= minimumFinishedSteps else { return nil }
        let remaining = plan.total - plan.done
        guard remaining > 0, let spread = spread(intervals) else { return nil }
        let low = anchor.addingTimeInterval(Double(remaining) * spread.low)
        let high = anchor.addingTimeInterval(Double(remaining) * spread.high)
        let each = "\(LiveReading.duration(spread.low))–\(LiveReading.duration(spread.high))"
        return ArrivalRange(basis: .planPace, low: low, high: high, samples: intervals.count,
                             explanation: "If the \(remaining) remaining \(remaining == 1 ? "step goes" : "steps go") like the \(intervals.count) finished (\(each) each)")
    }

    // MARK: History

    /// How long similar turns have taken: the middle half of finished turns
    /// with the same provider (and project when there are enough).
    public static func typicalDuration(of samples: [TimeInterval]) -> (low: TimeInterval, high: TimeInterval, longerThanUsual: TimeInterval, count: Int)? {
        let usable = samples.filter { $0.isFinite && $0 > 0 }.sorted()
        guard usable.count >= minimumHistory else { return nil }
        return (percentile(usable, 0.25), percentile(usable, 0.75), percentile(usable, 0.9), usable.count)
    }

    /// Arrival from how long similar turns took, for work that began at
    /// `startedAt`. Nil once the work has run past the usual range.
    public static func fromHistory(startedAt: Date, now: Date, samples: [TimeInterval]) -> ArrivalRange? {
        guard let typical = typicalDuration(of: samples) else { return nil }
        let low = startedAt.addingTimeInterval(typical.low), high = startedAt.addingTimeInterval(typical.high)
        guard high >= now else { return nil }
        return ArrivalRange(basis: .history, low: max(low, now), high: high, samples: typical.count,
                             explanation: "Similar turns took \(LiveReading.duration(typical.low))–\(LiveReading.duration(typical.high)) (\(typical.count) in this history)")
    }

    /// True once work has run longer than nine in ten similar finished turns.
    public static func isLongerThanUsual(elapsed: TimeInterval, samples: [TimeInterval]) -> Bool {
        guard let typical = typicalDuration(of: samples) else { return false }
        return elapsed > typical.longerThanUsual
    }

    // MARK: Budget

    /// One reading of the provider's own token counter for a goal.
    public struct UsageSample: Equatable, Sendable {
        public var at: Date
        public var tokens: Int
        public init(at: Date, tokens: Int) { self.at = at; self.tokens = tokens }
    }

    /// When the goal's token budget would be used up at the recent rate.
    /// Needs the provider's own budget and at least three minutes of readings;
    /// the range runs from the faster recent rate to the slower longer one.
    public static func budget(used: Int?, budget: Int?, samples: [UsageSample], now: Date) -> ArrivalRange? {
        guard let used, let budget, budget > used, samples.count >= 2 else { return nil }
        let ordered = samples.sorted { $0.at < $1.at }
        func rate(window: TimeInterval) -> Double? {
            guard let last = ordered.last else { return nil }
            let from = ordered.first { last.at.timeIntervalSince($0.at) <= window } ?? last
            let seconds = last.at.timeIntervalSince(from.at)
            guard seconds >= 180, last.tokens > from.tokens else { return nil }
            return Double(last.tokens - from.tokens) / seconds
        }
        guard let recent = rate(window: 10 * 60) else { return nil }
        let longer = rate(window: 30 * 60) ?? recent
        let fast = max(recent, longer), slow = min(recent, longer)
        let left = Double(budget - used)
        let sooner = now.addingTimeInterval(left / fast), later = now.addingTimeInterval(left / slow)
        return ArrivalRange(basis: .budget, low: sooner, high: later, samples: ordered.count,
                             explanation: "At the recent rate of use, the budget lasts \(LiveReading.duration(left / fast))–\(LiveReading.duration(left / slow))")
    }

    // MARK: Helpers

    /// Quickest and slowest for a few measurements; the middle half for more.
    static func spread(_ values: [Double]) -> (low: Double, high: Double)? {
        let sorted = values.filter { $0.isFinite && $0 > 0 }.sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        if sorted.count < 4 { return (first, last) }
        return (percentile(sorted, 0.25), percentile(sorted, 0.75))
    }

    static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard sorted.count > 1 else { return sorted.first ?? 0 }
        let position = fraction * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down)), upper = min(sorted.count - 1, lower + 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }
}

/// How an estimate moved, and what was recorded when it did. A change is stated
/// as a fact about the estimate ("moved 12 minutes later when the plan grew"),
/// never as a claim about why the work changed.
public struct EstimateHistory: Equatable, Sendable {
    public struct Entry: Equatable, Identifiable, Sendable {
        public var id: Int
        public var at: Date
        public var range: ArrivalRange?
        /// What was recorded around this time, if anything.
        public var trigger: DeclaredPlan.RevisionKind?
        /// How far the middle of the range moved from the previous one.
        public var movedBy: TimeInterval?
    }

    public private(set) var entries: [Entry] = []
    public static let maximumEntries = 100
    /// Smaller moves are not worth a new entry.
    public static let materialShift: TimeInterval = 3 * 60

    public init() {}

    /// Records the estimate if it moved materially, appeared, disappeared or
    /// followed a change of plan. Returns true if an entry was added.
    @discardableResult
    public mutating func observe(_ range: ArrivalRange?, trigger: DeclaredPlan.RevisionKind?, at date: Date) -> Bool {
        let previous = entries.last
        var moved: TimeInterval?
        switch (previous?.range, range) {
        case (nil, nil): if trigger == nil { return false }
        case (let before?, let now?):
            let shift = now.midpoint().timeIntervalSince(before.midpoint())
            if abs(shift) < Self.materialShift, trigger == nil, before.basis == now.basis { return false }
            moved = shift
        default: break
        }
        entries.append(Entry(id: (entries.last?.id ?? 0) + 1, at: date, range: range, trigger: trigger, movedBy: moved))
        if entries.count > Self.maximumEntries { entries.removeFirst(entries.count - Self.maximumEntries) }
        return true
    }
}
