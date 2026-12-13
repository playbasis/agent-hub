import Foundation

/// User-facing product identity. The repository, bundle identifier, data
/// directory and installed bundle path keep the ClaudeCodexBridge codename so
/// hooks, Keychain identity and saved state survive the rename.
public enum BridgeBrand {
    public static let productName = "Playbasis AI Agent Hub"
    /// Short form for tight spaces: window chrome, the panel and sentences.
    public static let shortName = "Agent Hub"
    public static let company = "Playbasis"
}

public enum CodexModelPresets {
    public static let astra63 = "gpt-6.3-astra"
    public static let astra62 = "gpt-6.2-astra"
    public static let sol62 = "gpt-6.2-sol"
    /// Suggestions, not an entitlement check or an allowlist for manual IDs. Newest first, the order
    /// Codex itself lists them; `CodexModelCatalog` adds whatever else the installed Codex offers.
    public static let recommended = [astra63, sol62, astra62, "gpt-6.1-terra", "gpt-6-luna"]

    /// The GPT generation in an ID such as `gpt-6.3-astra` (6.3) or `gpt-6-luna` (6.0); nil for any other shape.
    public static func generation(of model: String) -> Double? {
        let parts = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "gpt" else { return nil }
        let digits = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(digits.count),
              digits.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let version = Double(parts[1]), version.isFinite, version >= 1 else { return nil }
        return version
    }

    /// Prefer the desktop client for GPT-6 and later when available. An
    /// explicit executable setting still wins, regardless of the model.
    public static func needsDesktopClient(_ model: String) -> Bool {
        (generation(of: model) ?? 0) >= 6
    }
}

/// Gemini text models offered as suggestions, checked against Google's model list
/// (`GET /v1beta/models`) and the official `gemini-api` CLI's catalog on 2026-11-26.
/// Suggestions only: any model ID the key can use may be typed in.
public enum GeminiModelCatalog {
    /// The fastest current Flash model: the default for the coordinator, which makes
    /// many small JSON decisions.
    public static let defaultFlash = "gemini-3.8-flash"
    /// The official CLI's own default model.
    public static let cliDefault = "gemini-4-hydrogen"
    public static let recommended = [defaultFlash, cliDefault, "gemini-4-neon", "gemini-4-argon", "gemini-4-carbon",
                                     "gemini-3.7-flash", "gemini-3.5-flash-lite", "gemini-flash-latest", "gemini-pro-latest"]
}

/// Explicit native metadata only. Do not treat "auto" or an unrecognized tier
/// as evidence of Standard, and do not look at reasoning effort.
public enum CodexReportedSpeed: String, Codable, Sendable {
    case standard, fast, ultrafast

    public var title: String { rawValue.capitalized }

    static func read(_ object: [String: JSONValue]) -> String? {
        normalize(object["service_tier"]?.stringValue) ?? normalize(object["speed"]?.stringValue)
    }

    static func read(_ object: [String: Any]) -> String? {
        normalize(object["service_tier"] as? String) ?? normalize(object["speed"] as? String)
    }

    private static func normalize(_ raw: String?) -> String? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "standard", "default": return standard.rawValue
        case "fast", "priority": return fast.rawValue
        case "ultrafast": return ultrafast.rawValue
        default: return nil
        }
    }
}

/// Plain-language names for provider model identifiers and effort levels.
/// Raw identifiers stay available in tooltips and the inspector.
public enum ModelNaming {
    /// `gpt-6.1-terra` → "GPT-6.1 Terra", `claude-opus-5-5` → "Claude Opus 5.5",
    /// `claude-sonnet-4-5-20250929` → "Claude Sonnet 4.5", `gemini-3.5-flash`
    /// → "Gemini 3.5 Flash". Unknown shapes are title-cased, never dropped.
    public static func display(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return "Unknown model" }
        var parts = raw.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
        // Trailing release dates (20250929) and "latest" are noise to people.
        while let last = parts.last, (last.count == 8 && last.allSatisfy(\.isNumber)) || last == "latest" { parts.removeLast() }
        guard let brand = parts.first else { return raw }

        switch brand {
        case "gpt", "glm":
            let rest = Array(parts.dropFirst())
            guard let version = rest.first, isVersion(version) else { return words(parts, upper: [brand]) }
            return ([brand.uppercased() + "-" + version] + rest.dropFirst().map(word)).joined(separator: " ")
        case "claude", "gemini", "grok", "llama", "mistral", "qwen", "deepseek":
            var output = [word(brand)]
            var index = 1
            var version: [String] = []
            while index < parts.count {
                let part = parts[index]
                if isVersion(part) {
                    version.append(part)
                } else {
                    if !version.isEmpty { output.append(version.joined(separator: ".")); version = [] }
                    output.append(word(part))
                }
                index += 1
            }
            if !version.isEmpty { output.append(version.joined(separator: ".")) }
            return output.joined(separator: " ")
        default:
            // o3, o4-mini and other compact families read best as written.
            if brand.count <= 3, brand.first == "o", brand.dropFirst().allSatisfy(\.isNumber) {
                return ([brand] + parts.dropFirst().map(word)).joined(separator: " ")
            }
            return words(parts, upper: [])
        }
    }

    /// Provider effort identifiers in everyday words.
    public static func effort(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else { return "Default effort" }
        switch raw {
        case "xhigh", "x-high", "extra-high", "extra_high": return "Extra high"
        case "max", "maximum": return "Maximum"
        default: return word(raw.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))
        }
    }

    /// Display name of the subscription people recognise for each provider.
    public static func planOwner(_ agent: AgentName) -> String {
        switch agent {
        case .claude: return "Claude"
        case .codex: return "ChatGPT"
        case .grok: return "Grok"
        case .antigravity: return "Google Antigravity"
        case .none: return "Unknown"
        }
    }

    private static func isVersion(_ part: String) -> Bool {
        guard let first = part.first, first.isNumber else { return false }
        return part.allSatisfy { $0.isNumber || $0 == "." }
    }

    private static func word(_ part: String) -> String {
        guard let first = part.first else { return part }
        if part.allSatisfy({ $0.isNumber || $0 == "." }) { return part }
        return first.uppercased() + part.dropFirst()
    }

    private static func words(_ parts: [String], upper: Set<String>) -> String {
        parts.map { upper.contains($0) ? $0.uppercased() : word($0) }.joined(separator: " ")
    }
}
