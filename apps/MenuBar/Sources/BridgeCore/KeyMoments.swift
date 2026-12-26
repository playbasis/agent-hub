import Foundation

/// The moments in a session's live trace that are worth reading about: runs of
/// failures, what came after them, hand-offs, changes to the agent's plan,
/// questions and the goal's status. The same rules run on Claude Code and Codex
/// records, so a feed of both reads in one voice.
///
/// Each line states something recorded or declared. A success after failures is
/// reported as an order ("passed after 2 failures"), never as a fix.
public struct KeyMoment: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case failures, passedAfterFailures, handoff, helperJoined, helperEnded, planDeclared, planChanged, stepDone
        case question, denied, interrupted, compaction, goalStatus
    }

    public var id: String
    public var at: Date
    public var sessionID: String
    public var provider: AgentName
    public var kind: Kind
    public var headline: String
    public var detail: String?
    /// Observed in a record, or declared by the agent (plan and goal).
    public var evidence: RouteStatus.Evidence
    /// The native turn the moment belongs to, when the record names one.
    public var turnID: String?
    public var momentID: String?

    /// The saved turn this moment belongs to, if the session has it.
    public func matchingTurnID(in savedTurnIDs: [String]) -> String? {
        LiveMoment.matchingTurnID(provider: provider, turnID: turnID, in: savedTurnIDs)
    }
}

public enum KeyMoments {
    public static let defaultLimit = 14
    static let minimumRun = 2

    /// - Parameter titles: short names by session ID, for hand-offs.
    public static func moments(lanes: [LiveTailLane], titles: [String: String] = [:], now: Date,
                               window: TimeInterval = 30 * 60, limit: Int = defaultLimit) -> [KeyMoment] {
        let cutoff = now.addingTimeInterval(-window)
        var all: [KeyMoment] = []
        for lane in lanes {
            all += moments(in: lane, titles: titles, now: now)
        }
        return all.filter { $0.at >= cutoff && $0.at <= now.addingTimeInterval(LiveReading.clockSkewTolerance) }
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
            .prefix(limit).map { $0 }
    }

    static func moments(in lane: LiveTailLane, titles: [String: String], now: Date) -> [KeyMoment] {
        var result: [KeyMoment] = []
        let ordered = lane.moments.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        func make(_ id: String, _ at: Date, _ kind: KeyMoment.Kind, _ headline: String, detail: String? = nil,
                  evidence: RouteStatus.Evidence = .observed, turn: String? = nil, moment: String? = nil) -> KeyMoment {
            KeyMoment(id: "\(lane.sessionID)|\(id)", at: at, sessionID: lane.sessionID, provider: lane.provider, kind: kind,
                      headline: headline, detail: detail, evidence: evidence, turnID: turn, momentID: moment)
        }

        // Runs of failed calls in one category, and what followed each run.
        let calls = ordered.filter { [.tool, .fileChange].contains($0.kind) && !$0.isOpen }
        var index = 0
        while index < calls.count {
            guard calls[index].outcome == .failed else { index += 1; continue }
            let category = LiveReading.label(calls[index].category)
            var end = index
            while end + 1 < calls.count, calls[end + 1].outcome == .failed, LiveReading.label(calls[end + 1].category) == category { end += 1 }
            let length = end - index + 1
            let last = calls[end]
            if length >= minimumRun {
                result.append(make("fail:\(last.id)", last.endedAt ?? last.startedAt, .failures, "\(length) \(category) calls failed in a row",
                                   turn: last.turnID, moment: last.id))
            }
            if let next = calls[(end + 1)...].first(where: { LiveReading.label($0.category) == category }), next.outcome == .succeeded, length >= 1,
               length >= minimumRun {
                result.append(make("pass:\(next.id)", next.endedAt ?? next.startedAt, .passedAfterFailures,
                                   "\(category.prefix(1).uppercased() + category.dropFirst()) call succeeded after \(length) failures",
                                   detail: "Order only; not proof of a fix", turn: next.turnID, moment: next.id))
            }
            index = end + 1
        }

        for moment in ordered {
            switch (moment.kind, moment.outcome) {
            case (.helperUpdate, _):
                // Only the helper's end is worth a line. "Interacted" records
                // are routine traffic and stay in the lane, not in this list.
                guard ["completed", "interrupted"].contains(moment.toolName ?? "") else { continue }
                let related = moment.relatedSessionIDs.filter { $0 != lane.sessionID }
                guard !related.isEmpty else { continue }
                let names = related.map { titles[$0] ?? "another agent" }.joined(separator: ", ")
                let finished = moment.toolName == "completed"
                result.append(make("hand:\(moment.id)", moment.startedAt, .helperEnded,
                                   finished ? "A helper finished: \(names)" : "A helper was interrupted: \(names)",
                                   turn: moment.turnID, moment: moment.id))
            case (.handoff, _), (.helperJoined, _):
                // A session is never its own helper; a record that says so is not shown as one.
                let related = moment.relatedSessionIDs.filter { $0 != lane.sessionID }
                guard !related.isEmpty else { continue }
                let names = related.map { titles[$0] ?? "another agent" }.joined(separator: ", ")
                result.append(make("hand:\(moment.id)", moment.startedAt, moment.kind == .helperJoined ? .helperJoined : .handoff,
                                   moment.kind == .helperJoined ? "A helper started: \(names)" : "Handed work to \(names)",
                                   turn: moment.turnID, moment: moment.id))
            case (.question, _):
                result.append(make("q:\(moment.id)", moment.startedAt, .question, moment.isOpen ? "Asked you a question" : "Asked a question, now answered",
                                   turn: moment.turnID, moment: moment.id))
            case (_, .denied):
                result.append(make("deny:\(moment.id)", moment.startedAt, .denied, "A request was denied", turn: moment.turnID, moment: moment.id))
            case (_, .interrupted):
                result.append(make("int:\(moment.id)", moment.startedAt, .interrupted, "A call was interrupted", turn: moment.turnID, moment: moment.id))
            case (.compaction, _):
                result.append(make("cmp:\(moment.id)", moment.startedAt, .compaction, "Context was compacted", turn: moment.turnID, moment: moment.id))
            default: break
            }
        }

        // The agent's own plan, as it declared and changed it.
        if let plan = lane.plan {
            for revision in plan.revisions {
                let position = "\(revision.done) of \(revision.total) steps done"
                switch revision.kind {
                case .declared:
                    result.append(make("plan:\(revision.id)", revision.at, .planDeclared, "Declared a route of \(revision.total) \(revision.total == 1 ? "step" : "steps")", evidence: .declared))
                case .stepsAdded:
                    result.append(make("plan:\(revision.id)", revision.at, .planChanged, "Added \(revision.count) \(revision.count == 1 ? "step" : "steps") to the route",
                                       detail: "Now \(revision.total) steps; \(position)", evidence: .declared))
                case .stepsRemoved:
                    result.append(make("plan:\(revision.id)", revision.at, .planChanged, "Removed \(revision.count) \(revision.count == 1 ? "step" : "steps") from the route",
                                       detail: "Now \(revision.total) steps; \(position)", evidence: .declared))
                case .stepDone:
                    result.append(make("plan:\(revision.id)", revision.at, .stepDone, "Marked \(revision.count == 1 ? "a step" : "\(revision.count) steps") done",
                                       detail: position, evidence: .declared))
                case .stepStarted: break
                }
            }
        }
        if let goal = lane.goal, ["paused", "complete", "completed", "blocked"].contains(goal.status) {
            result.append(make("goal:\(goal.status)", goal.at, .goalStatus, "Goal \(goal.status == "completed" ? "complete" : goal.status)", evidence: .declared))
        }
        return result
    }
}
