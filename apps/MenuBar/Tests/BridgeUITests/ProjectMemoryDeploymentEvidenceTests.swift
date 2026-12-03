import Darwin
import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryDeploymentEvidenceTests: XCTestCase {
    private typealias Evidence = ProjectMemoryDeploymentEvidence
    private let known = ISO8601.date("2026-11-28T19:01:00+07:00")!
    private let after = ISO8601.date("2026-11-29T00:01:00+07:00")!
    private let revision = "1234567890abcdef1234567890abcdef12345678"

    private func setup(receiptRevision: String? = nil, timestamp: String = "2026-11-21T22:13:58.823+07:00",
                       pinned: Bool = true, scope: String = "production proof") throws -> ProjectProfile {
        let temp = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(temp) }
        let folder = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent("deployment-evidence-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let receipt = folder.appendingPathComponent("deployment.json")
        let bytes = try JSONSerialization.data(withJSONObject: ["release": receiptRevision ?? revision, "observedAtBangkok": timestamp,
            "consolidation": "deferred", "rawPrivateFields": "/Users/example/.ssh/private"])
        try bytes.write(to: receipt)
        let memory = folder.appendingPathComponent("memory.sqlite")
        let pin = ProjectMemoryStore.Evidence(digest: pinned ? TraceCrypto.digest(bytes) : String(repeating: "a", count: 64),
            locator: receipt.path, kind: "production-deployment-receipt")
        let authority = ProjectMemoryStore.Assumption(id: "authority", project: "example", key: "production.database.authority",
            version: 1, valueType: "text", value: "Example remained the database authority /Users/example/receipt",
            scope: scope, owner: "Operator", evidenceRequirement: "exact receipt", evidenceDigest: pin.digest,
            sourceLocator: pin.locator, recheckCondition: "location changes", validFrom: "2026-11-21", validUntil: "2026-11-22",
            learnedAt: known, redactedSearchText: "release")
        let store = try ProjectMemoryStore(url: memory, clock: { self.known })
        _ = try store.seed(.init(id: "example", evidence: [pin], assumptions: [authority], dependencies: [
            .init(project: "example", decisionKey: "promotion", assumptionKey: authority.key)
        ])) { _ in true }
        let decision = ProjectProfile.MemoryDecision(kind: "searchPromotion", title: "Promotion", outcome: "Not proven",
            owner: "Operator", environment: "production", observedAt: "2026-11-28", deadline: nil, nextProof: "Read exact check",
            source: nil, sourceDigest: nil, decisionKey: "promotion", allowedMemoryScopes: ["production proof"])
        let deployment = ProjectProfile.Release(service: "Reviewer", revision: String(revision.prefix(8)), environment: "production",
            observedAt: "2026-11-21T22:13:58+07:00", summary: "Recorded release", migration: nil,
            basis: .deployReceipt, source: .init(path: receipt.path))
        return .init(schema: ProjectProfile.schemaName, project: folder.path, name: "Example", timeZone: "Asia/Bangkok",
            migrations: nil, production: [deployment], memoryDecisions: [decision],
            memoryProjectID: "example", memoryRegisterPath: memory.path)
    }

    func testExactHistoricalReceiptOpensOnlyOnceKnownAndIsNotCurrentState() throws {
        let profile = try setup()
        let req = try XCTUnwrap(Evidence.request(profile: profile, displayed: profile.production))
        XCTAssertNil(Evidence.inspect(req, profile: profile, displayed: profile.production, knownAt: known.addingTimeInterval(-1)))
        let record = try XCTUnwrap(Evidence.inspect(req, profile: profile, displayed: profile.production, knownAt: after))
        XCTAssertEqual(record.revision, revision)
        XCTAssertEqual(record.recordedAt, ISO8601.date("2026-11-21T22:13:58.823+07:00"))
        XCTAssertEqual(record.learnedAt, known)
        XCTAssertTrue(record.moveWasDeferred)
        XCTAssertTrue(record.authority.contains("remained the database authority"))
        XCTAssertFalse(record.authority.contains("/Users/"))
        XCTAssertEqual(Evidence.revealPath(record, profile: profile, displayed: profile.production, knownAt: after),
                       profile.production[0].source.path)
        try Data("Changed receipt".utf8).write(to: URL(fileURLWithPath: profile.production[0].source.path))
        XCTAssertNil(Evidence.revealPath(record, profile: profile, displayed: profile.production, knownAt: after))
    }

    func testWrongArtifactTimestampDigestOrScopeRemainsUnavailable() throws {
        let cases = try [
            setup(receiptRevision: String(repeating: "b", count: 40)),
            setup(timestamp: "2026-11-21T22:14:58+07:00"),
            setup(pinned: false),
            setup(scope: "other work"),
        ]
        for profile in cases {
            let req = try XCTUnwrap(Evidence.request(profile: profile, displayed: profile.production))
            XCTAssertNil(Evidence.inspect(req, profile: profile, displayed: profile.production, knownAt: after))
        }
    }

    func testDifferentReleaseAndAmbiguousHeadlineNeverBorrowTheReceipt() throws {
        var profile = try setup()
        let original = profile.production
        var other = original[0]; other.revision = "fedcab12"
        profile.production.append(other)
        XCTAssertNil(Evidence.request(profile: profile, displayed: profile.production))
        let req = try XCTUnwrap(Evidence.request(profile: profile, displayed: original))
        XCTAssertNil(Evidence.inspect(req, profile: profile, displayed: [other], knownAt: after))
        var untrusted = original[0]; untrusted.basis = .report
        profile.production = [untrusted]
        XCTAssertNil(Evidence.request(profile: profile, displayed: [untrusted]))
    }

    func testReceiptPreviewRequiresIsolatedOverviewCapture() {
        var env = ["BRIDGE_PROJECT_DEPLOYMENT_RECEIPT_PREVIEW": "1", "BRIDGE_REPORTS_SECTION": "Project Overview",
                   "BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                   "BRIDGE_REFRESH_FIXTURE": "/tmp/fixture.json", "BRIDGE_PROJECT_PROFILES": "/tmp/profiles",
                   "BRIDGE_REPORTS_SNAPSHOT": "/tmp/receipt.png"]
        XCTAssertTrue(ProjectMemoryDeploymentEvidencePreview.isRequested(env))
        env["BRIDGE_GOAL_REPLAY_PREVIEW"] = nil
        XCTAssertFalse(ProjectMemoryDeploymentEvidencePreview.isRequested(env))
    }
}
