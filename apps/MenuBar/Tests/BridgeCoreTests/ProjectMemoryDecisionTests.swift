import XCTest
@testable import BridgeCore

final class ProjectMemoryDecisionTests: XCTestCase {
    typealias D = ProjectMemoryDecision
    private let period = "2026-11-28"
    private func contract(_ kind: D.Kind, _ requirements: [String]) -> D.Contract {
        .init(kind: kind, owner: "owner", deadline: kind == .searchDemo ? "2026-12-01" : nil,
              artifact: "candidate-1", environment: kind == .practiceSweep || kind == .practiceIndependentDecision ? "Practice" : "local",
              requirements: requirements, effectivePeriod: period, reopenWhen: ["artifact changes"],
              manifestID: kind == .searchPromotion ? "manifest-digest-1" : nil,
              importTargets: kind == .partnerImport ? .init(revisions: ["r1", "r2", "r3", "r4", "r5"], sourceDigest: String(repeating: "a", count: 64), sourceVerified: true) : nil)
    }
    private func receipt(_ c: D.Contract, _ criterion: String, _ outcome: D.Outcome = .pass,
                         kind: D.EvidenceKind = .acceptance, authority: D.Authority = .builder,
                         artifact: String? = nil, environment: String? = nil,
                         period: String? = nil, source: String = "/synthetic/receipt") -> D.Receipt {
        .init(identity: .init(artifact: artifact ?? c.artifact, environment: environment ?? c.environment, criterion: criterion),
              outcome: outcome, kind: kind, authority: authority,
              provenance: .init(locator: source, observedAt: "2026-11-28", effectivePeriod: period ?? self.period), manifestID: c.manifestID)
    }
    func testFrozenBaselineAndPromotionBoundary() {
        let demo = contract(.searchDemo, D.searchDemoCriteria)
        let desktop = receipt(demo, "desktop")
        let partial = D.evaluate(demo, receipts: [desktop], branchSchema: "0098", productionSchema: "0099")
        XCTAssertEqual(partial.status, .unconfirmed)
        XCTAssertTrue(partial.missing.contains("phone"))
        XCTAssertFalse(partial.prerequisiteMismatch)
        XCTAssertEqual(partial.deadline, "2026-12-01")
        XCTAssertEqual(partial.evidence.map(\.locator), ["/synthetic/receipt"])
        XCTAssertEqual(partial.reopenWhen, ["artifact changes"])
        let completed = demo.requirements.map { receipt(demo, $0) }
        XCTAssertEqual(D.evaluate(demo, receipts: completed, branchSchema: "0098", productionSchema: "0099").status, .ready)
        let incomplete = contract(.searchDemo, ["desktop"])
        let incompleteResult = D.evaluate(incomplete, receipts: [receipt(incomplete, "desktop")])
        XCTAssertEqual(incompleteResult.status, .unconfirmed)
        XCTAssertTrue(incompleteResult.missing.contains("contract: phone"))
        XCTAssertTrue(incompleteResult.missing.contains("contract: scorecard"))
        let promotion = contract(.searchPromotion, D.promotionCriteria)
        let result = D.evaluate(promotion, receipts: [], branchSchema: "0098", productionSchema: "0099")
        XCTAssertEqual(result.status, .unconfirmed)
        XCTAssertTrue(result.prerequisiteMismatch)
        let qualified = promotion.requirements.map { receipt(promotion, $0, authority: .releaseOwner) }
        XCTAssertEqual(D.evaluate(promotion, receipts: qualified, branchSchema: "0098", productionSchema: "0099").status, .unconfirmed)
        XCTAssertEqual(D.evaluate(promotion, receipts: qualified).status, .unconfirmed)
        XCTAssertEqual(D.evaluate(promotion, receipts: qualified, branchSchema: "0099", productionSchema: "0099").status, .ready)
        let partialPromotion = contract(.searchPromotion, ["representative-restore"])
        XCTAssertEqual(D.evaluate(partialPromotion, receipts: [receipt(partialPromotion, "representative-restore", authority: .releaseOwner)], branchSchema: "0099", productionSchema: "0099").status, .unconfirmed)
    }
    func testExplicitFailureAndContradictoryReceipts() {
        let c = contract(.searchDemo, ["phone"])
        XCTAssertEqual(D.evaluate(c, receipts: [receipt(c, "phone", .fail)]).status, .failed)
        let promotion = contract(.searchPromotion, ["restore"])
        let pass = receipt(promotion, "restore", authority: .releaseOwner, source: "/synthetic/old")
        let fail = receipt(promotion, "restore", .fail, authority: .releaseOwner, source: "/synthetic/new")
        let conflict = D.evaluate(promotion, receipts: [pass, fail])
        XCTAssertEqual(conflict.status, .unresolved)
        XCTAssertEqual(conflict.conflicting, ["restore"])
        XCTAssertEqual(conflict.evidence.count, 2)
    }
    func testFiveExactDistinctImporterAcknowledgementsNotGet() {
        let revisions = ["r1", "r2", "r3", "r4", "r5"]
        let c = contract(.partnerImport, revisions)
        let gets = revisions.map { receipt(c, $0, kind: .feedReadback, authority: .partnerImporter) }
        XCTAssertEqual(D.evaluate(c, receipts: gets).status, .unconfirmed)
        let acks = revisions.map { receipt(c, $0, kind: .importerAcknowledgement, authority: .partnerImporter) }
        let partial = D.evaluate(c, receipts: Array(acks.prefix(4)) + [acks[0]])
        XCTAssertEqual(partial.status, .unconfirmed)
        XCTAssertEqual(partial.missing, [revisions[4]])
        XCTAssertEqual(D.evaluate(c, receipts: acks).status, .ready)
        XCTAssertEqual(D.evaluate(contract(.partnerImport, ["r1", "r2", "r3", "r4", "other"]), receipts: acks).status, .unconfirmed)
        let unverified = D.Contract(kind: .partnerImport, owner: "owner", deadline: nil, artifact: c.artifact, environment: c.environment,
                                    requirements: revisions, effectivePeriod: period, reopenWhen: ["change"],
                                    importTargets: .init(revisions: revisions, sourceDigest: String(repeating: "a", count: 64), sourceVerified: false))
        XCTAssertEqual(D.evaluate(unverified, receipts: acks).status, .unconfirmed)
    }
    func testIdentityAuthorityAndIndependentPracticeSweep() {
        let c = contract(.practiceIndependentDecision, ["draft-decision", "adverse-control"])
        let wrong = [receipt(c, "draft-decision", authority: .builder),
                     receipt(c, "draft-decision", authority: .independentVerifier, artifact: "other"),
                     receipt(c, "draft-decision", authority: .independentVerifier, environment: "production"),
                     receipt(c, "draft-decision", authority: .independentVerifier, period: "different")]
        XCTAssertEqual(D.evaluate(c, receipts: wrong).status, .unconfirmed)
        let accepted = c.requirements.map { receipt(c, $0, authority: .independentVerifier) }
        XCTAssertEqual(D.evaluate(c, receipts: accepted).status, .ready)
        let broader = contract(.practiceSweep, c.requirements + ["recovery", "stop"])
        XCTAssertEqual(D.evaluate(broader, receipts: accepted).status, .unconfirmed)
    }
    func testInvalidMetadataAndOtherPeriodsFailClosed() {
        let c = contract(.practiceIndependentDecision, D.practiceDecisionCriteria)
        let passes = c.requirements.map { receipt(c, $0, authority: .independentVerifier) }
        let otherPeriod = receipt(c, "draft-decision", .fail, authority: .independentVerifier, period: "2026-11-27")
        XCTAssertEqual(D.evaluate(c, receipts: passes + [otherPeriod]).status, .unconfirmed)
        let malformed = D.Contract(kind: .practiceIndependentDecision, owner: " ", deadline: "2026-02-30", artifact: c.artifact,
                                   environment: c.environment, requirements: c.requirements, effectivePeriod: period, reopenWhen: [])
        XCTAssertEqual(D.evaluate(malformed, receipts: passes).status, .unconfirmed)
        let whitespaceSource = receipt(c, "draft-decision", authority: .independentVerifier, source: " ")
        XCTAssertEqual(D.evaluate(c, receipts: passes + [whitespaceSource]).status, .unconfirmed)
    }
}
