import Foundation

/// Renders only a selected decision's explicitly supplied dependency keys.
/// Inputs must already be approved local observations: this is not a source
/// verifier, classifier, authorization, or a mechanism for reading documents.
public enum ProjectMemoryContext {
    public struct Decision: Sendable {
        public let id: String
        public let title: String
        public let scope: String
        public let status: String
        public let owner: String
        public let deadline: String?
        public let nextCheck: String
        public let dependencyKeys: Set<String>
        public init(id: String, title: String, scope: String, status: String, owner: String,
                    deadline: String? = nil, nextCheck: String, dependencyKeys: Set<String>) {
            self.id = id; self.title = title; self.scope = scope; self.status = status
            self.owner = owner; self.deadline = deadline; self.nextCheck = nextCheck
            self.dependencyKeys = dependencyKeys
        }
    }
    public struct Assumption: Sendable {
        public let key: String
        public let value: String
        public let scope: String
        public let effective: String
        public let learned: String
        public let sourcePath: String?
        public init(key: String, value: String, scope: String, effective: String, learned: String, sourcePath: String? = nil) {
            self.key = key; self.value = value; self.scope = scope; self.effective = effective
            self.learned = learned; self.sourcePath = sourcePath
        }
    }
    public struct Issue: Sendable {
        public let decisionID: String
        public let description: String
        public let nextCheck: String
        public init(decisionID: String, description: String, nextCheck: String) {
            self.decisionID = decisionID; self.description = description; self.nextCheck = nextCheck
        }
    }

    /// Omits unrelated dependencies and unsafe references; never reads a file.
    /// Capping text limits accidental disclosure, not a guarantee that an
    /// arbitrary input is safe for external transmission.
    public static func render(decision: Decision, assumptions: [Assumption], issues: [Issue]) -> String {
        func text(_ value: String) -> String {
            TraceRedactor.redact(value.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " "), maximumCharacters: 400)
        }
        var lines = ["Decision: \(text(decision.title))", "Scope: \(text(decision.scope))",
                     "Status: \(text(decision.status))", "Owner: \(text(decision.owner))"]
        if let deadline = decision.deadline { lines.append("Deadline: \(text(deadline))") }
        lines.append("Next check: \(text(decision.nextCheck))")
        let matching = assumptions.filter { decision.dependencyKeys.contains($0.key) }
        let selected = matching.prefix(30)
        if !selected.isEmpty {
            lines.append("Applicable assumptions (effective date; learned date):")
            for item in selected {
                lines.append("- \(text(item.key)): \(text(item.value)) [\(text(item.scope)); effective \(text(item.effective)); learned \(text(item.learned))]")
                if let path = safeEvidencePath(item.sourcePath) { lines.append("  Evidence: \(path)") }
            }
        }
        let absent = decision.dependencyKeys.subtracting(Set(matching.map(\.key))).sorted()
        if !absent.isEmpty { lines.append("Dependencies not supplied: \(absent.prefix(30).map(text).joined(separator: ", "))") }
        if matching.count > selected.count { lines.append("Additional applicable assumptions omitted from this bounded packet.") }
        let selectedIssues = issues.filter { $0.decisionID == decision.id }.prefix(20)
        if !selectedIssues.isEmpty {
            lines.append("Open issues:")
            for item in selectedIssues { lines.append("- \(text(item.description)) · Next: \(text(item.nextCheck))") }
        }
        lines.append("Evidence is local and dated; missing proof is unconfirmed, not a failed check or authorization.")
        return lines.joined(separator: "\n")
    }

    private static func safeEvidencePath(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), path.utf8.count <= 2048,
              !path.contains("\n"), !path.contains("\r"), !path.contains("\0"),
              !path.contains("://"), !path.contains("//"), !path.hasSuffix("/"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        let restricted = [".env", ".ssh", ".aws", ".gnupg", "credentials", "auth.json", "id_rsa", "id_ed25519"]
        guard !path.split(separator: "/").contains(where: { part in
            let value = part.lowercased()
            return restricted.contains(value) || value.hasPrefix(".env.") || value.contains("credentials") || value.hasSuffix(".pem") || value.hasSuffix(".key")
        }) else { return nil }
        return path
    }
}
