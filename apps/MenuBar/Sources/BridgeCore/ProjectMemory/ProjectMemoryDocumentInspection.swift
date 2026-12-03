import Foundation

/// Local inspection of approved Markdown or plain-text references. It
/// emits navigation locators and a fixed advisory vocabulary, never text,
/// embeddings, acceptance, metrics or changes to the register.
public enum ProjectMemoryDocumentInspection {
    public typealias Hint = ProjectMemoryTranscriptInspection.Hint
    public enum ReportedSpeaker: String, Codable, Sendable { case author, operatorNote, reviewer, assistant }
    public enum State: String, Codable, Sendable { case allRead, moreToRead, unauthorized, unavailable, outsideDocument }

    public struct Approval: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let decisionKey: String
        public let path: String
        public let sha256: String
        public let firstLine: Int
        public let lastLine: Int
        /// Explicitly recorded attribution, not authenticated identity.
        public let reportedSpeaker: ReportedSpeaker?
        public var displayName: String { id.hasPrefix("decision-reference:") ? "Decision reference" : id }
    }
    public struct Cursor: Codable, Equatable, Sendable {
        fileprivate let projectID: String
        fileprivate let approved: Approval
        fileprivate let nextLine: Int
    }
    public struct Mention: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let hint: Hint
        public let line: Int
        /// Zero-based byte number in the exact pinned source.
        public let byteOffset: Int
        public let reportedSpeaker: ReportedSpeaker?
    }
    public struct Reading: Codable, Equatable, Sendable {
        public let state: State
        public let mentions: [Mention]
        /// The reviewed page's inclusive source range, not a hint count.
        public let firstInspectedLine: Int?
        public let lastInspectedLine: Int?
        public let cursor: Cursor?
    }
    private static let pageSize = 24
    private static let lineLimit = 20_000
    private static let rangeLimit = 256
    private static let maximumLineBytes = 8_192

    static func valid(_ approvals: [Approval], profile: ProjectProfile) -> Bool {
        guard approvals.count <= 12, Set(approvals.map(\.id)).count == approvals.count else { return false }
        if approvals.isEmpty { return true }
        guard let project = profile.memoryProjectID, validID(project) else { return false }
        let byPath = Dictionary(grouping: approvals, by: \.path)
        guard byPath.values.allSatisfy({ Set($0.map(\.sha256)).count == 1 }) else { return false }
        return approvals.allSatisfy { source in
            validID(source.id) && validID(source.decisionKey) && validSource(source) &&
            (profile.memoryDecisions ?? []).filter { $0.decisionKey == source.decisionKey }.count == 1
        }
    }

    /// This selection performs no I/O. A preexisting decision reference
    /// authorizes the configured line only, not its surrounding excerpt.
    public static func approvals(for decisionKey: String, profile: ProjectProfile) -> [Approval] {
        let items = profile.memoryDecisions ?? []
        guard let projectID = profile.memoryProjectID, validID(projectID), validID(decisionKey),
              let selected = items.first(where: { $0.decisionKey == decisionKey }),
              items.filter({ $0.decisionKey == decisionKey }).count == 1,
              valid(profile.documentApprovals ?? [], profile: profile) else { return [] }
        let explicit = profile.documentApprovals ?? []
        func agreesWithExistingPins(_ source: Approval) -> Bool {
            let decisionPins = items.compactMap { item -> String? in
                guard item.source?.path == source.path, let key = item.decisionKey,
                      item.freshnessBinding?.decisionKey == key, item.freshnessBinding?.projectID == projectID else { return nil }
                return item.sourceDigest
            }
            return (decisionPins + explicit.filter { $0.path == source.path }.map(\.sha256)).allSatisfy { $0 == source.sha256 }
        }
        var approved = explicit.filter { $0.decisionKey == decisionKey && agreesWithExistingPins($0) }
        let ambiguousDeliverable = ["searchDemo", "practiceIndependent"].contains(selected.kind) && items.filter { $0.kind == selected.kind }.count > 1
        if !ambiguousDeliverable, let binding = selected.freshnessBinding,
           binding.projectID == projectID, binding.decisionKey == decisionKey,
           let source = selected.source, let line = source.line, let digest = selected.sourceDigest {
            let reference = Approval(id: "decision-reference:" + decisionKey, decisionKey: decisionKey,
                path: source.path, sha256: digest, firstLine: line, lastLine: line, reportedSpeaker: nil)
            if validSource(reference), agreesWithExistingPins(reference) { approved.insert(reference, at: 0) }
        }
        return approved
    }

    /// Pages through the approved line interval in the immutable snapshot.
    /// Earlier lines are visited only for lexical structure (e.g., the
    /// opening of a fence). They are not candidates on a subsequent page.
    public static func inspect(profile: ProjectProfile, decisionKey: String, approvalID: String, after: Cursor? = nil) -> Reading {
        func reject(_ state: State) -> Reading {
            .init(state: state, mentions: [], firstInspectedLine: nil, lastInspectedLine: nil, cursor: nil)
        }
        guard let projectID = profile.memoryProjectID, (try? profile.validate()) != nil,
              let source = approvals(for: decisionKey, profile: profile).first(where: { $0.id == approvalID }) else {
            return reject(.unauthorized)
        }
        if let after {
            guard after.projectID == projectID, after.approved == source,
                  after.nextLine > source.firstLine, after.nextLine <= source.lastLine,
                  (after.nextLine - source.firstLine) % pageSize == 0 else { return reject(.unauthorized) }
        }
        guard let bytes = ProjectMemoryReviewedChanges.pinnedBytes(path: source.path, expected: source.sha256),
              !bytes.contains(0), String(data: bytes, encoding: .utf8) != nil else { return reject(.unavailable) }
        let first = after?.nextLine ?? source.firstLine
        let last = min(first + pageSize - 1, source.lastLine)
        // Count the final unterminated line without inventing an empty line
        // after a trailing LF. No approved interval is silently truncated.
        let count = bytes.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (bytes.last == 10 ? 0 : 1)
        guard source.lastLine <= count else { return reject(.outsideDocument) }
        var offset = bytes.startIndex, line = 1, context = Structure()
        var mentions: [Mention] = []
        while offset < bytes.endIndex, line <= last {
            guard !Task.isCancelled else { return reject(.unavailable) }
            let lf = bytes[offset...].firstIndex(of: 10) ?? bytes.endIndex
            let raw = String(decoding: bytes[offset..<lf], as: UTF8.self)
            let content = line == 1 && raw.hasPrefix("\u{feff}") ? String(raw.dropFirst()) : raw
            let structure = context.consume(content, line: line)
            if line >= first, lf - offset <= maximumLineBytes, structure != .ignored,
               !ProjectMemoryTranscriptInspection.secretShape(content), let prose = safeProse(content) {
                let hint: Hint = structure == .quotation ? .quotation : wordingHint(prose)
                if hint != .unclassified {
                    let id = TraceCrypto.digest("document-mention/1\0\(projectID)\0\(decisionKey)\0\(source.id)\0\(source.sha256)\0\(offset)")
                    mentions.append(.init(id: id, hint: hint, line: line, byteOffset: offset, reportedSpeaker: source.reportedSpeaker))
                }
            }
            line += 1
            offset = min(lf + 1, bytes.endIndex)
        }
        let more = last < source.lastLine
        return Reading(state: more ? .moreToRead : .allRead, mentions: mentions, firstInspectedLine: first, lastInspectedLine: last,
                       cursor: more ? .init(projectID: projectID, approved: source, nextLine: last + 1) : nil)
    }

    /// A reveal is a fresh scope and immutable-byte check, never authority.
    public static func revealPath(profile: ProjectProfile, decisionKey: String, approval: Approval) -> String? {
        guard (try? profile.validate()) != nil, approvals(for: decisionKey, profile: profile).contains(approval),
              ProjectMemoryReviewedChanges.pinnedBytes(path: approval.path, expected: approval.sha256) != nil else { return nil }
        return approval.path
    }

    private static func validSource(_ source: Approval) -> Bool {
        let kind = (source.path as NSString).pathExtension.lowercased()
        return ["md", "markdown", "txt"].contains(kind) && ProjectMemoryReviewedChanges.safePath(source.path) &&
            source.sha256.utf8.count == 64 && source.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            (1...lineLimit).contains(source.firstLine) && (source.firstLine...lineLimit).contains(source.lastLine) &&
            source.lastLine - source.firstLine < rangeLimit
    }
    private static func validID(_ text: String) -> Bool {
        (1...120).contains(text.utf8.count) && text.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }
    }

    private static func safeProse(_ text: String) -> String? {
        // Mask visible link labels/destinations and code before a vocabulary
        // search. Ambiguous Markdown delimiters fail closed for this line.
        if text.range(of: #"^\s*\[[^\]]+\]:"#, options: .regularExpression) != nil { return nil }
        let plain = text
            .replacingOccurrences(of: #"\x60+[^\x60\r\n]*\x60+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"!?(?:\[[^\]\r\n]*\])\s*(?:\([^()\r\n]*\)|\[[^\]\r\n]*\])"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b[a-z][a-z0-9+.-]{1,31}://[^\s<>]+"#, with: " ", options: .regularExpression)
        guard !plain.contains("`"),
              plain.range(of: #"\]\s*[(\[]|<[!/]*[A-Za-z][^>]*>"#, options: .regularExpression) == nil,
              !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return plain
    }

    private static func wordingHint(_ prose: String) -> Hint {
        let general = ProjectMemoryTranscriptInspection.label(prose)
        guard general == .unclassified else { return general }
        if prose.range(of: #"(?i)^\s*(?:(?:#{1,6}|[-+*]|[0-9]{1,8}[.)])\s+)*decision\s*:"#, options: .regularExpression) != nil {
            return .decisionLanguage
        }
        return .unclassified
    }

    private struct Structure {
        enum Line { case ignored, quotation, prose }
        var fence: (marker: Character, count: Int)?
        var comment = false, frontMatter = false, privateKey = false, quoted = false
        var htmlBlockEnd: String?

        mutating func consume(_ text: String, line: Int) -> Line {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if frontMatter {
                if trimmed == "---" || trimmed == "..." { frontMatter = false }
                return .ignored
            }
            if line == 1, trimmed == "---" { frontMatter = true; return .ignored }
            let lower = trimmed.lowercased()
            if let end = htmlBlockEnd {
                if lower.contains(end) { htmlBlockEnd = nil }
                return .ignored
            }
            if let active = fence {
                if trimmed.count >= active.count && trimmed.allSatisfy({ $0 == active.marker }) { fence = nil }
                return .ignored
            }
            if privateKey {
                if trimmed.uppercased().hasPrefix("-----END ") { privateKey = false }
                return .ignored
            }
            if trimmed.contains("-----BEGIN "), trimmed.contains("PRIVATE KEY-----") {
                privateKey = !trimmed.contains("-----END ")
                return .ignored
            }
            if comment || trimmed.contains("<!--") {
                var rest = trimmed[...]
                while true {
                    if comment {
                        guard let close = rest.range(of: "-->") else { break }
                        comment = false; rest = rest[close.upperBound...]
                    } else {
                        guard let open = rest.range(of: "<!--") else { break }
                        comment = true; rest = rest[open.upperBound...]
                    }
                }
                return .ignored
            }
            if trimmed.isEmpty { quoted = false; return .ignored }
            for tag in ["script", "pre", "code", "style", "textarea", "details"] {
                let starts = ["<\(tag)>", "<\(tag) ", "<\(tag)\t"].contains { lower.hasPrefix($0) }
                if starts {
                    let end = "</\(tag)>"
                    if !lower.contains(end) { htmlBlockEnd = end }
                    return .ignored
                }
            }
            // A fence can also be the first content of a list item.
            var structural = trimmed[...]
            while let marker = structural.range(of: #"^(?:[-+*]|[0-9]{1,8}[.)])\s+"#, options: .regularExpression) {
                structural = structural[marker.upperBound...]
            }
            if let marker = structural.first, marker == "`" || marker == "~" {
                let count = structural.prefix { $0 == marker }.count
                if count >= 3 { fence = (marker, count); return .ignored }
            }
            if text.hasPrefix("    ") || text.hasPrefix("\t") { return .ignored }
            if trimmed.hasPrefix(">") { quoted = true }
            // Markdown can continue a quote on an unprefixed adjacent line.
            // Treat ambiguous continuations as quotes until a blank boundary.
            return quoted ? .quotation : .prose
        }
    }
}
