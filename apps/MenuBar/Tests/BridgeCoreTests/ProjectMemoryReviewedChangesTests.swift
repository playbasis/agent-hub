import Darwin
import Foundation
import SQLite3
import XCTest
@testable import BridgeCore

final class ProjectMemoryReviewedChangesTests: XCTestCase {
    private typealias C = ProjectMemoryReviewedChanges
    private typealias E = ProjectMemoryChangeEvaluator
    private let day = "2026-11-21"
    private var known: Date { ISO8601.date("2026-11-21T12:00:00Z")! }
    private var period: E.Period { .init(from: day, until: "2026-11-30") }

    private func directory() throws -> URL {
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        let dir = URL(fileURLWithPath: String(cString: physical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func source(_ id: String, _ role: E.Authority, in dir: URL, bytes: Data? = nil) throws -> C.Approval {
        let file = dir.appendingPathComponent(id + ".json")
        let content = bytes ?? Data("retained synthetic bytes for \(id)".utf8)
        try content.write(to: file)
        return .init(evidenceID: id, path: file.path, sha256: TraceCrypto.digest(content), role: role, label: id)
    }
    private func bundle(_ dir: URL, sources: [C.Approval], claims: [E.Claim] = [],
                        supersessions: [E.Supersession] = [], comparisons: [E.Comparison] = [],
                        requirements: [E.ProofRequirement] = [], resolutions: [E.Resolution] = []) throws -> ProjectProfile {
        let data = try BridgeJSON.encoder.encode(C.Bundle(schema: C.schema, projectID: "pilot", decisionKey: "promotion",
            claims: claims, supersessions: supersessions, comparisons: comparisons, proofRequirements: requirements, resolutions: resolutions))
        let manifest = dir.appendingPathComponent("bundle.json")
        try data.write(to: manifest)
        var profile = ProjectProfile(schema: ProjectProfile.schemaName, project: "/example", name: "Pilot", production: [])
        profile.memoryProjectID = "pilot"
        profile.memoryDecisions = [.init(kind: "searchPromotion", title: "Search promotion", outcome: "Unconfirmed",
            owner: "Release owner", environment: "production", observedAt: day, nextProof: "Qualify the exact artifact", decisionKey: "promotion")]
        profile.reviewedDecisionChanges = [.init(projectID: "pilot", decisionKey: "promotion", path: manifest.path,
                                                  sha256: TraceCrypto.digest(data), sources: sources)]
        return profile
    }
    private func scope(_ key: String, _ environment: String = "production", _ target: E.TargetBinding? = nil) -> E.Scope {
        .init(project: "pilot", decision: "promotion", key: key, component: "database", environment: environment,
              target: target ?? .authorizedSingleton(namespace: "database-authority", identifier: environment))
    }
    private func claim(_ source: C.Approval, _ scope: E.Scope, _ value: String, kind: E.ClaimKind = .observation) -> E.Claim {
        .init(evidenceID: source.evidenceID, sourceDigest: source.sha256, scope: scope, kind: kind, value: value,
              authority: source.role, period: period, learnedAt: known)
    }
    private func inspect(_ profile: ProjectProfile, after: Double = 0, validAt: String? = nil) -> C.Report {
        C.inspect(profile: profile, decisionKey: "promotion", validAt: validAt ?? day, knownAt: known.addingTimeInterval(after))
    }

    func testSeparatesFourOutcomesAndCitesInputsInReviewedProfile() throws {
        let dir = try directory()
        let plan = try source("move-plan", .unverified, in: dir), deferment = try source("defer-move", .owner, in: dir)
        let branch = try source("branch", .receipt, in: dir), prod = try source("production", .receipt, in: dir)
        let rule = try source("manifest-rule", .owner, in: dir), need = try source("restore-needed", .owner, in: dir)
        let a = try source("same-target-a", .receipt, in: dir), b = try source("same-target-b", .receipt, in: dir)
        let move = scope("move")
        let scopeA = scope("manifest", "branch", .artifactSHA256(TraceCrypto.digest("exact candidate")))
        let scopeB = scope("manifest", "production", .artifactSHA256(TraceCrypto.digest("exact production")))
        let claims = [claim(plan, move, "Planned", kind: .plan), claim(branch, scopeA, TraceCrypto.digest("canonical 0098 manifest")),
                      claim(prod, scopeB, TraceCrypto.digest("canonical 0099 manifest")),
                      claim(a, scope("authority"), "host-A"), claim(b, scope("authority"), "host-B")]
        let events = [E.Supersession(evidenceID: deferment.evidenceID, sourceDigest: deferment.sha256, planEvidenceID: plan.evidenceID,
                                    scope: move, authority: .owner, period: period, learnedAt: known.addingTimeInterval(1), nextCheck: "Review separate move")]
        let rules = [E.Comparison(evidenceID: rule.evidenceID, sourceDigest: rule.sha256, project: "pilot", decision: "promotion",
            leftEvidenceID: branch.evidenceID, rightEvidenceID: prod.evidenceID,
            leftArtifactSHA256: TraceCrypto.digest("exact candidate"), rightArtifactSHA256: TraceCrypto.digest("exact production"),
            authority: .owner, period: period, learnedAt: known, nextCheck: "Reconcile the two manifests")]
        let requires = [E.ProofRequirement(evidenceID: need.evidenceID, sourceDigest: need.sha256,
            scope: scope("representative-restore", "production", .artifactSHA256(TraceCrypto.digest("exact candidate"))),
            authority: .owner, period: period, learnedAt: known, nextCheck: "Qualify the candidate against a restore")]
        let profile = try bundle(dir, sources: [plan, deferment, branch, prod, rule, need, a, b],
                                 claims: claims, supersessions: events, comparisons: rules, requirements: requires)
        XCTAssertNoThrow(try profile.validate())
        XCTAssertFalse(inspect(profile).issues.contains { $0.kind == .supersededPlan })
        let observed = inspect(profile, after: 1)
        XCTAssertEqual(observed.state, .evaluated)
        XCTAssertNil(observed.incomplete)
        XCTAssertEqual(Set(observed.issues.map(\.kind)), [.supersededPlan, .prerequisiteMismatch, .missingProof, .unresolvedContradiction])
        let mismatch = try XCTUnwrap(observed.issues.first { $0.kind == .prerequisiteMismatch })
        XCTAssertEqual(Set(mismatch.input.map(\.id)), [branch.evidenceID, prod.evidenceID, rule.evidenceID])
        XCTAssertEqual(Set(mismatch.input.compactMap(\.environment)), ["branch", "production"])
        XCTAssertTrue(C.mayReveal(try XCTUnwrap(mismatch.input.first), reference: try XCTUnwrap(profile.reviewedDecisionChanges?.first), in: profile))
    }

    func testResolutionRetainedButNewExactEvidenceCanReopen() throws {
        let dir = try directory()
        let a = try source("a", .receipt, in: dir), b = try source("b", .receipt, in: dir), c = try source("c", .receipt, in: dir)
        let owner = try source("owner", .owner, in: dir)
        let claims = [claim(a, scope("authority"), "host-A"), claim(b, scope("authority"), "host-B")]
        let before = try bundle(dir, sources: [a, b], claims: claims)
        let target = try XCTUnwrap(inspect(before).issues.first)
        let normalized = try XCTUnwrap(E.evaluate(claims: claims, validAt: day, knownAt: known).first)
        XCTAssertEqual(target.id, normalized.fingerprint)
        let closure = E.Resolution(evidenceID: owner.evidenceID, sourceDigest: owner.sha256, project: "pilot", decision: "promotion",
            kind: normalized.kind, targetEvidenceIDs: normalized.evidenceIDs, targetFingerprint: normalized.fingerprint,
            authority: .owner, period: period, learnedAt: known.addingTimeInterval(1))
        let renewed = E.Claim(evidenceID: c.evidenceID, sourceDigest: c.sha256, scope: scope("authority"),
            kind: .observation, value: "host-B", authority: .receipt, period: period, learnedAt: known.addingTimeInterval(2))
        let after = try bundle(dir, sources: [a, b, c, owner], claims: claims + [renewed], resolutions: [closure])
        XCTAssertFalse(try XCTUnwrap(inspect(after).issues.first).isResolved)
        let resolved = try XCTUnwrap(inspect(after, after: 1).issues.first)
        XCTAssertTrue(resolved.isResolved)
        XCTAssertEqual(resolved.resolutions.map(\.id), [owner.evidenceID])
        let open = inspect(after, after: 2).issues.filter { !$0.isResolved }
        XCTAssertEqual(open.count, 1)
        XCTAssertTrue(open[0].input.contains { $0.id == c.evidenceID })
    }

    func testChangedSourceLeavesNoMisleadingPartialVerdictAndFutureSourcesAreNotRequired() throws {
        let dir = try directory(), a = try source("a", .receipt, in: dir), b = try source("b", .receipt, in: dir)
        let claims = [claim(a, scope("authority"), "host-A"),
                      E.Claim(evidenceID: b.evidenceID, sourceDigest: b.sha256, scope: scope("authority"),
                              kind: .observation, value: "host-B", authority: .receipt, period: period, learnedAt: known.addingTimeInterval(1))]
        let profile = try bundle(dir, sources: [a, b], claims: claims)
        XCTAssertEqual(inspect(profile, after: -1).state, .noInputsAtCutoff)
        XCTAssertEqual(inspect(profile, after: 1).issues.count, 1)
        try Data("changed".utf8).write(to: URL(fileURLWithPath: b.path))
        let earlier = inspect(profile)
        XCTAssertEqual(earlier.state, .evaluated)
        XCTAssertTrue(earlier.issues.isEmpty)
        let later = inspect(profile, after: 1)
        XCTAssertEqual(later.state, .sourceUnavailable)
        XCTAssertTrue(later.issues.isEmpty)
    }

    func testRoleAndReferenceBindingCannotBeDeclaredByTheBundle() throws {
        let dir = try directory(), ownerText = try source("not-an-owner", .unverified, in: dir)
        let promoted = E.Claim(evidenceID: ownerText.evidenceID, sourceDigest: ownerText.sha256, scope: scope("authority"),
            kind: .observation, value: "host-B", authority: .owner, period: period, learnedAt: known)
        var profile = try bundle(dir, sources: [ownerText], claims: [promoted])
        XCTAssertEqual(inspect(profile).state, .invalid)
        profile.memoryProjectID = "not-pilot"
        XCTAssertThrowsError(try profile.validate())
        XCTAssertEqual(inspect(profile).state, .invalid)
    }

    func testV4LedgerReadsResolveAndReopenWithoutRewritingTheRegister() throws {
        let dir = try directory(), a = try source("a", .receipt, in: dir), b = try source("b", .receipt, in: dir)
        let legacyOwner = try source("bundle-owner", .owner, in: dir)
        let owner = try source("registered-owner", .owner, in: dir), reopen = try source("reopen-owner", .owner, in: dir)
        let claims = [claim(a, scope("authority"), "host-A"), claim(b, scope("authority"), "host-B")]
        let issue = try XCTUnwrap(E.evaluate(claims: claims, validAt: day, knownAt: known).first)
        let staleBundleResolution = E.Resolution(evidenceID: legacyOwner.evidenceID, sourceDigest: legacyOwner.sha256,
            project: "pilot", decision: "promotion", kind: issue.kind, targetEvidenceIDs: issue.evidenceIDs,
            targetFingerprint: issue.fingerprint, authority: .owner, period: period, learnedAt: known.addingTimeInterval(1))
        var profile = try bundle(dir, sources: [a, b, legacyOwner], claims: claims, resolutions: [staleBundleResolution])
        XCTAssertTrue(try XCTUnwrap(inspect(profile, after: 3).issues.first).isResolved)
        let db = dir.appendingPathComponent("memory.sqlite")
        var clock = known.addingTimeInterval(4)
        let store = try ProjectMemoryStore(url: db, clock: { clock })
        profile.memoryRegisterPath = db.path
        for item in [a, b, owner, reopen] {
            try store.importEvidence(.init(digest: item.sha256, locator: item.path, kind: "synthetic-pinned-record"))
        }
        for id in issue.evidenceIDs {
            let alias = try XCTUnwrap(issue.evidenceAliases[id]?.first)
            let input = try XCTUnwrap([a, b].first { $0.evidenceID == alias })
            let content = try XCTUnwrap(issue.evidenceContentDigests[id])
            _ = try store.registerIssueTarget(.init(id: id, project: "pilot", decisionKey: "promotion",
                contentDigest: content, sourceDigest: input.sha256)) { target, evidence in
                    let bytes = try Data(contentsOf: URL(fileURLWithPath: evidence.locator))
                    return target.contentDigest == content && evidence.digest == TraceCrypto.digest(bytes)
                }
            clock.addTimeInterval(1)
        }
        func save(_ action: ProjectMemoryStore.IssueResolution.Action, source: C.Approval, validFrom: String) throws {
            let event = ProjectMemoryStore.IssueResolution(id: source.evidenceID, project: "pilot", decisionKey: "promotion",
                kind: issue.kind.rawValue, issueFingerprint: issue.fingerprint, targetIDs: issue.evidenceIDs, action: action,
                reopensEventID: action == .reopen ? owner.evidenceID : nil, ownerPrincipal: "test-owner",
                ownerEvidenceDigest: source.sha256, validFrom: validFrom)
            _ = try store.recordIssueResolution(event, verifyOwner: { record, evidence in
                let bytes = try Data(contentsOf: URL(fileURLWithPath: source.path))
                return record.ownerPrincipal == "test-owner" && evidence.digest == TraceCrypto.digest(bytes)
            }, verifyTarget: { _, target, evidence in
                let bytes = try Data(contentsOf: URL(fileURLWithPath: evidence.locator))
                return target.contentDigest == issue.evidenceContentDigests[target.id] &&
                    evidence.digest == TraceCrypto.digest(bytes)
            })
        }
        try save(.resolve, source: owner, validFrom: day)
        clock.addTimeInterval(1)
        try save(.reopen, source: reopen, validFrom: "2026-11-22")
        try Data("obsolete bundle-only closure changed".utf8).write(to: URL(fileURLWithPath: legacyOwner.path))
        let frozen = try Data(contentsOf: db)
        let initial = inspect(profile, after: 5)
        XCTAssertEqual(initial.resolutionLedger, .checked)
        XCTAssertFalse(try XCTUnwrap(initial.issues.first).isResolved, "The stale bundle cannot close an issue before the ledger resolution.")
        let closed = try XCTUnwrap(inspect(profile, after: 6, validAt: "2026-11-22").issues.first)
        XCTAssertTrue(closed.isResolved)
        XCTAssertEqual(closed.resolutions.map(\.id), ["ledger:registered-owner"])
        let later = inspect(profile, after: 7, validAt: "2026-11-22")
        let opened = try XCTUnwrap(later.issues.first)
        XCTAssertFalse(opened.isResolved)
        XCTAssertEqual(opened.resolutionHistory.map(\.ledgerAction), [.resolve, .reopen])
        XCTAssertTrue(try XCTUnwrap(inspect(profile, after: 7).issues.first).isResolved, "A future-effective reopen doesn't close history early.")
        let ref = try XCTUnwrap(profile.reviewedDecisionChanges?.first), citation = try XCTUnwrap(opened.resolutionHistory.last)
        XCTAssertTrue(C.mayReveal(citation, reference: ref, in: profile, validAt: "2026-11-22", knownAt: clock))
        XCTAssertFalse(C.mayReveal(citation, reference: ref, in: profile, validAt: day, knownAt: clock))
        XCTAssertEqual(try Data(contentsOf: db), frozen)
        for suffix in ["-wal", "-shm", "-journal"] { XCTAssertFalse(FileManager.default.fileExists(atPath: db.path + suffix)) }
        try Data("changed owner record".utf8).write(to: URL(fileURLWithPath: reopen.path))
        let blocked = inspect(profile, after: 7, validAt: "2026-11-22")
        XCTAssertEqual(blocked.resolutionLedger, .incompleteEvidence)
        XCTAssertFalse(try XCTUnwrap(blocked.issues.first).isResolved, "Dropping an unreadable reopen cannot restore the resolve.")
        XCTAssertFalse(C.mayReveal(citation, reference: ref, in: profile, validAt: "2026-11-22", knownAt: clock))
        XCTAssertEqual(try Data(contentsOf: db), frozen)
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(db.path, &connection), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(connection, "UPDATE issue_resolution_events SET project='other' WHERE action='reopen'", nil, nil, nil), SQLITE_OK)
        sqlite3_close(connection)
        let corrupt = inspect(profile, after: 7, validAt: "2026-11-22")
        XCTAssertEqual(corrupt.resolutionLedger, .unavailable)
        XCTAssertFalse(try XCTUnwrap(corrupt.issues.first).isResolved)
    }

    func testMissingConfiguredLedgerIsUncertainWithoutCreatingAFile() throws {
        let dir = try directory(), a = try source("a", .receipt, in: dir), b = try source("b", .receipt, in: dir)
        var profile = try bundle(dir, sources: [a, b],
                                 claims: [claim(a, scope("authority"), "host-A"), claim(b, scope("authority"), "host-B")])
        let db = dir.appendingPathComponent("missing.sqlite")
        profile.memoryRegisterPath = db.path
        XCTAssertEqual(inspect(profile).resolutionLedger, .unavailable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
    }
}
