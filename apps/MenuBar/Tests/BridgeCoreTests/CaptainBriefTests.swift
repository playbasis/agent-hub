import XCTest
@testable import BridgeCore

final class CaptainBriefTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let root = "/fixture/project"
    private let source = ProjectProfile.Source(path: "/fixture/source.json")
    private func profile() -> ProjectProfile {
        ProjectProfile(schema: ProjectProfile.schemaName, project: root, name: "Fixture", timeZone: "Asia/Bangkok", production: [])
    }

    func testSameReceiptDoesNotPromoteOrDropASecondActorsPendingProof() {
        var p = profile()
        let date = "2026-11-02T01:30:00+07:00"
        func fact(_ title: String, _ status: ProjectProfile.Status, _ basis: ProjectProfile.Basis, _ at: String) -> ProjectProfile.Fact {
            .init(title: title, detail: nil, status: status, basis: basis, environment: title, observedAt: at, source: source)
        }
        p.facts = [fact("operator", .verified, .feedReadback, date),
                   fact("partner", .unconfirmed, .report, date),
                   fact("local", .verified, .localCheck, "2026-11-02"),
                   fact("old", .verified, .report, "2026-11-01T15:00:00Z"),
                   fact("later", .verified, .report, "2029-11-01")]
        let overview = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .present(modified: nil) })
        let brief = CaptainBrief(overview: overview, profile: p, now: now)
        XCTAssertEqual(brief.lines.map(\.title), ["operator", "partner", "local"])
        XCTAssertEqual(brief.lines.map(\.kind), [.observation, .unconfirmed, .local])
        XCTAssertTrue(brief.lines[1].scope.contains("partner"))
        XCTAssertEqual(Set(brief.lines.map(\.id)).count, 3)
        for state in [ProjectOverview.SourceState.missing, .present(modified: now)] {
            let stale = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in state })
            XCTAssertEqual(CaptainBrief(overview: stale, profile: p, now: now).lines.first?.kind, .recheck)
        }
    }

    func testNewerMissingReleaseNeedsRecheckRatherThanFallingBackToAnOlderSuccess() {
        var p = profile()
        p.production = [
            .init(service: "App", revision: "11111111", environment: "hosted", observedAt: "2026-10-31",
                  summary: "Earlier", source: .init(path: "/fixture/older")),
            .init(service: "App", revision: "22222222", environment: "hosted", observedAt: "2026-11-02",
                  summary: "Latest", source: source)
        ]
        let overview = ProjectOverview.build(profile: p, readings: [], now: now) { path in
            path == self.source.path ? .missing : .present(modified: nil)
        }
        let line = CaptainBrief(overview: overview, profile: p, now: now).lines.first
        XCTAssertEqual(line?.title, "Latest")
        XCTAssertEqual(line?.kind, .recheck)
    }

    func testShowcaseRemainsUndatedEvenWhenFilesExist() {
        var p = profile()
        p.showcase = .init(highlights: [.init(value: "72", label: "scripts", source: source)])
        let brief = CaptainBrief(overview: nil, profile: p, now: now, fileState: { _ in .present(modified: self.now) })
        XCTAssertEqual(brief.lines.first?.kind, .highlight)
        XCTAssertEqual(brief.lines.first?.evidence?.age, "Undated")
        XCTAssertNil(brief.next)
    }

    func testDiscoverBoundSiblingAndSkipChangedRepository() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.path, child = root + "/linked", wrong = root + "/moved"
        for path in [child, wrong] {
            try FileManager.default.createDirectory(atPath: path + "/.agent-hub/log", withIntermediateDirectories: true)
        }
        var configured = profile()
        configured.project = root
        configured.worktrees = [.init(name: "Old", path: wrong), .init(name: "Missing", path: root + "/gone")]
        let scope = await ProjectLogScope.resolve(project: root, profile: configured) { path, args in
            if args.first == "worktree" {
                return (0, [root, child, child, wrong].map { "worktree \($0)\0\0" }.joined())
            }
            return (0, "\(path)\n\(path == wrong ? wrong : root)/.git\n")
        }
        XCTAssertTrue(scope.incomplete)
        XCTAssertEqual(scope.worktrees.map(\.path), [root, child])
    }

    func testMinutesPreserveExplicitZeroAndMissing() throws {
        XCTAssertEqual(try CommitReview.operatorTime(minutes: " "), .unknown)
        XCTAssertEqual(try CommitReview.operatorTime(minutes: "0").lowHours, 0)
        XCTAssertEqual(try CommitReview.operatorTime(minutes: "15").lowHours, ExactDecimal("0.25"))
        for bad in ["-1", "0.5", "1e2", "90m"] { XCTAssertThrowsError(try CommitReview.operatorTime(minutes: bad)) }
    }

    func testOnlySpecificRevisionAndExplicitSessionAreRecorded() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = EconomicLedger(directory: folder)
        let sha = String(repeating: "a", count: 40), other = String(repeating: "b", count: 40)
        let root = self.root
        let git: WorktreeReader.Git = { path, args in
            if args.first == "rev-parse" { return (0, "\(path)\n\(path)/.git\n") }
            if args.first == "merge-base" { return (0, "") }
            if args.first == "log" {
                return (0, [sha, other].map { "\($0)\0" + "1700000000\0Local work\u{1e}text\0" }.joined())
            }
            return nil
        }
        let scope = ProjectLogScope(worktrees: [], repositoryID: root + "/.git", incomplete: false)
        let choices = try await CommitReview.recent(project: root, scope: scope, ledger: ledger, git: git)
        let a = try XCTUnwrap(choices.first), b = try XCTUnwrap(choices.last)
        XCTAssertEqual(choices.count, 2)
        XCTAssertEqual(a.commit.subject, "Local work text")
        let empty = try await ledger.state()
        XCTAssertEqual(empty, .empty, "Deferring a review writes nothing")
        let valid = CommitReview.Session(id: "codex:x", title: "Review", provider: .codex, projectPath: root, updatedAt: now)
        let wrong = CommitReview.Session(id: "codex:x", title: "Review", provider: .codex, projectPath: root + "-other", updatedAt: now)
        do {
            _ = try await a.record(accepted: true, minutes: "", sessions: [wrong], note: "", standard: .internalTool, ledger: ledger, git: git)
            XCTFail("Unrelated checkout accepted")
        } catch {}
        do {
            _ = try await a.record(accepted: true, minutes: "", sessions: [], note: "", standard: .internalTool, ledger: ledger,
                                   git: { path, args in args.first == "merge-base" ? (1, "") : (0, "\(path)\n\(path)/.git\n") })
            XCTFail("Unreachable revision accepted")
        } catch {}
        let accepted = try await a.record(accepted: true, minutes: "15", sessions: [valid, valid], note: "Reviewed",
                                          standard: .prototype, ledger: ledger, git: git)
        XCTAssertEqual(accepted.evidence.map(\.ref), [sha, "codex:x"])
        XCTAssertEqual(accepted.operatorTime.lowHours, ExactDecimal("0.25"))
        XCTAssertEqual(accepted.decision, .accepted)
        do {
            _ = try await a.record(accepted: true, minutes: "", sessions: [], note: "", standard: .prototype, ledger: ledger, git: git)
            XCTFail("Same commit counted twice")
        } catch {}
        let rejected = try await b.record(accepted: false, minutes: "", sessions: [], note: "", standard: .prototype, ledger: ledger, git: git)
        XCTAssertEqual(rejected.operatorTime, .unknown)
        let restored = try await CommitReview.recent(project: root, scope: scope, ledger: EconomicLedger(directory: folder), git: git)
        XCTAssertEqual(restored.map(\.decision?.decision), [.accepted, .rejected])
        let work = ActivitySession(id: valid.id, provider: .codex, nativeID: "x", title: valid.title, projectPath: root,
            createdAt: a.commit.timestamp, updatedAt: a.commit.timestamp, observedAt: now,
            turns: [.init(id: "one", startedAt: a.commit.timestamp, completedAt: a.commit.timestamp,
                          usage: .init(total: 42, provenance: .providerReported))], source: "fixture")
        let repository = ActivityRepository(id: a.repositoryID, name: "Fixture", root: root,
            commits: choices.map(\.commit), observedAt: now, commitHistoryAvailable: true)
        let frozen = ActivityOverview(generatedAt: max(now, rejected.createdAt.addingTimeInterval(1)), sessions: [work], repositories: [repository])
        let query = EconomicReportQuery(period: .all, project: root)
        let before = try EconomicReportBuilder.build(.init(overview: frozen, query: query, ledger: .empty, generatedAt: now))
        let after = try await EconomicReportService(ledger: EconomicLedger(directory: folder), overview: { frozen })
            .output(query)
        XCTAssertEqual(after.report.outcomes.accepted, 1)
        XCTAssertEqual(after.report.outcomes.rejected, 1)
        XCTAssertEqual(after.report.outcomes.items.first?.sessions, 1)
        XCTAssertEqual(after.report.outcomes.items.first?.operatorTime, accepted.operatorTime)
        XCTAssertEqual(after.report.outcomes.items.first?.landedAt, a.commit.timestamp)
        XCTAssertEqual(after.report.snapshot.accountingFingerprint, before.report.snapshot.accountingFingerprint)
        XCTAssertEqual(after.report.usage.tokens?.intValue, 42)
        XCTAssertNil(after.report.economics.netOpportunity)
    }
}
