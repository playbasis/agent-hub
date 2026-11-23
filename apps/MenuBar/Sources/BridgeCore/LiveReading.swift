import Foundation

/// Plain-language readings of a session's recent moments.
///
/// Every line states something countable or orderable from the records
/// ("3 tests calls failed in a row", "no new record for 4m"). None claims a
/// cause, a stage, progress, or that anything is running. A later success after
/// failures is reported as an order, never as a fix.
public enum LiveReading {
    public struct Observation: Equatable, Identifiable, Sendable {
        public enum Kind: String, Sendable {
            case pace, focus, failures, recovery, openCall, question, replied, silence
        }
        public var kind: Kind
        public var text: String
        public var id: String { kind.rawValue }
    }

    /// The visual layout may retain small clock skew; textual observations
    /// below do not claim future-dated events have already happened.
    static let clockSkewTolerance: TimeInterval = 60

    /// The newest of the snapshot's last evidence and any record already read
    /// from the followed files, ignoring skipped stretches and future stamps.
    public static func newestEvidence(snapshot: Date, lanes: [LiveTailLane], now: Date) -> Date {
        let live = lanes.flatMap(\.moments)
            .filter { $0.kind != .gap && $0.lastActivityAt <= now }
            .map(\.lastActivityAt).max()
        return max(snapshot, live ?? snapshot)
    }
    static let paceWindow: TimeInterval = 5 * 60
    static let silenceThreshold: TimeInterval = 60
    static let focusSample = 10
    static let focusMinimumCalls = 6

    /// - Parameters:
    ///   - lastWrittenAt: newest time the provider's own file recorded anything.
    ///   - lastCheckedAt: when the tail last looked. Nil means the file was not
    ///     checked live, and the reading says so instead of implying silence.
    public static func observations(moments: [LiveMoment], now: Date, lastWrittenAt: Date?, lastCheckedAt: Date?) -> [Observation] {
        let valid = moments
            // Keep clock-skewed records in the underlying trace, but don't
            // describe a future event as something that has already occurred.
            .filter { $0.startedAt <= now }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        var result: [Observation] = []

        if let open = openCall(valid, now: now) { result.append(open) }
        if let question = unansweredQuestion(valid, now: now) { result.append(question) }
        if let failures = failureRun(valid) { result.append(failures) }
        else if let recovery = recovery(valid) { result.append(recovery) }
        if let focus = focus(valid) { result.append(focus) }
        if let pace = pace(valid, now: now) { result.append(pace) }
        if let replied = replied(valid) { result.append(replied) }
        if let silence = silence(lastWrittenAt: lastWrittenAt, lastCheckedAt: lastCheckedAt, now: now) { result.append(silence) }
        return result
    }

    // MARK: Rules

    private static func calls(_ moments: [LiveMoment]) -> [LiveMoment] {
        moments.filter { [.tool, .fileChange].contains($0.kind) }
    }

    /// A gap can conceal intervening calls, so a sequence cannot safely be
    /// described as consecutive across it.
    private static func afterLastGap(_ moments: [LiveMoment]) -> [LiveMoment] {
        guard let gap = moments.lastIndex(where: { $0.kind == .gap }) else { return moments }
        return Array(moments.suffix(from: moments.index(after: gap)))
    }

    static func label(_ category: String?) -> String {
        switch category?.lowercased() {
        case nil, "", "other tools", "other": return "other tool"
        case let value?: return value
        }
    }

    /// The oldest call with a request and no result.
    static func openCall(_ moments: [LiveMoment], now: Date) -> Observation? {
        guard let open = moments.first(where: { $0.isOpen && [.tool, .fileChange, .handoff].contains($0.kind) }) else { return nil }
        let age = duration(now.timeIntervalSince(open.startedAt))
        let name = open.toolName.map { "\($0) call" } ?? "\(label(open.category)) call"
        let text: String
        switch open.provider {
        case .claude: text = "\(name) open for \(age): running, or waiting for approval"
        default: text = "\(name) recorded as in progress for \(age)"
        }
        return Observation(kind: .openCall, text: text)
    }

    static func unansweredQuestion(_ moments: [LiveMoment], now: Date) -> Observation? {
        guard let question = moments.last(where: { $0.kind == .question && $0.isOpen }) else { return nil }
        return Observation(kind: .question, text: "Asked a question \(duration(now.timeIntervalSince(question.startedAt))) ago; no answer recorded yet")
    }

    /// The newest unbroken run of failed calls, at least two long.
    static func failureRun(_ moments: [LiveMoment]) -> Observation? {
        let recorded = calls(afterLastGap(moments))
        guard let last = recorded.last, !last.isOpen, last.outcome == .failed else { return nil }
        var count = 0
        for call in recorded.reversed() {
            guard !call.isOpen, call.outcome == .failed, label(call.category) == label(last.category) else { break }
            count += 1
        }
        guard count >= 2 else { return nil }
        return Observation(kind: .failures, text: "The last \(count) \(label(last.category)) calls failed in a row")
    }

    /// Failed calls of one category followed by a later success of that
    /// category. Reported as order only.
    static func recovery(_ moments: [LiveMoment]) -> Observation? {
        let settled = calls(afterLastGap(moments)).filter { !$0.isOpen && ($0.outcome == .failed || $0.outcome == .succeeded) }
        guard let success = settled.last(where: { $0.outcome == .succeeded }) else { return nil }
        let same = settled.filter { label($0.category) == label(success.category) && $0.startedAt <= success.startedAt }
        var failed = 0
        for call in same.dropLast().reversed() {
            guard call.outcome == .failed else { break }
            failed += 1
        }
        guard failed >= 1 else { return nil }
        let noun = failed == 1 ? "call" : "calls"
        return Observation(kind: .recovery, text: "\(failed) \(label(success.category)) \(noun) failed, then a later one succeeded (order only)")
    }

    static func focus(_ moments: [LiveMoment]) -> Observation? {
        let sample = calls(moments).suffix(focusSample)
        guard sample.count >= focusMinimumCalls else { return nil }
        let counts = sample.reduce(into: [String: Int]()) { $0[label($1.category), default: 0] += 1 }
        guard let top = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), top.value * 10 >= sample.count * 6 else { return nil }
        return Observation(kind: .focus, text: "Mostly \(top.key) lately (\(top.value) of the last \(sample.count) calls)")
    }

    static func pace(_ moments: [LiveMoment], now: Date) -> Observation? {
        let recent = calls(moments).filter {
            let age = now.timeIntervalSince($0.startedAt)
            return age >= 0 && age <= paceWindow
        }
        guard !recent.isEmpty else { return nil }
        return Observation(kind: .pace, text: "\(recent.count) \(recent.count == 1 ? "call" : "calls") in the last 5 minutes")
    }

    /// The newest meaningful record is a finished reply and nothing is open.
    static func replied(_ moments: [LiveMoment]) -> Observation? {
        guard !moments.contains(where: \.isOpen),
              let newest = moments.last,
              newest.kind == .reply || (newest.kind == .turnFinished && newest.outcome == .succeeded) else { return nil }
        return Observation(kind: .replied, text: "Last record is a finished reply; nothing newer is recorded")
    }

    static func silence(lastWrittenAt: Date?, lastCheckedAt: Date?, now: Date) -> Observation? {
        guard let lastCheckedAt else {
            return Observation(kind: .silence, text: "Not watched live; this view updates about once a minute")
        }
        guard let lastWrittenAt else { return Observation(kind: .silence, text: "No record read yet") }
        let quiet = now.timeIntervalSince(lastWrittenAt)
        guard quiet >= silenceThreshold else { return nil }
        let checked = max(0, now.timeIntervalSince(lastCheckedAt))
        return Observation(kind: .silence, text: "No new record for \(duration(quiet)) · checked \(duration(checked)) ago")
    }

    /// "45s", "2m 10s", "1h 5m". Negative and non-finite values read as "0s".
    public static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0s" }
        let total = Int(min(seconds, 359_999))
        if total < 60 { return "\(total)s" }
        if total < 3_600 { return total % 60 == 0 ? "\(total / 60)m" : "\(total / 60)m \(total % 60)s" }
        return total % 3_600 < 60 ? "\(total / 3_600)h" : "\(total / 3_600)h \((total % 3_600) / 60)m"
    }
}
