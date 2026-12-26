import Foundation

/// Lets one agent use a skill installed for the other, by linking its folder.
/// It only ever creates a new link, and only removes a link to another copy:
/// no skill file is written, moved or deleted.
public enum SkillLinker {
    public enum Failure: LocalizedError, Equatable {
        case notOffered, alreadyThere(String), notALink(String)
        public var errorDescription: String? {
            switch self {
            case .notOffered: return "This skill can't be added for that agent."
            case .alreadyThere(let path): return "Something is already at \(path), so nothing was changed."
            case .notALink(let path): return "\(path) isn't a link to another copy, so nothing was changed."
            }
        }
    }

    /// Agents whose personal skill folder this can add to.
    public static let agents: [AgentName] = [.claude, .codex]

    static func skillsFolder(_ agent: AgentName, home: URL) -> URL {
        home.appendingPathComponent(agent == .claude ? ".claude/skills" : ".codex/skills", isDirectory: true)
    }

    private static func folder(_ skill: InstalledSkill) -> URL {
        URL(fileURLWithPath: skill.path).deletingLastPathComponent()
    }

    private static func destination(_ source: InstalledSkill, _ agent: AgentName, home: URL) -> URL {
        skillsFolder(agent, home: home).appendingPathComponent(folder(source).lastPathComponent)
    }

    /// Anything at the path, including a link that leads nowhere.
    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// The personal copy to link from, when `agent` has no copy of its own.
    public static func source(for agent: AgentName, copies: [InstalledSkill],
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) -> InstalledSkill? {
        guard agents.contains(agent), !copies.contains(where: { $0.provider == agent }),
              let source = copies.first(where: { $0.scope == .personal }),
              !exists(destination(source, agent, home: home)) else { return nil }
        return source
    }

    /// `agent`'s copy when it is a link to another listed copy, so removing it loses nothing.
    public static func link(for agent: AgentName, copies: [InstalledSkill],
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let base = skillsFolder(agent, home: home).standardizedFileURL.path
        for copy in copies where copy.provider == agent && copy.scope == .personal {
            let link = folder(copy)
            guard link.deletingLastPathComponent().standardizedFileURL.path == base,
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil else { continue }
            let target = link.resolvingSymlinksInPath().path
            if copies.contains(where: { $0.provider != agent && folder($0).resolvingSymlinksInPath().path == target }) { return link }
        }
        return nil
    }

    /// Something sits where the link would go, yet `agent` lists no copy: a
    /// broken link, or a folder without a SKILL.md.
    public static func blocked(for agent: AgentName, copies: [InstalledSkill],
                               home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        guard agents.contains(agent), !copies.contains(where: { $0.provider == agent }),
              let source = copies.first(where: { $0.scope == .personal }) else { return nil }
        let link = destination(source, agent, home: home)
        return exists(link) ? link : nil
    }

    /// What `agent` would be missing when using the copy it would be given.
    public static func unavailableTools(for agent: AgentName, copies: [InstalledSkill],
                                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        guard let source = source(for: agent, copies: copies, home: home),
              let handle = FileHandle(forReadingAtPath: source.path) else { return [] }
        defer { try? handle.close() }
        let text = String(decoding: (try? handle.read(upToCount: 512 * 1_024)) ?? Data(), as: UTF8.self)
        return SkillPortability.unavailable(in: text, to: agent)
    }

    @discardableResult
    public static func add(to agent: AgentName, copies: [InstalledSkill],
                           home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        guard let source = source(for: agent, copies: copies, home: home) else { throw Failure.notOffered }
        let link = destination(source, agent, home: home)
        guard !exists(link) else { throw Failure.alreadyThere(link.path) }
        try FileManager.default.createDirectory(at: skillsFolder(agent, home: home), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder(source).resolvingSymlinksInPath())
        return link
    }

    public static func remove(from agent: AgentName, copies: [InstalledSkill],
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        guard let link = link(for: agent, copies: copies, home: home) else {
            throw Failure.notALink(skillsFolder(agent, home: home).path)
        }
        // unlink(2) removes the link itself and can never follow it or take a folder.
        guard unlink(link.path) == 0 else { throw Failure.notALink(link.path) }
    }
}
