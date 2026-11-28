import XCTest
@testable import BridgeCore

/// The local evidence gate: what a check result is allowed to prove about a claim.
final class VerificationReceiptTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }

    private let treeA = "tree:sha256:" + String(repeating: "a", count: 64)
    private let treeB = "tree:sha256:" + String(repeating: "b", count: 64)
    private let orderCheck = VerificationCheck(name: "Project A finishes after B opens", identity: "ProjectOrderTests/testAFinishesAfterBOpens")
    private let criterionText = "Project A finishes after Project B opens"

    // MARK: Builders

    private func fixture() throws -> (ledger: OutcomeLedger, claim: OutcomeClaim) {
        let ledger = OutcomeLedger(url: nil)
        let claim = try ledger.addClaim(project: "/p/order", title: "A finishes after B opens", criterion: criterionText, now: at(0))
        return (ledger, claim)
    }

    @discardableResult
    private func select(_ ledger: OutcomeLedger, _ claim: OutcomeClaim, artifact: String? = nil, environment: String = "local",
                        check: VerificationCheck? = nil, now: Double) throws -> VerificationTarget {
        let check = check ?? orderCheck
        return try ledger.addVerificationTarget(claimID: claim.id, artifact: artifact ?? treeA, environment: environment,
                                                checkName: check.name, checkIdentity: check.identity, now: at(now))
    }

    private func subject(_ claim: OutcomeClaim, artifact: String? = nil, environment: String = "local", check: VerificationCheck? = nil) -> VerificationSubject {
        VerificationSubject(criterionVersion: claim.criterionVersion, criterionDigest: VerificationFormat.criterionDigest(claim.criterion),
                            artifact: artifact ?? treeA, environment: environment, check: check ?? orderCheck)
    }

    private func receipt(_ claim: OutcomeClaim, target: VerificationTarget, subject: VerificationSubject? = nil, targetID: String? = nil,
                         result: VerificationReceipt.Result = .passed, assertions: Int? = 4, exit: Int? = nil, ranAt: Double, input: String = "result") -> VerificationReceipt {
        VerificationReceipt(claimID: claim.id, targetID: targetID ?? target.id, subject: subject ?? target.subject, result: result,
                            assertionsExecuted: assertions, exitCode: exit, ranAt: at(ranAt), recordedAt: at(ranAt),
                            provenance: .init(importer: "test", inputName: "result.json", inputSHA256: VerificationFormat.sha256(input), sourcePath: nil))
    }

    @discardableResult
    private func record(_ ledger: OutcomeLedger, _ value: VerificationReceipt, now: Double) throws -> VerificationReceipt {
        try ledger.addVerificationReceipt(value, now: at(now))
    }

    private func status(_ ledger: OutcomeLedger, _ claim: OutcomeClaim) throws -> ClaimStatus { try XCTUnwrap(ledger.status(claimID: claim.id)) }

    private func isPassed(_ state: ClaimStatus.Rung?) -> Bool { if case .some(.passed) = state { return true } else { return false } }
    private func isFailed(_ state: ClaimStatus.Rung?) -> Bool { if case .some(.failed) = state { return true } else { return false } }

    private func dispositions(_ status: ClaimStatus) -> [VerificationDisposition] { status.verification.receipts.map(\.disposition) }

    private func isInvalid(_ error: Error) -> Bool {
        if let failure = error as? OutcomeLedger.Failure, case .invalid = failure { return true }
        return false
    }

    // MARK: A receipt must name the selected target

    /// Regression: an otherwise matching receipt whose targetID named another target used to count as a pass.
    func testAMatchingReceiptForAnotherTargetIDDoesNotCount() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        let stray = receipt(claim, target: target, targetID: "vt-" + String(repeating: "0", count: 24), ranAt: 2)
        XCTAssertTrue(stray.isWellFormed, "Everything but the target it names is in order")

        let assessment = VerificationJudge.assess(claim: claim, targets: [target], receipts: [stray], evidence: [])
        XCTAssertEqual(assessment.state, .needsMatchingCheck)
        XCTAssertEqual(assessment.receipts.map(\.disposition), [.otherTarget])
        XCTAssertEqual(assessment.receipts.first?.disposition.title, "Other target")
        XCTAssertTrue(assessment.countedReceipts.isEmpty)

        let derived = OutcomeDerivation.status(claim: claim, evidence: [], changes: [], targets: [target], receipts: [stray])
        XCTAssertEqual(derived.rungs[.checkedLocally], .notEvidenced)
        XCTAssertEqual(derived.highest, .claimed)
    }

    func testTheLedgerRefusesAReceiptPreparedForAnotherTargetAndAHandEditedLineDoesNotCount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let ledger = OutcomeLedger(url: url)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: criterionText, now: at(0))
        let target = try select(ledger, claim, now: 1)
        let stray = receipt(claim, target: target, targetID: "vt-" + String(repeating: "1", count: 24), ranAt: 2)
        XCTAssertThrowsError(try record(ledger, stray, now: 2)) { XCTAssertEqual(($0 as? OutcomeLedger.Failure), .invalid("This result was prepared for a different target than the one now in force.")) }
        XCTAssertTrue(ledger.verificationReceipts().isEmpty)

        // The same stray, written straight into the file: read back, shown, never counted.
        let line = try BridgeJSON.compactEncoder.encode(OutcomeLedger.Entry.verificationReceipt(stray))
        let handle = try FileHandle(forWritingTo: url); try handle.seekToEnd(); try handle.write(contentsOf: line + Data([10])); try handle.close()
        let reread = try XCTUnwrap(OutcomeLedger(url: url).status(claimID: claim.id))
        XCTAssertEqual(reread.verification.state, .needsMatchingCheck)
        XCTAssertEqual(dispositions(reread), [.otherTarget])
    }

    // MARK: A durable scope, not a recycled target

    func testReselectingTheTargetInForceChangesNothing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let ledger = OutcomeLedger(url: url)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: criterionText, now: at(0))
        let first = try select(ledger, claim, now: 1)
        let linesBefore = try String(contentsOf: url).split(separator: "\n").count
        let again = try select(ledger, claim, now: 5)
        XCTAssertEqual(again, first, "The same build, environment, test and standard is the same scope")
        XCTAssertEqual(try String(contentsOf: url).split(separator: "\n").count, linesBefore, "Nothing is appended")
    }

    /// Policy: a scope is the claim plus the exact subject. Going away and coming back restores that
    /// scope's own results, failures included, and never another scope's.
    func testReturningToAnEarlierBuildRestoresItsOwnFailuresAndNothingElse() throws {
        let (ledger, claim) = try fixture()
        let broken = try select(ledger, claim, artifact: treeA, now: 1)
        try record(ledger, receipt(claim, target: broken, result: .failed, assertions: 3, ranAt: 2, input: "broken"), now: 2)
        XCTAssertEqual(try status(ledger, claim).verification.state, .failed)

        let fixed = try select(ledger, claim, artifact: treeB, now: 3)
        XCTAssertNotEqual(fixed.id, broken.id)
        var current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .needsMatchingCheck, "The failure belonged to the other build and is not shown as this one's result")
        XCTAssertEqual(dispositions(current), [.otherBuild])
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced)
        try record(ledger, receipt(claim, target: fixed, result: .passed, assertions: 3, ranAt: 4, input: "fixed"), now: 4)
        XCTAssertEqual(try status(ledger, claim).verification.state, .passed)

        let back = try select(ledger, claim, artifact: treeA, now: 5)
        XCTAssertEqual(back.id, broken.id, "A durable scope ID: the same subject is the same scope")
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .failed, "The earlier failure on this build is not washed out by re-selecting it")
        XCTAssertTrue(isFailed(current.rungs[.checkedLocally]))
        XCTAssertEqual(current.verification.receipts.map(\.disposition), [.counts, .otherBuild])
    }

    func testSelectionsAreOrderedByTheirOwnTimestampsEvenIfTheClockMovedBack() throws {
        let (ledger, claim) = try fixture()
        let first = try select(ledger, claim, artifact: treeA, now: 10)
        let second = try select(ledger, claim, artifact: treeB, now: 5)
        XCTAssertGreaterThan(second.createdAt, first.createdAt)
        XCTAssertEqual(try status(ledger, claim).verification.target?.id, second.id)
    }

    // MARK: Dates

    func testImplausibleDatesNeverReachHashingAndNeverCount() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        for bad in [Double.nan, .infinity, -.infinity, 1e30, -5] {
            var value = receipt(claim, target: target, ranAt: 2)
            value.ranAt = Date(timeIntervalSince1970: bad)
            _ = value.expectedID
            XCTAssertFalse(value.hasPlausibleTimes, "\(bad)")
            XCTAssertFalse(value.isWellFormed, "\(bad)")
            XCTAssertThrowsError(try record(ledger, value, now: 2)) { XCTAssertTrue(self.isInvalid($0), "\(bad)") }
            let assessment = VerificationJudge.assess(claim: claim, targets: [target], receipts: [value], evidence: [])
            XCTAssertEqual(assessment.receipts.map(\.disposition), [.invalidBinding])
        }
        XCTAssertTrue(ledger.verificationReceipts().isEmpty)
        var badTarget = target
        badTarget.createdAt = Date(timeIntervalSince1970: .infinity)
        XCTAssertFalse(badTarget.isWellFormed)
        XCTAssertNil(VerificationFormat.milliseconds(Date(timeIntervalSince1970: .nan)))
    }

    func testAFinishTimeInTheFutureIsRefused() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        XCTAssertThrowsError(try record(ledger, receipt(claim, target: target, ranAt: 120), now: 2))
        XCTAssertNoThrow(try record(ledger, receipt(claim, target: target, ranAt: 2.0 + 4.0 / 60.0), now: 2), "A few seconds of clock skew is tolerated")
    }

    func testEvidenceMustFollowTheTargetByItsOwnTimestampsNotImportOrder() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 10)
        // Imported after the target, but the producer says it ran before the target existed.
        try record(ledger, receipt(claim, target: target, ranAt: 5, input: "early"), now: 11)
        var current = try status(ledger, claim)
        XCTAssertEqual(dispositions(current), [.ranBeforeTarget])
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced)
        XCTAssertEqual(current.verification.receipts.first?.disposition.title, "Ran before the target")
        try record(ledger, receipt(claim, target: target, ranAt: 12, input: "after"), now: 13)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .passed)
        XCTAssertEqual(dispositions(current), [.ranBeforeTarget, .counts])
    }

    // MARK: The acceptance fixture

    func testAMatchingPassAdvancesTheLocalCheck() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        XCTAssertEqual(try status(ledger, claim).highest, .claimed)
        let stored = try record(ledger, receipt(claim, target: target, assertions: 4, exit: 0, ranAt: 2), now: 2)
        let current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .passed)
        XCTAssertEqual(current.highest, .checkedLocally)
        XCTAssertTrue(isPassed(current.rungs[.checkedLocally]))
        XCTAssertEqual(current.evidence.first { $0.rung == .checkedLocally }?.reference, "verification:" + stored.id, "A stable path from the visible proof to the receipt")
        XCTAssertEqual(current.verification.countedReceipts.map(\.id), [stored.id])
        XCTAssertEqual(ledger.verificationReceipts().map(\.id), [stored.id])
    }

    func testAnEarlierFailureFollowedByALaterPassOnAnotherArtifactStaysFailed() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, artifact: treeA, now: 1)
        try record(ledger, receipt(claim, target: target, result: .failed, assertions: 3, ranAt: 2, input: "fail"), now: 2)
        try record(ledger, receipt(claim, target: target, subject: subject(claim, artifact: treeB), result: .passed, ranAt: 3, input: "other-pass"), now: 3)
        let current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .failed)
        XCTAssertTrue(isFailed(current.rungs[.checkedLocally]))
        XCTAssertEqual(dispositions(current), [.counts, .otherBuild])
        XCTAssertEqual(current.verification.receipts.last?.disposition.title, "Other build")
        XCTAssertTrue(current.verification.receipts.last?.reason.contains("Ran on tree bbbbbbbbbbbb") == true)
    }

    func testAPassInAnotherEnvironmentIsNeitherGreenNorAFailure() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, environment: "local", now: 1)
        try record(ledger, receipt(claim, target: target, subject: subject(claim, environment: "staging"), ranAt: 2), now: 2)
        let current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(dispositions(current), [.otherEnvironment])
        XCTAssertEqual(current.verification.receipts.first?.disposition.title, "Other environment")
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced)
        XCTAssertFalse(current.hasFailure)
        XCTAssertEqual(current.highest, .claimed)
    }

    func testARenamedOrVersionedCriterionCannotInheritEarlierResults() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        let stored = try record(ledger, receipt(claim, target: target, ranAt: 2), now: 2)
        XCTAssertEqual(try status(ledger, claim).verification.state, .passed)

        try ledger.changeCriterion(claimID: claim.id, to: "Project A finishes strictly after Project B opens", rationale: "Tighter", at: at(3))
        var current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .targetOutdated)
        XCTAssertEqual(current.verification.headline, "Target is for an older standard")
        XCTAssertEqual(dispositions(current), [.olderStandard])
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced, "Current proof becomes unavailable when the scope changes")
        XCTAssertTrue(current.verification.nextCheck.contains("standard v2"))
        XCTAssertEqual(ledger.verificationReceipts().map(\.id), [stored.id], "The earlier result is kept, not rewritten")

        // Same version number, different words: the digest tells them apart.
        let reworded = receipt(claim, target: target, subject: VerificationSubject(criterionVersion: 2, criterionDigest: VerificationFormat.criterionDigest("something else"),
                                                                                    artifact: treeA, environment: "local", check: orderCheck), ranAt: 4, input: "reworded")
        let judged = VerificationJudge.assess(claim: current.claim, targets: ledger.verificationTargets(), receipts: [reworded], evidence: [])
        XCTAssertEqual(judged.receipts.map(\.disposition), [.olderStandard])
        XCTAssertTrue(judged.receipts[0].reason.contains("wording differs"))

        let renewed = try select(ledger, claim, now: 5)
        XCTAssertNotEqual(renewed.id, target.id, "A new standard is a new scope")
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(renewed.subject.criterionVersion, 2)
    }

    func testAbsentOrZeroAssertionsNeverCountEvenWithExitZero() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        try record(ledger, receipt(claim, target: target, result: .passed, assertions: nil, exit: 0, ranAt: 2, input: "absent"), now: 2)
        try record(ledger, receipt(claim, target: target, result: .passed, assertions: 0, exit: 0, ranAt: 3, input: "zero-pass"), now: 3)
        try record(ledger, receipt(claim, target: target, result: .failed, assertions: 0, exit: 1, ranAt: 4, input: "zero-fail"), now: 4)
        let current = try status(ledger, claim)
        XCTAssertEqual(dispositions(current), [.noAssertions, .noAssertions, .noAssertions])
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced, "Neither green nor a manufactured failure")
        XCTAssertFalse(current.hasFailure)
        XCTAssertEqual(current.verification.receipts[0].disposition.title, "No assertions ran")
        XCTAssertTrue(current.verification.receipts[0].reason.contains("exit code of 0 doesn't count"))
    }

    func testAnEmptyOrInvalidBindingIsRefusedAndNeverCounts() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        let bindings: [(String, VerificationSubject)] = [
            ("empty build", subject(claim, artifact: "")),
            ("placeholder build", subject(claim, artifact: "tree:latest")),
            ("empty environment", subject(claim, environment: "")),
            ("placeholder environment", subject(claim, environment: "unknown")),
            ("no test identity", subject(claim, check: VerificationCheck(name: orderCheck.name, identity: ""))),
            ("no digest", VerificationSubject(criterionVersion: 1, criterionDigest: "", artifact: treeA, environment: "local", check: orderCheck)),
            ("version zero", VerificationSubject(criterionVersion: 0, criterionDigest: VerificationFormat.criterionDigest(criterionText), artifact: treeA, environment: "local", check: orderCheck)),
        ]
        for (label, bound) in bindings {
            let value = receipt(claim, target: target, subject: bound, ranAt: 2, input: label)
            XCTAssertFalse(value.isWellFormed, label)
            XCTAssertThrowsError(try record(ledger, value, now: 2), label)
            let assessment = VerificationJudge.assess(claim: claim, targets: [target], receipts: [value], evidence: [])
            XCTAssertEqual(assessment.receipts.map(\.disposition), [.invalidBinding], label)
            XCTAssertEqual(assessment.state, .needsMatchingCheck, label)
        }
        let current = try status(ledger, claim)
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced)
        XCTAssertFalse(current.hasFailure)
    }

    func testAReceiptEditedByHandNoLongerMatchesItsID() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        var edited = receipt(claim, target: target, result: .failed, ranAt: 2)
        edited.result = .passed
        XCTAssertFalse(edited.hasMatchingID)
        let assessment = VerificationJudge.assess(claim: claim, targets: [target], receipts: [edited], evidence: [])
        XCTAssertEqual(assessment.receipts.map(\.disposition), [.invalidBinding])
        XCTAssertTrue(assessment.receipts[0].reason.contains("ID doesn't match"))
    }

    func testTheSameResultImportedTwiceIsOneReceiptAndOppositeResultsConflict() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        let pass = receipt(claim, target: target, result: .passed, ranAt: 2, input: "pass-file")
        let first = try record(ledger, pass, now: 2)
        let second = try record(ledger, pass, now: 3)
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(ledger.verificationReceipts().count, 1)

        // A second file with the same outcome counts once; the extra one is shown as a duplicate.
        try record(ledger, receipt(claim, target: target, result: .passed, ranAt: 3, input: "pass-file-2"), now: 3)
        var current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .passed)
        XCTAssertEqual(dispositions(current), [.counts, .duplicate(of: first.id)])
        XCTAssertEqual(current.verification.countedReceipts.count, 1)

        try record(ledger, receipt(claim, target: target, result: .failed, ranAt: 4, input: "fail-file"), now: 4)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .conflicting)
        XCTAssertEqual(current.verification.headline, "Conflicting check results")
        XCTAssertTrue(dispositions(current).allSatisfy { $0 == .conflicting })
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced, "Two answers for one build are neither a pass nor a failure")
        XCTAssertFalse(current.hasFailure)
    }

    func testTheSameNameWithADifferentTestIdentityIsADifferentCheck() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        let lookalike = VerificationCheck(name: orderCheck.name, identity: "OtherSuite/testAFinishesAfterBOpens")
        try record(ledger, receipt(claim, target: target, subject: subject(claim, check: lookalike), ranAt: 2), now: 2)
        let current = try status(ledger, claim)
        XCTAssertEqual(dispositions(current), [.otherCheck])
        XCTAssertTrue(current.verification.receipts[0].reason.contains("Same name, different test identity"))
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced)

        let renamed = VerificationCheck(name: "A different name", identity: orderCheck.identity)
        let judged = VerificationJudge.assess(claim: claim, targets: [target], receipts: [receipt(claim, target: target, subject: subject(claim, check: renamed), ranAt: 3)], evidence: [])
        XCTAssertEqual(judged.receipts.map(\.disposition), [.otherCheck], "The identity is what matters, not only the name")
    }

    func testNotesAndModelOnlyEvidenceProduceNeitherGreenNorFailure() throws {
        let (ledger, claim) = try fixture()
        try select(ledger, claim, now: 1)
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .note, result: .pass, provenance: .assessed, summary: "A model thinks the order holds", at: at(2))
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .note, result: .inconclusive, provenance: .declared, summary: "Looked fine", at: at(3))
        let current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(current.highest, .claimed)
        XCTAssertFalse(isPassed(current.rungs[.checkedLocally]))
        XCTAssertFalse(isFailed(current.rungs[.checkedLocally]))
        XCTAssertFalse(current.hasFailure)
    }

    func testAcceptanceByAPersonIsContextAndIndependentOfTheCheck() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .acceptance, result: .pass, provenance: .declared, summary: "Looks right to me", at: at(2))
        var current = try status(ledger, claim)
        XCTAssertEqual(current.verification.acceptance.count, 1)
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced, "Acceptance isn't a check result")
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(current.setAside.map(\.kind), [.acceptance], "It is shown beside the proof, whole")

        try record(ledger, receipt(claim, target: target, result: .failed, assertions: 2, ranAt: 3), now: 3)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .failed, "Accepting something doesn't hide a failing check")
        XCTAssertEqual(current.verification.acceptance.count, 1)

        try ledger.addEvidence(claimID: claim.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "On main", at: at(4))
        XCTAssertTrue(isPassed(try status(ledger, claim).rungs[.merged]), "Other steps keep their own evidence")
    }

    func testWithoutATargetEarlierManualChecksKeepTheirOldMeaningAndAreLabelledUnbound() throws {
        let (ledger, claim) = try fixture()
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .declared, summary: "Ran it by hand", at: at(1))
        var current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .noTarget)
        XCTAssertEqual(current.highest, .checkedLocally, "An old ledger reads exactly as it did")
        XCTAssertEqual(current.verification.unboundEntries.count, 1)
        XCTAssertTrue(current.verification.detail.contains("name no build, environment or test"))
        XCTAssertTrue(current.setAside.isEmpty)
        XCTAssertTrue(current.verification.nextCheck.hasPrefix("Set a target"))

        try select(ledger, claim, now: 2)
        current = try status(ledger, claim)
        XCTAssertEqual(current.highest, .claimed, "Once a target governs the check, only a matching result counts")
        XCTAssertEqual(current.setAside.count, 1)
    }

    // MARK: Old ledgers, history and as-of

    func testAnOldLedgerReloadsUnchangedAndLaterEntriesOnlyAppend() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let old = OutcomeLedger(url: url)
        let claim = try old.addClaim(project: "/p", title: "Old claim", criterion: "Old standard", now: at(0))
        try old.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .declared, summary: "Ran it", at: at(1))
        try old.addEvidence(claimID: claim.id, rung: .deployed, kind: .deploy, result: .pass, provenance: .declared, summary: "Live", at: at(2))
        let before = try Data(contentsOf: url)

        let reloaded = OutcomeLedger(url: url)
        let status = try XCTUnwrap(reloaded.status(claimID: claim.id))
        XCTAssertEqual(status.highest, .deployed)
        XCTAssertEqual(status.verification.state, .noTarget)
        XCTAssertNil(reloaded.readProblem)
        XCTAssertEqual(try Data(contentsOf: url), before, "Reading changes nothing on disk")

        try reloaded.addVerificationTarget(claimID: claim.id, artifact: treeA, environment: "local", checkName: orderCheck.name, checkIdentity: orderCheck.identity, now: at(3))
        let after = try Data(contentsOf: url)
        XCTAssertEqual(after.prefix(before.count), before, "Earlier lines are never rewritten")
        XCTAssertGreaterThan(after.count, before.count)
        XCTAssertTrue(isPassed(try XCTUnwrap(OutcomeLedger(url: url).status(claimID: claim.id)).rungs[.deployed]), "Other steps keep their evidence")
    }

    func testAsOfShowsOnlyWhatWasSelectedAndRecordedByThen() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 10)
        try record(ledger, receipt(claim, target: target, ranAt: 11, input: "later"), now: 20)

        func then(_ minutes: Double) throws -> ClaimStatus { try XCTUnwrap(ledger.statuses(asOf: at(minutes)).first) }
        XCTAssertEqual(try then(5).verification.state, .noTarget, "Before the target was selected")
        XCTAssertNil(try then(5).verification.target)
        XCTAssertEqual(try then(15).verification.state, .needsMatchingCheck, "Selected, nothing recorded yet")
        XCTAssertEqual(try then(15).highest, .claimed)
        let recorded = try then(25)
        XCTAssertEqual(recorded.verification.state, .passed)
        // The producer's own ran-at time (minute 11) doesn't pull the receipt into minute 15.
        XCTAssertTrue(try then(15).verification.receipts.isEmpty)
        XCTAssertEqual(ledger.statuses().first?.verification.state, .passed, "Now still shows the latest")
    }

    func testAsOfBeforeACriterionChangeStillSeesTheOldProof() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        try record(ledger, receipt(claim, target: target, ranAt: 2), now: 2)
        try ledger.changeCriterion(claimID: claim.id, to: "A new bar", rationale: nil, at: at(10))
        XCTAssertEqual(try XCTUnwrap(ledger.statuses(asOf: at(5)).first).verification.state, .passed)
        XCTAssertEqual(try XCTUnwrap(ledger.statuses(asOf: at(15)).first).verification.state, .targetOutdated)
    }

    // MARK: Target validation

    func testATargetMustNameARealBuildEnvironmentAndTest() throws {
        let (ledger, claim) = try fixture()
        func attempt(artifact: String = "commit:a1b2c3d", environment: String = "local", name: String = "Check", identity: String = "Suite/testOne") throws {
            try ledger.addVerificationTarget(claimID: claim.id, artifact: artifact, environment: environment, checkName: name, checkIdentity: identity, now: at(1))
        }
        for bad in ["", "latest", "commit:latest", "main", "commit:abc", "tree:", "HEAD"] {
            XCTAssertThrowsError(try attempt(artifact: bad), bad) { XCTAssertTrue(self.isInvalid($0), bad) }
        }
        XCTAssertThrowsError(try attempt(environment: "unknown"))
        XCTAssertThrowsError(try attempt(environment: " "))
        XCTAssertThrowsError(try attempt(name: ""))
        XCTAssertThrowsError(try attempt(identity: "ab"))
        XCTAssertThrowsError(try attempt(identity: "none"))
        XCTAssertThrowsError(try ledger.addVerificationTarget(claimID: "claim-missing", artifact: "commit:a1b2c3d", environment: "local", checkName: "C", checkIdentity: "Suite/test", now: at(1))) {
            XCTAssertEqual($0 as? OutcomeLedger.Failure, .unknownClaim)
        }
        XCTAssertTrue(ledger.verificationTargets().isEmpty)
        try attempt()
        let frozen = try XCTUnwrap(ledger.verificationTargets(claimID: claim.id).first)
        XCTAssertEqual(frozen.subject.criterionDigest, VerificationFormat.criterionDigest(criterionText))
        XCTAssertEqual(frozen.subject.criterionVersion, 1)
        XCTAssertTrue(frozen.isWellFormed)
    }

    func testAReceiptNeedsATargetAndAKnownClaim() throws {
        let (ledger, claim) = try fixture()
        let phantom = VerificationTarget(claimID: claim.id, subject: subject(claim), note: nil, createdAt: at(1))
        XCTAssertThrowsError(try record(ledger, receipt(claim, target: phantom, ranAt: 2), now: 2)) {
            XCTAssertEqual($0 as? OutcomeLedger.Failure, .invalid("Set a verification target for this claim before importing a result."))
        }
        XCTAssertThrowsError(try record(ledger, receipt(OutcomeClaim(id: "claim-nope", project: "/p", title: "t", criterion: "c", criterionVersion: 1, createdAt: at(0)), target: phantom, ranAt: 2), now: 2)) {
            XCTAssertEqual($0 as? OutcomeLedger.Failure, .unknownClaim)
        }
    }

    // MARK: A broken and a fixed build, end to end through the import path

    private struct OrderSchedule { var aFinishes: Double; var bOpens: Double }

    /// A stand-in for a real check: it executes assertions and reports how many ran.
    private func runOrderCheck(_ schedule: OrderSchedule) -> (passed: Bool, assertions: Int) {
        var assertions = 0, failed = false
        assertions += 1; if !(schedule.aFinishes > schedule.bOpens) { failed = true }
        assertions += 1; if !(schedule.bOpens >= 0) { failed = true }
        assertions += 1; if !schedule.aFinishes.isFinite { failed = true }
        return (!failed, assertions)
    }

    private let zeroTarget = "vt-" + String(repeating: "0", count: 24)

    private func resultFile(_ claim: OutcomeClaim, targetID: String, artifact: String, environment: String = "local", outcome: (passed: Bool, assertions: Int), ranAt: Double) -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let document: [String: Any] = [
            "schema": VerificationImport.schema,
            "target_id": targetID,
            "check": ["name": orderCheck.name, "identity": orderCheck.identity],
            "artifact": artifact,
            "environment": environment,
            "criterion": ["version": claim.criterionVersion, "digest": VerificationFormat.criterionDigest(claim.criterion)],
            "result": outcome.passed ? "passed" : "failed",
            "assertions_executed": outcome.assertions,
            "exit_code": outcome.passed ? 0 : 1,
            "ran_at": formatter.string(from: at(ranAt)),
        ]
        return try! JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    }

    private func importFile(_ data: Data, into ledger: OutcomeLedger, claim: OutcomeClaim, now: Double) throws -> VerificationReceipt {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-input-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("order-check.json")
        try data.write(to: file)
        return try VerificationImport.importFile(at: file, into: ledger, claimID: claim.id, importer: "test", now: at(now))
    }

    func testABrokenBuildFailsAndTheFixedBuildPassesButNeitherBorrowsFromTheOther() throws {
        let (ledger, claim) = try fixture()
        let broken = OrderSchedule(aFinishes: 7, bOpens: 8)
        let fixed = OrderSchedule(aFinishes: 9, bOpens: 8)

        let brokenTarget = try select(ledger, claim, artifact: treeA, now: 1)
        let brokenResult = runOrderCheck(broken)
        XCTAssertFalse(brokenResult.passed)
        let brokenReceipt = try importFile(resultFile(claim, targetID: brokenTarget.id, artifact: treeA, outcome: brokenResult, ranAt: 2), into: ledger, claim: claim, now: 2)
        XCTAssertEqual(brokenReceipt.targetID, brokenTarget.id)
        var current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .failed)
        XCTAssertTrue(current.verification.headline.hasPrefix("Failed:"))
        XCTAssertTrue(isFailed(current.rungs[.checkedLocally]))
        XCTAssertEqual(brokenReceipt.assertionsExecuted, 3)

        let fixedTarget = try select(ledger, claim, artifact: treeB, now: 3)
        XCTAssertEqual(try status(ledger, claim).verification.state, .needsMatchingCheck, "The fix isn't proven until its own check has run")
        let fixedResult = runOrderCheck(fixed)
        XCTAssertTrue(fixedResult.passed)
        // A result produced for the fixed target can't be imported while the broken one is in force, nor the reverse.
        XCTAssertThrowsError(try importFile(resultFile(claim, targetID: brokenTarget.id, artifact: treeA, outcome: brokenResult, ranAt: 4), into: ledger, claim: claim, now: 4))
        try importFile(resultFile(claim, targetID: fixedTarget.id, artifact: treeB, outcome: fixedResult, ranAt: 4), into: ledger, claim: claim, now: 4)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .passed)
        XCTAssertEqual(current.highest, .checkedLocally)

        try select(ledger, claim, artifact: treeA, now: 5)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.state, .failed, "Back on the broken build, the proof is the failure again")
        XCTAssertEqual(ledger.verificationReceipts().count, 2)
    }

    // MARK: Import is strict

    private func importError(_ data: Data) -> String? {
        do {
            _ = try VerificationImport.receipt(from: data, claimID: "claim-x", targetID: zeroTarget, inputName: "r.json", sourcePath: nil, importer: "test", now: at(5))
            return nil
        } catch { return (error as? LocalizedError)?.errorDescription ?? "\(error)" }
    }

    func testTheImporterReadsOnlyTheDocumentedShape() throws {
        let (_, claim) = try fixture()
        let good = resultFile(claim, targetID: zeroTarget, artifact: treeA, outcome: (true, 3), ranAt: 2)
        XCTAssertNil(importError(good))

        func mutate(_ change: (inout [String: Any]) -> Void) -> Data {
            var object = try! JSONSerialization.jsonObject(with: good) as! [String: Any]
            change(&object)
            return try! JSONSerialization.data(withJSONObject: object)
        }
        XCTAssertNotNil(importError(Data("not json".utf8)))
        XCTAssertNotNil(importError(Data("[1]".utf8)))
        XCTAssertTrue(importError(mutate { $0["schema"] = "verification-result/2" })?.contains("schema") == true)
        XCTAssertTrue(importError(mutate { $0["surprise"] = 1 })?.contains("surprise") == true)
        XCTAssertTrue(importError(mutate { $0["check"] = ["name": "n", "identity": "Suite/test", "extra": "x"] })?.contains("check.extra") == true)
        XCTAssertNotNil(importError(mutate { $0.removeValue(forKey: "target_id") }), "A result that names no target is never bound to whichever one is selected")
        XCTAssertTrue(importError(mutate { $0["target_id"] = "latest" })?.contains("target_id") == true)
        XCTAssertTrue(importError(mutate { $0["target_id"] = "vt-" + String(repeating: "1", count: 24) })?.contains("produced for target vt-111111111111111111111111") == true)
        XCTAssertNotNil(importError(mutate { $0["target_id"] = 7 }))
        XCTAssertNotNil(importError(mutate { $0.removeValue(forKey: "artifact") }))
        XCTAssertNotNil(importError(mutate { $0.removeValue(forKey: "criterion") }))
        XCTAssertNotNil(importError(mutate { $0.removeValue(forKey: "ran_at") }))
        XCTAssertNotNil(importError(mutate { $0["result"] = "ok" }))
        XCTAssertNotNil(importError(mutate { $0["result"] = "unknown" }))
        XCTAssertNotNil(importError(mutate { $0["assertions_executed"] = -1 }))
        XCTAssertNotNil(importError(mutate { $0["assertions_executed"] = true }))
        XCTAssertNotNil(importError(mutate { $0["assertions_executed"] = 2.5 }))
        XCTAssertNotNil(importError(mutate { $0["artifact"] = "latest" }))
        XCTAssertNotNil(importError(mutate { $0["environment"] = "" }))
        XCTAssertNotNil(importError(mutate { $0["check"] = ["name": "n", "identity": ""] }))
        XCTAssertNotNil(importError(mutate { $0["criterion"] = ["version": 1, "digest": "abc"] }))
        XCTAssertTrue(importError(mutate { $0["ran_at"] = "9999-12-31T23:59:59.000Z" })?.contains("outside the supported range") == true)
        XCTAssertNotNil(importError(Data(count: VerificationImport.maximumBytes + 1)))
        // A missing count is allowed in the file; it is kept as absent, and an absent count never counts as proof.
        XCTAssertNil(importError(mutate { $0.removeValue(forKey: "assertions_executed") }))
    }

    func testAnImportedReceiptKeepsTheDigestAndPathOfTheFileItCameFrom() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        let data = resultFile(claim, targetID: target.id, artifact: treeA, outcome: (true, 3), ranAt: 2)
        let received = try importFile(data, into: ledger, claim: claim, now: 2)
        XCTAssertEqual(received.provenance.inputSHA256, VerificationFormat.sha256(data))
        XCTAssertEqual(received.provenance.inputName, "order-check.json")
        XCTAssertEqual(received.provenance.kind, .localImport)
        XCTAssertEqual(received.provenance.importer, "test")
        XCTAssertTrue(received.id.hasPrefix("vr-"))
        XCTAssertEqual(received.ranAt, at(2))
        XCTAssertEqual(received.recordedAt, at(2))
        // The same file again, any later: one receipt.
        let again = try importFile(data, into: ledger, claim: claim, now: 9)
        XCTAssertEqual(again.id, received.id)
        XCTAssertEqual(ledger.verificationReceipts().count, 1)
    }

    func testImportingNeedsATargetAndARegularFile() throws {
        let (ledger, claim) = try fixture()
        let data = resultFile(claim, targetID: zeroTarget, artifact: treeA, outcome: (true, 3), ranAt: 2)
        XCTAssertThrowsError(try importFile(data, into: ledger, claim: claim, now: 2)) {
            XCTAssertEqual(($0 as? VerificationImport.Failure)?.message, "Set a verification target for this claim before importing a result.")
        }
        try select(ledger, claim, now: 1)
        XCTAssertThrowsError(try VerificationImport.importFile(at: FileManager.default.temporaryDirectory, into: ledger, claimID: claim.id, importer: "test", now: at(2)))
        XCTAssertThrowsError(try VerificationImport.importFile(at: FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).json"),
                                                               into: ledger, claimID: claim.id, importer: "test", now: at(2)))
    }

    // MARK: A result belongs to the target it names

    func testAResultExportedForOneClaimIsNotRebondedToAnotherThroughTheFileImporter() throws {
        let ledger = OutcomeLedger(url: nil)
        let a = try ledger.addClaim(project: "/p/order", title: "Order A", criterion: criterionText, now: at(0))
        let b = try ledger.addClaim(project: "/p/order", title: "Order B", criterion: criterionText, now: at(0))
        let targetA = try select(ledger, a, now: 1)
        let targetB = try select(ledger, b, now: 1)
        XCTAssertEqual(targetA.subject, targetB.subject, "Byte-identical standard, build, environment and check")
        XCTAssertNotEqual(targetA.id, targetB.id, "The claim is part of the target's identity")

        let exportedForA = resultFile(a, targetID: targetA.id, artifact: treeA, outcome: (true, 3), ranAt: 2)
        XCTAssertThrowsError(try importFile(exportedForA, into: ledger, claim: b, now: 2)) {
            let message = ($0 as? VerificationImport.Failure)?.message ?? ""
            XCTAssertTrue(message.contains("produced for target \(targetA.id)"), message)
            XCTAssertTrue(message.contains("in force for this claim is \(targetB.id)"), message)
        }
        XCTAssertTrue(ledger.verificationReceipts(claimID: b.id).isEmpty, "Nothing was recorded, and nothing was rewritten to fit")
        XCTAssertEqual(ledger.status(claimID: b.id)?.verification.state, .needsMatchingCheck)
        XCTAssertEqual(ledger.status(claimID: b.id)?.rungs[.checkedLocally], .notEvidenced)

        let received = try importFile(exportedForA, into: ledger, claim: a, now: 2)
        XCTAssertEqual(received.targetID, targetA.id)
        XCTAssertEqual(ledger.status(claimID: a.id)?.verification.state, .passed)
        XCTAssertEqual(ledger.status(claimID: b.id)?.verification.state, .needsMatchingCheck, "A's proof is not B's")
    }

    func testAResultForTheRightTargetThatRanOnAnotherBuildIsKeptAndExplained() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, artifact: treeA, now: 1)
        let received = try importFile(resultFile(claim, targetID: target.id, artifact: treeB, outcome: (true, 3), ranAt: 2), into: ledger, claim: claim, now: 2)
        XCTAssertEqual(received.targetID, target.id, "The file's own binding is kept, not rewritten")
        XCTAssertEqual(received.subject.artifact, treeB, "What it says it ran on is kept as stated")
        let current = try status(ledger, claim)
        XCTAssertEqual(dispositions(current), [.otherBuild])
        XCTAssertEqual(current.verification.receipts.first?.disposition.title, "Other build")
        XCTAssertEqual(current.verification.state, .needsMatchingCheck)
        XCTAssertEqual(current.rungs[.checkedLocally], .notEvidenced)
        XCTAssertFalse(current.hasFailure)
    }

    func testAResultForAnEarlierTargetIsRefusedAfterTheTargetMovedOn() throws {
        let (ledger, claim) = try fixture()
        let first = try select(ledger, claim, artifact: treeA, now: 1)
        let file = resultFile(claim, targetID: first.id, artifact: treeA, outcome: (true, 3), ranAt: 2)
        try select(ledger, claim, artifact: treeB, now: 3)
        XCTAssertThrowsError(try importFile(file, into: ledger, claim: claim, now: 4)) {
            XCTAssertTrue((($0 as? VerificationImport.Failure)?.message ?? "").contains("wasn't imported"))
        }
        XCTAssertTrue(ledger.verificationReceipts().isEmpty)
    }

    func testTheDocumentedFixturesAreReadAsDescribed() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { root.deleteLastPathComponent() }
        let directory = root.appendingPathComponent("tests/fixtures/verification/v1")
        let targetID = "vt-0123456789abcdef01234567"
        func read(_ name: String) throws -> VerificationReceipt {
            try VerificationImport.receipt(from: Data(contentsOf: directory.appendingPathComponent(name)), claimID: "claim-x", targetID: targetID,
                                           inputName: name, sourcePath: nil, importer: "test", now: at(10))
        }
        let broken = try read("broken-fails.json")
        XCTAssertEqual(broken.result, .failed)
        XCTAssertEqual(broken.assertionsExecuted, 3)
        XCTAssertEqual(broken.targetID, targetID)
        XCTAssertEqual(try read("fixed-passes.json").result, .passed)
        let zero = try read("exit-zero-no-assertions.json")
        XCTAssertEqual(zero.assertionsExecuted, 0)
        XCTAssertEqual(zero.exitCode, 0)
        XCTAssertEqual(try read("right-target-other-build.json").subject.artifact, "tree:sha256:" + String(repeating: "3", count: 64))
        XCTAssertThrowsError(try read("other-target.json")) {
            XCTAssertTrue(($0 as? VerificationImport.Failure)?.message.contains("produced for target vt-fedcba9876543210fedcba98") == true)
        }
    }

    func testCopiedTargetDetailsContainWhatARunnerNeedsAndRoundTripThroughTheImporter() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        let details = target.runnerDetails
        for expected in [target.id, target.subject.criterionDigest, treeA, "local", orderCheck.identity, orderCheck.name, "verification-result/1"] {
            XCTAssertTrue(details.contains(expected), expected)
        }
        let open = try XCTUnwrap(details.firstIndex(of: "{"))
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(details[open...].utf8)) as? [String: Any])
        XCTAssertEqual(document["target_id"] as? String, target.id)
        document["result"] = "passed"
        document["assertions_executed"] = 2
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        document["ran_at"] = formatter.string(from: at(2))
        let file = try JSONSerialization.data(withJSONObject: document)
        _ = try importFile(file, into: ledger, claim: claim, now: 2)
        XCTAssertEqual(try status(ledger, claim).verification.state, .passed, "A runner given only the copied details produces a result that counts")
    }

    // MARK: The ledger file's first write

    func testTwoWritersCreatingABrandNewLedgerNeverLoseAnEntry() throws {
        for round in 0 ..< 25 {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-first-\(round)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("outcome-ledger.jsonl")
            let writers = [OutcomeLedger(url: url), OutcomeLedger(url: url)]
            let lock = NSLock()
            var failures: [Error] = []
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do { try writers[index].addClaim(project: "/p", title: "claim \(index)", criterion: "standard \(index)", now: self.at(Double(index))) }
                catch { lock.lock(); failures.append(error); lock.unlock() }
            }
            XCTAssertTrue(failures.isEmpty, "\(failures)")
            let fresh = OutcomeLedger(url: url)
            XCTAssertNil(fresh.readProblem)
            XCTAssertEqual(fresh.statuses().map(\.claim.title).sorted(), ["claim 0", "claim 1"], "round \(round)")
            XCTAssertEqual(try String(contentsOf: url).split(separator: "\n").count, 2, "round \(round)")
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
    }

    // MARK: How the reason and the next step are worded

    func testTheWordsShownForEachStateNameBothSidesAndTheNextCheck() throws {
        let (ledger, claim) = try fixture()
        var current = try status(ledger, claim)
        XCTAssertEqual(current.verification.headline, "No verification target set")
        XCTAssertTrue(current.verification.nextCheck.hasPrefix("Set a target: the build, environment and named check"))

        let target = try select(ledger, claim, now: 1)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.headline, "Needs a matching check")
        XCTAssertEqual(current.verification.detail, "No result has been recorded for this target.")
        XCTAssertEqual(current.verification.nextCheck, "Run Project A finishes after B opens on tree aaaaaaaaaaaa in local, then import its structured result. It has to report at least one assertion.")

        try record(ledger, receipt(claim, target: target, subject: subject(claim, environment: "staging"), ranAt: 2, input: "env"), now: 2)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.detail, "1 result is recorded, none matching. Latest: other environment. Ran in staging; the target is local.")

        try record(ledger, receipt(claim, target: target, result: .passed, assertions: 1, ranAt: 3, input: "ok"), now: 3)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.headline, "Verified: Project A finishes after B opens passed")
        XCTAssertEqual(current.verification.detail, "On tree aaaaaaaaaaaa in local, 1 assertion ran. This covers that build and environment only.")
        XCTAssertEqual(current.verification.receipts.last?.reason, "Matches the target: Project A finishes after B opens passed on tree aaaaaaaaaaaa in local, 1 assertion.")

        try record(ledger, receipt(claim, target: target, result: .failed, assertions: 2, ranAt: 4, input: "bad"), now: 4)
        current = try status(ledger, claim)
        XCTAssertEqual(current.verification.headline, "Conflicting check results")
        XCTAssertEqual(current.verification.detail, "Results for the same build, environment and check disagree (1 passed, 1 failed), so neither counts.")
    }

    func testAFailureNamesWhatToDoNext() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        try record(ledger, receipt(claim, target: target, result: .failed, assertions: 3, ranAt: 2), now: 2)
        let proof = try status(ledger, claim).verification
        XCTAssertEqual(proof.headline, "Failed: Project A finishes after B opens")
        XCTAssertEqual(proof.detail, "It failed on tree aaaaaaaaaaaa in local with 3 assertions run. A pass on another build or environment doesn't change that.")
        XCTAssertTrue(proof.nextCheck.hasPrefix("Fix the problem, set a target for the fixed build"))
    }

    // MARK: The brief

    func testTheBriefStatesWhatEachCheckProvesAndPointsAtTheReceipt() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        var brief = ResumeBrief.build(project: "/p/order", name: "order", claims: ledger.statuses(project: "/p/order"), decisions: [], analysis: nil, repository: nil, now: at(5))
        XCTAssertTrue(brief.open.contains { $0.contains("needs a matching check") })
        XCTAssertTrue(brief.nextCheck?.contains("Run Project A finishes after B opens on tree aaaaaaaaaaaa") == true)

        let stored = try record(ledger, receipt(claim, target: target, ranAt: 2), now: 2)
        brief = ResumeBrief.build(project: "/p/order", name: "order", claims: ledger.statuses(project: "/p/order"), decisions: [], analysis: nil, repository: nil, now: at(5))
        XCTAssertTrue(brief.verification.first?.contains("Verified: Project A finishes after B opens passed") == true)
        XCTAssertTrue(brief.verification.first?.contains("Receipt: " + stored.id) == true)
        XCTAssertTrue(brief.markdown.contains("## What each check proves"))
        XCTAssertTrue(brief.reusable.first?.contains("verification:" + stored.id) == true)
        XCTAssertFalse(brief.open.contains { $0.contains("needs a matching check") })
    }

    func testTheBriefLabelsOldUnboundChecksInsteadOfCountingThemAsProof() throws {
        let (ledger, claim) = try fixture()
        try ledger.addEvidence(claimID: claim.id, rung: .checkedLocally, kind: .check, result: .pass, provenance: .declared, summary: "By hand", at: at(1))
        let brief = ResumeBrief.build(project: "/p/order", name: "order", claims: ledger.statuses(project: "/p/order"), decisions: [], analysis: nil, repository: nil, now: at(5))
        XCTAssertTrue(brief.verification.first?.contains("name no build, environment or test") == true)
    }

    func testAFailedCheckIsNotDescribedAsPassingEarlier() throws {
        let (ledger, claim) = try fixture()
        let target = try select(ledger, claim, now: 1)
        try record(ledger, receipt(claim, target: target, result: .failed, assertions: 3, ranAt: 2), now: 2)
        let brief = ResumeBrief.build(project: "/p/order", name: "order", claims: ledger.statuses(project: "/p/order"), decisions: [], analysis: nil, repository: nil, now: at(5))
        XCTAssertFalse(brief.open.contains { $0.contains("after it passed earlier") })
        XCTAssertTrue(brief.open.contains { $0.contains("failed: project a finishes after b opens") })
    }

    // MARK: Two writers on one file

    func testALaterWriterIsReadByAnOpenLedgerWithoutLosingAnything() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let app = OutcomeLedger(url: url)
        let claim = try app.addClaim(project: "/p", title: "T", criterion: criterionText, now: at(0))
        XCTAssertEqual(app.statuses().count, 1)

        let cli = OutcomeLedger(url: url)
        let target = try cli.addVerificationTarget(claimID: claim.id, artifact: treeA, environment: "local", checkName: orderCheck.name, checkIdentity: orderCheck.identity, now: at(1))
        try cli.addVerificationReceipt(receipt(claim, target: target, ranAt: 2), now: at(2))

        XCTAssertNil(app.status(claimID: claim.id)?.verification.target, "Not read until it refreshes")
        XCTAssertTrue(app.refreshFromDisk())
        XCTAssertEqual(app.status(claimID: claim.id)?.verification.state, .passed)
        XCTAssertFalse(app.refreshFromDisk(), "Nothing new, nothing changed")

        // The app writes next: it reads what the other writer added first, then appends.
        try app.addEvidence(claimID: claim.id, rung: .merged, kind: .commit, result: .pass, provenance: .observed, summary: "On main", at: at(3))
        let fresh = OutcomeLedger(url: url)
        let status = try XCTUnwrap(fresh.status(claimID: claim.id))
        XCTAssertEqual(status.verification.state, .passed)
        XCTAssertTrue(isPassed(status.rungs[.merged]))
        XCTAssertNil(fresh.readProblem)
        let lines = try String(contentsOf: url).split(separator: "\n")
        XCTAssertEqual(lines.count, 4, "claim, target, receipt, evidence: and nothing rewritten")
    }

    func testConcurrentWritersNeverInterleaveOrDropALine() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let seed = OutcomeLedger(url: url)
        let claim = try seed.addClaim(project: "/p", title: "T", criterion: criterionText, now: at(0))
        let writers = [OutcomeLedger(url: url), OutcomeLedger(url: url)]
        let failures = NSLock()
        var failed = 0
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            do {
                try writers[index % 2].addEvidence(claimID: claim.id, rung: .merged, kind: .note, result: .pass, provenance: .declared, summary: "entry \(index)", at: self.at(Double(index)))
            } catch { failures.lock(); failed += 1; failures.unlock() }
        }
        XCTAssertEqual(failed, 0)
        let fresh = OutcomeLedger(url: url)
        XCTAssertNil(fresh.readProblem, "Every line is whole")
        XCTAssertEqual(try XCTUnwrap(fresh.status(claimID: claim.id)).evidence.count, 40)
        XCTAssertEqual(try String(contentsOf: url).split(separator: "\n").count, 41)
        writers[0].refreshFromDisk()
        XCTAssertEqual(writers[0].status(claimID: claim.id)?.evidence.count, 40)
    }

    func testAHandEditedTargetLineIsLeftOutAndCounted() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("outcome-ledger.jsonl")
        let ledger = OutcomeLedger(url: url)
        let claim = try ledger.addClaim(project: "/p", title: "T", criterion: criterionText, now: at(0))
        var forged = VerificationTarget(claimID: claim.id, subject: subject(claim), note: nil, createdAt: at(1))
        forged.subject.environment = "production"
        let line = try BridgeJSON.compactEncoder.encode(OutcomeLedger.Entry.verificationTarget(forged))
        let handle = try FileHandle(forWritingTo: url); try handle.seekToEnd(); try handle.write(contentsOf: line + Data([10])); try handle.close()
        let reread = OutcomeLedger(url: url)
        XCTAssertTrue(reread.verificationTargets().isEmpty)
        XCTAssertTrue(reread.readProblem?.hasPrefix("1 ledger entry couldn't be read") == true)
        XCTAssertEqual(reread.status(claimID: claim.id)?.verification.state, .noTarget)
    }
}
