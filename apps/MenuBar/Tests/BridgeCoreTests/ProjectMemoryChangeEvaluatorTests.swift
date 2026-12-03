import XCTest
import CryptoKit
@testable import BridgeCore

final class ProjectMemoryChangeEvaluatorTests: XCTestCase {
    private typealias E = ProjectMemoryChangeEvaluator
    private let learned = Date(timeIntervalSince1970: 100)
    private func digest(_ id: String) -> String { SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() }
    private func scope(_ decision: String, _ key: String, _ component: String, _ env: String, _ artifact: String? = nil, target: E.TargetBinding? = nil, unbound: Bool = false) -> E.Scope {
        .init(project: "synthetic-catalog", decision: decision, key: key, component: component, environment: env, artifact: artifact, target: unbound ? nil : (target ?? .authorizedSingleton(namespace: component, identifier: env)))
    }
    private func claim(_ id: String, _ scope: E.Scope, _ value: String, kind: E.ClaimKind = .observation, authority: E.Authority = .receipt, from: String = "2026-11-20", until: String? = "2026-12-05", learnedAt: Date = Date(timeIntervalSince1970: 100), proofOutcome: E.ProofOutcome? = nil) -> E.Claim {
        .init(evidenceID: id, sourceDigest: digest(id), scope: scope, kind: kind, value: value, authority: authority, period: .init(from: from, until: until), learnedAt: learnedAt, proofOutcome: proofOutcome)
    }
    func testDeferredServerMoveIsSeparateFromShippedProduct() throws {
        let server = scope("promotion", "server-move", "database", "production")
        let product = scope("promotion", "reviewer-deployment", "reviewer", "production")
        let plan = claim("plan", server, "move planned", kind: .plan, authority: .unverified, until: "2026-11-21")
        let release = claim("release", product, "product shipped")
        let deferment = E.Supersession(evidenceID: "owner-deferral", sourceDigest: digest("owner-deferral"), planEvidenceID: "plan", scope: server, authority: .owner, period: .init(from: "2026-11-21", until: "2026-12-05"), learnedAt: Date(timeIntervalSince1970: 101), nextCheck: "Review the deferred move separately")
        let before = try E.evaluate(claims: [plan, release], supersessions: [deferment], validAt: "2026-11-20", knownAt: learned)
        XCTAssertTrue(before.isEmpty)
        let after = try E.evaluate(claims: [plan, release], supersessions: [deferment], validAt: "2026-11-21", knownAt: Date(timeIntervalSince1970: 101))
        XCTAssertEqual(after.map(\.kind), [.supersededPlan])
        XCTAssertEqual(after[0].evidenceIDs, ["owner-deferral", "plan"])
        XCTAssertFalse(after.contains { $0.kind == .unresolvedContradiction })
    }

    func testManifestMismatchIsPromotionOnlyAndMissingProofIsUnconfirmed() throws {
        let branch = scope("promotion", "schema-manifest", "database", "branch", "candidate", target: .artifactSHA256(digest("candidate")))
        let production = scope("promotion", "schema-manifest", "database", "production", "deployed", target: .artifactSHA256(digest("deployed")))
        let left = claim("branch", branch, digest("complete-manifest-through-0098")), right = claim("production", production, digest("complete-manifest-through-0099"))
        let rule = E.Comparison(evidenceID: "qualification-rule", sourceDigest: digest("qualification-rule"), project: "synthetic-catalog", decision: "promotion", leftEvidenceID: "branch", rightEvidenceID: "production", leftArtifactSHA256: digest("candidate"), rightArtifactSHA256: digest("deployed"), authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Qualify the exact artifact on a representative restore")
        let phone = E.ProofRequirement(evidenceID: "phone-required", sourceDigest: digest("phone-required"), scope: scope("demo", "phone-width", "search", "local", "candidate", target: .artifactSHA256(digest("candidate"))), authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Run the phone-width journey")
        let advisory = claim("advisory", phone.scope, "pass", kind: .proof, authority: .unverified, proofOutcome: .pass)
        let issues = try E.evaluate(claims: [left, right, advisory], comparisons: [rule], proofRequirements: [phone], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(issues.filter { $0.kind == .prerequisiteMismatch }.map(\.decision), ["promotion"])
        XCTAssertEqual(issues.filter { $0.kind == .missingProof }.map(\.decision), ["demo"])
        XCTAssertFalse(issues.contains { $0.decision == "demo" && $0.kind == .prerequisiteMismatch })
        XCTAssertFalse(issues.first { $0.kind == .missingProof }!.isResolved)
    }

    func testContradictionRequiresSameEnvironmentAndOverlappingPeriod() throws {
        let prod = scope("promotion", "manifest", "database", "production", "target")
        let other = scope("promotion", "manifest", "database", "practice", "target")
        let a = claim("receipt-a", prod, "0098", from: "2026-11-20", until: "2026-11-25")
        let b = claim("receipt-b", prod, "0099", from: "2026-11-24", until: "2026-11-30", learnedAt: Date(timeIntervalSince1970: 101))
        let c = claim("other-environment", other, "0100")
        let overlap = try E.evaluate(claims: [a, b, c], validAt: "2026-11-24", knownAt: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(overlap.map(\.kind), [.unresolvedContradiction])
        XCTAssertEqual(Set(overlap[0].evidenceAliases.values.flatMap { $0 }), Set(["receipt-a", "receipt-b"]))
        XCTAssertFalse(overlap[0].isResolved)
        let disjoint = try E.evaluate(claims: [a, b, c], validAt: "2026-11-25", knownAt: Date(timeIntervalSince1970: 200))
        XCTAssertTrue(disjoint.isEmpty)
        let beforeKnowledge = try E.evaluate(claims: [a, b], validAt: "2026-11-24", knownAt: learned)
        XCTAssertTrue(beforeKnowledge.isEmpty)
    }

    func testExactResolutionIsRetainedAndLaterReceiptReopens() throws {
        let s = scope("promotion", "manifest", "database", "production", "target")
        let a = claim("a", s, "0098"), b = claim("b", s, "0099")
        let original = try E.evaluate(claims: [a,b], validAt: "2026-11-28", knownAt: learned)
        let resolution = E.Resolution(evidenceID: "owner-resolution", sourceDigest: digest("owner-resolution"), project: "synthetic-catalog", decision: "promotion", kind: .unresolvedContradiction, targetEvidenceIDs: Array(original[0].evidenceIDs.reversed()), targetFingerprint: original[0].fingerprint, authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: Date(timeIntervalSince1970: 110))
        let before = try E.evaluate(claims: [a,b], resolutions: [resolution], validAt: "2026-11-28", knownAt: learned)
        XCTAssertFalse(before[0].isResolved)
        let resolved = try E.evaluate(claims: [a,b], resolutions: [resolution], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 120))
        XCTAssertTrue(resolved[0].isResolved)
        XCTAssertEqual(resolved[0].resolutionEvidenceIDs, ["owner-resolution"])
        let c = claim("c", s, "0100", learnedAt: Date(timeIntervalSince1970: 130))
        let reopened = try E.evaluate(claims: [a,b,c], resolutions: [resolution], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 140))
        XCTAssertEqual(reopened.filter(\.isResolved).count, 1)
        XCTAssertEqual(reopened.filter { !$0.isResolved }.count, 2)
        XCTAssertEqual(reopened.first { $0.isResolved }?.evidenceIDs, original[0].evidenceIDs)
    }

    func testUnverifiedAuthorityCannotSupersedeOrResolve() throws {
        let s = scope("promotion", "manifest", "database", "production", "target")
        let a = claim("a", s, "0098"), b = claim("b", s, "0099")
        let original = try E.evaluate(claims: [a,b], validAt: "2026-11-28", knownAt: learned)
        let resolution = E.Resolution(evidenceID: "advisory", sourceDigest: digest("advisory"), project: "synthetic-catalog", decision: "promotion", kind: .unresolvedContradiction, targetEvidenceIDs: original[0].evidenceIDs, targetFingerprint: original[0].fingerprint, authority: .unverified, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: Date(timeIntervalSince1970: 101))
        let issues = try E.evaluate(claims: [a,b], resolutions: [resolution], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 102))
        XCTAssertEqual(issues.count, 1); XCTAssertFalse(issues[0].isResolved)
        XCTAssertThrowsError(try E.evaluate(claims: [a,a], validAt: "2026-11-28", knownAt: learned))
    }

    func testUnknownObservationEndIsNotExtrapolatedAndResolutionPersists() throws {
        let s = scope("promotion", "manifest", "database", "production", "target")
        let point = claim("point", s, "0098", from: "2026-11-20", until: nil)
        let ongoing = claim("other", s, "0099")
        XCTAssertEqual(try E.evaluate(claims: [point, ongoing], validAt: "2026-11-20", knownAt: learned).count, 1)
        let unknownCoverage = try E.evaluate(claims: [point, ongoing], validAt: "2026-11-21", knownAt: learned)
        XCTAssertTrue(unknownCoverage.isEmpty)
        XCTAssertEqual(unknownCoverage.incomplete, .temporalCoverage)
        let a = claim("a", s, "0098"), b = claim("b", s, "0099")
        let original = try E.evaluate(claims: [a,b], validAt: "2026-11-28", knownAt: learned)
        let resolution = E.Resolution(evidenceID: "owner", sourceDigest: digest("owner"), project: "synthetic-catalog", decision: "promotion", kind: .unresolvedContradiction, targetEvidenceIDs: original[0].evidenceIDs, targetFingerprint: original[0].fingerprint, authority: .owner, period: .init(from: "2026-11-20"), learnedAt: Date(timeIntervalSince1970: 101))
        let result = try E.evaluate(claims: [a, b], resolutions: [resolution], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 101))
        XCTAssertTrue(result[0].isResolved)
    }

    func testFailedUnknownAndConflictingProofNeverPass() throws {
        let s = scope("demo", "phone", "search", "local", "candidate", target: .artifactSHA256(digest("candidate")))
        let requirement = E.ProofRequirement(evidenceID: "required", sourceDigest: digest("required"), scope: s, authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Check phone")
        let failed = claim("failed", s, "failed", kind: .proof, proofOutcome: .fail)
        let unknown = claim("unknown", s, "unknown", kind: .proof, proofOutcome: .unknown)
        let passed = claim("passed", s, "pass", kind: .proof, proofOutcome: .pass)
        let failure = try E.evaluate(claims: [failed], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(failure.map(\.kind), [.failedProof]); XCTAssertEqual(failure[0].proofState, .failed)
        let incomplete = try E.evaluate(claims: [unknown], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(incomplete.map(\.kind), [.missingProof]); XCTAssertEqual(incomplete[0].proofState, .unknown)
        XCTAssertTrue(try E.evaluate(claims: [passed], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned).isEmpty)
        let conflicting = try E.evaluate(claims: [failed, passed], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned)
        XCTAssertTrue(conflicting.contains { $0.kind == .failedProof })
        XCTAssertTrue(conflicting.contains { $0.kind == .unresolvedContradiction })
        let unspecified = claim("unspecified", s, "failure", kind: .proof)
        XCTAssertThrowsError(try E.evaluate(claims: [unspecified], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned))
    }

    func testResolutionMustPostdateEvidenceAndBindContent() throws {
        let s = scope("promotion", "manifest", "database", "production", "target")
        let a = claim("a", s, "0098"), b = claim("b", s, "0099")
        let original = try E.evaluate(claims: [a, b], validAt: "2026-11-28", knownAt: learned)
        let early = E.Resolution(evidenceID: "early", sourceDigest: digest("early"), project: "synthetic-catalog", decision: "promotion", kind: .unresolvedContradiction, targetEvidenceIDs: original[0].evidenceIDs, targetFingerprint: original[0].fingerprint, authority: .owner, period: .init(from: "2026-11-20"), learnedAt: Date(timeIntervalSince1970: 99))
        let stale = try E.evaluate(claims: [a, b], resolutions: [early], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 120))
        XCTAssertFalse(stale[0].isResolved)
        let later = E.Resolution(evidenceID: "later", sourceDigest: digest("later"), project: "synthetic-catalog", decision: "promotion", kind: .unresolvedContradiction, targetEvidenceIDs: original[0].evidenceIDs, targetFingerprint: original[0].fingerprint, authority: .owner, period: .init(from: "2026-11-20"), learnedAt: Date(timeIntervalSince1970: 110))
        let changedContent = claim("a", s, "0100") // Same label, different evidence content.
        let changed = try E.evaluate(claims: [changedContent, b], resolutions: [later], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 120))
        XCTAssertFalse(changed[0].isResolved)
        XCTAssertNotEqual(changed[0].fingerprint, original[0].fingerprint)
        let changedBytes = E.Claim(evidenceID: "a", sourceDigest: digest("new-bytes"), scope: s, kind: .observation, value: "0098", authority: .receipt, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned)
        let changedSource = try E.evaluate(claims: [changedBytes, b], resolutions: [later], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 120))
        XCTAssertFalse(changedSource[0].isResolved)
        XCTAssertNotEqual(changedSource[0].fingerprint, original[0].fingerprint)
    }

    func testExplicitIncompleteLimits() throws {
        let many = (0..<513).map { claim("id-\($0)", scope("demo", "key-\($0)", "search", "local"), "x") }
        let input = try E.evaluate(claims: many, validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(input.incomplete, .inputLimit); XCTAssertTrue(input.isEmpty)
        let work = try E.evaluate(claims: Array(many.prefix(160)), validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(work.incomplete, .workLimit)
        let s = scope("demo", "key", "search", "local")
        let conflicts = (0..<30).map { claim("conflict-\($0)", s, "value-\($0)") }
        let output = try E.evaluate(claims: conflicts, validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(output.incomplete, .outputLimit); XCTAssertEqual(output.count, 200)
    }

    func testRepeatedUnderlyingSourceDoesNotBecomeMultipleObservations() throws {
        let s = scope("promotion", "manifest", "database", "production", "target")
        let shared = digest("one-receipt")
        let repeated = (0..<10).map { i in
            E.Claim(evidenceID: "quote-\(i)", sourceDigest: shared, scope: s, kind: .observation, value: "0098", authority: .receipt, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned)
        }
        XCTAssertTrue(try E.evaluate(claims: repeated, validAt: "2026-11-28", knownAt: learned).isEmpty)
        let inconsistent = E.Claim(evidenceID: "conflicting-interpretation", sourceDigest: shared, scope: s, kind: .observation, value: "0099", authority: .receipt, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned)
        XCTAssertThrowsError(try E.evaluate(claims: repeated + [inconsistent], validAt: "2026-11-28", knownAt: learned))
    }

    func testResolvedConflictDoesNotReopenForEarlierSortingAliasButDoesForNewSource() throws {
        let s = scope("promotion", "manifest", "database", "production", "target")
        let a = claim("a", s, "0098"), b = claim("b", s, "0099")
        let baseline = try E.evaluate(claims: [a,b], validAt: "2026-11-28", knownAt: learned)
        let resolution = E.Resolution(evidenceID: "owner", sourceDigest: digest("owner"), project: "synthetic-catalog", decision: "promotion", kind: .unresolvedContradiction, targetEvidenceIDs: baseline[0].evidenceIDs, targetFingerprint: baseline[0].fingerprint, authority: .owner, period: .init(from: "2026-11-20"), learnedAt: Date(timeIntervalSince1970: 110))
        let alias = E.Claim(evidenceID: "0-earlier-sorting-alias", sourceDigest: digest("b"), scope: s, kind: .observation, value: "0099", authority: .receipt, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: Date(timeIntervalSince1970: 120))
        let repeated = try E.evaluate(claims: [alias,a,b], resolutions: [resolution], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 130))
        XCTAssertNil(repeated.incomplete)
        XCTAssertEqual(repeated.count, 1); XCTAssertTrue(repeated[0].isResolved)
        XCTAssertEqual(repeated[0].fingerprint, baseline[0].fingerprint)
        XCTAssertEqual(repeated[0].evidenceIDs, baseline[0].evidenceIDs)
        XCTAssertTrue(repeated[0].evidenceAliases.values.contains { Set($0) == Set(["b", "0-earlier-sorting-alias"]) })
        let c = claim("c", s, "0099", learnedAt: Date(timeIntervalSince1970: 125))
        let genuinelyNew = try E.evaluate(claims: [alias,a,b,c], resolutions: [resolution], validAt: "2026-11-28", knownAt: Date(timeIntervalSince1970: 130))
        XCTAssertEqual(genuinelyNew.count, 2)
        XCTAssertEqual(genuinelyNew.filter(\.isResolved).count, 1)
        XCTAssertEqual(genuinelyNew.filter { !$0.isResolved }.count, 1)
    }

    func testEqualPlanAndSupersessionKnowledgeIsExplicitlyIncomplete() throws {
        let s = scope("promotion", "move", "database", "production")
        let plan = claim("plan", s, "move", kind: .plan, authority: .unverified, until: "2026-11-21")
        let event = E.Supersession(evidenceID: "defer", sourceDigest: digest("defer"), planEvidenceID: "plan", scope: s, authority: .owner, period: .init(from: "2026-11-21", until: "2026-12-05"), learnedAt: learned, nextCheck: "Establish causal order")
        let result = try E.evaluate(claims: [plan], supersessions: [event], validAt: "2026-11-21", knownAt: learned)
        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.incomplete, .chronologyUnknown)
    }

    func testUnboundOrWrongArtifactCannotSatisfyProof() throws {
        let unbound = scope("demo", "phone", "search", "local", unbound: true)
        let req = E.ProofRequirement(evidenceID: "req", sourceDigest: digest("req"), scope: unbound, authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Pin exact build and run phone check")
        let unboundPass = claim("pass", unbound, "pass", kind: .proof, proofOutcome: .pass)
        let result = try E.evaluate(claims: [unboundPass], proofRequirements: [req], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(result.incomplete, .identityUnbound)
        XCTAssertEqual(result.map(\.kind), [.missingProof])
        let bound = scope("demo", "phone", "search", "local", target: .artifactSHA256(digest("build-a")))
        let wrong = scope("demo", "phone", "search", "local", target: .artifactSHA256(digest("build-b")))
        let boundReq = E.ProofRequirement(evidenceID: "req", sourceDigest: digest("req"), scope: bound, authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Run exact build")
        let wrongPass = claim("wrong", wrong, "pass", kind: .proof, proofOutcome: .pass)
        let wrongResult = try E.evaluate(claims: [wrongPass], proofRequirements: [boundReq], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(wrongResult.map(\.kind), [.missingProof])
    }

    func testExactRevisionAndConsumerMustMatch() throws {
        let revisionID = "00000000-0000-4000-8000-000000000001"
        let target = E.TargetBinding.revision(consumer: "partner", syncID: revisionID, revision: 1)
        let wrongTarget = E.TargetBinding.revision(consumer: "other", syncID: revisionID, revision: 1)
        let required = scope("partner-import", "ack", "consumer", "production", target: target)
        let wrong = scope("partner-import", "ack", "consumer", "production", target: wrongTarget)
        let requirement = E.ProofRequirement(evidenceID: "req", sourceDigest: digest("req"), scope: required, authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Obtain matching acknowledgement")
        let otherConsumer = claim("ack", wrong, "ack", kind: .proof, proofOutcome: .pass)
        let missing = try E.evaluate(claims: [otherConsumer], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(missing.map(\.kind), [.missingProof])
        let exact = claim("ack", required, "ack", kind: .proof, proofOutcome: .pass)
        let established = try E.evaluate(claims: [exact], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned)
        XCTAssertTrue(established.isEmpty); XCTAssertNil(established.incomplete)
    }

    func testMigrationSuffixesAreNotFullManifests() throws {
        let branch = scope("promotion", "manifest", "database", "branch", target: .artifactSHA256(digest("candidate")))
        let production = scope("promotion", "manifest", "database", "production", target: .artifactSHA256(digest("production")))
        let rule = E.Comparison(evidenceID: "rule", sourceDigest: digest("rule"), project: "synthetic-catalog", decision: "promotion", leftEvidenceID: "branch", rightEvidenceID: "prod", leftArtifactSHA256: digest("candidate"), rightArtifactSHA256: digest("production"), authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Compare complete canonical manifests")
        let result = try E.evaluate(claims: [claim("branch", branch, "0098"), claim("prod", production, "0099")], comparisons: [rule], validAt: "2026-11-28", knownAt: learned)
        XCTAssertTrue(result.isEmpty); XCTAssertEqual(result.incomplete, .unverifiedManifest)
    }

    func testComparisonRejectsWrongTargetTypesAndUnrelatedArtifactsEvenIfValuesMatch() throws {
        let candidate = digest("candidate"), production = digest("production"), manifest = digest("same-manifest")
        let right = scope("promotion", "manifest", "database", "production", target: .artifactSHA256(production))
        let rule = E.Comparison(evidenceID: "rule", sourceDigest: digest("rule"), project: "synthetic-catalog", decision: "promotion", leftEvidenceID: "left", rightEvidenceID: "right", leftArtifactSHA256: candidate, rightArtifactSHA256: production, authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Bind exact artifacts")
        let wrongTargets: [E.TargetBinding] = [
            .artifactSHA256(digest("unrelated")),
            .authorizedSingleton(namespace: "database", identifier: "branch"),
            .revision(consumer: "partner", syncID: "abcdefab-cdef-4000-8000-000000000001", revision: 1)
        ]
        for target in wrongTargets {
            let left = scope("promotion", "manifest", "database", "branch", target: target)
            let result = try E.evaluate(claims: [claim("left", left, manifest), claim("right", right, manifest)], comparisons: [rule], validAt: "2026-11-28", knownAt: learned)
            XCTAssertTrue(result.isEmpty)
            XCTAssertEqual(result.incomplete, .identityUnbound)
        }
    }

    func testUnboundAuthoritativeEvidenceNeverComparesOrClears() throws {
        let s = scope("promotion", "manifest", "database", "production", unbound: true)
        let lone = try E.evaluate(claims: [claim("a", s, "0098")], validAt: "2026-11-28", knownAt: learned)
        XCTAssertTrue(lone.isEmpty); XCTAssertEqual(lone.incomplete, .identityUnbound)
        let pair = try E.evaluate(claims: [claim("a", s, "0098"), claim("b", s, "0099")], validAt: "2026-11-28", knownAt: learned)
        XCTAssertTrue(pair.isEmpty); XCTAssertEqual(pair.incomplete, .identityUnbound)
    }

    func testLegacyDisplayLabelsDoNotChangeTypedTargetIdentity() throws {
        let target = E.TargetBinding.artifactSHA256(digest("candidate"))
        let left = scope("demo", "phone", "search", "local", "label-a", target: target)
        let right = scope("demo", "phone", "search", "local", nil, target: target)
        let requirement = E.ProofRequirement(evidenceID: "required", sourceDigest: digest("required"), scope: left, authority: .owner, period: .init(from: "2026-11-20", until: "2026-12-05"), learnedAt: learned, nextCheck: "Run exact build")
        let pass = claim("pass", right, "pass", kind: .proof, proofOutcome: .pass)
        let accepted = try E.evaluate(claims: [pass], proofRequirements: [requirement], validAt: "2026-11-28", knownAt: learned)
        XCTAssertTrue(accepted.isEmpty); XCTAssertNil(accepted.incomplete)
        let conflict = try E.evaluate(claims: [claim("a", left, "one"), claim("b", right, "two")], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(conflict.map(\.kind), [.unresolvedContradiction])
        let otherLabel = scope("demo", "phone", "search", "local", "label-b", target: target)
        XCTAssertEqual(left, otherLabel)
    }

    func testRevisionUUIDCaseNormalizesToSameIdentity() throws {
        let low = "abcdefab-cdef-4000-8000-000000000001"
        let left = scope("partner-import", "ack", "consumer", "production", target: .revision(consumer: "partner", syncID: low, revision: 1))
        let right = scope("partner-import", "ack", "consumer", "production", target: .revision(consumer: "partner", syncID: low.uppercased(), revision: 1))
        let result = try E.evaluate(claims: [claim("a", left, "accepted"), claim("b", right, "rejected")], validAt: "2026-11-28", knownAt: learned)
        XCTAssertEqual(result.map(\.kind), [.unresolvedContradiction])
        XCTAssertNil(result.incomplete)
    }

    func testLoneUnverifiedObservationCannotProduceClearResult() throws {
        let s = scope("promotion", "manifest", "database", "production")
        let result = try E.evaluate(claims: [claim("advisory", s, "0099", authority: .unverified)], validAt: "2026-11-28", knownAt: learned)
        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.incomplete, .authorityUnknown)
    }
}
