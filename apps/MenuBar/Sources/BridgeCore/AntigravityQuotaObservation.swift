import Darwin
import Foundation

/// A dated operator reading from Antigravity's usage panel. Not a live
/// balance, model identity receipt, estimated tokens or launch eligibility.
public struct AntigravityQuotaObservation: Codable, Equatable, Sendable {
    public let schema: String
    public let observedAt: String
    public let plan: String
    public let modelGroup: String
    public let remainingPercent: Int
    public let period: String
    public let resetShown: String?
    public let selectedModel: String?
    public let selectedEffort: String?
    public let screenshotSHA256: String?

    public var date: Date? { ISO8601.date(observedAt) }

    public enum Freshness: Equatable, Sendable {
        case recorded, stale, expired
    }

    /// A narrow interpretation of a captured reset: an absolute, zoned
    /// timestamp or a compact duration such as "6d 22h". Other display text
    /// remains useful evidence but never drives a countdown.
    public var interpretedReset: Date? {
        guard let date, let resetShown else { return nil }
        if resetShown.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T.*(?:Z|[+-][0-9]{2}:[0-9]{2})$"#, options: .regularExpression) != nil {
            return ISO8601.date(resetShown)
        }
        let units: [(Character, Int)] = [("d", 86_400), ("h", 3_600), ("m", 60), ("s", 1)]
        let tokens = resetShown.split(separator: " ")
        var seconds = 0, previous = -1
        guard !tokens.isEmpty, tokens.count <= units.count else { return nil }
        for token in tokens {
            guard let unit = token.last, let index = units.firstIndex(where: { $0.0 == unit }), index > previous,
                  (1...3).contains(token.dropLast().count), let count = Int(token.dropLast()), count >= 0,
                  token.dropLast().utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            seconds += count * units[index].1
            previous = index
        }
        return date.addingTimeInterval(Double(seconds))
    }

    public func freshness(at now: Date = Date()) -> Freshness {
        guard let date, date <= now else { return .stale }
        if let interpretedReset, now >= interpretedReset { return .expired }
        let periodSeconds: TimeInterval = period == "5-hour" ? 18_000 : 604_800
        return now.timeIntervalSince(date) >= periodSeconds ? .stale : .recorded
    }

    public static func manual(observedAt: Date, plan: String, modelGroup: String, remainingPercent: Int, period: String,
                              resetShown: String? = nil, selectedModel: String? = nil, selectedEffort: String? = nil,
                              now: Date = Date()) throws -> Self {
        guard observedAt.timeIntervalSinceReferenceDate.isFinite, observedAt <= now else {
            throw BridgeError.invalidRequest("Enter when you saw this reading, not a future time.")
        }
        func trimmed(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        let reading = Self(schema: "antigravity-quota-observation/1", observedAt: ISO8601.withoutFractional.string(from: observedAt),
                           plan: trimmed(plan) ?? "", modelGroup: trimmed(modelGroup) ?? "", remainingPercent: remainingPercent, period: period,
                           resetShown: trimmed(resetShown), selectedModel: trimmed(selectedModel), selectedEffort: trimmed(selectedEffort),
                           screenshotSHA256: nil)
        guard reading.isValid(now: now) else {
            throw BridgeError.invalidRequest("Enter a plan, model group and whole percentage (0–100). Keep text fields under 100 bytes.")
        }
        return reading
    }

    public static func read(url: URL = BridgePaths.applicationSupport.appendingPathComponent("antigravity-quota-observation.json"),
                            now: Date = Date()) -> Self? {
        guard url.isFileURL, let parent = realpath(url.deletingLastPathComponent().path, nil) else { return nil }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + url.lastPathComponent
        guard let bytes = ProjectMemoryReviewedChanges.stableBytes(path: path, limit: 4_096) else { return nil }
        return decode(bytes, now: now)
    }

    static func decode(_ bytes: Data, now: Date) -> Self? {
        guard bytes.count <= 4_096, let value = try? JSONDecoder().decode(Self.self, from: bytes), value.isValid(now: now) else { return nil }
        return value
    }

    func isValid(now: Date) -> Bool {
        guard schema == "antigravity-quota-observation/1", let date, date <= now, (0...100).contains(remainingPercent),
              ["weekly", "5-hour"].contains(period) else { return false }
        return [plan, modelGroup, resetShown, selectedModel, selectedEffort].compactMap { $0 }
            .allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 100 &&
                !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) } &&
            (screenshotSHA256.map { $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } } ?? true)
    }
}
