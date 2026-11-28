import XCTest
@testable import BridgeCore

final class ProofDiffTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func day(_ days: Double) -> Date { now.addingTimeInterval(days * 86_400) }
    private lazy var since = day(-7)

    private func finding(_ id: String, at: Date, kind: SessionFinding.Kind = .passedAfterCheckChanged) -> SessionFinding {
        SessionFinding(id: id, kind: kind, sessionID: "s", at: at, subject: "tools/laps-test.mjs", summary: "Passed after the check itself was edited: 8 → 16", numberChanges: [.init(from: "8", to: "16")],
                       count: 1, elapsedSeconds: 60, modelRequests: 2, tokens: 1_000, evidence: [])
    }

    private func build(_ ledger: OutcomeLedger, findings: [SessionFinding]? = []) -> ProofDiff {
        ProofDiff.build(claimsThen: ledger.statuses(project: "/p", asOf: since), claimsNow: ledger.statuses(project: "/p"), decisions: ledger.decisions(project: "/p"), findings: findings, since: since, now: now)
    }

    func testWhatBecameTrueSeparatesGainsLossesStandardChangesAndNewWork() throws {
        let ledger = OutcomeLedger(url: nil)
        // A: gains merged and deployed after the window opened.
        let a = try ledger.addClaim(project: "/p", title: "Payments are idempotent", criterion: "A repeat returns the first result", now: day(-10))
        try ledger.addEvidence(claimID: a.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "Payment tests pass", at: day(-9))
        try ledger.addEvidence(claimID: a.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "On main", at: day(-5))
        try ledger.addEvidence(claimID: a.id, rung: .deployed, kind: .deploy, result: .pass, provenance: .declared, summary: "Release live", environment: "production", at: day(-3))
        // B: failed against 8, the standard moved to 16, then passed.
        let b = try ledger.addClaim(project: "/p", title: "Bots stay out of trouble", criterion: "At most 8 hits per run", now: day(-10))
        try ledger.addEvidence(claimID: b.id, rung: .checkedLocally, kind: .check, result: .fail, provenance: .observed, summary: "10, 12 and 10 hits", at: day(-9))
        try ledger.changeCriterion(claimID: b.id, to: "At most 16 hits per run", rationale: "Dense traffic makes some hits unavoidable", at: day(-3))
        try ledger.addEvidence(claimID: b.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "The same runs pass the revised limit", at: day(-2))
        // C: passed under the old standard, then the standard moved with nothing new.
        let c = try ledger.addClaim(project: "/p", title: "Imports finish in time", criterion: "Under 10 minutes", now: day(-10))
        try ledger.addEvidence(claimID: c.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "Took 8 minutes", at: day(-9))
        try ledger.changeCriterion(claimID: c.id, to: "Under 5 minutes", rationale: nil, at: day(-4))
        // D: deployed, then a later failure.
        let d = try ledger.addClaim(project: "/p", title: "Feeds stay in sync", criterion: "Both feeds match", now: day(-10))
        try ledger.addEvidence(claimID: d.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "Feeds matched", at: day(-9))
        try ledger.addEvidence(claimID: d.id, rung: .checkedLocally, kind: .check, result: .fail, provenance: .observed, summary: "Feeds diverged", at: day(-2))
        // E: made inside the window.
        try ledger.addClaim(project: "/p", title: "Backfill is safe to rerun", criterion: "Two runs leave one row", now: day(-2))
        try ledger.addDecision(project: "/p", title: "Ship the schema change separately", rationale: nil, reopenIf: "A full restore fits the window", now: day(-1))

        let diff = build(ledger, findings: [finding("recent", at: day(-2)), finding("old", at: day(-9))])
        func entries(_ kind: ProofDiff.Kind) -> [ProofDiff.Entry] { diff.changes.filter { $0.kind == kind } }

        XCTAssertEqual(diff.changes.first?.kind, .noLongerVerified, "What stopped holding comes first")
        XCTAssertEqual(entries(.noLongerVerified).count, 2)
        XCTAssertTrue(entries(.noLongerVerified).contains { $0.claimTitle == "Imports finish in time" && $0.detail.contains("shown against the earlier standard, and nothing yet against the new one") })
        XCTAssertTrue(entries(.noLongerVerified).contains { $0.claimTitle == "Feeds stay in sync" && $0.detail.contains("failed on") })
        XCTAssertEqual(entries(.criterionChanged).count, 2)
        XCTAssertTrue(entries(.criterionChanged).contains { $0.detail.contains("\"At most 8 hits per run\" became \"At most 16 hits per run\", because Dense traffic") })
        let gained = entries(.newlyVerified)
        XCTAssertEqual(gained.count, 3, "Merged and deployed for A, and checked locally for B under the new standard")
        XCTAssertTrue(gained.contains { $0.claimTitle == "Payments are idempotent" && $0.detail.hasPrefix("Deployed: Release live (production)") })
        XCTAssertTrue(gained.contains { $0.claimTitle == "Bots stay out of trouble" && $0.detail.hasPrefix("Checked locally: The same runs pass the revised limit") })
        XCTAssertEqual(entries(.checkMoved).count, 1, "Only the check that moved inside the window")
        XCTAssertEqual(entries(.newClaim).map(\.claimTitle), ["Backfill is safe to rerun"])
        XCTAssertEqual(entries(.decisionMade).count, 1)
        XCTAssertFalse(diff.unknowns.isEmpty, "Open questions are listed apart from what moved")
        XCTAssertTrue(diff.headline.contains("2 no longer verified") && diff.headline.contains("3 newly verified"), diff.headline)
        XCTAssertEqual(diff.notes, [])
    }

    func testTheEarlierPictureIsRebuiltFromHistoryAndNothingLaterLeaksIn() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "Bots stay out of trouble", criterion: "At most 8 hits per run", now: day(-10))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "Passed at 8", at: day(-9))
        try ledger.changeCriterion(claimID: claim.id, to: "At most 16 hits per run", rationale: nil, at: day(-3))
        try ledger.addEvidence(claimID: claim.id, rung: .deployed, kind: .deploy, result: .pass, provenance: .declared, summary: "Live", at: day(-2))
        try ledger.addClaim(project: "/p", title: "Made later", criterion: "C", now: day(-1))

        let then = ledger.statuses(project: "/p", asOf: day(-5))
        XCTAssertEqual(then.map(\.claim.title), ["Bots stay out of trouble"], "A claim made later didn't exist yet")
        let earlier = try XCTUnwrap(then.first)
        XCTAssertEqual(earlier.claim.criterion, "At most 8 hits per run")
        XCTAssertEqual(earlier.claim.criterionVersion, 1)
        XCTAssertEqual(earlier.highest, .checkedLocally, "The later deployment doesn't leak into the earlier picture")
        XCTAssertTrue(earlier.changes.isEmpty)
        let now = try XCTUnwrap(ledger.status(claimID: claim.id))
        XCTAssertEqual(now.claim.criterion, "At most 16 hits per run")
        XCTAssertEqual(ledger.statuses(project: "/p", asOf: day(-20)).count, 0)
    }

    func testAQuietWindowSaysNothingMovedAndAnUnanalysedProjectSaysWhatItCouldNotSee() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: day(-10))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "ok", at: day(-9))
        let quiet = build(ledger, findings: nil)
        XCTAssertTrue(quiet.isQuiet)
        XCTAssertTrue(quiet.headline.hasPrefix("No claim, standard or decision changed since"), "Unanalysed isn't reported as quiet: \(quiet.headline)")
        XCTAssertTrue(quiet.headline.hasSuffix("checks that moved can't be seen yet"))
        XCTAssertTrue(build(ledger, findings: []).headline.hasPrefix("Nothing about what can be claimed changed since"), "Analyzed and nothing moved")
        XCTAssertEqual(quiet.notes.count, 1)
        XCTAssertTrue(quiet.notes[0].contains("haven't been analyzed"))
        XCTAssertEqual(quiet.unknowns.count, 1)
        let empty = build(OutcomeLedger(url: nil))
        XCTAssertEqual(empty.headline, "No claims are recorded for this project yet, so there is nothing to compare")
    }

    func testARungAboveAFailureIsCappedNotDescribedAsNoLongerEvidenced() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: day(-10))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "ok", at: day(-9))
        try ledger.addEvidence(claimID: claim.id, rung: .deployed, kind: .deploy, result: .pass, provenance: .declared, summary: "Live", at: day(-8))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .fail, provenance: .observed, summary: "Broke", at: day(-2))
        let lost = build(ledger).changes.filter { $0.kind == .noLongerVerified }.map(\.detail)
        XCTAssertTrue(lost.contains { $0.hasPrefix("Checked locally failed on") })
        XCTAssertTrue(lost.contains { $0.contains("Deployed evidence stands, but a failure at checked locally stops it counting") }, "\(lost)")
        XCTAssertFalse(lost.contains { $0.contains("is no longer evidenced") })
    }

    func testAModelOpinionNeverCountsAsNewlyVerifiedAndTheBriefCarriesTheDiff() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: day(-10))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedIndependently, kind: .note, result: .pass, provenance: .assessed, summary: "A model thinks so", at: day(-2))
        let diff = build(ledger)
        XCTAssertFalse(diff.changes.contains { $0.kind == .newlyVerified })
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "ok", at: day(-1))
        var brief = ResumeBrief.build(project: "/p", name: "p", claims: ledger.statuses(), decisions: [], analysis: nil, repository: nil, now: now)
        brief.proofDiff = build(ledger)
        XCTAssertTrue(brief.markdown.contains("## What changed: since "))
        XCTAssertTrue(brief.markdown.contains("Newly verified: T: Checked locally: ok"))
    }
}
