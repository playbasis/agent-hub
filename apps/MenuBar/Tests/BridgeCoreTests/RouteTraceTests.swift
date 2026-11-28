import XCTest
@testable import BridgeCore

final class RouteTraceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func day(_ days: Double) -> Date { now.addingTimeInterval(days * 86_400) }
    private let root = "/w/acme"

    private func turn(_ id: String, at: Date, files: [String] = [], categories: [String: Int] = [:], status: String = "completed") -> ActivityTurn {
        ActivityTurn(id: id, startedAt: at, completedAt: at.addingTimeInterval(120), status: status, categories: categories,
                     artifacts: files.map { ActivityArtifact(id: id + $0, path: root + "/" + $0, kind: "file", status: "observed") })
    }
    private func session(_ id: String, provider: AgentName = .claude, title: String, turns: [ActivityTurn], parent: String? = nil) -> ActivitySession {
        ActivitySession(id: id, provider: provider, nativeID: id, title: title, projectPath: root, createdAt: now, updatedAt: turns.last?.completedAt ?? now, observedAt: now,
                        runtimeState: "idle", parentSessionID: parent, turns: turns, source: "test")
    }

    /// A route with a dead end, a verified chain, a replaced decision and a standard that moved.
    private func fixture() throws -> (sessions: [ActivitySession], repository: ActivityRepository, ledger: OutcomeLedger) {
        let repository = ActivityRepository(id: "r", name: "acme", root: root, commits: [
            ActivityCommit(id: "4f2a91cd0e11", subject: "Make payments idempotent", timestamp: day(-3), paths: ["src/pay.ts", "src/db.ts"]),
            ActivityCommit(id: "77aa00bb1122", subject: "Revert \"Try a queue\"", timestamp: day(-4), paths: ["src/queue.ts"]),
        ], observedAt: now, commitHistoryAvailable: true)
        let lead = session("lead", title: "Fix payments", turns: [
            turn("t1", at: day(-8), files: ["src/pay.ts"]),                  // superseded by t2
            turn("t2", at: day(-6), files: ["src/pay.ts", "src/db.ts"]),     // on the path
            turn("t3", at: day(-5), files: ["src/db.ts"]),                   // on the path
            turn("t4", at: day(-7), files: ["src/spike.ts"]),                // never committed
            turn("t5", at: day(-7).addingTimeInterval(600), files: []),      // reading only
            turn("t6", at: day(-2), files: ["src/after.ts"]),                // after the verification
            turn("t7", at: day(-9), files: [], status: "interrupted"),
        ])
        let helper = session("helper", provider: .codex, title: "Rehearse the restore", turns: [turn("h1", at: day(-6), files: ["scripts/restore.sh"])], parent: "lead")
        let ledger = OutcomeLedger(url: nil)
        let payments = try ledger.addClaim(project: root, title: "Payments are idempotent", criterion: "A repeat returns the first result", now: day(-9))
        try ledger.changeCriterion(claimID: payments.id, to: "A repeat returns the first result and writes one row", rationale: "A duplicate row slipped through", at: day(-9).addingTimeInterval(3_600))
        try ledger.addEvidence(claimID: payments.id, rung: .checkedLocally, kind: .check, result: .fail, provenance: .observed, summary: "Duplicate row", at: day(-6))
        try ledger.addEvidence(claimID: payments.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "Payment tests pass", at: day(-4))
        try ledger.addEvidence(claimID: payments.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "On main", subject: "4f2a91c", at: day(-3))
        let backfill = try ledger.addClaim(project: root, title: "A restore fits the window", criterion: "Restore of the full table under the window", now: day(-9))
        try ledger.addEvidence(claimID: backfill.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .declared, summary: "Rehearsal restored 678 MB in 16 s", environment: "staging", at: day(-8))
        let first = try ledger.addDecision(project: root, title: "Ship the release with the database move", rationale: nil, reopenIf: nil, now: day(-9))
        try ledger.addDecision(project: root, title: "Ship the release separately from the database move", rationale: "Two bundled jobs held each other up", reopenIf: nil, replacing: first.id, now: day(-6))
        return ([lead, helper], repository, ledger)
    }

    private func build(_ f: (sessions: [ActivitySession], repository: ActivityRepository, ledger: OutcomeLedger), findings: [SessionFinding]? = []) -> RouteTrace {
        RouteTrace.build(project: root, sessions: f.sessions, repository: f.repository, claims: f.ledger.statuses(project: root), decisions: f.ledger.decisions(project: root, includeSuperseded: true), findings: findings, now: now)
    }

    func testTheGoldenPathIsTheShortestChainThatChangedTheVerifiedFilesAndIsLabelledAsWorkedOutAfterwards() throws {
        let trace = build(try fixture())
        let path = try XCTUnwrap(trace.goldenPath)
        XCTAssertEqual(path.steps.map { $0.id.split(separator: "|").last.map(String.init) }, ["t2", "t3"], "t1 touched pay.ts too but t2 supersedes it; the spike, the reading and the later turn are off the path")
        XCTAssertEqual(path.turnsTouchingLandedFiles, 3)
        XCTAssertEqual(path.landedFiles, 2)
        XCTAssertEqual(path.sessionsOnPath, 1)
        XCTAssertEqual(path.verifiedAt, day(-3))
        XCTAssertTrue(path.revisions[0].hasPrefix("4f2a91cd Make payments idempotent"))
        XCTAssertEqual(path.turnsBeforeVerification, 7, "Every turn recorded before the verification, helper included, except the one after it")
        XCTAssertEqual(try XCTUnwrap(path.shareOfTurns), 2.0 / 7.0, accuracy: 1e-9)
        XCTAssertTrue(path.summary.contains("locates the effort that fed it; the rest isn't shown to be waste"))
        XCTAssertEqual(RouteTrace.label, "Worked out afterwards from the evidence. It is not the plan that was followed.")
    }

    func testTheRouteShowsWhereItBentWithTheRecordBehindEachSignalAndNoCauses() throws {
        let trace = build(try fixture(), findings: [SessionFinding(id: "f", kind: .passedAfterCheckChanged, sessionID: "lead", at: day(-5), subject: "tools/laps-test.mjs",
                                                                  summary: "Passed after the check itself was edited: 8 → 16", numberChanges: [.init(from: "8", to: "16")], count: 1, elapsedSeconds: 60, modelRequests: 2, tokens: 1, evidence: [])])
        func items(_ kind: RouteTrace.Kind) -> [String] { trace.divergences.filter { $0.kind == kind }.map(\.summary) }
        XCTAssertEqual(items(.criterionChanged).count, 1)
        XCTAssertTrue(items(.criterionChanged)[0].contains("because A duplicate row slipped through"))
        XCTAssertEqual(items(.decisionReplaced).count, 1)
        XCTAssertTrue(items(.decisionReplaced)[0].contains("\"Ship the release with the database move\" was replaced by \"Ship the release separately from the database move\""))
        XCTAssertEqual(items(.decisionMade).count, 0, "The replacing decision isn't listed twice")
        XCTAssertEqual(items(.checkBarMoved).count, 1)
        XCTAssertEqual(items(.retriedAfterFailure).count, 1)
        XCTAssertTrue(items(.retriedAfterFailure)[0].hasPrefix("Payments are idempotent, checked locally: failed on"))
        XCTAssertEqual(items(.reverted).count, 1)
        let unlanded = try XCTUnwrap(items(.unlandedWork).first)
        XCTAssertTrue(unlanded.contains("changed files that no later commit touched"))
        XCTAssertTrue(unlanded.contains("this doesn't say which"))
        XCTAssertEqual(items(.interrupted), ["1 of 8 turns were interrupted before they finished"])
        for divergence in trace.divergences {
            for cause in ["because the agent", "wasted", "mistake", "failed to"] { XCTAssertFalse(divergence.summary.localizedCaseInsensitiveContains(cause), divergence.summary) }
        }
        XCTAssertTrue(RouteTrace.limits.contains { $0.contains("doesn't say which branch") })
        XCTAssertTrue(RouteTrace.limits.contains { $0.contains("no cause") })
    }

    func testEvidenceFromBeforeTheRouteChangedStillCountsOnlyUnderTheCurrentStandard() throws {
        let trace = build(try fixture())
        XCTAssertEqual(trace.reusable.count, 1, "Only the restore rehearsal: the payments evidence was gathered after the route changed")
        XCTAssertTrue(trace.reusable[0].contains("Rehearsal restored 678 MB in 16 s"))
        XCTAssertFalse(trace.reusable.contains { $0.contains("Payment tests pass") })
    }

    /// Real histories record changed files on almost no turns, so the path is read from transcript edits.
    func testTheGoldenPathIsTracedFromTranscriptEditsWhenTurnsRecordNoChangedFiles() throws {
        let lead = session("lead", title: "Fix payments", turns: [
            turn("t1", at: day(-8)), turn("t2", at: day(-6)), turn("t3", at: day(-5)), turn("t4", at: day(-7)), turn("t5", at: day(-2)),
        ])
        let f = try fixture()
        func edit(_ file: String, _ at: Date) -> ProjectAnalysis.SessionEdit { .init(sessionID: "lead", at: at, file: file) }
        let edits = [
            edit(root + "/src/pay.ts", day(-8).addingTimeInterval(30)),     // inside t1, superseded by t2
            edit("src/pay.ts", day(-6).addingTimeInterval(30)),             // relative paths work too
            edit(root + "/src/db.ts", day(-6).addingTimeInterval(60)),
            edit(root + "/src/db.ts", day(-5).addingTimeInterval(10)),
            edit(root + "/src/spike.ts", day(-7).addingTimeInterval(20)),
            edit(root + "/src/pay.ts", day(-4)),                            // between turns: outside any recorded turn
            edit("/elsewhere/other.ts", day(-6)),                           // not in the project
            edit("./src/pay.ts", day(-6).addingTimeInterval(45)),           // a shell edit's ./ is the project's own path
            edit("../../scripts/restore.sh", day(-6).addingTimeInterval(50)), // can't be placed, so it isn't guessed at
        ]
        let trace = RouteTrace.build(project: root, sessions: [lead], repository: f.repository, claims: f.ledger.statuses(project: root), decisions: [], findings: [], edits: edits, now: now)
        let path = try XCTUnwrap(trace.goldenPath)
        XCTAssertEqual(path.steps.map { $0.id.split(separator: "|").last.map(String.init) }, ["t2", "t3"])
        XCTAssertEqual(path.turnsTouchingLandedFiles, 3)
        XCTAssertEqual(path.landedFiles, 2)
        XCTAssertTrue(trace.notes.contains { $0.contains("1 recorded file change fell outside any recorded turn") }, "\(trace.notes)")
        XCTAssertEqual(RouteTrace.placed("./././a/b.ts"), "a/b.ts")
        XCTAssertNil(RouteTrace.placed("../a.ts"))
        XCTAssertNil(RouteTrace.placed("a/../b.ts"))
    }

    func testWithoutAnalysedEditsTheNoteSaysWhyAndWhatToDo() throws {
        let f = try fixture()
        let bare = f.sessions.map { s -> ActivitySession in var copy = s; copy.turns = s.turns.map { t in var c = t; c.artifacts = []; return c }; return copy }
        let unanalysed = RouteTrace.build(project: root, sessions: bare, repository: f.repository, claims: f.ledger.statuses(project: root), decisions: [], findings: nil, edits: nil, now: now)
        XCTAssertNil(unanalysed.goldenPath)
        XCTAssertTrue(unanalysed.notes.contains { $0.contains("analyze this project's sessions to read every edit") })
        let analysed = RouteTrace.build(project: root, sessions: bare, repository: f.repository, claims: f.ledger.statuses(project: root), decisions: [], findings: [], edits: [], now: now)
        XCTAssertTrue(analysed.notes.contains { $0.contains("No analyzed turn changed a file of the verified revision") })
    }

    func testASessionInASubfolderOrARemovedWorktreeStillMatchesRepositoryPaths() throws {
        let repository = ActivityRepository(id: "r", name: "acme", root: root, commits: [ActivityCommit(id: "4f2a91cd0e11", subject: "Ship", timestamp: day(-3), paths: ["apps/web/src/x.ts", "src/y.ts"])],
                                            observedAt: now, commitHistoryAvailable: true)
        func s(_ id: String, folder: String, _ turnId: String) -> ActivitySession {
            var value = session(id, title: id, turns: [turn(turnId, at: day(-5))]); value.projectPath = folder; return value
        }
        let worktree = root + "/.claude/worktrees/feat"
        let gone = s("gone", folder: worktree, "b")
        let goneEdit = ProjectAnalysis.SessionEdit(sessionID: "gone", at: day(-5).addingTimeInterval(10), file: "src/y.ts")
        // Whichever project the identity layer files that folder under.
        let goneProject = ProjectIdentity.shared.canonical(worktree) ?? worktree
        let goneLedger = OutcomeLedger(url: nil)
        let goneClaim = try goneLedger.addClaim(project: goneProject, title: "T", criterion: "C", now: day(-9))
        try goneLedger.addEvidence(claimID: goneClaim.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "ok", subject: "4f2a91c", at: day(-3))
        let removed = RouteTrace.build(project: goneProject, sessions: [gone], repository: repository, claims: goneLedger.statuses(project: goneProject), decisions: [], findings: [], edits: [goneEdit], now: now)
        XCTAssertEqual(try XCTUnwrap(removed.goldenPath).landedFiles, 1, "A removed worktree's src/y.ts is the repository's src/y.ts")
        // A project that is a subfolder of the repository keeps its subfolder in the repository's path.
        let subProject = root + "/apps/web"
        let subLedger = OutcomeLedger(url: nil)
        let subClaim = try subLedger.addClaim(project: subProject, title: "T", criterion: "C", now: day(-9))
        try subLedger.addEvidence(claimID: subClaim.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "ok", subject: "4f2a91c", at: day(-3))
        let sub = s("sub", folder: subProject, "a")
        let subEdit = ProjectAnalysis.SessionEdit(sessionID: "sub", at: day(-5).addingTimeInterval(10), file: "src/x.ts")
        let inside = RouteTrace.build(project: subProject, sessions: [sub], repository: repository, claims: subLedger.statuses(project: subProject), decisions: [], findings: [], edits: [subEdit], now: now)
        XCTAssertEqual(try XCTUnwrap(inside.goldenPath).steps.first?.files, ["apps/web/src/x.ts"])
    }

    func testEvidenceMeasuredAgainstAnOlderStandardDoesNotAnchorAPathAndAMissingRevisionIsNamed() throws {
        let f = try fixture()
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: root, title: "T", criterion: "C", now: day(-9))
        try ledger.addEvidence(claimID: claim.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "ok", subject: "4f2a91c", at: day(-3))
        try ledger.changeCriterion(claimID: claim.id, to: "A stricter C", rationale: nil, at: day(-2))
        let stale = RouteTrace.build(project: root, sessions: f.sessions, repository: f.repository, claims: ledger.statuses(project: root), decisions: [], findings: [], now: now)
        XCTAssertNil(stale.goldenPath, "The pass was against the earlier standard, so it doesn't anchor a path")
        let other = OutcomeLedger(url: nil)
        let c2 = try other.addClaim(project: root, title: "T", criterion: "C", now: day(-9))
        try other.addEvidence(claimID: c2.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "ok", subject: "deadbeef00", at: day(-3))
        let missing = RouteTrace.build(project: root, sessions: f.sessions, repository: f.repository, claims: other.statuses(project: root), decisions: [], findings: [], now: now)
        XCTAssertTrue(missing.notes.contains { $0.contains("deadbeef00 isn't among the commits read") }, "\(missing.notes)")
    }

    func testNoCommitPathsOrAnOldScanNeverMakeEveryTurnLookUncommitted() throws {
        let f = try fixture()
        // Commits with no paths can't vouch for any file.
        let bare = ActivityRepository(id: "r", name: "acme", root: root, commits: [ActivityCommit(id: "4f2a91cd0e11", subject: "Ship", timestamp: day(-3))], observedAt: now, commitHistoryAvailable: true)
        let noPaths = RouteTrace.build(project: root, sessions: f.sessions, repository: bare, claims: [], decisions: [], findings: [], now: now)
        XCTAssertFalse(noPaths.divergences.contains { $0.kind == .unlandedWork })
        // A scan read 40 days ago only covers the 30 days before it: older turns are outside what it could see.
        let old = ActivityRepository(id: "r", name: "acme", root: root, commits: [ActivityCommit(id: "4f2a91cd0e11", subject: "Ship", timestamp: day(-45), paths: ["src/other.ts"])], observedAt: day(-40), commitHistoryAvailable: true)
        let stale = RouteTrace.build(project: root, sessions: f.sessions, repository: old, claims: [], decisions: [], findings: [], now: now)
        XCTAssertFalse(stale.divergences.contains { $0.kind == .unlandedWork }, "Turns after the scan's window aren't judged against it")
        XCTAssertTrue(stale.notes.contains { $0.contains("Commits were last read on") })
    }

    func testTheSameFileChangedInManyTurnsIsCountedNotCalledRework() throws {
        let turns = (0 ..< 6).map { turn("r\($0)", at: day(-8 + Double($0)), files: ["src/pay.ts"]) }
        let trace = RouteTrace.build(project: root, sessions: [session("s", title: "Payments", turns: turns)], repository: nil, claims: [], decisions: [], findings: nil, now: now)
        let item = try XCTUnwrap(trace.divergences.first { $0.kind == .repeatedChanges })
        XCTAssertTrue(item.summary.contains("src/pay.ts was changed in 6 turns across 1 session"))
        XCTAssertTrue(item.summary.contains("not whether it was rework"))
        XCTAssertTrue(RouteTrace.limits.contains { $0.contains("Corrections appear only as turns a person interrupted") })
    }

    func testCoverageOfTheAnalysedSessionsIsStated() throws {
        let f = try fixture()
        let trace = RouteTrace.build(project: root, sessions: f.sessions, repository: f.repository, claims: [], decisions: [], findings: [], edits: [], analysedSessionIDs: ["lead"], now: now)
        XCTAssertTrue(trace.notes.contains { $0.contains("File changes were read from 1 of 2 sessions") }, "\(trace.notes)")
    }

    func testPausesNameNoCauseAndOneThreadCarryingSeveralKindsIsShownAsAMixNotAFault() throws {
        var turns: [ActivityTurn] = []
        for i in 0 ..< 24 { turns.append(turn("a\(i)", at: day(-30).addingTimeInterval(Double(i) * 3_600), categories: ["implementation": 4, "tests": 3, "research": 3])) }
        turns.append(turn("late", at: day(-20)))
        let trace = RouteTrace.build(project: root, sessions: [session("one", title: "Deploy, recovery and search", turns: turns)], repository: nil, claims: [], decisions: [], findings: nil, now: now)
        let thread = try XCTUnwrap(trace.divergences.first { $0.kind == .oneThreadManyKinds })
        XCTAssertTrue(thread.summary.contains("carried 100% of the project's turns across"))
        XCTAssertTrue(thread.summary.contains("not whether it should have been split"))
        let pause = try XCTUnwrap(trace.divergences.first { $0.kind == .paused })
        XCTAssertTrue(pause.summary.hasSuffix("the cause isn't recorded"))
        XCTAssertNil(trace.goldenPath)
        XCTAssertTrue(trace.notes.contains { $0.contains("commits haven't been read") })
        XCTAssertTrue(trace.notes.contains { $0.contains("haven't been analyzed") })
    }

    func testWithoutARevisionNamedInEvidenceNoPathIsInventedAndTheBriefSaysSo() throws {
        let f = try fixture()
        let bare = OutcomeLedger(url: nil)
        let claim = try bare.addClaim(project: root, title: "T", criterion: "C", now: day(-9))
        try bare.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "ok", at: day(-4))
        let trace = RouteTrace.build(project: root, sessions: f.sessions, repository: f.repository, claims: bare.statuses(project: root), decisions: [], findings: [], now: now)
        XCTAssertNil(trace.goldenPath)
        XCTAssertTrue(trace.notes.contains { $0.contains("Record the revision when adding evidence") })
        var brief = ResumeBrief.build(project: root, name: "acme", claims: [], decisions: [], analysis: nil, repository: nil, now: now)
        brief.route = build(f).briefLines
        XCTAssertTrue(brief.markdown.contains("## How we got here (worked out afterwards from the evidence. It is not the plan that was followed)"))
        XCTAssertTrue(brief.markdown.contains("Golden path: 2 turns in 1 session made the last change to each of the 2 files"))
    }
}
