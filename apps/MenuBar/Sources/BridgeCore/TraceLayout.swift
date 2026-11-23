import Foundation

/// How much recent time one lane shows. Time runs left (oldest) to right (now).
public enum TraceWindow: Int, CaseIterable, Identifiable, Sendable {
    case tenMinutes = 600
    case thirtyMinutes = 1_800
    case twoHours = 7_200

    public var id: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue) }
    public var title: String {
        switch self {
        case .tenMinutes: return "10 min"
        case .thirtyMinutes: return "30 min"
        case .twoHours: return "2 hours"
        }
    }
}

/// One drawn mark: where it sits, what it is, and the words that describe it.
/// Positions are in points from the left edge of the lane.
public struct TraceMark: Equatable, Identifiable, Sendable {
    public enum Shape: String, Sendable {
        /// A model step: a dot on the baseline.
        case dot
        /// Something with a duration (tool call, file change, hand-off).
        case bar
        /// A point in time (request, reply, plan, turn edge, compaction).
        case tick
        /// Bytes that were skipped, not an event.
        case gap
        /// The agent changed its declared plan: a small diamond above the line.
        case marker
    }

    public var id: String
    public var moment: LiveMoment
    public var shape: Shape
    public var x: Double
    /// Width in points; at least the minimum so a short call stays visible.
    public var width: Double
    /// 0 sits on the baseline; concurrent calls stack upward.
    public var row: Int
    /// Began before the window, so its left end is cut off.
    public var clippedLeft: Bool
    /// Open calls extend to "now" and are drawn hollow.
    public var extendsToNow: Bool
    /// Failures carry a glyph as well as a colour.
    public var glyph: Glyph?

    public enum Glyph: String, Sendable { case failed, denied, interrupted, question }

    /// The work category in the display form the theme colours by ("Tests").
    public var categoryName: String { ActivityAnalytics.displayCategory(moment.category ?? "other") }

    /// A sentence for assistive technology and the hover tooltip. States what
    /// was recorded; never why.
    public func description(now: Date) -> String {
        let moment = self.moment
        let what: String
        switch moment.kind {
        case .tool: what = [moment.category.map(LiveReading.label), moment.toolName.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ") + " call"
        case .fileChange: what = "File change" + (moment.artifact.map { ": \($0)" } ?? "")
        case .handoff: what = "Hand-off to another agent"
        case .helperJoined: what = "Helper agent started"
        case .helperUpdate:
            switch moment.toolName {
            case "completed": what = "Helper agent finished"
            case "interrupted": what = "Helper agent interrupted"
            case "interacted": what = "Interaction with a helper agent"
            default: what = "Update about a helper agent"
            }
        case .modelStep: what = "Model step"
        case .request: what = "Request"
        case .reply: what = "Reply"
        case .plan: what = "Plan update"
        case .compaction: what = "Context compacted"
        case .question: what = "Question for you"
        case .turnStarted: what = "Turn started"
        case .turnFinished: what = "Turn finished"
        case .gap: what = "Some records were skipped here"
        }
        var parts = [what.trimmingCharacters(in: .whitespaces)]
        switch moment.outcome {
        case .failed: parts.append("failed")
        case .denied: parts.append("denied")
        case .interrupted: parts.append("interrupted")
        case .open: parts.append("no result recorded yet")
        case .succeeded: if moment.kind == .tool || moment.kind == .fileChange { parts.append("succeeded") }
        case .unknown:
            if [.tool, .fileChange, .handoff, .question].contains(moment.kind) { parts.append("outcome not recorded") }
        }
        parts.append("\(LiveReading.duration(now.timeIntervalSince(moment.startedAt))) ago")
        if let end = moment.endedAt, end.timeIntervalSince(moment.startedAt) >= 1 {
            parts.append("took \(LiveReading.duration(end.timeIntervalSince(moment.startedAt)))")
        }
        return parts.joined(separator: ", ")
    }
}

/// Turns moments into positioned marks. Pure: the same moments, window, width
/// and second give the same marks, so the lane never reshuffles between draws.
public enum TraceLayout {
    public static let minimumBarWidth = 3.0
    public static let dotWidth = 4.0
    public static let maximumRows = 3
    /// Space kept between bars sharing a row.
    public static let rowGap = 2.0

    public static func marks(moments: [LiveMoment], now: Date, window: TraceWindow, width: Double,
                             maximumRows rowLimit: Int = TraceLayout.maximumRows) -> [TraceMark] {
        let rowLimit = max(1, min(rowLimit, maximumRows))
        guard width.isFinite, width > 8 else { return [] }
        let span = window.seconds
        let origin = now.addingTimeInterval(-span)
        func position(_ date: Date) -> Double { (date.timeIntervalSince(origin) / span) * width }

        var rowEnds: [Double] = []
        var result: [TraceMark] = []
        let ordered = moments
            .filter { $0.startedAt <= now.addingTimeInterval(LiveReading.clockSkewTolerance) }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }

        for moment in ordered {
            let end = moment.endedAt ?? now
            guard end >= origin || moment.isOpen else { continue }
            let clippedLeft = moment.startedAt < origin
            let rawStart = max(0, position(moment.startedAt))
            let rawEnd = min(width, max(rawStart, position(min(end, now))))
            let shape = Self.shape(of: moment)
            var mark = TraceMark(id: moment.id, moment: moment, shape: shape, x: rawStart, width: 0, row: 0,
                                 clippedLeft: clippedLeft, extendsToNow: moment.isOpen, glyph: glyph(of: moment))
            switch shape {
            case .bar:
                mark.width = max(minimumBarWidth, rawEnd - rawStart)
                mark.x = min(mark.x, width - mark.width)
                var row: Int
                if let free = rowEnds.firstIndex(where: { $0 + rowGap <= mark.x }) { row = free }
                else if rowEnds.count < rowLimit { rowEnds.append(0); row = rowEnds.count - 1 }
                else { row = rowLimit - 1 }
                rowEnds[row] = max(rowEnds[row], mark.x + mark.width)
                mark.row = row
            case .dot:
                mark.width = dotWidth
                mark.x = min(mark.x, width - dotWidth)
            case .marker:
                mark.width = 5
                mark.x = min(mark.x, width - 5)
            case .tick, .gap:
                mark.width = shape == .gap ? max(minimumBarWidth, rawEnd - rawStart) : minimumBarWidth
                mark.x = min(mark.x, width - mark.width)
            }
            result.append(mark)
        }
        return result
    }

    /// How often a lane needs redrawing: when its time axis has moved about
    /// three points, never faster than once a second or slower than every ten.
    /// A 10-minute lane on 540 pt moves ~0.9 pt a second, a 2-hour lane ~0.07.
    /// Each redraw costs real CPU in a window that stays open, so this is the
    /// slowest cadence that still reads as continuous.
    public static func redrawInterval(window: TraceWindow, width: Double) -> TimeInterval {
        guard width.isFinite, width > 8 else { return 1 }
        let pointsPerSecond = width / window.seconds
        return min(10, max(1, (3 / pointsPerSecond).rounded(.up)))
    }

    /// Where the lane's baseline stops being solid: after the newest record.
    /// Nil when there are no moments in view.
    public static func lastRecordX(marks: [TraceMark]) -> Double? {
        marks.map { $0.extendsToNow ? Double.infinity : $0.x + $0.width }.max()
    }

    static func shape(of moment: LiveMoment) -> TraceMark.Shape {
        switch moment.kind {
        case .tool, .fileChange, .handoff: return .bar
        case .modelStep: return .dot
        case .gap: return .gap
        case .plan: return .marker
        default: return .tick
        }
    }

    static func glyph(of moment: LiveMoment) -> TraceMark.Glyph? {
        switch moment.outcome {
        case .failed: return .failed
        case .denied: return .denied
        case .interrupted: return .interrupted
        default: return moment.kind == .question && moment.isOpen ? .question : nil
        }
    }
}
