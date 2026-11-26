import Foundation

/// How much of a plan's allowance is left, and where an even pace leads, so a
/// goal's remaining forecast can be read beside it. It does not turn a
/// percentage of a plan into tokens: the provider reports the percentage, not
/// the size of the allowance, and a conversion would be invented.
public enum ForecastRunway {
    public struct Reading: Equatable, Sendable {
        public var label: String
        public var leftPercent: Int
        public var resetsIn: TimeInterval?
        /// Used share divided by elapsed share of the window; above 1 is faster than even.
        public var paceRatio: Double?
        /// If the window continues at the pace so far, when the allowance runs out, relative to now.
        public var runsOutIn: TimeInterval?
        public var runsOutBeforeReset: Bool
        /// The reported reset time has already passed, so the figure is from the previous window.
        public var stale = false

        public var sentence: String {
            if stale { return "\(label): the last reading is from before its reset, so what is left now isn't known" }
            var text = "\(label): \(leftPercent)% left"
            if let resetsIn { text += ", resets in \(ResumeBrief.duration(resetsIn))" }
            if runsOutBeforeReset, let runsOutIn { text += ". Estimate: at this pace it runs out in about \(ResumeBrief.duration(runsOutIn)), before the reset" }
            else if let paceRatio, paceRatio > 0, resetsIn != nil { text += ". At this pace it lasts to the reset" }
            return text
        }
    }

    public static let minimumElapsedShare = 0.05

    public static func reading(for window: QuotaWindow, now: Date) -> Reading? {
        guard window.usedRatio.isFinite, (0 ... 1.0001).contains(window.usedRatio) else { return nil }
        let left = Int(((1 - min(1, window.usedRatio)) * 100).rounded())
        if let reset = window.resetAt, reset <= now {
            return Reading(label: window.label, leftPercent: left, resetsIn: nil, paceRatio: nil, runsOutIn: nil, runsOutBeforeReset: false, stale: true)
        }
        let resets = window.resetAt.map { max(0, $0.timeIntervalSince(now)) }
        guard let untilReset = resets, let minutes = window.durationMinutes, minutes > 0 else {
            return Reading(label: window.label, leftPercent: left, resetsIn: resets, paceRatio: nil, runsOutIn: nil, runsOutBeforeReset: false)
        }
        let length = Double(minutes) * 60
        let elapsed = max(60, length - untilReset)
        let expected = min(1, elapsed / length)
        let pace = expected > 0 ? window.usedRatio / expected : nil
        // Out when used reaches 1: elapsed * (1 - used) / used from now. A pace read
        // from the first few minutes of a window says little, so none is projected then.
        let runsOut: TimeInterval? = window.usedRatio > 0.02 && expected >= minimumElapsedShare ? elapsed * (1 - window.usedRatio) / window.usedRatio : nil
        let before = runsOut.map { $0 < untilReset } ?? false
        return Reading(label: window.label, leftPercent: left, resetsIn: resets, paceRatio: pace, runsOutIn: runsOut, runsOutBeforeReset: before)
    }
}
