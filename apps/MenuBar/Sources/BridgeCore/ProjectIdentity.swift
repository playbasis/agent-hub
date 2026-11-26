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

    /// Previews use an in-memory set unless BRIDGE_PROJECT_GROUPS names a file.
    public static let shared: ProjectIdentity = {
        let environment = ProcessInfo.processInfo.environment
        if environment["BRIDGE_UI_PREVIEW"] == "1" {
            return ProjectIdentity(groupsURL: environment["BRIDGE_PROJECT_GROUPS"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil },
                                   fileSystem: LiveProjectFileSystem())
        }
        return ProjectIdentity(groupsURL: BridgePaths.applicationSupport.appendingPathComponent("project-groups.json"), fileSystem: LiveProjectFileSystem())
    }()

    private struct Stored: Codable { var version = 1; var groups: [ConfirmedProjectGroup] }

    private let fileSystem: ProjectFileSystem
    private let groupsURL: URL?
    private let home: String
    private let lock = NSLock()
    private var groups: [ConfirmedProjectGroup] = []
    private var loaded = false
    private var cache: [String: (path: String, link: ProjectLink)] = [:]
    private var changes = 0

    /// Bumps whenever the confirmed groups change, so cached reports know to rebuild.
    public var revision: Int { lock.lock(); defer { lock.unlock() }; return changes }

    public init(groupsURL: URL?, fileSystem: ProjectFileSystem, home: String = NSHomeDirectory(), groups: [ConfirmedProjectGroup] = []) {
        self.groupsURL = groupsURL; self.fileSystem = fileSystem; self.home = home
        self.groups = groups; self.loaded = !groups.isEmpty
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

    private func compute(_ raw: String) -> (path: String, link: ProjectLink) {
        let path = Self.normalized(raw)
        var folder = path
        var link = ProjectLink.own
        if let project = Self.claudeWorktreeProject(path) {
            folder = project; link = .claudeWorktree
        } else if let main = gitMainCheckout(path), main != path {
            folder = main; link = .gitWorktree
        }
        if let group = groups.first(where: { group in group.members.contains { Self.contains($0, folder) || Self.contains($0, path) } }) {
            return (group.primary, .confirmed)
        }
        return (folder, link)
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
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    public func removeGroup(primary: String) {
        lock.lock()
        loadIfNeeded()
        groups.removeAll { $0.primary == primary }; cache.removeAll(); changes += 1
        persist()
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// The name a confirmed group goes by, if the folder is one.
    public func groupName(for primary: String) -> String? {
        confirmedGroups.first { $0.primary == primary }?.name
    }

    // MARK: Storage

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let groupsURL, let data = try? Data(contentsOf: groupsURL), data.count <= 1_048_576,
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1 else { return }
        groups = Array(stored.groups.prefix(200))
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
