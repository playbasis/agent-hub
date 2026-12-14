import Foundation

/// Discover only registered siblings of the selected Git root, not repositories
/// found by crawling a parent folder. A stale registration can now contain a
/// *different* checkout. Check its top level and common directory before trust.
public struct ProjectLogScope: Sendable {
    public var worktrees: [ShipLogWorktree]
    public var repositoryID: String?
    public var incomplete: Bool

    public static func resolve(project: String, profile: ProjectProfile?, git: WorktreeReader.Git? = nil) async -> Self {
        let run = git ?? WorktreeReader.runGit
        let root = ProjectProfileStore.canonical(project)
        var scope = Self(worktrees: [], incomplete: false)
        var seen = Set<String>(), labels = Set<String>()
        func add(_ path: String, name: String? = nil) {
            let canonical = ProjectProfileStore.canonical(path)
            guard seen.insert(canonical).inserted else { return }
            let base = name ?? (path as NSString).lastPathComponent
            var label = base, suffix = 1
            while !labels.insert(label).inserted { suffix += 1; label = "\(base) (\(suffix))" }
            scope.worktrees.append(.init(label: label, path: path))
        }
        let configured = profile?.worktrees ?? []
        add(root, name: configured.first { $0.path == root }?.name)
        guard root != "/", root != FileManager.default.homeDirectoryForCurrentUser.path else { return scope }
        guard let common = await repository(at: root, git: run) else {
            scope.incomplete = FileManager.default.fileExists(atPath: root + "/.git") || configured.contains { $0.path != root }
            return scope
        }
        scope.repositoryID = common
        guard let raw = await run(root, ["worktree", "list", "--porcelain", "-z"]),
              raw.status == 0, raw.output.hasSuffix("\0"), !raw.output.contains("[…bridge output truncated…]") else {
            scope.incomplete = true
            return scope
        }
        let registered = ActivityGitReader.worktrees(raw.output)
        if registered.count > 512 { scope.incomplete = true }
        let roots = Set(registered.prefix(512).map(\.path))
        // Check declared paths as well: the folder could have been recycled
        // since the operator wrote the profile. Prefer their original labels.
        var declared: [String: String] = [:]
        var preferred: [String] = []
        for tree in configured {
            let path = ProjectProfileStore.canonical(tree.path)
            if seen.contains(path) || declared[path] != nil { continue }
            guard roots.contains(path) else { scope.incomplete = true; continue }
            declared[path] = tree.name
            preferred.append(path)
        }
        var checks = 0
        for path in preferred + registered.prefix(512).map(\.path) {
            if Task.isCancelled { break }
            guard path.hasPrefix("/"), path != "/", !seen.contains(path),
                  path == ProjectProfileStore.canonical(path),
                  declared[path] != nil || FileManager.default.fileExists(atPath: path + "/.agent-hub") else { continue }
            guard checks < 32 else { scope.incomplete = true; break }
            checks += 1
            guard await repository(at: path, git: run) == common else { scope.incomplete = true; continue }
            add(path, name: declared[path])
        }
        return scope
    }

    static func repository(at path: String, git: WorktreeReader.Git) async -> String? {
        guard let result = await git(path, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"]),
              result.status == 0 else { return nil }
        let lines = result.output.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 3, lines[2].isEmpty, lines[0].hasPrefix("/"), lines[1].hasPrefix("/"),
              ProjectProfileStore.canonical(String(lines[0])) == path else { return nil }
        return ProjectProfileStore.canonical(String(lines[1]))
    }
}
