import XCTest
@testable import BridgeCore

final class OutcomeLedgerTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }

    /// Acme, November 24: the release shipped; the live feed was verified; Northwind's
    /// import never was. One green badge would hide where the evidence stops.
    func testTheReleaseShippedAndTheFeedWasVerifiedButThePartnerImportWasNot() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p/acme-web", title: "Draft events reach Northwind", criterion: "Five draft revisions appear in the live feed and Northwind imports them", now: at(0))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "Saved draft reopens with no category", environment: "local", at: at(1))
        try ledger.addEvidence(claimID: claim.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "On main", subject: "a1b2c3d", at: at(2))
        try ledger.addEvidence(claimID: claim.id, rung: .deployed, kind: .deploy, result: .pass, provenance: .declared, summary: "Release 0badf00d live", subject: "0badf00d", environment: "production", at: at(3))
        try ledger.addEvidence(claimID: claim.id, rung: .deployed, kind: .receipt, result: .pass, provenance: .declared, summary: "Both feeds returned the five revisions", environment: "production", at: at(4))
        let status = try XCTUnwrap(ledger.status(claimID: claim.id))
        XCTAssertEqual(status.highest, .deployed)
        XCTAssertEqual(status.boundary, .confirmedExternally, "The evidence stops before the outside world confirms it")
        XCTAssertEqual(status.rungs[.confirmedExternally], .notEvidenced)
        XCTAssertEqual(status.rungs[.checkedIndependently], .notEvidenced, "Nobody independent checked it; that gap shows even though higher rungs have evidence")
        XCTAssertEqual(OutcomeRung.confirmedExternally.missing, "No outside confirmation")
    }

    func testAModelOpinionNeverRaisesARung() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: at(0))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedIndependently, kind: .note, result: .pass, provenance: .assessed, summary: "A model thinks it holds", at: at(1))
        let status = try XCTUnwrap(ledger.status(claimID: claim.id))
        XCTAssertEqual(status.highest, .claimed)
        XCTAssertFalse(status.hasStandingPass)
        XCTAssertEqual(status.rungs[.checkedIndependently], .opinionOnly(at: at(1)))
        XCTAssertFalse(EvidenceProvenance.assessed.canRaiseARung)
        XCTAssertTrue(EvidenceProvenance.observed.canRaiseARung && EvidenceProvenance.declared.canRaiseARung)
    }

    func testProjectChooserCountsOnlyActualStandingPasses() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: at(0))
        XCTAssertFalse(try XCTUnwrap(ledger.status(claimID: claim.id)).hasStandingPass)
        try ledger.addEvidence(claimID: claim.id, rung: .deployed, kind: .deploy, result: .pass,
                               provenance: .observed, summary: "Deployment observed", at: at(1))
        XCTAssertTrue(try XCTUnwrap(ledger.status(claimID: claim.id)).hasStandingPass)
        try ledger.addEvidence(claimID: claim.id, rung: .checkedIndependently, kind: .check, result: .fail,
                               provenance: .observed, summary: "Independent check failed", at: at(2))
        let capped = try XCTUnwrap(ledger.status(claimID: claim.id))
        XCTAssertEqual(capped.highest, .checkedLocally)
        XCTAssertFalse(capped.hasStandingPass, "The cap does not invent a local pass")
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass,
                               provenance: .observed, summary: "Local check explicitly passed", at: at(3))
        XCTAssertTrue(try XCTUnwrap(ledger.status(claimID: claim.id)).hasStandingPass)
        try ledger.changeCriterion(claimID: claim.id, to: "New criterion", rationale: nil, at: at(4))
        XCTAssertFalse(try XCTUnwrap(ledger.status(claimID: claim.id)).hasStandingPass)
    }

    func testALaterFailureOverturnsAnEarlierPassAndCapsTheRungsAboveIt() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: at(0))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "ok", at: at(1))
        try ledger.addEvidence(claimID: claim.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "merged", at: at(2))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .fail, provenance: .observed, summary: "regressed", at: at(3))
        let status = try XCTUnwrap(ledger.status(claimID: claim.id))
        XCTAssertTrue(status.hasFailure)
        XCTAssertEqual(status.highest, .claimed, "Merged does not stand over a failed local check")
        XCTAssertEqual(status.boundary, .checkedLocally)
    }

    func testChangingTheCriterionKeepsOldEvidenceAndSaysItWasMeasuredAgainstTheOldBar() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "Bots stay out of trouble", criterion: "At most 8 hits per bot run", now: at(0))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .fail, provenance: .observed, summary: "10, 12 and 10 hits", at: at(1))
        let change = try ledger.changeCriterion(claimID: claim.id, to: "At most 16 hits per bot run", rationale: "Dense traffic makes some contact unavoidable", at: at(2))
        XCTAssertEqual(change.version, 2)
        XCTAssertEqual(change.previous, "At most 8 hits per bot run")
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "10, 12 and 10 hits pass the new bar", at: at(3))
        let status = try XCTUnwrap(ledger.status(claimID: claim.id))
        XCTAssertEqual(status.claim.criterionVersion, 2)
        XCTAssertEqual(status.staleEvidence.count, 1, "The failure against the original bar is kept and marked as older")
        XCTAssertEqual(status.staleEvidence.first?.result, .fail)
        XCTAssertEqual(status.changes.map(\.version), [2])
        XCTAssertEqual(status.highest, .checkedLocally)
    }

    func testTheLedgerIsAppendOnlyOwnerOnlyAndSurvivesARestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let first = OutcomeLedger(url: url)
        let claim = try first.addClaim(project: "/p", title: "A claim", criterion: "A standard", now: at(0))
        try first.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .observed, summary: "ok", at: at(1))
        try first.changeCriterion(claimID: claim.id, to: "A higher standard", rationale: nil, at: at(2))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let lines = try String(contentsOf: url).split(separator: "\n")
        XCTAssertEqual(lines.count, 4, "Claim, evidence, change, and the claim as changed: nothing is rewritten")
        let again = OutcomeLedger(url: url).statuses()
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(again.first?.claim.criterion, "A higher standard")
        XCTAssertEqual(again.first?.evidence.count, 1)
    }

    func testAFailedWriteNeverShowsAsSavedAndAnUnreadableFileIsNotShownAsEmpty() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        // A directory where the file should be: every write fails.
        let blocked = directory.appendingPathComponent("blocked.jsonl")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let ledger = OutcomeLedger(url: blocked)
        XCTAssertThrowsError(try ledger.addClaim(project: "/p", title: "T", criterion: "C"))
        XCTAssertTrue(ledger.statuses().isEmpty, "Nothing appears that isn't on disk")
        XCTAssertNotNil(ledger.readProblem)

        // Too large to read: shown as a problem, and nothing new is appended on top of it.
        let big = directory.appendingPathComponent("big.jsonl")
        try Data(count: OutcomeLedger.maximumBytes + 1).write(to: big)
        let oversized = OutcomeLedger(url: big)
        XCTAssertNotNil(oversized.readProblem)
        XCTAssertThrowsError(try oversized.addClaim(project: "/p", title: "T", criterion: "C")) { XCTAssertEqual($0 as? OutcomeLedger.Failure, .unreadable) }

        // An entry this version can't read is counted and left out, not silently dropped.
        let mixed = directory.appendingPathComponent("mixed.jsonl")
        let good = OutcomeLedger(url: mixed)
        try good.addClaim(project: "/p", title: "T", criterion: "C")
        let handle = try FileHandle(forWritingTo: mixed); try handle.seekToEnd(); try handle.write(contentsOf: Data("{\"future\":{}}\n".utf8)); try handle.close()
        let reread = OutcomeLedger(url: mixed)
        XCTAssertEqual(reread.statuses().count, 1)
        XCTAssertTrue(reread.readProblem?.hasPrefix("1 ledger entry couldn't be read") == true)
    }

    func testAForecastClosesOnceAndALaterEntryCannotMoveItsRange() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let ledger = OutcomeLedger(url: url)
        let forecast = try ledger.addForecast(project: "/p", title: "Dec trial", metric: .days, low: 3, high: 5, basis: nil, now: at(0))
        try ledger.closeForecast(id: forecast.id, actual: 4, now: at(10))
        XCTAssertThrowsError(try ledger.closeForecast(id: forecast.id, actual: 9)) { XCTAssertEqual($0 as? OutcomeLedger.Failure, .alreadyClosed) }
        // A hand-written line that tries to widen the frozen range is ignored on reading.
        var moved = forecast; moved.low = 1; moved.high = 20; moved.actual = 4; moved.closedAt = at(11)
        let line = try BridgeJSON.compactEncoder.encode(OutcomeLedger.Entry.forecast(moved))
        let handle = try FileHandle(forWritingTo: url); try handle.seekToEnd(); try handle.write(contentsOf: line + Data([10])); try handle.close()
        let reread = try XCTUnwrap(OutcomeLedger(url: url).forecasts().first)
        XCTAssertEqual(reread.low, 3); XCTAssertEqual(reread.high, 5); XCTAssertEqual(reread.actual, 4)
    }

    func testARungAboveAGapSaysWhatWasNeverEvidenced() throws {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: "C", now: at(0))
        try ledger.addEvidence(claimID: claim.id, rung: .deployed, kind: .deploy, result: .pass, provenance: .declared, summary: "Live", at: at(1))
        let status = try XCTUnwrap(ledger.status(claimID: claim.id))
        XCTAssertEqual(status.highest, .deployed)
        XCTAssertEqual(status.unevidencedBelow, [.checkedLocally, .checkedIndependently, .merged])
        let brief = ResumeBrief.build(project: "/p", name: "p", claims: [status], decisions: [], analysis: nil, repository: nil, now: at(2))
        XCTAssertTrue(brief.verified[0].contains("nothing recorded for checked locally, checked independently, merged"))
        XCTAssertTrue(brief.reusable[0].hasPrefix("T, deployed: Live"))
    }

    func testEmptyTextAndUnknownClaimsAreRefused() throws {
        let ledger = OutcomeLedger(url: nil)
        XCTAssertThrowsError(try ledger.addClaim(project: "/p", title: "  ", criterion: "C")) { XCTAssertEqual($0 as? OutcomeLedger.Failure, .empty("A claim's title")) }
        XCTAssertThrowsError(try ledger.addEvidence(claimID: "nope", rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "x")) { XCTAssertEqual($0 as? OutcomeLedger.Failure, .unknownClaim) }
        let claim = try ledger.addClaim(project: "/p", title: "T\u{0}\u{7}", criterion: "C")
        XCTAssertEqual(claim.title, "T", "Control characters are stripped")
    }

    func testStatusesCanBeScopedToAProject() throws {
        let ledger = OutcomeLedger(url: nil)
        try ledger.addClaim(project: "/a", title: "A", criterion: "x", now: at(0))
        try ledger.addClaim(project: "/b", title: "B", criterion: "y", now: at(1))
        XCTAssertEqual(ledger.statuses(project: "/a").map(\.claim.title), ["A"])
        XCTAssertEqual(ledger.statuses().map(\.claim.title), ["B", "A"], "Newest first")
    }

    func testARungIsSavedByNameSoReorderingTheLadderCannotChangeAnOldLine() throws {
        let data = try BridgeJSON.compactEncoder.encode(["rung": OutcomeRung.checkedIndependently])
        XCTAssertEqual(String(data: data, encoding: .utf8), "{\"rung\":\"checked_independently\"}")
        let back = try BridgeJSON.decoder.decode([String: OutcomeRung].self, from: Data("{\"rung\":\"confirmed_externally\"}".utf8))
        XCTAssertEqual(back["rung"], .confirmedExternally)
        XCTAssertThrowsError(try BridgeJSON.decoder.decode([String: OutcomeRung].self, from: Data("{\"rung\":\"shipped\"}".utf8)), "An unknown rung is refused, not guessed")
        XCTAssertThrowsError(try BridgeJSON.decoder.decode([String: OutcomeRung].self, from: Data("{\"rung\":4}".utf8)), "A bare number no longer means anything")
    }
}
