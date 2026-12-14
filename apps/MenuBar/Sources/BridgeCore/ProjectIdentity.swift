import Foundation

/// How a folder was tied to the project it is shown under.
public enum ProjectLink: String, Codable, Equatable, Sendable {
    /// The folder itself; nothing else is known to share its project.
    case own
    /// Git says it is the same repository as the main checkout: a worktree of it
    /// (same common directory) or a folder inside it.
    case gitWorktree
    /// Claude Code's own convention: `<project>/.claude/worktrees/<name>`.
    case claudeWorktree
    /// The operator confirmed it belongs to a named project.
    case confirmed
    /// The operator's own profile names the folder as part of the project.
    case profile
    /// Claude Code's scratchpad for a session started inside the project:
    /// `<tmp>/claude-<uid>/<encoded project folder>/<session>/scratchpad`.
    case claudeScratchpad
    /// Codex recorded every thread in the folder as started in one remote
    /// repository, and the project's main checkout has that same remote. Only
    /// for a folder Git no longer vouches for: one that was removed, or is not
    /// in a repository.
    case recordedRepository
}

/// A grouping the operator confirmed, for things no file proves: related
/// repositories, independent clones, folders that aren't under Git.
public struct ConfirmedProjectGroup: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    /// The path every member is shown under.
    public var primary: String
    /// Folders in the group; each also covers the folders beneath it.
    public var members: [String]
    public var id: String { primary }
    public init(name: String, primary: String, members: [String]) { self.name = name; self.primary = primary; self.members = members }
}

/// A grouping the evidence suggests but does not prove. Shown for the operator
/// to confirm; never applied on its own.
public struct ProjectSuggestion: Codable, Equatable, Identifiable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// A removed Codex worktree whose folder name matches one known project.
        case removedWorktreeName
        /// A folder inside another project's folder that isn't under Git.
        case nestedFolder
        /// Another live checkout of the same remote. Git's files prove the same repository, but a clone made to
        /// review or try something is not necessarily the same project, so it is offered, never applied.
        case sameRepository
    }
    public var path: String
    public var into: String
    public var reason: Reason
    public var id: String { path }
}

/// Reads just enough of the file system to find which project a folder
/// belongs to. A seam so tests can describe a Mac without touching one.
public protocol ProjectFileSystem: Sendable {
    func exists(_ path: String) -> Bool
    func isDirectory(_ path: String) -> Bool
    /// The first few kilobytes of a small regular file, or nil.
    func readSmall(_ path: String) -> String?
    /// The names directly inside a folder; empty when it is gone or unreadable.
    func children(_ path: String) -> [String]
}

extension ProjectFileSystem {
    public func children(_ path: String) -> [String] { [] }
}

public struct LiveProjectFileSystem: ProjectFileSystem {
    public init() {}
    public func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    public func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    public func readSmall(_ path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 4_096,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    public func children(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
    }
}

/// A project as an operator's own profile declares it: its folder and the
/// folders the profile lists as carrying its work (worktrees, historical
/// checkouts). Written by the operator, so it groups like a confirmed group.
public struct ProjectDeclaration: Equatable, Sendable {
    public var name: String
    public var project: String
    public var folders: [String]
    public init(name: String, project: String, folders: [String] = []) { self.name = name; self.project = project; self.folders = folders }
}

/// Which project a saved folder belongs to, so one project that Claude Code and
/// Codex touched through five checkouts and a dozen worktrees is one project in
/// every report, with every total unchanged. Grouping only changes the label a
/// session is filed under: each session keeps its own folder, and no record is
/// merged, copied or dropped.
///
/// Only proof groups on its own: the same Git common directory, or Claude
/// Code's `.claude/worktrees` layout. Everything else is either a suggestion
/// for the operator to confirm or stays as it is.
public final class ProjectIdentity: @unchecked Sendable {
    public static let didChange = Notification.Name("ProjectIdentityDidChange")

    /// Pages react to this by changing their own state, so it always arrives on the main thread,
    /// even when the change was found by a background read.
    private static func announceChange() {
        if Thread.isMainThread { NotificationCenter.default.post(name: didChange, object: nil) }
        else { DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) } }
    }

    /// Previews use an in-memory set unless BRIDGE_PROJECT_GROUPS names a file.
    public static let shared: ProjectIdentity = {
        let environment = TestIsolation.storageEnvironment()
        if environment["BRIDGE_UI_PREVIEW"] == "1" {
            return ProjectIdentity(groupsURL: environment["BRIDGE_PROJECT_GROUPS"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil },
                                   fileSystem: LiveProjectFileSystem(), declarations: { ProjectIdentity.declarationsFromProfiles() })
        }
        // A test run never reads the profiles of whoever runs it.
        let underTest = TestIsolation.isRunning
        return ProjectIdentity(groupsURL: BridgePaths.applicationSupport.appendingPathComponent("project-groups.json"), fileSystem: LiveProjectFileSystem(),
                               declarations: { underTest ? [] : ProjectIdentity.declarationsFromProfiles() })
    }()

    /// What the operator's profile files declare. Read off the hot path:
    /// `reloadDeclarations()` calls it, never `canonical`.
    public static func declarationsFromProfiles() -> [ProjectDeclaration] {
        ProjectProfileStore.load().profiles.values.map { profile in
            var folders = (profile.worktrees ?? []).map(\.path) + (profile.historyAliases ?? []).map(\.path)
            // A profile's key is symlink-resolved; sessions record the path as the agent saw it. Cover both.
            folders += folders.map { ProjectProfileStore.canonical($0) }
            return ProjectDeclaration(name: profile.name, project: profile.project, folders: Array(Set(folders)).sorted())
        }.sorted { $0.project < $1.project }
    }

    private struct Stored: Codable { var version = 1; var groups: [ConfirmedProjectGroup] }

    private let fileSystem: ProjectFileSystem
    private let groupsURL: URL?
    private let home: String
    private let lock = NSLock()
    private var groups: [ConfirmedProjectGroup] = []
    private var loaded = false
    private var cache: [String: (path: String, link: ProjectLink)] = [:]
    private var changes = 0
    private let declarationSource: @Sendable () -> [ProjectDeclaration]
    private var declarations: [ProjectDeclaration] = []
    /// Claude scratchpad owner folders by encoded name (nil: not decodable), so each is decoded once.
    private var scratchOwners: [String: String?] = [:]
    /// Folder → the one remote repository Codex recorded for it, when its threads agree.
    private var folderOrigins: [String: String] = [:]
    /// Folders sessions ran in; the places a project's repository can be looked for.
    private var observedFolders: Set<String> = []
    /// Remote repository → the main checkout that has it, when exactly one does. Built on demand.
    private var originProjects: [String: String]?

    /// Bumps whenever the confirmed groups change, so cached reports know to rebuild.
    public var revision: Int { lock.lock(); defer { lock.unlock() }; return changes }

    /// `declarations` is how profiles reach this type; the default declares nothing, so a test never reads a real Mac's profiles.
    public init(groupsURL: URL?, fileSystem: ProjectFileSystem, home: String = NSHomeDirectory(), groups: [ConfirmedProjectGroup] = [],
                declarations: @escaping @Sendable () -> [ProjectDeclaration] = { [] }) {
        self.groupsURL = groupsURL; self.fileSystem = fileSystem; self.home = home
        self.groups = groups; self.loaded = !groups.isEmpty
        self.declarationSource = declarations
    }

    // MARK: Resolving

    /// The project folder a saved folder is filed under; the folder itself when
    /// nothing ties it to another. Nil stays nil: unattributed work stays so.
    public func canonical(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return resolve(path).path
    }

    public func link(for path: String) -> ProjectLink { resolve(path).link }

    public var confirmedGroups: [ConfirmedProjectGroup] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return groups
    }

    private func resolve(_ raw: String) -> (path: String, link: ProjectLink) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        if let hit = cache[raw] { return hit }
        let result = compute(raw)
        cache[raw] = result
        return result
    }

    /// Order matters. Claude's own folder conventions and Git's own files say
    /// what a folder is; the operator's confirmed groups and profiles then
    /// decide where it is filed; what Codex recorded only fills in for a folder
    /// Git can no longer vouch for.
    private func compute(_ raw: String) -> (path: String, link: ProjectLink) {
        let path = Self.normalized(raw)
        var folder = path
        var link = ProjectLink.own
        if let owner = scratchpadOwner(path) {
            // The project the session was started in, which may itself be a worktree.
            link = .claudeScratchpad
            folder = Self.claudeWorktreeProject(owner) ?? gitMainCheckout(owner) ?? owner
        } else if let project = Self.claudeWorktreeProject(path) {
            folder = project; link = .claudeWorktree
        } else if let main = gitMainCheckout(path), main != path {
            folder = main; link = .gitWorktree
        }
        if let group = groups.first(where: { group in group.members.contains { Self.contains($0, folder) || Self.contains($0, path) } }) {
            return (group.primary, .confirmed)
        }
        if let declared = declaredProject(folder: folder, path: path), declared != folder {
            return (declared, .profile)
        }
        if link == .own, let project = recordedRepositoryProject(path), project != path {
            return (project, .recordedRepository)
        }
        return (folder, link)
    }

    // MARK: Profiles

    /// The project a profile files this folder under: the longest listed folder
    /// that is the folder or contains it. Two profiles claiming it equally
    /// is a conflict, which files it nowhere.
    private func declaredProject(folder: String, path: String) -> String? {
        var best: (length: Int, targets: Set<String>) = (0, [])
        for declaration in declarations {
            let target = gitMainCheckout(declaration.project) ?? declaration.project
            for member in declaration.folders where Self.contains(member, folder) || Self.contains(member, path) {
                if member.count > best.length { best = (member.count, [target]) }
                else if member.count == best.length { best.targets.insert(target) }
            }
        }
        return best.targets.count == 1 ? best.targets.first : nil
    }

    /// Re-reads the operator's profiles. True when what they declare changed,
    /// so cached reports know to rebuild.
    @discardableResult
    public func reloadDeclarations() -> Bool {
        let next = Self.usable(declarationSource(), home: home)
        lock.lock()
        loadIfNeeded()
        guard next != declarations else { lock.unlock(); return false }
        declarations = next; cache.removeAll(); originProjects = nil; changes += 1
        lock.unlock()
        Self.announceChange()
        return true
    }

    public var declaredProjects: [ProjectDeclaration] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return declarations
    }

    /// The name the operator gave a project: its profile's name, else its
    /// confirmed group's. Nil when it has neither, and the folder's name is all there is.
    public func declaredName(for project: String) -> String? {
        let declared = declaredProjects
        if let match = declared.first(where: { canonical($0.project) == project }) { return match.name }
        return groupName(for: project)
    }

    // MARK: Claude's scratchpad

    /// `/private/tmp/claude-501/-Users-me-app/<session id>/scratchpad/…` → `-Users-me-app`.
    static func claudeScratchpadEncodedOwner(_ path: String) -> String? {
        guard let range = path.range(of: #"^(?:/private)?(?:/tmp|/var/folders/[^/]+/[^/]+/T)/claude-[0-9]+/(-[^/]+)/[0-9A-Fa-f]{8}-[0-9A-Fa-f-]{27}/scratchpad(?:/|$)"#, options: .regularExpression) else { return nil }
        let parts = path[range].split(separator: "/")
        return parts.first { $0.hasPrefix("-") }.map(String.init)
    }

    /// How Claude Code spells a folder in a folder name: every character that
    /// is not a letter or digit becomes `-` (JavaScript counts an emoji as two).
    static func claudeEncoded(_ name: String) -> String {
        var out = ""
        for scalar in name.unicodeScalars {
            let letter = scalar.value < 128 && (CharacterSet.alphanumerics.contains(scalar))
            out += letter ? String(scalar) : (scalar.value > 0xFFFF ? "--" : "-")
        }
        return out
    }

    /// The folder a scratchpad belongs to. Decoded by looking at the disk, not
    /// by guessing which dashes were slashes: the answer is the one existing
    /// folder whose path spells to the encoded name, or nothing.
    private func scratchpadOwner(_ path: String) -> String? {
        guard let encoded = Self.claudeScratchpadEncodedOwner(path) else { return nil }
        if let known = scratchOwners[encoded] { return known }
        var found: [String] = []
        decode(directory: "/", rest: Substring(encoded.dropFirst()), depth: 0, into: &found)
        let normalizedHome = Self.normalized(home)
        let owner = found.count == 1 && found[0] != normalizedHome && found[0] != "/" && !Self.isTemporary(found[0]) ? found[0] : nil
        scratchOwners[encoded] = .some(owner)
        return owner
    }

    private static func isTemporary(_ path: String) -> Bool { ProjectFolderClassifier.isTemporary(path) }

    private func decode(directory: String, rest: Substring, depth: Int, into found: inout [String]) {
        guard depth < 32, found.count < 2 else { return }
        for name in fileSystem.children(directory) {
            let encoded = Self.claudeEncoded(name)
            guard !encoded.isEmpty else { continue }
            let child = (directory == "/" ? "" : directory) + "/" + name
            if rest == encoded { if fileSystem.isDirectory(child) { found.append(child) } }
            else if rest.hasPrefix(encoded + "-"), fileSystem.isDirectory(child) {
                decode(directory: child, rest: rest.dropFirst(encoded.count + 1), depth: depth + 1, into: &found)
            }
        }
    }

    // MARK: Recorded repositories

    /// What Codex recorded: for each folder, the remote repository its threads
    /// started in. Folders whose threads disagree record nothing, and a few
    /// stray threads cannot move a folder: nine in ten must agree.
    public func observe(folders records: [ProjectFolderRecord]) {
        var origins: [String: [String: Int]] = [:]
        var seen = Set<String>()
        for record in records {
            guard let path = record.path else { continue }
            seen.insert(Self.normalized(path))
            for (origin, count) in record.origins { origins[Self.normalized(path), default: [:]][origin, default: 0] += count }
        }
        var chosen: [String: String] = [:]
        for (folder, counts) in origins {
            let total = counts.values.reduce(0, +)
            if let top = counts.max(by: { $0.value < $1.value }), total > 0, Double(top.value) / Double(total) >= 0.9 { chosen[folder] = top.key }
        }
        lock.lock()
        loadIfNeeded()
        guard chosen != folderOrigins || seen != observedFolders else { lock.unlock(); return }
        folderOrigins = chosen; observedFolders = seen; originProjects = nil; cache.removeAll(); changes += 1
        lock.unlock()
        Self.announceChange()
    }

    /// The project whose main checkout has the remote this folder's threads
    /// recorded, for a folder that is in no repository Git can show.
    private func recordedRepositoryProject(_ path: String) -> String? {
        guard let origin = folderOrigins[path], gitMainCheckout(path) == nil else { return nil }
        if originProjects == nil { originProjects = buildOriginProjects() }
        return originProjects?[origin]
    }

    /// Remote → the single main checkout that has it. Looked for in the
    /// folders profiles, groups and sessions already name; the disk is never scanned.
    private func buildOriginProjects() -> [String: String] {
        var roots = Set(declarations.map(\.project)).union(groups.map(\.primary)).union(observedFolders)
        roots = Set(roots.compactMap { gitMainCheckout($0) })
        var byOrigin: [String: Set<String>] = [:]
        for root in roots {
            guard let config = fileSystem.readSmall(root + "/.git/config"), let url = RepositoryOrigin.originURL(inGitConfig: config),
                  let origin = RepositoryOrigin.normalize(url) else { continue }
            byOrigin[origin, default: []].insert(root)
        }
        return byOrigin.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    /// `<project>/.claude/worktrees/<name>[/…]` → `<project>`.
    static func claudeWorktreeProject(_ path: String) -> String? {
        guard let range = path.range(of: "/.claude/worktrees/") else { return nil }
        let project = String(path[path.startIndex ..< range.lowerBound])
        return project.isEmpty ? nil : project
    }

    /// The main checkout of the repository a folder is in, by reading Git's own
    /// files: a worktree's `.git` file names its git directory, whose
    /// `commondir` names the shared one. Nil when the folder is gone or isn't
    /// in a repository, so a removed worktree is never guessed at.
    private func gitMainCheckout(_ path: String) -> String? {
        guard fileSystem.exists(path) else { return nil }
        var current = path
        for _ in 0 ..< 40 {
            if current == "/" || current == home || current.isEmpty { return nil }
            let git = current + "/.git"
            if fileSystem.isDirectory(git) { return current }
            if fileSystem.exists(git), let text = fileSystem.readSmall(git),
               let line = text.split(separator: "\n").first, line.hasPrefix("gitdir:") {
                let gitDirectory = Self.absolute(String(line.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces), relativeTo: current)
                if let relative = fileSystem.readSmall(gitDirectory + "/commondir")?.trimmingCharacters(in: .whitespacesAndNewlines), !relative.isEmpty {
                    let common = Self.absolute(relative, relativeTo: gitDirectory)
                    return common.hasSuffix("/.git") ? String(common.dropLast(5)) : common
                }
                // A submodule or similar: its own repository.
                return current
            }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    // MARK: Suggestions

    /// Folders the evidence points at without proving. Each is shown for the
    /// operator to confirm; none changes a total until they do.
    public func suggestions(for roots: Set<String>) -> [ProjectSuggestion] {
        lock.lock(); loadIfNeeded(); lock.unlock()
        let resolved = Dictionary(uniqueKeysWithValues: roots.map { ($0, resolve($0)) })
        // Folders still standing that nothing groups yet.
        let standing = roots.filter { resolved[$0]?.link == .own && fileSystem.exists($0) && $0 != home }
        var result: [ProjectSuggestion] = []
        for path in roots.sorted() where resolved[path]?.link == .own {
            let normal = Self.normalized(path)
            // A removed Codex worktree: ~/.codex/worktrees/<id>/<name>.
            if !fileSystem.exists(normal), let name = Self.codexWorktreeName(normal) {
                let matches = standing.filter { ($0 as NSString).lastPathComponent == name }
                if matches.count == 1, let target = matches.first { result.append(ProjectSuggestion(path: path, into: target, reason: .removedWorktreeName)) }
                continue
            }
            // A folder inside another project's folder, with no repository of its own.
            let outer = standing.filter { $0 != path && Self.contains($0, normal) && !fileSystem.isDirectory(path + "/.git") }
                .min { $0.count < $1.count }
            if let outer { result.append(ProjectSuggestion(path: path, into: outer, reason: .nestedFolder)) }
        }
        // Live checkouts that name the same remote: one is offered to join the one named like the repository
        // (else the shortest path), so a pair is one suggestion and a trio is two.
        var byOrigin: [String: [String]] = [:]
        for path in standing.sorted() where fileSystem.isDirectory(path + "/.git") {
            guard let config = fileSystem.readSmall(path + "/.git/config"), let url = RepositoryOrigin.originURL(inGitConfig: config),
                  let origin = RepositoryOrigin.normalize(url) else { continue }
            byOrigin[origin, default: []].append(path)
        }
        for (origin, checkouts) in byOrigin.sorted(by: { $0.key < $1.key }) where checkouts.count > 1 {
            let repository = (origin as NSString).lastPathComponent
            func rank(_ path: String) -> (Int, Int, String) { ((path as NSString).lastPathComponent == repository ? 0 : 1, path.count, path) }
            guard let primary = checkouts.min(by: { rank($0) < rank($1) }) else { continue }
            for path in checkouts where path != primary { result.append(ProjectSuggestion(path: path, into: primary, reason: .sameRepository)) }
        }
        return result
    }

    /// `~/.codex/worktrees/<id>/<name>[/…]` → `<name>`.
    static func codexWorktreeName(_ path: String) -> String? {
        guard let range = path.range(of: "/.codex/worktrees/") else { return nil }
        let parts = path[range.upperBound...].split(separator: "/")
        return parts.count >= 2 ? String(parts[1]) : nil
    }

    // MARK: Confirming

    public func confirm(name: String, primary: String, members: [String]) {
        lock.lock()
        loadIfNeeded()
        let cleaned = Self.normalized(primary)
        let all = Array(Set(members.map(Self.normalized) + [cleaned])).sorted()
        var merged = groups.filter { $0.primary != cleaned }
        // A folder belongs to one group: moving it removes it from another.
        merged = merged.map { group in
            var copy = group; copy.members = group.members.filter { !all.contains($0) }; return copy
        }.filter { !$0.members.isEmpty }
        merged.append(ConfirmedProjectGroup(name: String(name.prefix(60)), primary: cleaned, members: all))
        groups = merged; cache.removeAll(); changes += 1
        persist()
        lock.unlock()
        Self.announceChange()
    }

    /// Accepts a suggestion: the folder joins the group its target is already in,
    /// or a new group named after the target (its profile's name when it has one).
    public func accept(_ suggestion: ProjectSuggestion, name: String? = nil) {
        let existing = confirmedGroups.first { $0.members.contains(suggestion.into) || $0.primary == suggestion.into }
        let fallback = name ?? declaredName(for: suggestion.into) ?? URL(fileURLWithPath: suggestion.into).lastPathComponent
        confirm(name: existing?.name ?? fallback, primary: existing?.primary ?? suggestion.into,
                members: (existing?.members ?? [suggestion.into]) + [suggestion.path])
    }

    public func removeGroup(primary: String) {
        lock.lock()
        loadIfNeeded()
        groups.removeAll { $0.primary == primary }; cache.removeAll(); changes += 1
        persist()
        lock.unlock()
        Self.announceChange()
    }

    /// The name a confirmed group goes by, if the folder is one.
    public func groupName(for primary: String) -> String? {
        confirmedGroups.first { $0.primary == primary }?.name
    }

    // MARK: Storage

    private func loadIfNeeded() {
        if !declarationsLoaded { declarationsLoaded = true; declarations = usable(declarationSource()) }
        guard !loaded else { return }
        loaded = true
        guard let groupsURL, let data = try? Data(contentsOf: groupsURL), data.count <= 1_048_576,
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1 else { return }
        groups = Array(stored.groups.prefix(200))
    }

    private var declarationsLoaded = false

    /// A declaration that would swallow the home folder or the disk is a typo, not a project.
    private func usable(_ values: [ProjectDeclaration]) -> [ProjectDeclaration] { Self.usable(values, home: home) }
    private static func usable(_ values: [ProjectDeclaration], home: String = NSHomeDirectory()) -> [ProjectDeclaration] {
        let blocked: Set<String> = ["/", normalized(home)]
        return values.compactMap { value in
            let project = normalized(value.project)
            guard project.hasPrefix("/"), !blocked.contains(project) else { return nil }
            return ProjectDeclaration(name: value.name, project: project,
                                      folders: Array(Set(value.folders.map(normalized).filter { $0.hasPrefix("/") && !blocked.contains($0) })).sorted())
        }
    }

    private func persist() {
        guard let groupsURL else { return }
        do {
            try FileManager.default.createDirectory(at: groupsURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(Stored(groups: groups)).write(to: groupsURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: groupsURL.path)
        } catch {}
    }

    // MARK: Paths

    static func normalized(_ path: String) -> String {
        var value = path
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }

    /// Whether `inner` is `outer` or inside it, by whole path components.
    static func contains(_ outer: String, _ inner: String) -> Bool {
        let outer = normalized(outer), inner = normalized(inner)
        return inner == outer || inner.hasPrefix(outer + "/")
    }

    static func absolute(_ path: String, relativeTo base: String) -> String {
        let full = path.hasPrefix("/") ? path : base + "/" + path
        var parts: [Substring] = []
        for part in full.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }
}
