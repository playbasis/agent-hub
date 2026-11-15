import Foundation

/// One arrival range the Hub showed, frozen at the first moment it was shown,
/// and later what actually happened. Comparing the two is how a reader learns
/// how far to trust the next range.
///
/// Stored only on this Mac, outside the `activity/1` contract. It holds times,
/// counts and an opaque session identifier: no titles, paths or prompts.
public struct EstimateForecast: Codable, Equatable, Identifiable, Sendable {
    public enum Basis: String, Codable, Sendable {
        /// Remaining declared steps at the pace of the finished ones; arrives
        /// when the plan's last step is marked done.
        case planPace
        /// How long similar turns took; arrives when the turn finishes.
        case history
    }

    public enum Resolution: String, Codable, Sendable {
        case arrived
        /// The plan changed after the range was shown (steps added or removed),
        /// so the range no longer describes what ran.
        case rerouted
        /// The turn failed or was interrupted, so there was no arrival to compare.
        case endedWithoutArriving
    }

    public var id: String
    public var sessionID: String
    public var provider: String
    public var basis: Basis
    public var madeAt: Date
    public var low: Date
    public var high: Date
    public var samples: Int
    /// Plan size when the range was shown (plan pace only).
    public var steps: Int?
    public var resolution: Resolution?
    public var arrivedAt: Date?

    public enum Result: String, Sendable { case early, inside, late }

    /// How the arrival compared with the range; nil unless it arrived.
    public var result: Result? {
        guard resolution == .arrived, let arrivedAt else { return nil }
        if arrivedAt < low { return .early }
        if arrivedAt > high { return .late }
        return .inside
    }
}

/// Keeps the forecasts honest: a range is recorded once, never revised, and a
/// miss is counted as a miss.
public enum EstimateLedger {
    public static let maximumForecasts = 400
    /// An open forecast not resolved within this long is dropped, not counted:
    /// the page was probably closed before the work ended.
    public static let expireAfter: TimeInterval = 12 * 3_600

    /// The forecasts after seeing `lane` at `now`.
    /// - Parameters:
    ///   - startedAt: when the turn in progress began (`RouteStatus.openTurnStart`).
    ///   - samples: finished-turn durations for this provider and project.
    public static func update(_ forecasts: [EstimateForecast], lane: LiveTailLane, startedAt: Date?,
                              samples: [TimeInterval], now: Date) -> [EstimateForecast] {
        var list = forecasts
        let moments = lane.moments.filter { $0.startedAt <= now.addingTimeInterval(LiveReading.clockSkewTolerance) }

        // Plan pace.
        if let plan = lane.plan, let declaredAt = plan.declaredAt {
            let id = "\(lane.sessionID)|planPace|\(Int(declaredAt.timeIntervalSince1970))"
            if let index = list.firstIndex(where: { $0.id == id }) {
                if list[index].resolution == nil, plan.total != list[index].steps {
                    list[index].resolution = .rerouted
                } else if list[index].resolution == nil, plan.isComplete {
                    if let done = plan.steps.compactMap(\.changedAt).max() {
                        list[index].resolution = .arrived; list[index].arrivedAt = done
                    }
                }
            } else if let range = RouteEstimate.planPace(plan) {
                list.append(EstimateForecast(id: id, sessionID: lane.sessionID, provider: lane.provider.rawValue, basis: .planPace,
                                             madeAt: now, low: range.low, high: range.high, samples: range.samples, steps: plan.total))
            }
        }

        // History: what is shown while a turn runs and no plan paces it.
        let paced = RouteEstimate.planPace(lane.plan) != nil
        if let startedAt, !paced, let range = RouteEstimate.fromHistory(startedAt: startedAt, now: now, samples: samples) {
            let id = "\(lane.sessionID)|history|\(Int(startedAt.timeIntervalSince1970))"
            if !list.contains(where: { $0.id == id }) {
                list.append(EstimateForecast(id: id, sessionID: lane.sessionID, provider: lane.provider.rawValue, basis: .history,
                                             madeAt: now, low: range.low, high: range.high, samples: range.samples))
            }
        }
        // Resolve open history forecasts for this session from the turn's end.
        for index in list.indices where list[index].sessionID == lane.sessionID && list[index].basis == .history && list[index].resolution == nil {
            let began = list[index].id.split(separator: "|").last.flatMap { Double($0) }.map(Date.init(timeIntervalSince1970:))
            guard let began, startedAt != began else { continue }
            // That turn is no longer the open one: find how it ended.
            let end = moments.filter { $0.startedAt >= began.addingTimeInterval(-1) }
                .first { $0.kind == .turnFinished || ($0.kind == .reply && $0.provider == .claude) }
            if let end {
                if end.kind == .turnFinished, end.outcome != .succeeded {
                    list[index].resolution = .endedWithoutArriving
                } else {
                    list[index].resolution = .arrived; list[index].arrivedAt = end.lastActivityAt
                }
            }
        }

        list.removeAll { $0.resolution == nil && now.timeIntervalSince($0.madeAt) > expireAfter }
        if list.count > maximumForecasts {
            // Oldest resolved first; open ones are kept while they can still resolve.
            let victims = list.filter { $0.resolution != nil }.sorted { $0.madeAt < $1.madeAt }.prefix(list.count - maximumForecasts).map(\.id)
            list.removeAll { victims.contains($0.id) }
        }
        return list
    }
}

/// How the ranges shown so far compared with what happened.
public struct EstimateAccuracy: Equatable, Sendable {
    public var basis: EstimateForecast.Basis
    public var compared: Int
    public var inside: Int
    public var early: Int
    public var late: Int
    /// How many were set aside (re-routed, or ended without arriving).
    public var setAside: Int

    /// Fewest comparisons before the record is worth a sentence.
    public static let minimumCompared = 5

    public static func summarize(_ forecasts: [EstimateForecast], basis: EstimateForecast.Basis, provider: AgentName? = nil) -> EstimateAccuracy? {
        let scoped = forecasts.filter { $0.basis == basis && (provider == nil || $0.provider == provider?.rawValue) }
        let results = scoped.compactMap(\.result)
        guard results.count >= minimumCompared else { return nil }
        return EstimateAccuracy(basis: basis, compared: results.count, inside: results.filter { $0 == .inside }.count,
                                early: results.filter { $0 == .early }.count, late: results.filter { $0 == .late }.count,
                                setAside: scoped.filter { $0.resolution == .rerouted || $0.resolution == .endedWithoutArriving }.count)
    }

    /// One plain sentence, with its denominator.
    public var sentence: String {
        let what = basis == .planPace ? "Plan-pace ranges" : "Usual-duration ranges"
        var text = "\(what) held \(inside) of \(compared) times"
        var misses: [String] = []
        if late > 0 { misses.append("\(late) finished later") }
        if early > 0 { misses.append("\(early) earlier") }
        if !misses.isEmpty { text += " (\(misses.joined(separator: ", ")))" }
        if setAside > 0 { text += "; \(setAside) set aside" }
        return text
    }
}
