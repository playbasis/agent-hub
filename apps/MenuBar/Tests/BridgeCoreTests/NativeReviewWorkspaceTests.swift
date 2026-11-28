import Foundation
import XCTest
@testable import BridgeCore

final class NativeReviewWorkspaceTests: XCTestCase {
    func testFingerprintOfOperatorSelectedWorktree() async throws {
        guard let path = ProcessInfo.processInfo.environment["HUB_REVIEW_FINGERPRINT_WORKTREE"], path.hasPrefix("/") else {
            throw XCTSkip("Set HUB_REVIEW_FINGERPRINT_WORKTREE to inspect an isolated linked worktree.")
        }
        let lease = try await NativeReviewWorkspace.acquire(at: URL(fileURLWithPath: path, isDirectory: true))
        let target = try await lease.snapshot()
        XCTAssertTrue(target.head.count == 40 || target.head.count == 64)
        XCTAssertEqual(target.contentDigest.count, 64)
        print("NATIVE_REVIEW_FINGERPRINT head=\(target.head) tree=\(target.contentDigest)")
    }

    private func git(_ args: [String], at path: URL) async throws {
        let result = try await ProcessRunner.run(executable: "/usr/bin/git", arguments: args,
            currentDirectory: path, stdin: "", timeoutSeconds: 15, maximumOutputCharacters: 5_000)
        guard result.status == 0, !result.timedOut else { throw BridgeError.processFailed(result.stderr) }
    }

    private func fixture() async throws -> (repo: URL, first: URL, second: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-lease-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        let first = root.appendingPathComponent("one")
        let second = root.appendingPathComponent("two")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
        try await git(["init", "-q"], at: repo)
        try Data("base".utf8).write(to: repo.appendingPathComponent("tracked"))
        try Data("*.scratch\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try await git(["add", "--", "tracked", ".gitignore"], at: repo)
        try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                       "-c", "commit.gpgsign=false", "commit", "--no-verify", "-qm", "Fixture"], at: repo)
        try await git(["worktree", "add", "--detach", first.path, "HEAD"], at: repo)
        try await git(["worktree", "add", "--detach", second.path, "HEAD"], at: repo)
        return (repo, first, second)
    }

    func testLeaseIsExclusivePerWorktreeAndReleasedOnClose() async throws {
        let f = try await fixture()
        var first: NativeReviewWorkspace? = try await NativeReviewWorkspace.acquire(at: f.first)
        let sibling = try await NativeReviewWorkspace.acquire(at: f.second)
        XCTAssertNotEqual(first?.id, sibling.id)
        do {
            _ = try await NativeReviewWorkspace.acquire(at: f.first)
            XCTFail("A second writer must not acquire the same worktree")
        } catch let error as BridgeError {
            XCTAssertEqual(error, .invalidRequest("Another native review already holds this worktree."))
        }
        let original = first?.id
        first = nil
        let reopened = try await NativeReviewWorkspace.acquire(at: f.first)
        XCTAssertEqual(reopened.id, original)
        do {
            _ = try await NativeReviewWorkspace.acquire(at: f.repo)
            XCTFail("The user's main checkout is not a pilot workspace")
        } catch {}
        withExtendedLifetime((sibling, reopened)) {}
    }

    func testFingerprintTracksContentDeletionModeUntrackedAndStaging() async throws {
        let f = try await fixture()
        let lease = try await NativeReviewWorkspace.acquire(at: f.first)
        let base = try await lease.snapshot()
        let file = f.first.appendingPathComponent("tracked")
        try Data("test".utf8).write(to: file)
        let edited = try await lease.snapshot()
        XCTAssertEqual(edited.head, base.head)
        XCTAssertNotEqual(edited.contentDigest, base.contentDigest, "Same-size rewrites change the digest")
        try await git(["add", "tracked"], at: f.first)
        let staged = try await lease.snapshot()
        XCTAssertNotEqual(staged.contentDigest, edited.contentDigest)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let mode = try await lease.snapshot()
        XCTAssertNotEqual(mode.contentDigest, staged.contentDigest)
        try FileManager.default.removeItem(at: file)
        let deleted = try await lease.snapshot()
        XCTAssertNotEqual(deleted.contentDigest, mode.contentDigest)
        try Data("more".utf8).write(to: f.first.appendingPathComponent("new source"))
        let untracked = try await lease.snapshot()
        XCTAssertNotEqual(untracked.contentDigest, deleted.contentDigest)
        try Data("build output".utf8).write(to: f.first.appendingPathComponent("artifact.scratch"))
        let ignored = try await lease.snapshot()
        XCTAssertEqual(ignored, untracked)
    }

    func testFingerprintDoesNotFollowLinks() async throws {
        let f = try await fixture()
        let lease = try await NativeReviewWorkspace.acquire(at: f.first)
        try FileManager.default.createSymbolicLink(at: f.first.appendingPathComponent("outside"),
                                                  withDestinationURL: f.repo.appendingPathComponent("tracked"))
        do {
            _ = try await lease.snapshot()
            XCTFail("An out-of-scope symlink must not be read or silently skipped")
        } catch let error as BridgeError {
            XCTAssertEqual(error, .invalidRequest("The native review worktree could not be identified or fingerprinted safely."))
        }
    }

    func testLeasedDriverBindsReceiptsToActualWriterChange() async throws {
        let f = try await fixture()
        let lease = try await NativeReviewWorkspace.acquire(at: f.first)
        let target = try await lease.snapshot()
        let journal = f.repo.deletingLastPathComponent().appendingPathComponent("journal")
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let changedFile = f.first.appendingPathComponent("tracked")
        let driver = NativeReviewDriver(dependencies: .init(now: { now },
            snapshot: { throw BridgeError.invalidRequest("A leased driver must not use the injected snapshotter.") },
            authenticate: { _ in .nativeSubscription },
            execute: { turn in
                if turn.ticket.phase == .build { try Data("fixture patch".utf8).write(to: changedFile) }
                return .init(sessionID: "fixture-\(turn.ticket.phase.provider.rawValue)", handoff: "Fixture issue")
            },
            approveHandoff: { _, _ in "Approved fixture" }))
        let result = try await driver.run(.init(goal: "Fixture", criterion: "Same checkout throughout",
            initialTarget: target, deadline: now.addingTimeInterval(60), maximumTurnSeconds: 10),
            in: lease, journalParent: journal)
        XCTAssertTrue(result.exchangeFinished)
        XCTAssertEqual(result.receipts.count, 4)
        let built = try XCTUnwrap(result.receipts.first)
        let reviewed = try XCTUnwrap(result.receipts.dropFirst().first)
        XCTAssertEqual(built.ticket.input, target)
        XCTAssertNotEqual(built.output.contentDigest, target.contentDigest)
        XCTAssertEqual(reviewed.ticket.input, built.output)
        XCTAssertEqual(reviewed.output, built.output)
    }
}
