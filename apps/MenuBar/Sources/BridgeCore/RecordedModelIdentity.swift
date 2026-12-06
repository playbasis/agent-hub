import Foundation

/// A display-grouping identity for model IDs already carried by local records.
/// Never use a setting, alias, or name resemblance to supply model evidence.
public enum RecordedModelIdentity {
    /// Fold known Antigravity effort variants into one model row without
    /// changing the source receipt or grouping models across harnesses.
    public static func accountingModel(_ raw: String?, provider: AgentName) -> String? {
        guard let id = trimmed(raw) else { return nil }
        return provider == .antigravity ? (antigravityVariants[id]?.model ?? id) : id
    }

    /// Effort encoded in a documented Antigravity execution model ID.
    /// Unrecognized suffixes and bare IDs are not evidence of effort.
    public static func antigravityEffort(_ raw: String?) -> String? {
        guard let id = trimmed(raw) else { return nil }
        return antigravityVariants[id]?.effort
    }

    private static func trimmed(_ raw: String?) -> String? {
        guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return id
    }

    // Deliberately exact: don't strip suffixes from other models, and don't
    // treat API resource names, rolling aliases or picker labels as IDs.
    private static let antigravityVariants: [String: (model: String, effort: String)] = {
        let models = ["gemini-4-hydrogen", "gemini-4-neon", "gemini-4-carbon", "gemini-4-argon"]
        var variants: [String: (String, String)] = [:]
        for model in models {
            for effort in ["low", "medium", "high"] {
                variants["\(model)-\(effort)"] = (model, effort)
            }
        }
        for model in ["gemini-4-hydrogen", "gemini-4-neon"] {
            variants["\(model)-xhigh"] = (model, "xhigh")
        }
        return variants
    }()
}
