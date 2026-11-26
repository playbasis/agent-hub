import XCTest
@testable import BridgeCore

/// A Mac described as data: folders, and the small files Git leaves in them.
private struct FakeMac: ProjectFileSystem {
    var directories: Set<String> = []
    var files: [String: String] = [:]
    func exists(_ path: String) -> Bool { directories.contains(path) || files[path] != nil }
    func isDirectory(_ path: String) -> Bool { directories.contains(path) }
    func readSmall(_ path: String) -> String? { files[path] }
}

final class ProjectIdentityTests: XCTestCase {
    private let home = "/Users/me"

    /// acme-web (main), two Codex worktrees of it and a sibling clone; a
    /// non-Git app folder with a removed Codex worktree; the kart sim; a mobile
    /// repo with Claude worktrees that were removed.
    private func mac() -> FakeMac {
        var mac = FakeMac()
        mac.directories = ["/Users/me/acme-web", "/Users/me/acme-web/.git", "/Users/me/acme-web/.git/worktrees/a", "/Users/me/acme-web/.git/worktrees/b",
                           "/Users/me/.codex/worktrees/a/acme-web", "/Users/me/.codex/worktrees/b/acme-web-next",
                           "/Users/me/acme-db", "/Users/me/kart-sim", "/Users/me/Acme Market Expansion", "/Users/me/Acme Market Expansion/video",
                           "/Users/me/mobile", "/Users/me/mobile/.git", "/Users/me/slim-clone", "/Users/me/slim-clone/.git", "/Users/me/slim-sub", "/Users/me/acme-web/docs"]
        mac.files = [
            "/Users/me/.codex/worktrees/a/acme-web/.git": "gitdir: /Users/me/acme-web/.git/worktrees/a\n",
            "/Users/me/acme-web/.git/worktrees/a/commondir": "../..\n",
            "/Users/me/.codex/worktrees/b/acme-web-next/.git": "gitdir: /Users/me/acme-web/.git/worktrees/b\n",
            "/Users/me/acme-web/.git/worktrees/b/commondir": "../..\n",
            "/Users/me/slim-sub/.git": "gitdir: ../acme-web/.git/modules/sub\n",
        ]
        return mac
    }

    private func identity(groups: [ConfirmedProjectGroup] = []) -> ProjectIdentity {
        ProjectIdentity(groupsURL: nil, fileSystem: mac(), home: home, groups: groups)
    }

    func testWorktreesOfOneRepositoryAreOneProjectByGitsOwnFiles() {
        let id = identity()
        XCTAssertEqual(id.canonical("/Users/me/.codex/worktrees/a/acme-web"), "/Users/me/acme-web")
        XCTAssertEqual(id.canonical("/Users/me/.codex/worktrees/b/acme-web-next"), "/Users/me/acme-web", "A differently named worktree of the same repository still joins it")
        XCTAssertEqual(id.canonical("/Users/me/acme-web"), "/Users/me/acme-web")
        XCTAssertEqual(id.canonical("/Users/me/acme-web/docs"), "/Users/me/acme-web", "A folder inside the repository belongs to it")
        XCTAssertEqual(id.link(for: "/Users/me/.codex/worktrees/a/acme-web"), .gitWorktree)
        XCTAssertEqual(id.link(for: "/Users/me/acme-web"), .own)
    }

    func testAnIndependentCloneAndASubmoduleAreNotMerged() {
        let id = identity()
        XCTAssertEqual(id.canonical("/Users/me/slim-clone"), "/Users/me/slim-clone", "A clone has its own Git directory; only the operator can say it is the same project")
        XCTAssertEqual(id.canonical("/Users/me/slim-sub"), "/Users/me/slim-sub", "A submodule is its own repository")
    }

    func testClaudeWorktreeFoldersFollowTheirProjectEvenAfterTheyAreRemoved() {
        let id = identity()
        XCTAssertEqual(id.canonical("/Users/me/mobile/.claude/worktrees/youthful-hugle-34b998"), "/Users/me/mobile")
        XCTAssertEqual(id.link(for: "/Users/me/mobile/.claude/worktrees/youthful-hugle-34b998"), .claudeWorktree)
        XCTAssertEqual(id.canonical("/Users/me/mobile/.claude/worktrees/x/src"), "/Users/me/mobile")
    }

    func testARemovedWorktreeIsNeverGuessedAtButIsSuggested() {
        let id = identity()
        let removed = "/Users/me/.codex/worktrees/861a/acme-db"
        XCTAssertEqual(id.canonical(removed), removed, "Nothing proves it; the totals do not move")
        let suggestions = id.suggestions(for: [removed, "/Users/me/acme-db", "/Users/me/acme-web"])
        XCTAssertEqual(suggestions, [ProjectSuggestion(path: removed, into: "/Users/me/acme-db", reason: .removedWorktreeName)])
    }

    func testANestedFolderWithoutItsOwnRepositoryIsSuggestedNotMerged() {
        let id = identity()
        let nested = "/Users/me/Acme Market Expansion/video"
        XCTAssertEqual(id.canonical(nested), nested)
        let suggestions = id.suggestions(for: [nested, "/Users/me/Acme Market Expansion", "/Users/me"])
        XCTAssertEqual(suggestions.map(\.into), ["/Users/me/Acme Market Expansion"])
        XCTAssertEqual(suggestions.first?.reason, .nestedFolder)
    }

    func testAConfirmedGroupFilesEveryMemberAndWhateverIsBeneathItUnderOneFolder() {
        let group = ConfirmedProjectGroup(name: "Acme", primary: "/Users/me/acme-web",
                                          members: ["/Users/me/acme-web", "/Users/me/acme-db", "/Users/me/Acme Market Expansion", "/Users/me/slim-clone"])
        let id = identity(groups: [group])
        XCTAssertEqual(id.canonical("/Users/me/Acme Market Expansion/video/v3"), "/Users/me/acme-web", "Anything beneath a member joins it")
        XCTAssertEqual(id.canonical("/Users/me/.codex/worktrees/861a/acme-db"), "/Users/me/.codex/worktrees/861a/acme-db", "An unconfirmed removed worktree still isn't pulled in")
        XCTAssertEqual(id.canonical("/Users/me/acme-db"), "/Users/me/acme-web")
        XCTAssertEqual(id.canonical("/Users/me/.codex/worktrees/a/acme-web"), "/Users/me/acme-web")
        XCTAssertEqual(id.link(for: "/Users/me/slim-clone"), .confirmed)
        XCTAssertEqual(id.canonical("/Users/me/kart-sim"), "/Users/me/kart-sim")
    }

    func testUnattributedWorkStaysUnattributedAndHomeIsNeverARepository() {
        let id = identity()
        XCTAssertNil(id.canonical(nil))
        XCTAssertNil(id.canonical(""))
        XCTAssertEqual(id.canonical("/Users/me"), "/Users/me")
    }

    func testConfirmingPersistsMovesAFolderBetweenGroupsAndCanBeRemoved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("project-groups.json")
        let first = ProjectIdentity(groupsURL: url, fileSystem: mac(), home: home)
        first.confirm(name: "Acme", primary: "/Users/me/acme-web", members: ["/Users/me/acme-db"])
        XCTAssertEqual(first.canonical("/Users/me/acme-db"), "/Users/me/acme-web")
        first.confirm(name: "Apps", primary: "/Users/me/kart-sim", members: ["/Users/me/acme-db"])
        XCTAssertEqual(first.canonical("/Users/me/acme-db"), "/Users/me/kart-sim", "A folder belongs to one group")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        // Survives a restart.
        XCTAssertEqual(ProjectIdentity(groupsURL: url, fileSystem: mac(), home: home).canonical("/Users/me/acme-db"), "/Users/me/kart-sim")
        first.removeGroup(primary: "/Users/me/kart-sim")
        XCTAssertEqual(first.canonical("/Users/me/acme-db"), "/Users/me/acme-db")
    }

    func testRelativeCommondirAndTrailingSlashesAreHandled() {
        XCTAssertEqual(ProjectIdentity.absolute("../..", relativeTo: "/a/.git/worktrees/x"), "/a/.git")
        XCTAssertEqual(ProjectIdentity.normalized("/a/b///"), "/a/b")
        XCTAssertTrue(ProjectIdentity.contains("/a/b", "/a/b/c"))
        XCTAssertFalse(ProjectIdentity.contains("/a/b", "/a/bc"), "Whole path components only")
    }
}
