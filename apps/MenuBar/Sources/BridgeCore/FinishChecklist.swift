import Foundation

/// What a session's own records show once its latest turn has stopped writing:
/// plain facts, each with the kind of evidence behind it. It is a reading of the
/// live trace, not a verdict. It never says the work is done, correct or safe
/// to merge; it lists what was recorded so the reader can judge.
///
/// Built only from `LiveMoment` metadata (kinds, categories, outcomes, order,
/// file names), so it adds nothing to the saved `activity/1` contract and never
/// touches prompts, commands or output.
public struct FinishChecklist: Equatable, Sendable {
    public enum Tone: String, Sendable {
        /// Nothing in the record needs a second look.
        case clear
        /// The record shows something the reader may want to check.
        case attention
        /// The followed part of the history can't answer this.
        case unknown
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public enum Topic: String, Sendable { case ended, openCalls, question, failures, tests, edits, denied, earlier }
        public var topic: Topic
        public var tone: Tone
        public var text: String
        public var detail: String?
        /// The newest moment the row rests on, so the row can open it.
        public var momentID: String?
        public var id: String { topic.rawValue }
    }

    public var rows: [Row]
    /// When the newest record the checklist rests on was written.
    public var basedOn: Date

    public var needsAttention: Int { rows.filter { $0.tone == .attention }.count }

    /// The category the providers use for test runs (same vocabulary as
    /// `ActivityTurn.categories`).
    static let testCategory = "tests"

    /// Returns nil while the session is still moving: a call is open, or the
    /// newest record is not a finished reply or turn. A checklist for work in
    /// flight would read as a verdict on something that has not ended.
    public static func build(moments: [LiveMoment], now: Date) -> FinishChecklist? {
        let valid = moments
            .filter { $0.startedAt <= now.addingTimeInterval(LiveReading.clockSkewTolerance) }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        guard let newest = valid.last(where: { $0.kind != .gap }) else { return nil }
        let ended = newest.kind == .reply || newest.kind == .turnFinished
        guard ended else { return nil }

        // Only the newest turn: everything after the last request or turn start.
        var start = valid.startIndex
        if let boundary = valid.lastIndex(where: { $0.kind == .request || $0.kind == .turnStarted }) { start = boundary }
        let turn = Array(valid[start...])
        // A gap inside the turn can hide calls; say so rather than imply completeness.
        let hasGap = turn.contains { $0.kind == .gap } || (valid.first?.kind == .gap && start == valid.startIndex)

        var rows: [Row] = []
        let calls = turn.filter { [.tool, .fileChange].contains($0.kind) }

        // How it ended.
        if newest.kind == .turnFinished {
            switch newest.outcome {
            case .failed: rows.append(Row(topic: .ended, tone: .attention, text: "The turn ended with an error", momentID: newest.id))
            case .interrupted: rows.append(Row(topic: .ended, tone: .attention, text: "The turn was interrupted", momentID: newest.id))
            default: rows.append(Row(topic: .ended, tone: .clear, text: "The turn finished", momentID: newest.id))
            }
        } else {
            rows.append(Row(topic: .ended, tone: .clear, text: "The last record is a finished reply", momentID: newest.id))
        }

        // Calls recorded as requested with no result.
        let open = valid.filter(\.isOpen)
        if open.isEmpty {
            rows.append(Row(topic: .openCalls, tone: .clear, text: "No call is left without a result"))
        } else {
            rows.append(Row(topic: .openCalls, tone: .attention,
                            text: "\(open.count) \(open.count == 1 ? "call has" : "calls have") no recorded result",
                            detail: "Waiting for approval, or the record stops there", momentID: open.last?.id))
        }

        if let question = turn.last(where: { $0.kind == .question && $0.isOpen }) {
            rows.append(Row(topic: .question, tone: .attention, text: "A question to you is still open", momentID: question.id))
        }

        let denied = calls.filter { $0.outcome == .denied }
        if !denied.isEmpty {
            rows.append(Row(topic: .denied, tone: .attention,
                            text: "\(denied.count) \(denied.count == 1 ? "request was" : "requests were") denied",
                            momentID: denied.last?.id))
        }

        // Failures that no later call of the same kind followed.
        let settled = calls.filter { !$0.isOpen && ($0.outcome == .failed || $0.outcome == .succeeded) }
        var lastByCategory: [String: LiveMoment] = [:]
        for call in settled { lastByCategory[LiveReading.label(call.category)] = call }
        let unresolved = lastByCategory.filter { $0.value.outcome == .failed }
        if let worst = unresolved.max(by: { ($0.value.startedAt, $1.key) < ($1.value.startedAt, $0.key) }) {
            let names = unresolved.keys.sorted()
            let more = names.count > 1 ? " (and \(names.count - 1) other \(names.count == 2 ? "kind" : "kinds"))" : ""
            rows.append(Row(topic: .failures, tone: .attention,
                            text: "The last \(worst.key) call failed\(more)",
                            detail: "No later call of that kind is recorded", momentID: worst.value.id))
        } else if settled.contains(where: { $0.outcome == .failed }) {
            rows.append(Row(topic: .failures, tone: .clear, text: "Calls that failed were followed by later ones that succeeded",
                            detail: "Order only; not proof of a fix"))
        } else if !settled.isEmpty {
            rows.append(Row(topic: .failures, tone: .clear, text: "No call failed in this turn"))
        }

        // Files changed, and whether the newest test run came after the newest edit.
        let edits = calls.filter { $0.kind == .fileChange && $0.outcome == .succeeded }
        let names = Set(edits.compactMap(\.artifact))
        let lastEdit = edits.last
        let tests = settled.filter { $0.category == testCategory }
        let lastTest = tests.last
        if let lastEdit {
            let count = names.isEmpty ? edits.count : names.count
            let noun = names.isEmpty ? (count == 1 ? "edit" : "edits") : (count == 1 ? "file" : "files")
            rows.append(Row(topic: .edits, tone: .clear, text: "\(count) \(noun) changed",
                            detail: names.isEmpty ? "File names weren't recorded" : names.sorted().prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : ""),
                            momentID: lastEdit.id))
        }
        if let lastTest {
            let outcome = lastTest.outcome == .succeeded ? "passed" : "failed"
            if let lastEdit, lastEdit.startedAt > lastTest.startedAt {
                rows.append(Row(topic: .tests, tone: .attention,
                                text: "Files changed after the last test run",
                                detail: "That run \(outcome) before the last edit", momentID: lastTest.id))
            } else if lastTest.outcome == .failed {
                rows.append(Row(topic: .tests, tone: .attention, text: "The last test run failed", momentID: lastTest.id))
            } else {
                rows.append(Row(topic: .tests, tone: .clear,
                                text: lastEdit == nil ? "The last test run passed" : "The last test run passed after the last edit",
                                detail: "Recorded outcome of a command; not a check of coverage", momentID: lastTest.id))
            }
        } else if lastEdit != nil {
            rows.append(Row(topic: .tests, tone: .attention, text: "No test run is recorded in this turn",
                            detail: hasGap ? "Part of the history was skipped" : nil))
        }

        if hasGap {
            rows.append(Row(topic: .earlier, tone: .unknown, text: "Part of this turn's history wasn't followed",
                            detail: "Counts above may be lower than what happened"))
        }
        return FinishChecklist(rows: rows, basedOn: newest.lastActivityAt)
    }
}
