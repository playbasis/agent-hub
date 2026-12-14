import Foundation

/// The one list of projects every page shows. Built from what is on this Mac:
/// every folder sessions have run in (over the whole saved history, so it does
/// not move with the recent-sessions window), the operator's profiles and
/// confirmed groups, and Git's own files, through `ProjectIdentity`. Each page
/// used to build its own list from whatever sessions it happened to hold, so
/// the same work appeared under different names and in different orders.
///
/// The catalog only labels and orders. A session keeps its own folder, no total
/// moves, and a folder that is not a project (a temporary folder, one chat's
/// scratch folder, the home folder) is listed apart, not dropped.
public struct ProjectCatalog: Equatable, Sendable {
    /// Where an entry's name came from, for the one line that says why.
    public enum NameSource: String, Equatable, Sendable {
        /// The operator's profile named it.
        case profile
        /// The operator's confirmed group named it.
        case group
        /// All there is is the folder's own name.
        case folder
    }

    /// A folder filed under an entry, with how it came to be there.
    public struct Member: Equatable, Sendable {
        public var path: String?
        public var sessions: Int
        public var link: ProjectLink
    }

    public struct Entry: Equatable, Identifiable, Sendable {
        public var id: String { path }
        /// The key every report uses for this project: what `ProjectIdentity.canonical` returns for its folders.
        public var path: String
        public var name: String
        public var nameSource: NameSource
        /// `.project` for a project; otherwise what kind of folder it is.
        public var kind: ProjectFolderKind
        public var hasProfile: Bool
        public var hasShowcase: Bool
        public var sessions: Int
        public var lastActiveAt: Date?
        public var providers: [AgentName]
        /// The folders filed here, most sessions first (at most `maxMembers`).
        public var members: [Member]
        public var folderCount: Int
        /// False when the folder is gone from this Mac.
        public var folderExists: Bool
        /// A short plain-words note such as "Codex chat · Dec 7", for entries whose name alone does not say what they are.
        public var note: String?
        /// What the evidence suggests this folder belongs to, for the operator to accept. Never applied by itself.
        public var suggestion: ProjectSuggestion?
        public var isScratch: Bool { kind.isScratch }
    }

    public static let maxMembers = 12

    /// Projects: showcase first, then other profiled projects, then the rest by most recent work.
    public var projects: [Entry]
    /// Chats, temporary folders and other places no one chose as a project.
    public var scratch: [Entry]
    public var all: [Entry] { projects + scratch }

    public static let empty = ProjectCatalog(projects: [], scratch: [])

    public func entry(for path: String) -> Entry? { all.first { $0.path == path } }

    /// Display names by project key: what a page labels a project with.
    public var names: [String: String] { Dictionary(all.map { ($0.path, $0.name) }, uniquingKeysWith: { first, _ in first }) }

    // MARK: Building

    /// - Parameters:
    ///   - folders: every folder sessions ran in (`ActivityOverview.projectFolders`).
    ///   - profiles: the operator's project profiles.
    ///   - extra: project folders known from elsewhere (the outcome ledger), listed even with no sessions.
    public static func build(folders: [ProjectFolderRecord], profiles: [ProjectProfile] = [], extra: Set<String> = [],
                             identity: ProjectIdentity = .shared, fileSystem: ProjectFileSystem = LiveProjectFileSystem(),
                             home: String = NSHomeDirectory()) -> ProjectCatalog {
        struct Draft {
            var sessions = 0
            var last: Date?
            var providers: Set<String> = []
            var members: [Member] = []
        }
        var drafts: [String: Draft] = [:]
        let unattributed = ActivityAccountingQuery.unattributedProjectID
        for record in folders {
            let key = identity.canonical(record.path) ?? unattributed
            var draft = drafts[key] ?? Draft()
            draft.sessions += record.sessions
            draft.last = max(draft.last ?? record.lastUpdatedAt, record.lastUpdatedAt)
            draft.providers.formUnion(record.providers.filter { $0.value > 0 }.keys)
            draft.members.append(Member(path: record.path, sessions: record.sessions, link: record.path.map { identity.link(for: $0) } ?? .own))
            drafts[key] = draft
        }
        // A profile's project is a project, seen or not.
        var profileByKey: [String: ProjectProfile] = [:]
        for profile in profiles {
            let key = identity.canonical(profile.project) ?? profile.project
            if profileByKey[key] == nil { profileByKey[key] = profile }
            if drafts[key] == nil { drafts[key] = Draft() }
        }
        // Records written under a folder that has since been regrouped still belong to its project.
        for raw in extra {
            let key = identity.canonical(raw) ?? raw
            if drafts[key] == nil { drafts[key] = Draft() }
        }

        let nameInputs = Set(drafts.keys.filter { $0 != unattributed && !(ProjectFolderClassifier.classify($0, home: home, isRepository: isRepository($0, fileSystem)).isScratch) })
        let folderNames = ProjectNaming.folderLabels(for: nameInputs)

        var projects: [Entry] = [], scratch: [Entry] = []
        for (key, draft) in drafts {
            let profile = profileByKey[key]
            let group = identity.groupName(for: key)
            var kind: ProjectFolderKind = key == unattributed ? .noFolder : ProjectFolderClassifier.classify(key, home: home, isRepository: isRepository(key, fileSystem))
            // Someone who wrote a profile or confirmed a group for a folder has said it is a project.
            if kind.isScratch, profile != nil || group != nil { kind = .project }
            let sorted = draft.members.sorted { $0.sessions != $1.sessions ? $0.sessions > $1.sessions : ($0.path ?? "") < ($1.path ?? "") }
            let source: NameSource = profile != nil ? .profile : (group != nil ? .group : .folder)
            let exists = key == unattributed ? true : fileSystem.exists(key)
            let (fallbackName, note) = kind == .project ? (folderNames[key] ?? ProjectNaming.lastComponent(key), nil) : scratchLabel(key, kind: kind, home: home, exists: exists)
            let entry = Entry(path: key, name: profile?.name ?? group ?? fallbackName, nameSource: source, kind: kind,
                              hasProfile: profile != nil, hasShowcase: profile?.showcase != nil,
                              sessions: draft.sessions, lastActiveAt: draft.last,
                              providers: draft.providers.compactMap { AgentName(rawValue: $0) }.sorted { $0.rawValue < $1.rawValue },
                              members: Array(sorted.prefix(maxMembers)), folderCount: sorted.count,
                              folderExists: exists, note: note, suggestion: nil)
            if kind.isScratch { scratch.append(entry) } else { projects.append(entry) }
        }
        // What the evidence suggests, beside each entry it concerns; a folder inside another is named after it until the operator decides.
        let suggestions = Dictionary(identity.suggestions(for: Set(drafts.keys.filter { $0 != unattributed })).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let titles = Dictionary((projects + scratch).map { ($0.path, $0.name) }, uniquingKeysWith: { first, _ in first })
        func annotate(_ entries: inout [Entry], rename: Bool) {
            for index in entries.indices {
                guard let suggestion = suggestions[entries[index].path] else { continue }
                entries[index].suggestion = suggestion
                if rename, suggestion.reason == .nestedFolder, entries[index].nameSource == .folder, let outer = titles[suggestion.into] {
                    entries[index].name = "\(outer) › \(entries[index].name)"
                }
            }
        }
        // Only a project is renamed after what it sits in; a chat keeps the name it has.
        annotate(&projects, rename: true); annotate(&scratch, rename: false)
        func recent(_ a: Entry, _ b: Entry) -> Bool {
            if a.lastActiveAt != b.lastActiveAt { return (a.lastActiveAt ?? .distantPast) > (b.lastActiveAt ?? .distantPast) }
            if a.sessions != b.sessions { return a.sessions > b.sessions }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        func byName(_ a: Entry, _ b: Entry) -> Bool {
            let order = a.name.localizedCaseInsensitiveCompare(b.name)
            return order == .orderedSame ? a.path < b.path : order == .orderedAscending
        }
        let showcase = projects.filter(\.hasShowcase).sorted(by: byName)
        let profiled = projects.filter { $0.hasProfile && !$0.hasShowcase }.sorted(by: byName)
        let rest = projects.filter { !$0.hasProfile }.sorted(by: recent)
        // The biggest one-off folders first: a busy chat is the likeliest to be real work.
        let apart = scratch.sorted { $0.sessions != $1.sessions ? $0.sessions > $1.sessions : recent($0, $1) }
        return ProjectCatalog(projects: showcase + profiled + rest, scratch: apart)
    }

    private static func isRepository(_ path: String, _ fileSystem: ProjectFileSystem) -> Bool {
        fileSystem.isDirectory(path + "/.git") || fileSystem.exists(path + "/.git")
    }

    /// A name and a note for a folder that is not a project.
    private static func scratchLabel(_ key: String, kind: ProjectFolderKind, home: String, exists: Bool) -> (String, String?) {
        // Folder names carry Gregorian dates, whatever calendar this Mac displays in; and no year is printed.
        let gregorian = Calendar(identifier: .gregorian)
        func day(_ text: String?) -> String? {
            guard let text else { return nil }
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let date = gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
            return date.formatted(Date.FormatStyle(calendar: gregorian).month(.abbreviated).day())
        }
        switch kind {
        case .codexChat:
            let name = ProjectFolderClassifier.codexChatName(key, home: home) ?? ProjectNaming.lastComponent(key)
            return (name, ["Codex chat", day(ProjectFolderClassifier.codexChatDay(key, home: home))].compactMap { $0 }.joined(separator: " · "))
        case .claudeScratch:
            return ("Claude scratch chat", ["No project", day(ProjectFolderClassifier.claudeScratchDay(key))].compactMap { $0 }.joined(separator: " · "))
        case .temporary: return (ProjectNaming.lastComponents(key, 2), "Temporary folder")
        case .appData: return (ProjectNaming.lastComponent(key), "App data folder")
        case .codexWorktree:
            // ~/.codex/worktrees/<id>/<name>
            let parts = key.components(separatedBy: "/.codex/worktrees/").last?.split(separator: "/").map(String.init) ?? []
            let name = parts.count >= 2 ? parts[1] : ProjectNaming.lastComponent(key)
            return (name, "Codex worktree" + (parts.first.map { " \($0)" } ?? "") + (exists ? "" : ", removed"))
        case .codexOutput: return (ProjectNaming.lastComponent(key), "Codex output folder")
        case .homeOrRoot: return ("Home folder", "Sessions started in the home folder, not in a project")
        case .noFolder: return ("No folder recorded", "The agent did not record where it worked")
        case .project: return (ProjectNaming.lastComponent(key), nil)
        }
    }
}

extension ProjectCatalog.Entry {
    /// An entry for a project known only by name, for a list shown before the catalog is built or for a profile it was not built with.
    public static func placeholder(path: String, name: String, profile: Bool = false, showcase: Bool = false) -> ProjectCatalog.Entry {
        ProjectCatalog.Entry(path: path, name: name, nameSource: profile ? .profile : .folder, kind: .project, hasProfile: profile, hasShowcase: showcase, sessions: 0,
                             lastActiveAt: nil, providers: [], members: [], folderCount: 0, folderExists: FileManager.default.fileExists(atPath: path),
                             note: nil, suggestion: nil)
    }
}

public enum ProjectNaming {
    public static func lastComponent(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }

    /// `…/trial4/a2` → `trial4 / a2`.
    public static func lastComponents(_ path: String, _ count: Int) -> String {
        path.split(separator: "/").suffix(count).joined(separator: " / ")
    }

    /// Folder names, with the parent folder added when two projects share one.
    public static func folderLabels(for paths: Set<String>) -> [String: String] {
        let names = Dictionary(grouping: paths) { lastComponent($0) }
        var labels: [String: String] = [:]
        for (name, group) in names {
            for path in group {
                let parent = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
                labels[path] = group.count > 1 ? "\(name) · \(parent)" : name
            }
        }
        return labels
    }
}

extension ProjectCatalog {
    /// The catalog as plain text, for `bridge projects` and for checking the
    /// grouping against a real Mac. With `folders`, each entry lists the folders
    /// filed under it and what tied each one there.
    public func text(now: Date = Date(), folders: Bool = false) -> String {
        func age(_ date: Date?) -> String {
            guard let date else { return "no sessions yet" }
            let days = Int(now.timeIntervalSince(date) / 86_400)
            return days <= 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
        }
        func link(_ value: ProjectLink) -> String {
            switch value {
            case .own: return "its own folder"
            case .gitWorktree: return "Git worktree of the same repository"
            case .claudeWorktree: return "Claude worktree"
            case .confirmed: return "confirmed by you"
            case .profile: return "listed in the profile"
            case .claudeScratchpad: return "Claude scratchpad started in the project"
            case .recordedRepository: return "Codex recorded the same remote repository"
            }
        }
        func lines(_ entries: [Entry]) -> [String] {
            entries.flatMap { entry -> [String] in
                var flags = [entry.hasShowcase ? "showcase" : nil, entry.hasProfile ? "profile" : (entry.nameSource == .group ? "group" : nil),
                             entry.folderExists ? nil : "folder missing", entry.note].compactMap { $0 }
                if entry.providers.count > 1 || entry.providers.first != nil { flags.append(entry.providers.map(\.rawValue).joined(separator: "+")) }
                var out = ["- \(entry.name) — \(entry.sessions) \(entry.sessions == 1 ? "session" : "sessions") · \(age(entry.lastActiveAt)) · \(entry.folderCount) \(entry.folderCount == 1 ? "folder" : "folders")"
                           + (flags.isEmpty ? "" : " · " + flags.joined(separator: " · "))]
                if folders {
                    out.append("    key: \(entry.path)")
                    if let suggestion = entry.suggestion { out.append("    suggested: into \(suggestion.into) (\(suggestion.reason.rawValue)), not applied") }
                    for member in entry.members { out.append("    \(member.sessions) · \(member.path ?? "(no folder)") — \(link(member.link))") }
                    if entry.folderCount > entry.members.count { out.append("    … and \(entry.folderCount - entry.members.count) more folders") }
                }
                return out
            }
        }
        let sessions = all.map(\.sessions).reduce(0, +)
        return (["# Projects (\(projects.count)) — \(sessions) saved sessions in all", ""] + lines(projects)
                + ["", "# Chats and scratch folders (\(scratch.count)) — not projects, listed apart", ""] + lines(scratch)).joined(separator: "\n")
    }
}
