import Foundation

/// One plain statement of where a session's work stands, and which kind of
/// evidence it rests on. The kind decides how it is drawn: observed (a record),
/// declared (the agent's own plan or goal status), or estimated (arithmetic).
public struct RouteStatus: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case notFollowed, underway, quiet, waitingForYou, callOpen, repeatingFailures, longerThanUsual, complete
    }
    public enum Evidence: String, Sendable { case observed, declared, estimated }

    public var kind: Kind
    public var evidence: Evidence
    public var headline: String
    public var detail: String?

    /// How long with no new record before a followed session reads as quiet.
    public static let quietAfter: TimeInterval = 2 * 60

    public static func status(lane: LiveTailLane, now: Date, startedAt: Date? = nil, historySamples: [TimeInterval] = []) -> RouteStatus {
        if lane.status == .unavailable && lane.moments.isEmpty && lane.plan == nil {
            return RouteStatus(kind: .notFollowed, evidence: .observed, headline: "Not followed live",
                               detail: "Its session file can't be read from here")
        }
        let moments = lane.moments.filter { $0.startedAt <= now.addingTimeInterval(LiveReading.clockSkewTolerance) }
        if lane.goal?.status == "complete" || lane.goal?.status == "completed" {
            return RouteStatus(kind: .complete, evidence: .declared, headline: "Goal reported complete",
                               detail: "\(lane.provider == .codex ? "Codex" : "The provider") marked the goal complete")
        }
        if let plan = lane.plan, plan.isComplete {
            return RouteStatus(kind: .complete, evidence: .declared, headline: "Every step marked done",
                               detail: "\(plan.total) \(plan.total == 1 ? "step" : "steps") in the agent's own plan")
        }
        if let question = moments.last(where: { $0.kind == .question && $0.isOpen }) {
            return RouteStatus(kind: .waitingForYou, evidence: .observed, headline: "Waiting for your answer",
                               detail: "Asked \(LiveReading.duration(now.timeIntervalSince(question.startedAt))) ago")
        }
        if let denied = moments.last(where: { $0.kind != .modelStep && $0.kind != .gap }), denied.outcome == .denied {
            return RouteStatus(kind: .waitingForYou, evidence: .observed, headline: "A request was denied",
                               detail: "\(LiveReading.duration(now.timeIntervalSince(denied.startedAt))) ago")
        }
        if let open = moments.first(where: { $0.isOpen && [.tool, .fileChange, .handoff].contains($0.kind) }) {
            let name = open.toolName ?? LiveReading.label(open.category)
            let age = LiveReading.duration(now.timeIntervalSince(open.startedAt))
            return RouteStatus(kind: .callOpen, evidence: .observed, headline: "\(name) call open for \(age)",
                               detail: open.provider == .claude ? "Running, or waiting for approval" : "Recorded as in progress")
        }
        if let failures = LiveReading.failureRun(moments) {
            return RouteStatus(kind: .repeatingFailures, evidence: .observed, headline: "Repeating failures", detail: failures.text)
        }
        if let startedAt, RouteEstimate.isLongerThanUsual(elapsed: now.timeIntervalSince(startedAt), samples: historySamples) {
            return RouteStatus(kind: .longerThanUsual, evidence: .estimated, headline: "Running longer than usual",
                               detail: "Past nine in ten similar finished turns")
        }
        if let replied = LiveReading.replied(moments) {
            return RouteStatus(kind: .waitingForYou, evidence: .observed, headline: "Replied", detail: replied.text)
        }
        if let written = lane.lastWrittenAt, now.timeIntervalSince(written) >= quietAfter, lane.status == .watching {
            return RouteStatus(kind: .quiet, evidence: .observed, headline: "Quiet",
                               detail: "No new record for \(LiveReading.duration(now.timeIntervalSince(written)))")
        }
        if let plan = lane.plan, let position = plan.currentPosition {
            return RouteStatus(kind: .underway, evidence: .declared, headline: "Step \(position) of \(plan.total)",
                               detail: plan.isPartial ? "At least \(plan.total); some steps were created before this view began" : "From the agent's own plan")
        }
        return RouteStatus(kind: .underway, evidence: .observed, headline: "Active", detail: nil)
    }
}
