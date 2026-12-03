import Darwin
import Foundation
import XCTest
@testable import BridgeCore

final class ProjectEditorialReadbackTests: XCTestCase {
    private typealias E = ProjectEditorialReadback
    private let cutoff = ISO8601DateFormatter().date(from: "2031-03-05T11:00:00Z")!
    private func location(_ name: String) throws -> URL {
        let raw = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(raw) }
        let dir = URL(fileURLWithPath: String(cString: raw), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent(name)
    }
    private func profile(_ cohort: ProjectProfile.EditorialCohort) -> ProjectProfile {
        var profile = ProjectProfile(schema: ProjectProfile.schemaName, project: "/synthetic", name: "Synthetic", timeZone: "UTC", production: [])
        profile.editorial = [cohort]
        return profile
    }
    private func measure(_ label: String, _ count: Int?, _ denominator: Int? = nil) -> ProjectProfile.EditorialCohort.Measure {
        .init(label: label, count: count, denominator: denominator)
    }
    private func inspect(_ cohort: ProjectProfile.EditorialCohort) -> E.Review {
        E.inspect(profile: profile(cohort), cohort: cohort, asOf: cutoff)
    }

    private func fixture(_ scope: String, _ counts: [String: Int], day: String = "2031-03-02") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schema": "project-editorial-readback/1", "scope": scope,
                                                     "observedOn": day, "counts": counts], options: [.sortedKeys])
    }

    func testLaterIntakeConservesItsOwnDenominatorAndDoesNotAdoptWeeklyTotals() throws {
        let url = try location("intake.json")
        var counts = ["inputs": 12, "inserted": 5, "existing": 1, "held": 3, "inactive": 2, "repeated": 1,
                      "newOccurrences": 5, "candidatePairs": 5, "approvals": 0]
        let bytes = try fixture("production-intake", counts)
        try bytes.write(to: url)
        var c = ProjectProfile.EditorialCohort(title: "Intake", environment: "Production intake", observedAt: "2031-03-02",
            measures: [measure(E.weekly, 8), measure(E.later, 5, 12), measure(E.intakeHeld, 3, 12), measure(E.approvals, 0)],
            source: .init(path: url.path))
        let matched = inspect(c)
        XCTAssertEqual(matched.state, .matched)
        XCTAssertEqual(matched.recordedDay, "2031-03-02")
        XCTAssertEqual(matched.measures.first { $0.label == E.later }?.denominator, 12)
        XCTAssertFalse(matched.measures.contains { $0.label == E.weekly })
        c.measures[1].denominator = 8
        XCTAssertEqual(inspect(c).state, .differs)
        c.measures[1].denominator = 12
        counts.removeValue(forKey: "approvals")
        try fixture("production-intake", counts).write(to: url)
        let dropped = inspect(c)
        XCTAssertEqual(dropped.state, .differs)
        XCTAssertNil(try XCTUnwrap(dropped.measures.first { $0.label == E.approvals }).count)
        counts["held"] = 4
        try fixture("production-intake", counts).write(to: url)
        XCTAssertEqual(inspect(c).state, .unavailable)
        c.sourceDigest = TraceCrypto.digest(bytes)
        XCTAssertEqual(inspect(c).state, .differs)
    }

    func testLocalAuditKeepsPracticePassesSeparateFromHostedProof() throws {
        let url = try location("audit.json")
        let counts = ["total": 12, "published": 3, "elapsed": 1, "remaining": 8,
                      "practicePassed": 6, "practiceHeld": 2, "hostedPassed": 0]
        let bytes = try fixture("local-field-audit", counts)
        try bytes.write(to: url)
        var c = ProjectProfile.EditorialCohort(title: "Local audit", environment: "Local field checks", observedAt: "2031-03-02",
            measures: [measure(E.published, 3, 12), measure(E.elapsed, 1, 12), measure(E.practicePass, 6, 8),
                       measure(E.practiceHeld, 2, 8), measure(E.hostedPass, 0, 8)],
            source: .init(path: url.path), sourceDigest: TraceCrypto.digest(bytes))
        XCTAssertEqual(inspect(c).state, .matched)
        XCTAssertTrue(inspect(c).pinned)
        c.measures[4].count = 6
        XCTAssertEqual(inspect(c).state, .differs)
        XCTAssertEqual(inspect(c).measures.first { $0.label == E.hostedPass }?.count, 0)
        try fixture("local-field-audit", counts, day: "2031-03-01").write(to: url)
        c.sourceDigest = nil
        XCTAssertEqual(inspect(c).state, .unavailable)
        c.environment = "Production feeds"
        XCTAssertEqual(inspect(c).state, .unsupported)
    }

    func testFiveExactFeedTargetsCannotBecomeFiveImports() throws {
        let url = try location("feed.json")
        let ids = (1...5).map { String(format: "00000000-0000-4000-8000-%012d", $0) }
        let records = ids.map { ["sync_id": $0, "revision": 1, "current_revision": 1,
                                 "record_fingerprint": String(repeating: "a", count: 64)] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: [
            "status": "retained", "hostedReview": ["data": "live"],
            "partnerWireReceipt": ["observedAtUtc": "2026-11-24T02:00:00Z", "methods": ["GET"],
                "exactPublishedRevisions": 5, "pending": ["status": 200, "matchingSyncIds": ids],
                "catalog": ["status": 200, "matchingSyncIds": ids]],
            "publishedVerifiedRevisions": records
        ])
        try data.write(to: url)
        let c = ProjectProfile.EditorialCohort(title: "Partner delivery", environment: "Production feeds", observedAt: "2026-11-24",
            measures: [measure(E.feed, 5), measure(E.imports, nil)], source: .init(path: url.path))
        var p = profile(c)
        p.memoryProjectID = "synthetic"
        p.memoryDecisions = [.init(kind: "partnerImport", title: "Import", outcome: "Unconfirmed", owner: "Partner",
            environment: "production", observedAt: "2026-11-24", nextProof: "Verify import", decisionKey: "import")]
        p.partnerImportEvidence = .init(feed: .init(path: url.path, sourceDigest: TraceCrypto.digest(data),
            freshnessBinding: .init(projectID: "synthetic", decisionKey: "import")), expectedFeedStatus: "retained",
            consumer: "partner", environment: "production", ackSources: [
                .init(path: url.path + ".not-approved-for-any-import-conclusion", sourceDigest: TraceCrypto.digest(data))
            ])
        let observed = E.inspect(profile: p, cohort: c, asOf: cutoff)
        XCTAssertEqual(observed.state, .matched)
        XCTAssertEqual(observed.measures.first { $0.label == E.feed }?.count, 5)
        XCTAssertNil(try XCTUnwrap(observed.measures.first { $0.label == E.imports }).count)
        var misclaimed = c
        misclaimed.measures[1].count = 5
        p.editorial = [misclaimed]
        XCTAssertEqual(E.inspect(profile: p, cohort: misclaimed, asOf: cutoff).state, .differs)
        p.partnerImportEvidence?.feed.freshnessBinding?.projectID = "different-project"
        XCTAssertEqual(E.inspect(profile: p, cohort: misclaimed, asOf: cutoff).state, .unavailable)
    }
}
