import Foundation

/// What a folder an agent session ran in is, judged only by where it is. A
/// folder that is not a place anyone chose to keep work in (a temporary folder,
/// a one-chat scratch folder, the home folder) is not a project, so the project
/// pages list it apart. Nothing is hidden or dropped: its sessions still count
/// everywhere, and the operator can still open it.
public enum ProjectFolderKind: String, Codable, Equatable, Sendable {
    /// A folder someone chose to work in.
    case project
    /// Codex Desktop's folder for one chat: `~/Documents/Codex/<date>/<name>`.
    case codexChat
    /// `/tmp`, `/private/tmp`, `/private/var/folders/…`.
    case temporary
    /// Claude desktop's scratch workspace for a chat that has no project.
    case claudeScratch
    /// Another app's data folder, such as this app's own Application Support.
    case appData
    /// `~/.codex/worktrees/<id>/<name>`: a checkout Codex made for one task.
    /// One that Git still ties to a repository is filed under that repository;
    /// what reaches the list is a checkout whose folder has since been removed.
    case codexWorktree
    /// `~/.codex/outputs/…`: where Codex keeps what a chat produced.
    case codexOutput
    /// The home folder itself, or the root of the disk.
    case homeOrRoot
    /// The session recorded no folder.
    case noFolder

    /// A folder to list apart from the projects.
    public var isScratch: Bool { self != .project }
}

public enum ProjectFolderClassifier {
    /// `home` is a parameter so tests can describe a Mac without touching one.
    /// `isRepository` says the folder has a Git repository of its own: one
    /// inside a Codex chat folder is then a project the chat made, not the chat.
    public static func classify(_ path: String?, home: String = NSHomeDirectory(), isRepository: Bool = false) -> ProjectFolderKind {
        guard let raw = path, !raw.isEmpty else { return .noFolder }
        let path = ProjectIdentity.normalized(raw), home = ProjectIdentity.normalized(home)
        if path == "/" || path == home { return .homeOrRoot }
        if isTemporary(path) { return .temporary }
        if path.hasPrefix(home + "/Library/Application Support/Claude/scratch-workspaces/") { return .claudeScratch }
        if path == home + "/Library/Application Support/ClaudeCodexBridge" || path.hasPrefix(home + "/Library/Application Support/ClaudeCodexBridge/")
            || path.hasPrefix(home + "/Library/Application Support/Claude/") || path.hasPrefix(home + "/Library/Caches/") { return .appData }
        if path.hasPrefix(home + "/.codex/worktrees/") { return .codexWorktree }
        if path.hasPrefix(home + "/.codex/outputs/") { return .codexOutput }
        if codexChatName(path, home: home) != nil, !isRepository { return .codexChat }
        return .project
    }

    static func isTemporary(_ path: String) -> Bool {
        for root in ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders", "/private/var/folders"] where ProjectIdentity.contains(root, path) { return true }
        return false
    }

    /// `~/Documents/Codex/<date>/<name>[/…]` and `~/Documents/Codex/<date>-<name>[/…]`: the folder Codex Desktop
    /// makes for a chat. Anything beneath it (an `outputs` folder, a repository
    /// the chat made) belongs to that chat's folder unless Git says otherwise.
    /// The chat's own name, or nil when the path is not inside one.
    public static func codexChatName(_ path: String, home: String = NSHomeDirectory()) -> String? {
        let prefix = ProjectIdentity.normalized(home) + "/Documents/Codex/"
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard let first = parts.first, first.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil else { return nil }
        // `2026-12-07/i-w` has the date as its own folder; `2026-10-24-new-realtime-voice-chat` has it as a prefix.
        if first.count == 10 { return parts.count >= 2 ? parts[1] : nil }
        return String(first.dropFirst(11))
    }

    /// The day in a Codex chat folder's name, as `2026-12-07`.
    public static func codexChatDay(_ path: String, home: String = NSHomeDirectory()) -> String? {
        let prefix = ProjectIdentity.normalized(home) + "/Documents/Codex/"
        guard path.hasPrefix(prefix), let first = path.dropFirst(prefix.count).split(separator: "/").first,
              first.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil else { return nil }
        return String(first.prefix(10))
    }

    /// `scratch-2026-12-09-6e5aac` → `2026-12-09`.
    public static func claudeScratchDay(_ path: String) -> String? {
        guard let last = path.split(separator: "/").last(where: { $0.hasPrefix("scratch-") }) else { return nil }
        let day = last.dropFirst("scratch-".count).prefix(10)
        return day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? String(day) : nil
    }
}

/// The repository a Codex thread says it started in, reduced to a shape two
/// spellings of one remote share: no scheme, no credentials, no `.git`, no
/// trailing slash, host in lower case. `https://user:token@GitHub.com/a/b.git`
/// and `git@github.com:a/b` are both `github.com/a/b`.
///
/// The original text is never kept: a remote URL can carry a token.
public enum RepositoryOrigin {
    public static func normalize(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.utf8.count <= 400,
              !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        // Query strings and fragments can contain access material; neither
        // contributes to the identity of the repository.
        if let end = text.firstIndex(where: { $0 == "?" || $0 == "#" }) { text = String(text[..<end]) }
        var host = "", path = ""
        if let scheme = text.range(of: "://") {
            guard ["https", "http", "git", "ssh"].contains(String(text[..<scheme.lowerBound]).lowercased()) else { return nil }
            text = String(text[scheme.upperBound...])
            if let at = text.firstIndex(of: "@"), at < (text.firstIndex(of: "/") ?? text.endIndex) { text = String(text[text.index(after: at)...]) }
            guard let slash = text.firstIndex(of: "/") else { return nil }
            host = String(text[..<slash]); path = String(text[text.index(after: slash)...])
            // `host:port`
            if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        } else if let at = text.firstIndex(of: "@"), let colon = text[at...].firstIndex(of: ":") {
            // scp-style: git@host:owner/name
            host = String(text[text.index(after: at) ..< colon]); path = String(text[text.index(after: colon)...])
        } else {
            return nil
        }
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix(".git") { path.removeLast(4) }
        while path.hasPrefix("/") { path.removeFirst() }
        host = host.lowercased()
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard host.range(of: #"\A[a-z0-9][a-z0-9.-]*\z"#, options: .regularExpression) != nil,
              parts.count >= 2, parts.allSatisfy({ part in
                  part != "." && part != ".." && String(part).range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil
              }) else { return nil }
        return host + "/" + path
    }

    /// The repository's own name: `github.com/a/b` → `b`.
    public static func repositoryName(_ origin: String) -> String { origin.split(separator: "/").last.map(String.init) ?? origin }

    /// The `origin` remote of a repository, read from the text of its Git `config`.
    public static func originURL(inGitConfig config: String) -> String? {
        var inOrigin = false
        for rawLine in config.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inOrigin = line.replacingOccurrences(of: " ", with: "").lowercased() == "[remote\"origin\"]"; continue }
            guard inOrigin, line.hasPrefix("url") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "url" { return parts[1] }
        }
        return nil
    }
}

/// One folder sessions ran in, counted over every session ever saved, not just
/// the recent ones the pages load. Small enough to ride with the activity
/// snapshot, so the project list does not move when the recent window does.
public struct ProjectFolderRecord: Codable, Equatable, Sendable {
    /// The folder as the agent recorded it; nil for sessions with no folder.
    public var path: String?
    public var sessions: Int
    public var lastUpdatedAt: Date
    /// Sessions per provider, by `AgentName.rawValue`.
    public var providers: [String: Int]
    /// Recorded repositories (see `RepositoryOrigin`) → sessions that named each.
    public var origins: [String: Int]
    public init(path: String?, sessions: Int, lastUpdatedAt: Date, providers: [String: Int] = [:], origins: [String: Int] = [:]) {
        self.path = path; self.sessions = sessions; self.lastUpdatedAt = lastUpdatedAt; self.providers = providers; self.origins = origins
    }
}

extension ProjectFolderRecord {
    /// The same summary, taken from sessions in memory: for a snapshot written before the database
    /// reported folders, or by another runtime. It covers only the sessions it is given.
    public static func records(from sessions: [ActivitySession]) -> [ProjectFolderRecord] {
        struct Key: Hashable { var path: String?; var provider: String; var origin: String? }
        var groups: [Key: (count: Int, last: Date)] = [:]
        for session in sessions {
            let path = session.projectPath.flatMap { $0.isEmpty ? nil : $0 }
            let key = Key(path: path, provider: session.provider.rawValue, origin: session.repositoryOrigin)
            let current = groups[key]
            groups[key] = ((current?.count ?? 0) + 1, max(current?.last ?? session.updatedAt, session.updatedAt))
        }
        var byPath: [String?: ProjectFolderRecord] = [:]
        for (key, value) in groups {
            var record = byPath[key.path] ?? ProjectFolderRecord(path: key.path, sessions: 0, lastUpdatedAt: value.last, providers: [:], origins: [:])
            record.sessions += value.count
            record.lastUpdatedAt = max(record.lastUpdatedAt, value.last)
            record.providers[key.provider, default: 0] += value.count
            if let origin = key.origin { record.origins[origin, default: 0] += value.count }
            byPath[key.path] = record
        }
        return byPath.values.sorted { ($0.path ?? "") < ($1.path ?? "") }
    }
}
