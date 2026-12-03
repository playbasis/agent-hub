import XCTest
import CryptoKit
import Darwin
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class PartnerImportDisplayTests: XCTestCase {
    private let ids = (1...5).map { String(format: "00000000-0000-4000-8000-%012d", $0) }
    private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func fingerprint(_ i: Int) -> String { digest(Data("synthetic-\(i)".utf8)) }
    private func directory() throws -> URL {
        let path = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(path) }
        let dir = URL(fileURLWithPath: String(cString: path), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }; return dir
    }
    private func save(_ object: [String: Any], at url: URL, binding: ProjectProfile.MemorySourceBinding?) throws -> ProjectProfile.PartnerImportSource {
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]); try bytes.write(to: url)
        return .init(path: url.path, sourceDigest: digest(bytes), freshnessBinding: binding)
    }
    private func feed() -> [String: Any] {
        let page: [String: Any] = ["status": 200, "matchingSyncIds": ids]
        return ["status": "synthetic-feed", "hostedReview": ["data": "live"],
                "partnerWireReceipt": ["observedAtUtc": "2026-11-24T03:04:05Z", "methods": ["GET"], "exactPublishedRevisions": 5, "pending": page, "catalog": page],
                "publishedVerifiedRevisions": ids.enumerated().map { i, id in ["sync_id": id, "revision": 1, "current_revision": 1, "record_fingerprint": fingerprint(i)] }]
    }
    private func ack(_ count: Int) -> [String: Any] {
        ["schema": "partner-import-ack/1", "receiptID": "10000000-0000-4000-8000-000000000001", "consumer": "synthetic-consumer", "environment": "production", "issuer": "synthetic-issuer", "recordedAt": "2026-11-25T04:05:06Z",
         "entries": ids.prefix(count).enumerated().map { i, id in ["syncID": id, "revision": 1, "fingerprint": fingerprint(i), "outcome": "accepted"] }]
    }
    private func profile(feed: ProjectProfile.PartnerImportSource, acknowledgements: [ProjectProfile.PartnerImportSource]? = nil) throws -> ProjectProfile {
        let object: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic", "name": "Synthetic", "production": [], "timeZone": "UTC", "memoryProjectID": "synthetic",
            "memoryDecisions": [["kind": "partnerImport", "decisionKey": "import", "title": "Import", "outcome": "Unconfirmed", "owner": "Owner", "environment": "production", "observedAt": "2026-11-24", "nextProof": "Obtain ACKs"]]]
        var result = try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: object))
        result.partnerImportEvidence = .init(feed: feed, expectedFeedStatus: "synthetic-feed", consumer: "synthetic-consumer", environment: "production", ackSources: acknowledgements)
        return result
    }
    func testOnlyBoundSourcesAreReadAndReportsRemainUnauthenticated() throws {
        let dir = try directory(), binding = ProjectProfile.MemorySourceBinding(projectID: "synthetic", decisionKey: "import")
        let feedSource = try save(feed(), at: dir.appendingPathComponent("feed.json"), binding: binding)
        let four = try save(ack(4), at: dir.appendingPathComponent("ack.json"), binding: binding)
        var p = try profile(feed: feedSource)
        XCTAssertEqual(ProjectMemoryFreshnessSelection.plan(p).partnerIndex, 0)
        let noACK = try XCTUnwrap(PartnerImportDisplay.read(p, asOf: Date(timeIntervalSince1970: 2_000_000_000)))
        XCTAssertEqual(noACK.state, .result(.noExpectedACKSource)); XCTAssertNil(noACK.reportedAccepted)
        XCTAssertEqual(noACK.sourceReportedTargetCount, 5)
        p.partnerImportEvidence?.ackSources = [four]
        let partial = try XCTUnwrap(PartnerImportDisplay.read(p, asOf: Date(timeIntervalSince1970: 2_000_000_000)))
        XCTAssertEqual(partial.state, .result(.partialReported)); XCTAssertEqual(partial.reportedAccepted, 4)
        XCTAssertEqual(partial.sourceReportedTargetCount, 5, "The number of feed targets does not depend on candidate ACK count")
        XCTAssertEqual(partial.feedObservedAt, ISO8601DateFormatter().date(from: "2026-11-24T03:04:05Z"))
        let rendered = String(describing: partial)
        XCTAssertFalse(rendered.contains(ids[0])); XCTAssertFalse(rendered.contains(feedSource.sourceDigest)); XCTAssertFalse(rendered.contains(feedSource.path))
        var unbound = p; unbound.partnerImportEvidence?.ackSources?[0].freshnessBinding = .init(projectID: "other", decisionKey: "import")
        XCTAssertNil(ProjectMemoryFreshnessSelection.plan(unbound).partnerIndex)
        XCTAssertFalse(ProjectMemoryFreshnessSelection.plan(unbound).warnings.isEmpty)
        XCTAssertNil(PartnerImportDisplay.read(unbound), "An unapproved candidate must not be read")
        var reads = 0
        let spy: (ProjectProfile.PartnerImportConfiguration, Date) -> PartnerImportDisplay = { _,_ in reads += 1; return .init(state: .checking) }
        XCTAssertNil(PartnerImportDisplay.read(unbound, asOf: Date(), inspect: spy))
        XCTAssertEqual(reads, 0, "Binding rejection must occur before the adapter can open any source")
        var unboundFeed = p; unboundFeed.partnerImportEvidence?.feed.freshnessBinding = nil
        XCTAssertNil(ProjectMemoryFreshnessSelection.plan(unboundFeed).partnerIndex)
        XCTAssertNil(PartnerImportDisplay.read(unboundFeed))
        var wrongRole = p; wrongRole.memoryDecisions?[0].kind = "searchDemo"
        XCTAssertNil(ProjectMemoryFreshnessSelection.plan(wrongRole).partnerIndex)
        XCTAssertNil(PartnerImportDisplay.read(wrongRole))
        var duplicate = p; duplicate.memoryDecisions?.append(try XCTUnwrap(p.memoryDecisions?.first))
        XCTAssertNil(ProjectMemoryFreshnessSelection.plan(duplicate).partnerIndex)
        XCTAssertNil(PartnerImportDisplay.read(duplicate))
        XCTAssertNil(PartnerImportDisplay.read(duplicate, asOf: Date(), inspect: spy)); XCTAssertEqual(reads, 0)
        XCTAssertNotNil(PartnerImportDisplay.read(p, asOf: Date(), inspect: spy)); XCTAssertEqual(reads, 1)
    }
    func testSanitizedStateTextAndOmittedDecisionRemainUnconfirmed() throws {
        let states: [PartnerImportEvidence.State] = [.invalidConfiguration, .feedMissing, .feedUnreadable, .feedChanged, .feedFuture, .noExpectedACKSource, .ackMissing, .ackUnreadable, .ackChanged, .ackFuture, .partialReported, .allTargetsReported, .conflicting]
        for state in states {
            let text = ProjectMemoryDecisionWidget.partnerStateText(state, accepted: 4, rejected: 0)
            XCTAssertTrue(text.lowercased().contains("unconfirmed"))
            XCTAssertFalse(text.contains(ids[0])); XCTAssertFalse(text.contains("/synthetic/"))
        }
        XCTAssertFalse(ProjectMemoryDecisionWidget.partnerStateText(.noExpectedACKSource, accepted: nil, rejected: nil).contains("0/5"))
        let p = try profile(feed: .init(path: "/synthetic/feed.json", sourceDigest: String(repeating: "a", count: 64), freshnessBinding: .init(projectID: "synthetic", decisionKey: "import")))
        let model = ProjectMemoryWidgetModel.from(profile: p)
        XCTAssertFalse(model.rankedRechecks.contains { $0.contextIndex == 0 }, "Unranked partner result must use additional-evidence disclosure")
    }
    func testStalePartnerScanCannotAppearCurrent() throws {
        let p = try profile(feed: .init(path: "/synthetic/feed.json", sourceDigest: String(repeating: "a", count: 64), freshnessBinding: .init(projectID: "synthetic", decisionKey: "import")))
        let old = ProjectMemoryReadbackKey(profile: p, activityRevision: 1, overviewRevision: Date(timeIntervalSince1970: 1))
        let current = ProjectMemoryReadbackKey(profile: p, activityRevision: 2, overviewRevision: Date(timeIntervalSince1970: 2))
        let value = PartnerImportDisplay(state: .result(.allTargetsReported), feedObservedAt: Date(timeIntervalSince1970: 10),
            sourceReportedTargetCount: 3, reportedAccepted: 3)
        let cache = ProjectMemoryReadbackCache(key: old, value: value, checkedAt: Date(timeIntervalSince1970: 100))
        let pending = ProjectMemoryReadbackPresentation.resolve(current: current, cache: cache)
        XCTAssertTrue(pending.checking); XCTAssertEqual(pending.checkedAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(ProjectMemoryDecisionWidget.partnerTargetLine(value, check: nil),
                       "Feed receipt reports 3 target revisions · Actual imports unknown")
        XCTAssertNil(ProjectMemoryDecisionWidget.partnerTargetLine(value, check: .init(checking: pending.checking, checkedAt: pending.checkedAt)))
        XCTAssertNil(ProjectMemoryDecisionWidget.partnerTargetLine(value, check: .init(checking: false, checkedAt: pending.checkedAt, failure: .timedOut)))
        let incomplete = ProjectMemoryReadbackCheck(checking: pending.checking, checkedAt: pending.checkedAt, kind: .partnerScan, failure: .timedOut).label ?? ""
        XCTAssertTrue(incomplete.contains("incomplete")); XCTAssertTrue(incomplete.contains("previous"))
    }

    func testReceiptActionRechecksExactProjectDecisionAndFeedBytes() throws {
        typealias Evidence = ProjectMemoryPartnerFeedEvidence
        let dir = try directory(), binding = ProjectProfile.MemorySourceBinding(projectID: "synthetic", decisionKey: "import")
        let file = dir.appendingPathComponent("feed.json")
        let approved = try save(feed(), at: file, binding: binding)
        let unavailableACK = ProjectProfile.PartnerImportSource(path: dir.appendingPathComponent("absent-ack.json").path,
            sourceDigest: String(repeating: "b", count: 64), freshnessBinding: binding)
        var p = try profile(feed: approved, acknowledgements: [unavailableACK])
        XCTAssertNil(Evidence.request(profile: p, decisionKey: "import"), "Receipt reveal is limited to the selected project")
        p.project = dir.path
        let query = try XCTUnwrap(Evidence.request(profile: p, decisionKey: "import"))
        XCTAssertNil(Evidence.request(profile: p, decisionKey: "similar-import"))
        let time = try XCTUnwrap(ISO8601.date("2026-11-28T12:00:00Z"))
        let early = try XCTUnwrap(ISO8601.date("2026-11-23T12:00:00Z"))
        XCTAssertNil(Evidence.inspect(query, profile: p, asOf: early))
        let previouslySeen = try XCTUnwrap(Evidence.inspect(query, profile: p, asOf: time))
        XCTAssertEqual(previouslySeen.reportedTargets, 5, "A missing ACK does not hide otherwise valid feed evidence")
        XCTAssertEqual(Evidence.revealPath(previouslySeen, profile: p, asOf: time), file.path)
        var unbound = p
        unbound.partnerImportEvidence?.feed.freshnessBinding = nil
        XCTAssertNil(Evidence.revealPath(previouslySeen, profile: unbound, asOf: time))
        var changedConfig = p
        changedConfig.partnerImportEvidence?.consumer = "different"
        XCTAssertNil(Evidence.revealPath(previouslySeen, profile: changedConfig, asOf: time))
        try Data("Unreviewed replacement".utf8).write(to: file)
        XCTAssertNil(Evidence.revealPath(previouslySeen, profile: p, asOf: time))
        XCTAssertNil(PartnerImportDisplay.read(p, asOf: time)?.sourceReportedTargetCount)
    }

    func testPartnerReceiptPreviewRequiresIsolationAndCannotCompeteWithDeploymentPreview() {
        var env = ["BRIDGE_PROJECT_PARTNER_RECEIPT_PREVIEW": "1", "BRIDGE_REPORTS_SECTION": "Project Overview",
                   "BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                   "BRIDGE_REFRESH_FIXTURE": "/tmp/fixture.json", "BRIDGE_PROJECT_PROFILES": "/tmp/profiles",
                   "BRIDGE_REPORTS_SNAPSHOT": "/tmp/receipt.png"]
        XCTAssertTrue(ProjectMemoryPartnerFeedEvidencePreview.isRequested(env))
        env["BRIDGE_PROJECT_DEPLOYMENT_RECEIPT_PREVIEW"] = "1"
        XCTAssertFalse(ProjectMemoryPartnerFeedEvidencePreview.isRequested(env))
        XCTAssertFalse(ProjectMemoryDeploymentEvidencePreview.isRequested(env))
        env["BRIDGE_PROJECT_DEPLOYMENT_RECEIPT_PREVIEW"] = nil
        env["BRIDGE_GOAL_REPLAY_PREVIEW"] = nil
        XCTAssertFalse(ProjectMemoryPartnerFeedEvidencePreview.isRequested(env))
    }

    func testClosedDisclosureNamesWarningAndAsOfIsSeparateFromCompletion() {
        let cases: [(PartnerImportDisplay.State, String)] = [
            (.result(.feedChanged), "feed changed"), (.result(.ackChanged), "ACK candidate changed"),
            (.result(.conflicting), "conflicting"), (.result(.feedFuture), "future-dated feed"),
            (.result(.ackFuture), "future-dated ACK"), (.incomplete, "scan incomplete")
        ]
        for (state, expected) in cases {
            let label = ProjectMemoryDecisionWidget.partnerClosedLabel(state)
            XCTAssertTrue(label.contains(expected)); XCTAssertTrue(label.contains("unconfirmed"))
        }
        let timedOut = ProjectMemoryReadbackCheck(checking: true, checkedAt: Date(timeIntervalSince1970: 200), kind: .partnerScan, failure: .timedOut)
        let stale = ProjectMemoryDecisionWidget.partnerClosedLabel(.result(.allTargetsReported), check: timedOut)
        XCTAssertTrue(stale.contains("refresh incomplete")); XCTAssertTrue(stale.contains("previous")); XCTAssertTrue(stale.contains("unconfirmed"))
        let firstFailure = ProjectMemoryReadbackCheck(checking: true, checkedAt: nil, kind: .partnerScan, failure: .timedOut)
        let initial = ProjectMemoryDecisionWidget.partnerClosedLabel(.incomplete, check: firstFailure)
        XCTAssertTrue(initial.contains("scan incomplete")); XCTAssertFalse(initial.contains("previous"))
        let asOf = Date(timeIntervalSince1970: 100), completed = Date(timeIntervalSince1970: 200)
        let evaluation = ProjectMemoryDecisionWidget.partnerAsOfText(asOf)
        let completion = ProjectMemoryReadbackCheck(checking: false, checkedAt: completed, kind: .partnerScan).label ?? ""
        XCTAssertTrue(evaluation.contains("1970-01-01T00:01:40.000Z")); XCTAssertTrue(evaluation.contains("scan completion shown separately"))
        XCTAssertTrue(completion.contains("1970-01-01T00:03:20Z")); XCTAssertFalse(completion.contains("00:01:40"))
        let firstFraction = ProjectMemoryDecisionWidget.partnerAsOfText(Date(timeIntervalSince1970: 100.125))
        let laterFraction = ProjectMemoryDecisionWidget.partnerAsOfText(Date(timeIntervalSince1970: 100.875))
        XCTAssertTrue(firstFraction.contains("00:01:40.125Z")); XCTAssertTrue(laterFraction.contains("00:01:40.875Z"))
        XCTAssertTrue(firstFraction.contains("approximately")); XCTAssertTrue(firstFraction.contains("comparisons use full precision"))
    }
}
