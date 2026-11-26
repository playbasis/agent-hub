import Foundation

/// How much a session read on each model request, and what compactions did to it.
/// A long thread re-reads its whole context on every request, so the size of that
/// context is where most tokens go; this shows it as a curve with its compactions
/// instead of a single "99% re-read" figure. Everything is observed from the
/// session's own records; the one what-if is labelled as an estimate with its
/// assumptions.
public struct ContextPoint: Codable, Equatable, Sendable {
    public var at: Date
    public var tokens: Int
    public init(at: Date, tokens: Int) { self.at = at; self.tokens = tokens }
}

public struct ContextWhatIf: Codable, Equatable, Sendable {
    public var threshold: Int
    public var carried: Int
    public var restarts: Int
    public var estimatedTokensSaved: Int
    /// Of the tokens this session read across all requests.
    public var shareOfRead: Double

    public var assumption: String {
        "Estimate: if each request that would pass \(TokenHistory.compact(threshold)) tokens had instead started a fresh thread carrying \(TokenHistory.compact(carried)) of notes, then grown at the session's own pace. It ignores the cost of re-establishing what was dropped."
    }
}

public struct ContextProfile: Codable, Equatable, Identifiable, Sendable {
    public struct Compaction: Codable, Equatable, Sendable {
        public var at: Date
        /// Median tokens read per request in the requests just before and just after.
        public var before: Int?
        public var after: Int?
    }

    public var sessionID: String
    /// At most 400 points (always the first, last and peak) for drawing.
    public var points: [ContextPoint]
    public var compactions: [Compaction]
    public var requests: Int
    /// Tokens read across every request, as recorded.
    public var totalRead: Int
    public var peak: Int
    public var median: Int
    public var p90: Int
    /// Requests that read more than `ContextForensics.heavyThreshold`.
    public var heavyRequests: Int
    public var readInHeavyRequests: Int
    public var whatIf: ContextWhatIf?
    /// True when only part of the session's record was read (a very large transcript
    /// is read from its end), so the figures cover that part only.
    public var partial = false
    public var id: String { sessionID }
}

public enum ContextForensics {
    public static let heavyThreshold = 400_000
    public static let carriedAfterRestart = 40_000
    public static let maximumPoints = 400
    static let neighbourhood = 8

    /// Nil when there are fewer than ten requests: a curve of a few points says nothing.
    public static func profile(sessionID: String, requests: [ContextPoint], compactions: [Date]) -> ContextProfile? {
        let ordered = requests.filter { $0.tokens > 0 }.sorted { $0.at < $1.at }
        guard ordered.count >= 10 else { return nil }
        let sizes = ordered.map(\.tokens).sorted()
        let heavy = ordered.filter { $0.tokens > heavyThreshold }
        let marks = compactions.sorted().map { at -> ContextProfile.Compaction in
            let before = ordered.filter { $0.at < at }.suffix(neighbourhood).map(\.tokens)
            let after = ordered.filter { $0.at >= at }.prefix(neighbourhood).map(\.tokens)
            return .init(at: at, before: median(before), after: median(after))
        }
        return ContextProfile(sessionID: sessionID, points: downsample(ordered), compactions: marks, requests: ordered.count,
                              totalRead: ordered.reduce(0) { $0 + $1.tokens }, peak: sizes.last ?? 0, median: sizes[sizes.count / 2],
                              p90: sizes[max(0, min(sizes.count - 1, Int((Double(sizes.count) * 0.9).rounded(.up)) - 1))], heavyRequests: heavy.count,
                              readInHeavyRequests: heavy.reduce(0) { $0 + $1.tokens }, whatIf: whatIf(ordered.map(\.tokens)))
    }

    /// Replays the session with a restart whenever its context would pass the threshold.
    static func whatIf(_ sizes: [Int], threshold: Int = heavyThreshold, carried: Int = carriedAfterRestart) -> ContextWhatIf? {
        guard let first = sizes.first, sizes.contains(where: { $0 > threshold }) else { return nil }
        var simulated = first > threshold ? carried : first
        var read = simulated, restarts = first > threshold ? 1 : 0
        for index in sizes.indices.dropFirst() {
            // Growth the session really showed; a compaction's drop is not growth.
            simulated += max(0, sizes[index] - sizes[index - 1])
            // A real compaction that leaves less than the replay carries is followed.
            simulated = min(simulated, sizes[index])
            if simulated > threshold { simulated = carried; restarts += 1 }
            read += min(simulated, sizes[index])
        }
        let total = sizes.reduce(0, +)
        let saved = max(0, total - read)
        return ContextWhatIf(threshold: threshold, carried: carried, restarts: restarts, estimatedTokensSaved: saved, shareOfRead: total > 0 ? Double(saved) / Double(total) : 0)
    }

    static func median(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(); return sorted[sorted.count / 2]
    }

    static func downsample(_ points: [ContextPoint]) -> [ContextPoint] {
        guard points.count > maximumPoints else { return points }
        // One slot is kept for the peak, so the result never exceeds the maximum.
        let slots = maximumPoints - 1
        let step = Double(points.count - 1) / Double(slots - 1)
        var picked = Set((0 ..< slots).map { min(points.count - 1, Int((Double($0) * step).rounded())) })
        if let peak = points.indices.max(by: { points[$0].tokens < points[$1].tokens }) { picked.insert(peak) }
        return picked.sorted().map { points[$0] }
    }
}
