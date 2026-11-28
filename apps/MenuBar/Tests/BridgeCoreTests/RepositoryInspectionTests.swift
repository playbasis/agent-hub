import XCTest
@testable import BridgeCore

final class RepositoryInspectionTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ id: String, folder: String?, at: Double) -> ActivitySession {
        ActivitySession(id: id, provider: .claude, nativeID: id, title: id, projectPath: folder, createdAt: base, updatedAt: base.addingTimeInterval(at), observedAt: base, runtimeState: "idle", turns: [], source: "test")
    }

    /// acme-web's 215 sessions ran in about 20 worktree and scratch folders; the newest twelve raw folders
    /// crowded the real repository out of the limit, so it was never inspected.
    func testTheProjectsOwnFolderIsInspectedBeforeAnyNewerScratchFolder() {
        let main = "/w/acme"
        var sessions = (0 ..< 5).map { session("old-main\($0)", folder: main + "/.claude/worktrees/w\($0)", at: Double($0)) }
        for index in 0 ..< 30 { sessions.append(session("scratch\(index)", folder: "/w/scratch-\(index)", at: Double(100 + index))) }
        func canonical(_ path: String?) -> String? { path.map { $0.hasPrefix(main) ? main : $0 } }
        let paths = ActivityReportingService.repositoryPaths(sessions: sessions, pinned: nil, limit: 12, canonical: canonical)
        XCTAssertEqual(paths.count, 12)
        XCTAssertTrue(paths.contains(main), "The repository is read through its main checkout even though its sessions are the oldest")
        XCTAssertFalse(paths.contains(main + "/.claude/worktrees/w0"), "A worktree folder is the same repository, so it doesn't take a slot while projects are waiting")
        XCTAssertEqual(paths.first, main, "The project with the most sessions comes first, not the most recently touched scratch folder")
        XCTAssertEqual(Set(paths).count, paths.count)
        XCTAssertEqual(ActivityReportingService.repositoryPaths(sessions: sessions, pinned: "/w/pinned", limit: 12, canonical: canonical).first, "/w/pinned")
    }

    func testAFolderThatIsNotARepositoryIsSaidToBeNotARepositoryNotAFailure() async throws {
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("plain-\(UUID().uuidString)")
        let checkout = FileManager.default.temporaryDirectory.appendingPathComponent("checkout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: checkout.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain); try? FileManager.default.removeItem(at: checkout) }
        XCTAssertFalse(ActivityGitReader.isInsideCheckout(plain.path))
        XCTAssertTrue(ActivityGitReader.isInsideCheckout(checkout.path))
        XCTAssertTrue(ActivityGitReader.isInsideCheckout(checkout.appendingPathComponent("sub/dir").path), "A folder inside a checkout counts")
        let reader = ActivityGitReader(execute: { _, _ in throw ActivityGitReader.ReadError.failed })
        let result = await reader.read(paths: [plain.path, checkout.path])
        let notRepo = try XCTUnwrap(result.first { $0.root == plain.path })
        XCTAssertEqual(notRepo.warning, "Not a Git repository, so there are no commits to read.")
        let unreadable = try XCTUnwrap(result.first { $0.root == checkout.path })
        XCTAssertTrue(unreadable.warning?.contains("Git couldn't read this folder") == true)
    }

    func testRetainedEvidenceIsOnlyClaimedWhenThereWasSomethingToRetain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("repo-retain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try ActivityDatabase(url: directory.appendingPathComponent("activity.sqlite"))
        let commit = ActivityCommit(id: "abc1234", subject: "Ship", timestamp: base, paths: ["a.swift"])
        // A folder that was never readable, read again and still unreadable: nothing was retained.
        try database.repositories([ActivityRepository(id: "/x", name: "x", root: "/x", observedAt: base, warning: "Not a Git repository, so there are no commits to read.", commitHistoryAvailable: false)])
        try database.repositories([ActivityRepository(id: "/x", name: "x", root: "/x", observedAt: base.addingTimeInterval(60), warning: "Not a Git repository, so there are no commits to read.", commitHistoryAvailable: false)])
        let never = try XCTUnwrap(try database.overview().repositories.first { $0.root == "/x" })
        XCTAssertEqual(never.warning, "Not a Git repository, so there are no commits to read.", "There was no earlier successful observation to retain")
        // A repository that was read, then failed: its commits are kept and the failure is said.
        try database.repositories([ActivityRepository(id: "/y", name: "y", root: "/y", commits: [commit], observedAt: base, commitHistoryAvailable: true)])
        try database.repositories([ActivityRepository(id: "/y", name: "y", root: "/y", observedAt: base.addingTimeInterval(60), warning: "Git inspection unavailable here.", commitHistoryAvailable: false)])
        let kept = try XCTUnwrap(try database.overview().repositories.first { $0.root == "/y" })
        XCTAssertEqual(kept.commits.count, 1)
        XCTAssertTrue(kept.warning?.hasPrefix("Latest inspection failed; retained evidence is from the last successful observation.") == true)
        XCTAssertEqual(kept.observedAt, base, "Retained evidence keeps its own date")
    }

    func testAProjectFindsItsRepositoryByWorktreeOrGroupedFolderAndPrefersOneWithCommits() {
        let main = ActivityRepository(id: "/w/acme/.git", name: "acme", root: "/w/acme", worktrees: [ActivityWorktree(path: "/w/acme"), ActivityWorktree(path: "/w/acme-wt")],
                                      commits: [ActivityCommit(id: "abc1234", subject: "s", timestamp: base)], observedAt: base, commitHistoryAvailable: true)
        let placeholder = ActivityRepository(id: "/w/acme-wt", name: "acme-wt", root: "/w/acme-wt", observedAt: base, warning: "unreadable", commitHistoryAvailable: false)
        let other = ActivityRepository(id: "/w/other", name: "other", root: "/w/other", commits: [], observedAt: base, commitHistoryAvailable: true)
        let all = [placeholder, other, main]
        func canonical(_ path: String?) -> String? { path == "/w/acme-wt" ? "/w/acme" : path }
        XCTAssertEqual(ActivityRepository.match(for: "/w/acme", in: all, canonical: canonical)?.id, "/w/acme/.git")
        XCTAssertEqual(ActivityRepository.match(for: "/w/acme-wt", in: all, canonical: canonical)?.id, "/w/acme/.git", "A worktree finds the repository that lists it, not its own unreadable placeholder")
        XCTAssertEqual(ActivityRepository.match(for: "/w/nowhere", in: all, canonical: canonical)?.id, nil)
        XCTAssertEqual(ActivityRepository.match(for: "/w/acme-wt", in: [placeholder], canonical: canonical)?.id, "/w/acme-wt", "With nothing better it falls back to the exact record")
    }
}
