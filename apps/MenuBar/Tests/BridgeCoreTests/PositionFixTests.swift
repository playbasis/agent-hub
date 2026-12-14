import XCTest
@testable import BridgeCore

final class PositionFixTests: XCTestCase {
    private let zone = ActivityAnalytics.reportingTimeZone
    private var now: Date { ProjectProfile.date("2026-12-08T21:00:00+07:00", in: zone)! }

    private func release(_ service: String, _ revision: String, _ observed: String, basis: ProjectProfile.Basis? = .deployReceipt) -> ProjectProfile.Release {
        .init(service: service, revision: revision, environment: "production", observedAt: observed, summary: service,
              migration: nil, basis: basis, source: .init(path: "/docs/receipt.json"))
    }

    private func profile(_ production: [ProjectProfile.Release], worktrees: [String]) -> ProjectProfile {
        ProjectProfile(schema: ProjectProfile.schemaName, project: "/w/acme", name: "Acme", timeZone: "Asia/Bangkok", migrations: nil,
                       production: production, facts: [], worktrees: worktrees.map { .init(name: $0, path: "/w/\($0)", workstream: nil) },
                       milestones: [], risks: [])
    }

    func testFixesAreRevisionBoundObservationsNewestFirst() {
        let p = profile([
            release("Old", "aaaa1111", "2026-11-21"),
            release("Planned", "bbbb2222", "2026-12-07", basis: .plan),
            release("Image", "sha256:abc", "2026-12-06"),
            release("New", "cccc3333", "2026-12-06T04:00:00Z"),
        ], worktrees: [])
        XCTAssertEqual(PositionFix.fixes(in: p).map(\.release.service), ["New", "Old"],
                       "A plan isn't an observation and an image digest isn't a Git revision")
    }

    func testCoveredDriftingAndDivergedLinesReadPlainly() {
        let p = profile([release("Reviewer", "cccc3333", "2026-12-06T04:00:00Z"), release("API", "aaaa1111", "2026-11-21")],
                        worktrees: ["preview", "arizona", "main"])
        let oldest = ProjectProfile.date("2026-11-01T10:00:00+07:00", in: zone)!
        let fix = PositionFix.build(profile: p, readings: [
            .init(path: "/w/preview", coveredBy: ["cccc3333"], contains: ["aaaa1111"]),
            .init(path: "/w/arizona", uncovered: 15, oldestUncovered: ProjectProfile.date("2026-12-07T09:00:00+07:00", in: zone),
                  contains: ["cccc3333", "aaaa1111"]),
            .init(path: "/w/main", uncovered: 812, oldestUncovered: oldest),
        ], now: now)

        XCTAssertEqual(fix.latest?.release.service, "Reviewer")
        XCTAssertEqual(fix.lines[0].summary, "Everything here is in the Reviewer deployment from Dec 6")
        if case .covered(let by) = fix.lines[0].state { XCTAssertEqual(by.release.revision, "cccc3333") } else { XCTFail("preview is covered") }

        XCTAssertEqual(fix.lines[1].summary, "15 commits not in any deployment; built on the Reviewer deployment from Dec 6 · oldest yesterday")
        XCTAssertNil(fix.lines[1].caveat, "A line built on a fix needs no copy caveat")

        XCTAssertEqual(fix.lines[2].summary, "812 commits not in any deployment; this line includes no recorded deployment · oldest 5 weeks ago")
        XCTAssertTrue(fix.lines[2].caveat?.contains("cherry-pick") == true, "Ancestry can't see copied changes, and the line says so")

        XCTAssertEqual(fix.headline, "Last verified deployment: Reviewer, Dec 6. main has 812 commits not in any deployment, the oldest from Nov 1.")
        XCTAssertEqual(fix.sinceFix, "2 of 3 worktrees have commits not in any deployment; main has 812 commits since Nov 1")
    }

    func testNothingToMeasureFromIsSaidNotGuessed() {
        let none = PositionFix.build(profile: profile([], worktrees: ["main"]), readings: [.init(path: "/w/main", uncovered: 3)], now: now)
        XCTAssertNil(none.latest)
        XCTAssertEqual(none.lines.first?.state, .unknown("No fix recorded"))
        XCTAssertTrue(none.headline.hasPrefix("No production release with a Git revision"))

        let p = profile([release("Reviewer", "cccc3333", "2026-12-06")], worktrees: ["other", "gone", "unread"])
        let fix = PositionFix.build(profile: p, readings: [
            .init(path: "/w/other", unknownRevisions: ["cccc3333"]),
            .init(path: "/w/gone", problem: "Folder not found"),
        ], now: now)
        XCTAssertEqual(fix.lines.map(\.summary), ["None of the deployed revisions are in this repository", "Folder not found", "Not read yet"])
        XCTAssertEqual(fix.headline, "Last verified deployment: Reviewer, Dec 6.", "Unread lines don't claim coverage")
        XCTAssertNil(fix.sinceFix, "Nothing read, nothing to say")
    }

    func testEveryReadLineCoveredSaysSo() {
        let p = profile([release("Reviewer", "cccc3333", "2026-12-06")], worktrees: ["a", "b"])
        let fix = PositionFix.build(profile: p, readings: [.init(path: "/w/a", coveredBy: ["cccc3333"]), .init(path: "/w/b", uncovered: 0, contains: ["cccc3333"])], now: now)
        XCTAssertEqual(fix.lines[1].summary, "Everything here is in a recorded deployment")
        XCTAssertEqual(fix.headline, "Last verified deployment: Reviewer, Dec 6. Every worktree read is covered by a deployment.")
        XCTAssertEqual(fix.sinceFix, "All 2 worktrees read are in a deployment")
    }

    /// The reader against a real repository: one deployed commit, a line built on
    /// it with two more commits, and a line that split off before it.
    func testReaderCountsCommitsNoDeploymentContains() async throws {
        try prepareIsolatedProbeDirectory()
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("position-fix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        func git(_ args: String...) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"] + args
            process.environment = ["GIT_CONFIG_NOSYSTEM": "1", "HOME": repo.path, "GIT_COMMITTER_DATE": "2026-12-01T00:00:00Z", "GIT_AUTHOR_DATE": "2026-12-01T00:00:00Z"]
            let out = Pipe(); process.standardOutput = out; process.standardError = Pipe()
            try process.run(); process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, args.joined(separator: " "))
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git("init", "-q", "-b", "main")
        _ = try git("commit", "-q", "--allow-empty", "-m", "base")
        _ = try git("checkout", "-q", "-b", "side")
        _ = try git("commit", "-q", "--allow-empty", "-m", "side work")
        _ = try git("checkout", "-q", "main")
        _ = try git("commit", "-q", "--allow-empty", "-m", "deployed")
        let deployed = try git("rev-parse", "HEAD")
        _ = try git("commit", "-q", "--allow-empty", "-m", "after 1")
        _ = try git("commit", "-q", "--allow-empty", "-m", "after 2")

        let reader = PositionFixReader()
        let ahead = await reader.read(repo.path, revisions: [deployed, "dddd4444dddd4444"])
        XCTAssertEqual(ahead.uncovered, 2)
        XCTAssertEqual(ahead.contains, [deployed])
        XCTAssertEqual(ahead.coveredBy, [])
        XCTAssertEqual(ahead.unknownRevisions, ["dddd4444dddd4444"])
        XCTAssertEqual(ahead.oldestUncovered, ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z"))

        _ = try git("checkout", "-q", "side")
        let diverged = await reader.read(repo.path, revisions: [deployed])
        XCTAssertEqual(diverged.uncovered, 1, "Only the side commit; the shared base is in the deployment")
        XCTAssertEqual(diverged.contains, [])

        _ = try git("checkout", "-q", deployed)
        let covered = await reader.read(repo.path, revisions: [deployed])
        XCTAssertEqual(covered.coveredBy, [deployed])
        XCTAssertNil(covered.uncovered, "Covered lines aren't counted")

        let missing = await reader.read(repo.path + "-missing", revisions: [deployed])
        XCTAssertEqual(missing.problem, "Folder not found")
    }
}
