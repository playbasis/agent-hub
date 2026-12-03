import Darwin
import Foundation

/// Reads one explicitly approved local transcript. Mentions are navigation
/// and triage hints only: they cannot become receipts, decisions, or metrics.
public enum ProjectMemoryTranscriptInspection {
    public enum Provider: String, Codable, Sendable { case claude, codex }
    public enum Speaker: String, Codable, Sendable { case user, assistant }
    public enum Hint: String, Codable, Sendable { case proposal, observation, decisionLanguage, quotation, unclassified }
    public enum State: String, Codable, Sendable {
        case caughtUp, moreToRead, awaitingLine, unauthorized, missing, unreadable, changed, wrongSession, sourceTooLarge
    }

    /// A profile entry approves one exact native session, not its folder.
    /// The digest pins the first complete JSON record, excluding the newline.
    public struct Approval: Codable, Equatable, Sendable {
        public let id: String
        public let provider: Provider
        public let sessionID: UUID
        public let path: String
        public let firstRecordDigest: String

        public init(id: String, provider: Provider, sessionID: UUID, path: String, firstRecordDigest: String) {
            self.id = id; self.provider = provider; self.sessionID = sessionID
            self.path = path; self.firstRecordDigest = firstRecordDigest
        }

        var isValid: Bool {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            return id.range(of: #"^[a-z0-9][a-z0-9._-]{0,79}$"#, options: .regularExpression) != nil &&
                path.hasPrefix("/") && path.hasSuffix(".jsonl") && path.utf8.count <= 4_096 &&
                !path.contains("\0") && !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) &&
                Self.isDigest(firstRecordDigest)
        }

        fileprivate static func isDigest(_ value: String) -> Bool {
            value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    /// Local continuation only. Digests of transcripts must not leave this Mac.
    public struct Cursor: Codable, Equatable, Sendable {
        fileprivate let version: Int
        fileprivate let projectID: String
        fileprivate let approval: Approval
        fileprivate let device: Int32
        fileprivate let inode: UInt64
        fileprivate let offset: Int
        fileprivate let nextLine: Int
        fileprivate let prefixDigest: String
    }
    public struct Mention: Codable, Identifiable, Equatable, Sendable {
        public let id: String
        public let speaker: Speaker
        public let hint: Hint
        public let line: Int
        public let byteOffset: Int
        public let recordedAt: Date?
    }
    public struct Reading: Codable, Equatable, Sendable {
        public let state: State
        public let provider: Provider?
        public let nativeSessionID: UUID?
        public let mentions: [Mention]
        /// Complete newline-terminated records skipped for size or syntax.
        public let unreadableRecords: Int
        public let cursor: Cursor?
    }

    private static let maximumFile = 8 * 1_024 * 1_024
    private static let maximumLine = 64 * 1_024
    private static let defaultBatch = 128

    /// Revalidate the approved profile before each call. Read only the one
    /// named file; rehash the bounded old prefix but only parse new records.
    /// A rewrite/replacement requires a fresh approval, not an automatic reset.
    public static func inspect(profile: ProjectProfile, approvalID: String, after: Cursor? = nil) -> Reading {
        func empty(_ state: State) -> Reading {
            Reading(state: state, provider: nil, nativeSessionID: nil, mentions: [], unreadableRecords: 0, cursor: nil)
        }
        guard let projectID = profile.memoryProjectID, !projectID.isEmpty, (try? profile.validate()) != nil,
              let approvals = profile.transcriptApprovals,
              let approval = approvals.first(where: { $0.id == approvalID }) else { return empty(.unauthorized) }
        // Review the unchanged scope before opening, including a decoded cursor.
        if let after, after.version != 1 || after.projectID != projectID || after.approval != approval ||
            after.offset <= 0 || after.offset > maximumFile || after.nextLine < 2 || !Approval.isDigest(after.prefixDigest) {
            return empty(.unauthorized)
        }

        var directory = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { return empty(.unreadable) }
        let parts = approval.path.split(separator: "/").map(String.init)
        for part in parts.dropLast() {
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            let error = errno
            close(directory)
            guard next >= 0 else { return empty(error == ENOENT ? .missing : .unreadable) }
            directory = next
        }
        let descriptor = openat(directory, parts.last!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        let openError = errno
        defer { close(directory) }
        guard descriptor >= 0 else { return empty(openError == ENOENT ? .missing : .unreadable) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_uid == getuid(), before.st_size >= 0 else { return empty(.unreadable) }
        guard before.st_size <= maximumFile else { return empty(.sourceTooLarge) }
        let size = Int(before.st_size)
        var bytes = Data()
        do {
            while bytes.count < size {
                guard let chunk = try handle.read(upToCount: min(size - bytes.count, 64 * 1_024)),
                      !chunk.isEmpty else { return empty(.unreadable) }
                bytes.append(chunk)
            }
        } catch { return empty(.unreadable) }
        var current = stat(), named = stat()
        guard fstat(descriptor, &current) == 0, lstat(approval.path, &named) == 0,
              before.st_dev == named.st_dev, before.st_ino == named.st_ino,
              before.st_size == current.st_size,
              before.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec else { return empty(.unreadable) }

        if let after {
            guard after.device == before.st_dev, after.inode == before.st_ino, after.offset <= size,
                  bytes[after.offset - 1] == 10,
                  TraceCrypto.digest(Data(bytes.prefix(after.offset))) == after.prefixDigest,
                  bytes.prefix(after.offset).reduce(1, { $0 + ($1 == 10 ? 1 : 0) }) == after.nextLine else {
                return empty(.changed)
            }
        }
        guard let firstEnd = bytes.firstIndex(of: 10) else { return empty(.awaitingLine) }
        guard firstEnd > 0, firstEnd <= maximumLine else { return empty(.unreadable) }
        let first = Data(bytes.prefix(firstEnd))
        guard TraceCrypto.digest(first) == approval.firstRecordDigest else { return empty(.changed) }
        guard let header = parse(first), identifies(header, approval: approval, first: true) else {
            return empty(.wrongSession)
        }

        var offset = after?.offset ?? 0
        var line = after?.nextLine ?? 1
        var mentions: [Mention] = []
        var unreadable = 0, processed = 0
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        while processed < defaultBatch, offset < size, let end = bytes[offset...].firstIndex(of: 10) {
            let start = offset
            defer { line += 1; processed += 1 }
            offset = end + 1
            guard end - start <= maximumLine, let row = parse(Data(bytes[start..<end])) else {
                unreadable += 1; continue
            }
            // Abort the batch, never merge cross-thread data, even if an earlier record matched.
            guard identifies(row, approval: approval, first: start == 0) else { return empty(.wrongSession) }
            guard let (speaker, text) = visibleText(row, provider: approval.provider) else { continue }
            let recordedAt = (row["timestamp"] as? String).flatMap { formatter.date(from: $0) ?? plain.date(from: $0) }
            // No payload, digest of message text, tool output or free-text label is emitted.
            let fingerprint = TraceCrypto.digest("project-memory-mention/1\0\(projectID)\0\(approval.id)\0\(approval.provider.rawValue)\0\(approval.sessionID)\0\(approval.firstRecordDigest)\0\(start)")
            mentions.append(Mention(id: fingerprint, speaker: speaker, hint: label(text), line: line,
                                    byteOffset: start, recordedAt: recordedAt))
        }
        let state: State = offset == size ? .caughtUp : (bytes[offset...].contains(10) ? .moreToRead : .awaitingLine)
        let cursor = Cursor(version: 1, projectID: projectID, approval: approval, device: before.st_dev, inode: before.st_ino,
                            offset: offset, nextLine: line, prefixDigest: TraceCrypto.digest(Data(bytes.prefix(offset))))
        return Reading(state: state, provider: approval.provider, nativeSessionID: approval.sessionID,
                       mentions: mentions, unreadableRecords: unreadable, cursor: cursor)
    }

    private static func parse(_ item: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: item)) as? [String: Any]
    }
    private static func identifies(_ item: [String: Any], approval: Approval, first: Bool) -> Bool {
        let payload = item["payload"] as? [String: Any] ?? [:]
        let type = item["type"] as? String
        let identities: [Any?]
        switch approval.provider {
        case .codex:
            if first {
                guard type == "session_meta",
                      (payload["id"] as? String).flatMap(UUID.init(uuidString:)) == approval.sessionID else { return false }
            }
            if !first && type == "session_meta" { return false }
            identities = [item["sessionId"], item["session_id"], payload["sessionId"], payload["session_id"]] +
                (type == "session_meta" ? [payload["id"] as Any?] : [])
        case .claude:
            identities = [item["sessionId"], item["session_id"]]
        }
        let present = identities.compactMap { $0 }
        if first && present.isEmpty { return false }
        return present.allSatisfy { ($0 as? String).flatMap(UUID.init(uuidString:)) == approval.sessionID }
    }

    private static func visibleText(_ item: [String: Any], provider: Provider) -> (Speaker, String)? {
        let message: [String: Any]
        switch provider {
        case .codex:
            guard item["type"] as? String == "response_item", let payload = item["payload"] as? [String: Any],
                  payload["type"] as? String == "message" else { return nil }
            message = payload
        case .claude:
            guard let role = item["type"] as? String, Speaker(rawValue: role) != nil,
                  let child = item["message"] as? [String: Any], child["role"] as? String == role,
                  item["sessionId"] != nil || item["session_id"] != nil,
                  item["isSidechain"] as? Bool != true, item["isMeta"] as? Bool != true else { return nil }
            message = child
        }
        guard let role = message["role"] as? String, let speaker = Speaker(rawValue: role),
              [item, message].allSatisfy(supportedChannel),
              [item, message].allSatisfy({ row in
                  !["isSynthetic", "isMeta", "isCompactSummary"].contains { row[$0] as? Bool == true }
              }) else { return nil }
        let parts: [String]
        if let content = message["content"] as? String { parts = [content] }
        else if let blocks = message["content"] as? [[String: Any]] {
            let supported = provider == .claude ? "text" : (speaker == .user ? "input_text" : "output_text")
            guard !blocks.isEmpty, blocks.allSatisfy({ $0["type"] as? String == supported && $0["text"] is String && supportedChannel($0) }) else {
                return nil
            }
            parts = blocks.compactMap { $0["text"] as? String }
        } else { return nil }
        let joined = parts.joined(separator: " ")
        let start = joined.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let generatedEnvelope = ["<environment_context>", "<subagent_notification>",
                                 "<local-command-stdout>", "<local-command-caveat>", "<command-name>",
                                 "# agents.md instructions"].contains { start.hasPrefix($0) }
        guard !joined.isEmpty, !secretShape(joined), !secretShape(parts.joined()),
              !generatedEnvelope else { return nil }
        return (speaker, joined)
    }

    private static func supportedChannel(_ value: [String: Any]) -> Bool {
        ["phase", "channel"].allSatisfy { key in
            guard let raw = value[key], !(raw is NSNull) else { return true }
            return (raw as? String).map { ["final", "commentary", "final_answer"].contains($0) } ?? false
        }
    }

    static func secretShape(_ text: String) -> Bool {
        text.range(of: #"(?i)bearer\s+\S{6,}|-----BEGIN [^-]{0,32}PRIVATE KEY-----|\b(?:sk-|ghp_|github_pat_|AKIA)[\w-]{8,}|\b(?:api[ _-]?key|password|credential|secret|(?:access|refresh)[ _-]?token)\s*["']?\s*(?:[:=]|%3d)\s*["']?[^\s"']{4,}"#,
                   options: .regularExpression) != nil
    }

    static func label(_ text: String) -> Hint {
        // Cheap, conservative precedence. A quote-like passage can never be
        // presented as a decision suggestion, let alone a confirmed decision.
        if text.range(of: #"(?im)(^\s*>|^\s*```|[“”"]|\b(?:quot(?:e|ed|ing)|said|wrote|according to)\b)"#,
                      options: .regularExpression) != nil { return .quotation }
        if text.range(of: #"(?i)\b(?:suggest|propos(?:e|al|ed)|recommend|should|could|let(?:'|’)s)\b"#,
                      options: .regularExpression) != nil { return .proposal }
        if text.range(of: #"(?i)\b(?:observed|reported|recorded|measured|saw)\b"#,
                      options: .regularExpression) != nil { return .observation }
        if text.range(of: #"(?i)\b(?:decided|approved|selected|chose)\b"#,
                      options: .regularExpression) != nil { return .decisionLanguage }
        return .unclassified
    }
}
