import Foundation

/// What each provider's own session files record, and what a given session has
/// actually shown. Tracing two different tools through one view is only honest
/// if the view says where one of them records less than the other.
///
/// The support column is knowledge of the provider formats, taken from
/// inspecting real session files (record and field names only), and is the one
/// place to update when a provider changes what it writes. A "not seen" mark
/// never means the provider cannot record it, only that it did not in the part
/// of the history being followed.
public enum TelemetryCoverage {
    public enum Support: String, Sendable {
        /// The provider writes this reliably.
        case recorded
        /// Written in a limited form (explained in the note).
        case partial
        /// Not found in the records.
        case notRecorded
        /// Not seen in sampled records; may exist in cases not sampled.
        case unverified
    }

    public enum Signal: String, CaseIterable, Identifiable, Sendable {
        case timing, inFlight, results, plan, goal, handoffs, questions
        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .timing: return "Timing"
            case .inFlight: return "In flight"
            case .results: return "Results"
            case .plan: return "Plan"
            case .goal: return "Goal"
            case .handoffs: return "Hand-offs"
            case .questions: return "Questions"
            }
        }

        public var meaning: String {
            switch self {
            case .timing: return "When each action happened, and how long it took"
            case .inFlight: return "An action that has started and not finished"
            case .results: return "Whether an action succeeded, failed, was interrupted or denied"
            case .plan: return "The agent's own plan or task list, and changes to it"
            case .goal: return "A goal with a status and a token budget"
            case .handoffs: return "Work passed to another agent, with a link to it"
            case .questions: return "Asking you something, or a permission request"
            }
        }
    }

    public struct Entry: Equatable, Sendable {
        public var support: Support
        public var note: String
    }

    public static func entry(_ signal: Signal, provider: AgentName) -> Entry {
        switch (signal, provider) {
        case (.timing, .codex): return Entry(support: .recorded, note: "Each completed action has its own start and end")
        case (.timing, .claude): return Entry(support: .recorded, note: "A request and its result are each dated")
        case (.inFlight, .claude): return Entry(support: .partial, note: "A request with no result yet is visible, but running and waiting for approval look the same")
        case (.inFlight, .codex): return Entry(support: .notRecorded, note: "Only completed actions are written, so a long command looks like silence")
        case (.results, .codex): return Entry(support: .recorded, note: "Status and exit code")
        case (.results, .claude): return Entry(support: .recorded, note: "Error, interrupted and denied flags on the result")
        case (.plan, .codex): return Entry(support: .recorded, note: "update_plan writes the whole list each time")
        case (.plan, .claude): return Entry(support: .recorded, note: "Task and plan tools; tasks are tracked by ID")
        case (.goal, .codex): return Entry(support: .recorded, note: "Status, tokens and time used")
        case (.goal, .claude): return Entry(support: .notRecorded, note: "No goal records")
        case (.handoffs, .codex): return Entry(support: .recorded, note: "Sender and receiver thread IDs")
        case (.handoffs, .claude): return Entry(support: .partial, note: "A Task call is recorded without a link to the agent it started")
        case (.questions, .claude): return Entry(support: .recorded, note: "Questions to you and permission denials")
        case (.questions, .codex): return Entry(support: .unverified, note: "No approval or question records in the sampled history")
        default: return Entry(support: .notRecorded, note: "Not applicable to this provider")
        }
    }

    // MARK: What a session actually showed

    public enum Seen: String, Sendable {
        /// Appeared in the followed records.
        case seen
        /// The provider records it, but none appeared in the followed records.
        case notSeen
        /// The provider doesn't record it (or only in a form we can't read).
        case notRecorded
    }

    public struct SignalState: Equatable, Identifiable, Sendable {
        public var signal: Signal
        public var seen: Seen
        public var entry: Entry
        public var id: String { signal.rawValue }
    }

    /// One state per signal for a followed session.
    public static func states(for lane: LiveTailLane) -> [SignalState] {
        Signal.allCases.map { signal in
            let entry = entry(signal, provider: lane.provider)
            if entry.support == .notRecorded { return SignalState(signal: signal, seen: .notRecorded, entry: entry) }
            return SignalState(signal: signal, seen: appeared(signal, in: lane) ? .seen : .notSeen, entry: entry)
        }
    }

    static func appeared(_ signal: Signal, in lane: LiveTailLane) -> Bool {
        let moments = lane.moments
        switch signal {
        case .timing: return moments.contains { [.tool, .fileChange, .handoff].contains($0.kind) && $0.endedAt != nil && !$0.isOpen }
        case .inFlight: return moments.contains { $0.isOpen }
        case .results: return moments.contains { [.tool, .fileChange, .handoff].contains($0.kind) && [.succeeded, .failed, .interrupted, .denied].contains($0.outcome) }
        case .plan: return lane.plan != nil
        case .goal: return lane.goal != nil
        case .handoffs: return moments.contains { $0.kind == .handoff || $0.kind == .helperJoined }
        case .questions: return moments.contains { $0.kind == .question || $0.outcome == .denied }
        }
    }

    /// Plain text of the whole matrix, for an explanation popover.
    public static var explanation: String {
        let rows = Signal.allCases.map { signal -> String in
            func word(_ provider: AgentName) -> String {
                switch entry(signal, provider: provider).support {
                case .recorded: return "yes"
                case .partial: return "partly"
                case .notRecorded: return "no"
                case .unverified: return "not seen"
                }
            }
            return "\(signal.title): Claude Code \(word(.claude)), Codex \(word(.codex))"
        }
        return "What each tool writes to its session files, which this view reads. " + rows.joined(separator: ". ")
            + ". A hollow mark means none appeared in the part of the history being followed; it does not mean the tool can't record it."
    }
}
