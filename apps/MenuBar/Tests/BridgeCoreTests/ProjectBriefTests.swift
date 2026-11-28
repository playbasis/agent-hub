import XCTest
@testable import BridgeCore

final class ProjectBriefTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func day(_ days: Double) -> Date { now.addingTimeInterval(days * 86_400) }

    private func turn(_ id: String, at: Date, openEnded: Bool = false) -> ActivityTurn {
        ActivityTurn(id: id, startedAt: at, completedAt: openEnded ? nil : at.addingTimeInterval(120), status: "completed")
    }
    private func session(_ id: String, project: String, turns: [ActivityTurn]) -> ActivitySession {
        ActivitySession(id: id, provider: .claude, nativeID: id, title: id, projectPath: project, createdAt: now, updatedAt: turns.last?.completedAt ?? now, observedAt: now,
                        runtimeState: "idle", turns: turns, source: "test")
    }
    private let identity: (String?) -> String? = { $0 }

    // MARK: Scope

    func testTheKeyFollowsOnlyTheProjectsOwnRecords() {
        let acme = session("g1", project: "/w/acme", turns: [turn("a", at: day(-1))])
        let kart = session("r1", project: "/w/kart", turns: [turn("b", at: day(-1))])
        let before = ProjectBriefKey.make(project: "/w/acme", sessions: [acme, kart], grouping: 1, canonical: identity)
        var kartMoved = kart; kartMoved.turns.append(turn("c", at: day(0)))
        XCTAssertEqual(before, ProjectBriefKey.make(project: "/w/acme", sessions: [acme, kartMoved], grouping: 1, canonical: identity),
                       "A refresh that only touches another project leaves this one's result current")
        var acmeMoved = acme; acmeMoved.turns.append(turn("d", at: day(0))); acmeMoved.updatedAt = day(0)
        let after = ProjectBriefKey.make(project: "/w/acme", sessions: [acmeMoved, kart], grouping: 1, canonical: identity)
        XCTAssertNotEqual(before.source, after.source)
        XCTAssertTrue(before.sameScope(as: after))
        XCTAssertFalse(before.sameScope(as: ProjectBriefKey.make(project: "/w/acme", sessions: [acme], grouping: 2, canonical: identity)), "Regrouping changes what the project is")
    }

    func testASlowResultForOneProjectNeverLandsOnAnother() {
        var results = ProjectBriefResults<String>()
        let acme = ProjectBriefKey(project: "/w/acme", grouping: 1, source: "a")
        let kart = ProjectBriefKey(project: "/w/kart", grouping: 1, source: "b")
        let acmeRun = results.begin(acme)
        // The operator switches to Kart while Acme is still being analysed.
        XCTAssertNil(results.lookup(kart))
        XCTAssertTrue(results.publish("acme analysis", builtFrom: acme, run: acmeRun))
        XCTAssertNil(results.lookup(kart), "Acme's result is filed under Acme only")
        guard case .current(let value)? = results.lookup(acme) else { return XCTFail("Acme keeps its own result") }
        XCTAssertEqual(value, "acme analysis")
    }

    func testAnOlderRunCannotReplaceANewerOne() {
        var results = ProjectBriefResults<String>()
        let key = ProjectBriefKey(project: "/w/acme", grouping: 1, source: "a")
        let first = results.begin(key), second = results.begin(key)
        XCTAssertTrue(results.isRunning("/w/acme"))
        XCTAssertTrue(results.publish("second", builtFrom: key, run: second))
        XCTAssertFalse(results.isRunning("/w/acme"))
        XCTAssertFalse(results.publish("first", builtFrom: key, run: first), "The slower, older run is dropped")
        guard case .current(let value)? = results.lookup(key) else { return XCTFail() }
        XCTAssertEqual(value, "second")
        // And while a newer run is still going, an older one finishing is dropped too.
        let third = results.begin(key), fourth = results.begin(key)
        XCTAssertFalse(results.publish("third", builtFrom: key, run: third))
        XCTAssertTrue(results.publish("fourth", builtFrom: key, run: fourth))
    }

    func testProjectBriefCompletionMustMatchAnOutstandingTicketExactly() {
        var results = ProjectBriefResults<String>()
        let key = ProjectBriefKey(project: "/w/kart", grouping: 1, source: "snapshot-a")
        let otherSnapshot = ProjectBriefKey(project: key.project, grouping: 1, source: "snapshot-b")
        let ticket = results.begin(key)
        XCTAssertFalse(results.publish("wrong snapshot", builtFrom: otherSnapshot, run: ticket))
        XCTAssertFalse(results.publish("fabricated", builtFrom: key, run: ticket + 1))
        XCTAssertTrue(results.isRunning(key.project))
        XCTAssertTrue(results.publish("correct", builtFrom: key, run: ticket))
        XCTAssertFalse(results.publish("duplicate reply", builtFrom: key, run: ticket))
        XCTAssertEqual(results.entries[key.project]?.value, "correct")
        let interrupted = results.begin(key)
        results.removeAll()
        XCTAssertFalse(results.publish("late reply after reset", builtFrom: key, run: interrupted))
        XCTAssertNil(results.lookup(key))
    }

    func testAResultFromEarlierRecordsIsShownAsEarlierAndADifferentWindowIsNotShown() {
        var results = ProjectBriefResults<String>()
        let then = ProjectBriefKey(project: "/w/acme", grouping: 1, source: "a")
        results.publish("then", builtFrom: then, run: results.begin(then))
        guard case .earlier(let value, let key)? = results.lookup(ProjectBriefKey(project: "/w/acme", grouping: 1, source: "b")) else { return XCTFail() }
        XCTAssertEqual(value, "then"); XCTAssertEqual(key, then)
        XCTAssertNil(results.lookup(ProjectBriefKey(project: "/w/acme", grouping: 1, source: "a", window: 10)))
        XCTAssertNil(results.lookup(ProjectBriefKey(project: "/w/acme", grouping: 2, source: "a")))
    }

    // MARK: Starting state

    func testOneHonestStartingStateReplacesTheEmptyCards() {
        let repository = ActivityRepository(id: "r", name: "acme", root: "/w/acme", commits: [ActivityCommit(id: "abc", subject: "x", timestamp: now)], observedAt: now, commitHistoryAvailable: true)
        let start = ProjectBriefStart.build(name: "Acme Web", sessionCount: 215, repository: repository, analysed: false, claims: 0, decisions: 0)
        XCTAssertTrue(start.isStarting)
        XCTAssertEqual(start.headline, "Acme Web · 215 session records")
        XCTAssertEqual(start.detail, "Git history is available. Recent sessions haven't been analyzed, and no acceptance claims or decisions have been recorded.")
        XCTAssertEqual(start.actions, [.analyze, .reviewCommits, .addClaim])
        XCTAssertEqual(start.actions.map(\.title), ["Analyze recent sessions", "Review commits", "Add a claim"])
    }

    func testTheStartingStateSaysWhenCommitsArentReadOrTheFolderIsntARepository() {
        let unread = ProjectBriefStart.build(name: "Kart", sessionCount: 1, repository: nil, analysed: false, claims: 0, decisions: 0)
        XCTAssertEqual(unread.headline, "Kart · 1 session record")
        XCTAssertTrue(unread.detail.hasPrefix("Commits haven't been read."))
        XCTAssertEqual(unread.actions, [.analyze, .readCommits, .addClaim])
        let notRepo = ActivityRepository(id: "r", name: "dd", root: "/w/dd", observedAt: now, warning: "Not a Git repository, so there are no commits to read.", commitHistoryAvailable: false)
        let plain = ProjectBriefStart.build(name: "dd", sessionCount: 3, repository: notRepo, analysed: false, claims: 0, decisions: 0)
        XCTAssertTrue(plain.detail.hasPrefix("This folder isn't a Git repository."))
        XCTAssertFalse(plain.actions.contains(.readCommits))
    }

    func testOnceEvidenceExistsTheBriefShowsAndMissingRecordsAreOneLine() {
        let analysed = ProjectBriefStart.build(name: "Acme", sessionCount: 4, repository: nil, analysed: true, claims: 0, decisions: 0)
        XCTAssertFalse(analysed.isStarting)
        XCTAssertEqual(analysed.missing, "No acceptance claims or decisions recorded yet.")
        let claimed = ProjectBriefStart.build(name: "Acme", sessionCount: 4, repository: nil, analysed: false, claims: 2, decisions: 0)
        XCTAssertFalse(claimed.isStarting)
        XCTAssertEqual(claimed.missing, "No decisions recorded yet.")
        XCTAssertNil(ProjectBriefStart.build(name: "Acme", sessionCount: 4, repository: nil, analysed: true, claims: 1, decisions: 1).missing)
    }

    // MARK: Drill-down

    func testAFindingOpensTheExactTurnAndToolCallItCameFrom() {
        let s = session("claude:s", project: "/w/kart", turns: [turn("t1", at: day(-1)), turn("t2", at: day(-1).addingTimeInterval(600)), turn("t3", at: day(-1).addingTimeInterval(1_200), openEnded: true)])
        let edit = SessionFinding.Ref(sessionID: "claude:s", recordID: "toolu_edit", at: day(-1).addingTimeInterval(60), note: "Edited tools/laps-test.mjs")
        let rerun = SessionFinding.Ref(sessionID: "claude:s", recordID: "toolu_rerun", at: day(-1).addingTimeInterval(650), note: "Passed")
        XCTAssertEqual(FindingLocator.locate(edit, in: [s]), .init(sessionID: "claude:s", turnID: "t1", itemID: "toolu_edit"))
        XCTAssertEqual(FindingLocator.locate(rerun, in: [s]), .init(sessionID: "claude:s", turnID: "t2", itemID: "toolu_rerun"))
        let gap = SessionFinding.Ref(sessionID: "claude:s", recordID: nil, at: day(-1).addingTimeInterval(1_000), note: "Between turns")
        XCTAssertNil(FindingLocator.locate(gap, in: [s]), "Long after t2 ended and before t3 began: no turn holds it")
        let open = SessionFinding.Ref(sessionID: "claude:s", recordID: nil, at: day(0), note: "In a turn with no recorded end")
        XCTAssertEqual(FindingLocator.locate(open, in: [s])?.turnID, "t3")
        XCTAssertNil(FindingLocator.locate(SessionFinding.Ref(sessionID: "claude:gone", recordID: nil, at: day(-1), note: ""), in: [s]))

        // A short turn inside a long one doesn't hide the long one.
        let long = session("claude:l", project: "/w/kart", turns: [
            ActivityTurn(id: "long", startedAt: day(-1), completedAt: day(-1).addingTimeInterval(1_000), status: "completed"),
            ActivityTurn(id: "nested", startedAt: day(-1).addingTimeInterval(100), completedAt: day(-1).addingTimeInterval(200), status: "completed")])
        let inside = SessionFinding.Ref(sessionID: "claude:l", recordID: nil, at: day(-1).addingTimeInterval(500), note: "")
        XCTAssertEqual(FindingLocator.locate(inside, in: [long])?.turnID, "long")
        XCTAssertEqual(FindingLocator.locate(inside, index: ["claude:l": long])?.turnID, "long")

        let finding = SessionFinding(id: "f1", kind: .passedAfterCheckChanged, sessionID: "claude:s", at: day(-1), subject: "tools/laps-test.mjs", summary: "8 → 16",
                                     numberChanges: [.init(from: "8", to: "16")], count: 1, elapsedSeconds: nil, modelRequests: nil, tokens: nil, evidence: [edit, rerun])
        XCTAssertEqual(FindingLocator.locate(finding, in: [s])?.turnID, "t2", "The finding opens where the check passed")
        XCTAssertEqual(FindingLocator.locate(entryID: "check|f1", findings: [finding], sessions: [s])?.itemID, "toolu_rerun")
        XCTAssertEqual(FindingLocator.locate(entryID: "bar|f1", findings: [finding], sessions: [s])?.turnID, "t2")
        XCTAssertNil(FindingLocator.locate(entryID: "criterion|f1", findings: [finding], sessions: [s]), "Only finding-backed entries resolve")
    }

    // MARK: Today

    func testTodayListsWhatChangedSinceTheLastVisitAndWhatNeedsADecision() throws {
        let ledger = OutcomeLedger(url: nil)
        let laps = try ledger.addClaim(project: "/w/kart", title: "Bots stay out of trouble", criterion: "At most 8 hits", now: day(-10))
        try ledger.addEvidence(claimID: laps.id, rung: .checkedLocally, kind: .check, result: .fail, provenance: .observed, summary: "12 hits", at: day(-9))
        try ledger.changeCriterion(claimID: laps.id, to: "At most 16 hits", rationale: nil, at: day(-1))
        let quiet = try ledger.addClaim(project: "/w/acme", title: "Events reach the partner", criterion: "Partner import accepts them", now: day(-10))
        try ledger.addEvidence(claimID: quiet.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "Producer tests pass", at: day(-9))
        try ledger.addEvidence(claimID: quiet.id, rung: .checkedIndependently, kind: .check, result: .fail, provenance: .observed, summary: "Partner import rejected", at: day(-8))
        try ledger.addDecision(project: "/w/acme", title: "Ship the release separately", rationale: nil, reopenIf: "a full restore fits the window", now: day(-8))

        let digest = TodayDigest.build(ledger: ledger, since: day(-2), now: now, names: { _ in ["/w/kart": "Kart Sim"] })
        XCTAssertEqual(digest.projectsRecorded, 2)
        XCTAssertEqual(digest.changed.map(\.name), ["Kart Sim"], "Only the kart standard moved since the last visit; Acme's records are older")
        XCTAssertTrue(digest.changed[0].changes.contains { $0.kind == .criterionChanged })
        XCTAssertEqual(Set(digest.attention.map(\.kind)), [.failedEvidence, .uncheckedStandard, .reopenCondition])
        XCTAssertTrue(digest.attention.contains { $0.kind == .failedEvidence && $0.text.contains("checked independently failed") && $0.name == "acme" })
        XCTAssertTrue(digest.attention.contains { $0.kind == .uncheckedStandard && $0.text.contains("v2") })
        XCTAssertEqual(Set(digest.needsDecision.map(\.kind)), [.failedEvidence, .uncheckedStandard], "A reopen condition is watched, not a call to make")
        XCTAssertEqual(digest.watching.map(\.kind), [.reopenCondition])

        let firstVisit = TodayDigest.build(ledger: ledger, since: nil, now: now, names: { _ in [:] })
        XCTAssertNil(firstVisit.since)
        XCTAssertEqual(firstVisit.changed.count, 0, "A first visit compares with the last 24 hours, when nothing changed")
    }

    // MARK: Wording from one definition

    func testCommitLinksLeadWithTheStrongerEvidence() {
        XCTAssertEqual(ShippedCodeReport.linkPhrase(strong: 17, linked: 42), "17 tied to an agent by co-author or files · 25 more only by timing")
        XCTAssertEqual(ShippedCodeReport.linkPhrase(strong: 0, linked: 3), "3 tied only by timing")
        XCTAssertEqual(ShippedCodeReport.linkPhrase(strong: 2, linked: 2), "2 tied to an agent by co-author or files")
        XCTAssertEqual(ShippedCodeReport.linkPhrase(strong: 0, linked: 0), "none tied to an agent session")
    }

    func testClaudeTimingIsDescribedOnceAndNeverAsUncounted() {
        XCTAssertTrue(ActivityAnalytics.TimingMethod.sentence.contains("A Claude request is timed from the prompt or tool result"))
        XCTAssertFalse(ActivityAnalytics.TimingMethod.sentence.contains("isn't counted yet"))
    }
}
