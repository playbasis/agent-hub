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

    public static func read(url: URL = BridgePaths.applicationSupport.appendingPathComponent("antigravity-quota-observation.json"),
                            now: Date = Date()) -> Self? {
        guard let bytes = ProjectMemoryReviewedChanges.stableBytes(path: url.path, limit: 4_096) else { return nil }
        return decode(bytes, now: now)
    }

    static func decode(_ bytes: Data, now: Date) -> Self? {
        guard let value = try? JSONDecoder().decode(Self.self, from: bytes), value.schema == "antigravity-quota-observation/1",
              let date = value.date, date <= now, (0...100).contains(value.remainingPercent),
              ["weekly", "5-hour"].contains(value.period),
              [value.plan, value.modelGroup, value.resetShown, value.selectedModel, value.selectedEffort].compactMap({ $0 })
                .allSatisfy({ !$0.isEmpty && $0.utf8.count <= 100 && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }),
              value.screenshotSHA256.map({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }) ?? true else { return nil }
        return value
    }
}
