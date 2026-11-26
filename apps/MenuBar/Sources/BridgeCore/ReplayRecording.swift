import Foundation

/// A goal's saved turns laid out on one shared time axis: one lane per session
/// (the lead and its helpers), one bar per recorded turn.
///
/// This is the same trace grammar as the live view, built from stored history
/// instead of a live tail, so a finished job can be read the way a running one
/// is. Everything drawn is a recorded turn time or status. Idle stretches
/// between work are shortened to a fixed width and named as skipped, so a long
/// overnight pause does not flatten everything else. Nothing is inferred:
/// a turn without a recorded end is a point, not a guessed duration, and a turn
/// without a recorded start is counted as undated rather than placed.
public struct ReplayRecording: Equatable, Sendable {
    public struct Bar: Equatable, Identifiable, Sendable {
        public var id: String { rowID }
        public var rowID: String
        public var start: Date
        /// Nil when the turn recorded no end: drawn as a point.
        public var end: Date?
        /// Positions on the condensed axis, 0 (first record) to 1 (last).
        public var x0: Double
        public var x1: Double
        public var status: TurnStatus
    }

    public struct Lane: Equatable, Identifiable, Sendable {
        public var id: String { sessionID }
        public var sessionID: String
        public var provider: AgentName
        public var isRoot: Bool
        public var bars: [Bar]
    }

    /// An idle stretch that was shortened. `x` is where it sits on the axis.
    public struct Skip: Equatable, Sendable {
        public var from: Date
        public var to: Date
        public var x: Double
        public var duration: TimeInterval { to.timeIntervalSince(from) }
    }

    public var lanes: [Lane]
    public var skips: [Skip]
    public var start: Date?
    public var end: Date?
    /// Turns with no usable start time, left out of the picture.
    public var undated: Int
    /// Turns that did not fit the row limit.
    public var omitted: Int

    /// Quiet stretches longer than this are shortened.
    public static let idleThreshold: TimeInterval = 10 * 60
    /// Rows beyond this are not laid out (the list still shows them).
    public static let maximumBars = 2_000
    public static let maximumLanes = 12

    public var isEmpty: Bool { lanes.allSatisfy { $0.bars.isEmpty } }
    public var barCount: Int { lanes.reduce(0) { $0 + $1.bars.count } }

    /// Dated turns in recorded order, across lanes.
    public var orderedBars: [Bar] {
        lanes.flatMap(\.bars).sorted { $0.start == $1.start ? $0.rowID < $1.rowID : $0.start < $1.start }
    }

    public static let empty = ReplayRecording(lanes: [], skips: [], start: nil, end: nil, undated: 0, omitted: 0)

    // MARK: Building

    public static func build(index: GoalReplayIndex, now: Date) -> ReplayRecording {
        struct Raw { var row: GoalReplayIndex.Row; var start: Date; var end: Date? }
        var raws: [Raw] = []
        var undated = 0
        for row in index.rows {
            let turn = row.sourceTurn
            guard let start = turn.startedAt, start.timeIntervalSince1970.isFinite, start <= now else { undated += 1; continue }
            var end = turn.completedAt.flatMap { $0.timeIntervalSince1970.isFinite && $0 <= now && $0 >= start ? $0 : nil }
            if end == start { end = nil }
            // A turn over a day is a clock or a stuck record: drawn as a moment, not a day-long bar.
            if let known = end, ActivityAnalytics.isSuspectLength(start: start, end: known) { end = nil }
            raws.append(Raw(row: row, start: start, end: end))
        }
        raws.sort { $0.start == $1.start ? $0.row.id < $1.row.id : $0.start < $1.start }
        let omitted = max(0, raws.count - maximumBars)
        if omitted > 0 { raws = Array(raws.prefix(maximumBars)) }
        guard let first = raws.first?.start else {
            var none = ReplayRecording.empty
            none.undated = undated
            return none
        }

        // Merge occupied time, then shorten the long quiet stretches between.
        var spans: [(Date, Date)] = []
        for raw in raws.sorted(by: { $0.start < $1.start }) {
            let end = raw.end ?? raw.start
            if let last = spans.last, raw.start <= last.1 { spans[spans.count - 1].1 = max(last.1, end) }
            else { spans.append((raw.start, end)) }
        }
        var skipped: [(from: Date, to: Date)] = []
        for (a, b) in zip(spans, spans.dropFirst()) where b.0.timeIntervalSince(a.1) > idleThreshold {
            skipped.append((a.1, b.0))
        }
        let occupied = spans.reduce(0.0) { $0 + max(0, $1.1.timeIntervalSince($1.0)) }
        let quiet = zip(spans, spans.dropFirst()).reduce(0.0) { total, pair in
            let gap = pair.1.0.timeIntervalSince(pair.0.1)
            return total + (gap > idleThreshold ? 0 : max(0, gap))
        }
        // A shortened stretch is drawn as a small fixed share of the axis.
        let skipWidth = max((occupied + quiet) * 0.03, 20)
        let virtualTotal = max(occupied + quiet + skipWidth * Double(skipped.count), 1)

        func position(_ date: Date) -> Double {
            var virtual = 0.0, cursor = first
            for gap in skipped {
                if date <= gap.from { return (virtual + max(0, date.timeIntervalSince(cursor))) / virtualTotal }
                virtual += max(0, gap.from.timeIntervalSince(cursor)) + skipWidth
                cursor = gap.to
                if date < gap.to { return virtual / virtualTotal }
            }
            return (virtual + max(0, date.timeIntervalSince(cursor))) / virtualTotal
        }

        let lastEnd = spans.last?.1 ?? first
        var lanesByID: [String: Lane] = [:]
        var order: [String] = []
        for raw in raws {
            let row = raw.row
            let x0 = position(raw.start)
            let x1 = raw.end.map(position) ?? x0
            let bar = Bar(rowID: row.id, start: raw.start, end: raw.end, x0: x0, x1: max(x0, x1), status: TurnStatus(row.sourceTurn))
            if lanesByID[row.sessionID] == nil {
                lanesByID[row.sessionID] = Lane(sessionID: row.sessionID, provider: row.provider,
                                                isRoot: row.sessionID == index.rootSessionID, bars: [])
                order.append(row.sessionID)
            }
            lanesByID[row.sessionID]?.bars.append(bar)
        }
        // The lead first, then helpers by when they first appear.
        var lanes = order.compactMap { lanesByID[$0] }
        lanes.sort { ($0.isRoot ? 0 : 1) < ($1.isRoot ? 0 : 1) }
        if lanes.count > maximumLanes { lanes = Array(lanes.prefix(maximumLanes)) }
        let skips = skipped.map { gap in Skip(from: gap.from, to: gap.to, x: position(gap.from) + (skipWidth / virtualTotal) / 2) }
        return ReplayRecording(lanes: lanes, skips: skips, start: first, end: lastEnd, undated: undated, omitted: omitted)
    }

    // MARK: Stepping

    /// The recorded turn before or after `rowID` in time order, or the first
    /// (or last) when nothing is selected.
    public func neighbour(of rowID: String?, forward: Bool) -> Bar? {
        let bars = orderedBars
        guard !bars.isEmpty else { return nil }
        guard let rowID, let index = bars.firstIndex(where: { $0.rowID == rowID }) else { return forward ? bars.first : bars.last }
        let next = forward ? index + 1 : index - 1
        return bars.indices.contains(next) ? bars[next] : nil
    }

    /// The bar nearest a position on the axis within `tolerance`, preferring one
    /// that contains it. Used for pointer hit testing.
    public func bar(near x: Double, lane: Int, tolerance: Double) -> Bar? {
        guard lanes.indices.contains(lane) else { return nil }
        let candidates = lanes[lane].bars
        if let inside = candidates.last(where: { $0.x0 - tolerance <= x && x <= $0.x1 + tolerance }) {
            // Among overlapping candidates take the one whose centre is closest.
            return candidates.filter { $0.x0 - tolerance <= x && x <= $0.x1 + tolerance }
                .min { abs(($0.x0 + $0.x1) / 2 - x) < abs(($1.x0 + $1.x1) / 2 - x) } ?? inside
        }
        return nil
    }

    // MARK: Words

    /// A sentence for the hover tooltip and assistive technology.
    public func description(of bar: Bar, laneTitle: String) -> String {
        let when = bar.start.formatted(.dateTime.day().month().hour().minute())
        var text = "\(laneTitle), \(bar.status.title.lowercased()), started \(when)"
        if let end = bar.end { text += ", \(LiveReading.duration(end.timeIntervalSince(bar.start)))" }
        else { text += ", no end recorded" }
        return text
    }

    public func skipDescription(_ skip: Skip) -> String {
        "\(LiveReading.duration(skip.duration)) with no recorded turns, shortened"
    }

    /// One line for the header: what the recording covers.
    public var summary: String {
        guard let start, let end else { return undated > 0 ? "\(undated) \(undated == 1 ? "turn has" : "turns have") no recorded time" : "No dated turns" }
        let span = LiveReading.duration(end.timeIntervalSince(start))
        let sessions = lanes.count
        var text = "\(barCount) \(barCount == 1 ? "turn" : "turns") · \(sessions) \(sessions == 1 ? "session" : "sessions") · \(span) from first to last record"
        if !skips.isEmpty { text += " · \(skips.count) quiet \(skips.count == 1 ? "stretch" : "stretches") shortened" }
        if undated > 0 { text += " · \(undated) undated left out" }
        return text
    }
}
