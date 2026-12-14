import XCTest
import CryptoKit
import Darwin
@testable import BridgeCore

final class PartnerImportEvidenceTests: XCTestCase {
    private typealias Adapter = PartnerImportEvidence
    private let ids = (1...101).map { String(format: "00000000-0000-4000-8000-%012d", $0) }
    private func fingerprint(_ i: Int) -> String { SHA256.hash(data: Data("synthetic-record-\(i)".utf8)).map { String(format: "%02x", $0) }.joined() }
    private func directory() throws -> URL {
        let canonical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(canonical) }
        let dir = URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func save(_ object: Any, at url: URL) throws -> Adapter.ApprovedSource {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]); try data.write(to: url)
        return .init(path: url.path, expectedDigest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    private func feed(_ targetCount: Int = 5) -> [String: Any] {
        let ids = Array(self.ids.prefix(targetCount))
        let page: [String: Any] = ["status": 200, "matchingSyncIds": ids]
        return ["status": "synthetic-hosted-readback",
                "consumerImportAckVerified": false,
                "hostedReview": ["data": "live"],
                "partnerWireReceipt": ["observedAtUtc": "2026-11-24T03:04:05Z", "methods": ["GET"], "exactPublishedRevisions": targetCount, "pending": page, "catalog": page],
                "publishedVerifiedRevisions": ids.enumerated().map { i, id in ["sync_id": id, "revision": 1, "current_revision": 1, "record_fingerprint": fingerprint(i)] }]
    }

    func testEighteenTargetsAreNotConfirmedByPartialWrongOrUnauthenticatedEvidence() throws {
        let dir = try directory()
        let source = try save(feed(18), at: dir.appendingPathComponent("batch.json"))
        let wrong = try save(ack(18, consumer: "another"), at: dir.appendingPathComponent("different.json"))
        XCTAssertFalse(review(source, [wrong]).independentlyConfirmed)
        XCTAssertNil(review(source, [wrong]).reportedAccepted)
        let partial = try save(ack(17), at: dir.appendingPathComponent("partial.json"))
        XCTAssertEqual(review(source, [partial]).reportedAccepted, 17)
        let all = try save(ack(18), at: dir.appendingPathComponent("complete.json"))
        let result = review(source, [all, all])
        XCTAssertEqual(result.reportedAccepted, 18)
        XCTAssertFalse(result.independentlyConfirmed)
        let excess = try save(feed(101), at: dir.appendingPathComponent("oversized.json"))
        XCTAssertEqual(review(excess, nil).state, .feedUnreadable)
    }

    func testAThreeRevisionBatchPreservesExactCoverageWithoutClaimingImport() throws {
        let dir = try directory()
        let source = try save(feed(3), at: dir.appendingPathComponent("feed.json"))
        let noImporterProof = review(source, nil)
        XCTAssertEqual(noImporterProof.sourceReportedTargetRevisions.count, 3)
        XCTAssertNil(noImporterProof.reportedAccepted)
        let receipt = try save(ack(3), at: dir.appendingPathComponent("ack.json"))
        let reports = review(source, [receipt])
        XCTAssertEqual(reports.state, .allTargetsReported)
        XCTAssertEqual(reports.reportedAccepted, 3)
        XCTAssertFalse(reports.independentlyConfirmed)
        let empty = try save(feed(0), at: dir.appendingPathComponent("empty.json"))
        XCTAssertEqual(review(empty, nil).state, .feedUnreadable)
    }
    private func ack(_ count: Int = 5, receiptID: String = "10000000-0000-4000-8000-000000000001", consumer: String = "synthetic-consumer", environment: String = "production", outcome: String = "accepted") -> [String: Any] {
        ["schema": "partner-import-ack/1", "receiptID": receiptID, "consumer": consumer, "environment": environment,
         "issuer": "synthetic-issuer", "recordedAt": "2026-11-25T04:05:06Z",
         "entries": ids.prefix(count).enumerated().map { i, id in ["syncID": id, "revision": 1, "fingerprint": fingerprint(i), "outcome": outcome] }]
    }
    private func review(_ feed: Adapter.ApprovedSource, _ sources: [Adapter.ApprovedSource]?) -> Adapter.Review {
        Adapter.review(feed: feed, expectedFeedStatus: "synthetic-hosted-readback", consumer: "synthetic-consumer", environment: "production", ackSources: sources, asOf: Date(timeIntervalSince1970: 2_000_000_000))
    }

    /// Explicit local acceptance; normal public tests never open local data.
    func testExplicitLocalFeedWhenRequested() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["BRIDGE_TEST_PARTNER_FEED"] == "1",
              let path = env["BRIDGE_TEST_PARTNER_PATH"], path.hasPrefix("/"),
              let digest = env["BRIDGE_TEST_PARTNER_SHA256"], let status = env["BRIDGE_TEST_PARTNER_STATUS"] else {
            throw XCTSkip("Explicit local partner feed not requested")
        }
        let result = Adapter.review(feed: .init(path: path, expectedDigest: digest), expectedFeedStatus: status,
                                    consumer: "local-review", environment: "production", ackSources: nil)
        XCTAssertEqual(result.state, .noExpectedACKSource)
        XCTAssertEqual(result.sourceReportedTargetRevisions.count, 5)
        XCTAssertNil(result.reportedAccepted)
        XCTAssertFalse(result.independentlyConfirmed)
    }

    func testFeedDoesNotImplyImportAndMissingUnreadableChangedDiffer() throws {
        let dir = try directory(), feedSource = try save(feed(), at: dir.appendingPathComponent("feed.json"))
        let none = review(feedSource, nil)
        XCTAssertEqual(none.state, .noExpectedACKSource); XCTAssertNil(none.reportedAccepted); XCTAssertFalse(none.independentlyConfirmed)
        XCTAssertEqual(none.sourceReportedTargetRevisions.count, 5)
        let missing = Adapter.ApprovedSource(path: dir.appendingPathComponent("missing.json").path, expectedDigest: String(repeating: "a", count: 64))
        XCTAssertEqual(review(feedSource, [missing]).state, .ackMissing)
        let invalidURL = dir.appendingPathComponent("invalid.json"), invalid = Data("not-json".utf8); try invalid.write(to: invalidURL)
        let invalidSource = Adapter.ApprovedSource(path: invalidURL.path, expectedDigest: SHA256.hash(data: invalid).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(review(feedSource, [invalidSource]).state, .ackUnreadable)
        let changedURL = dir.appendingPathComponent("changed.json"), original = try save(ack(), at: changedURL)
        try Data("changed".utf8).write(to: changedURL)
        let changed = review(feedSource, [original])
        XCTAssertEqual(changed.state, .ackChanged); XCTAssertNil(changed.reportedAccepted)
        XCTAssertFalse(changed.independentlyConfirmed)
    }

    func testPartialAllReportedAndDuplicateSourceNeverBecomeAuthority() throws {
        let dir = try directory(), feedSource = try save(feed(), at: dir.appendingPathComponent("feed.json"))
        let partial = try save(ack(4), at: dir.appendingPathComponent("partial.json"))
        let partialReview = review(feedSource, [partial, partial])
        XCTAssertEqual(partialReview.state, .partialReported); XCTAssertEqual(partialReview.reportedAccepted, 4)
        XCTAssertEqual(partialReview.ackDigests.count, 1); XCTAssertFalse(partialReview.independentlyConfirmed)
        let all = try save(ack(), at: dir.appendingPathComponent("all.json"))
        let complete = review(feedSource, [all])
        XCTAssertEqual(complete.state, .allTargetsReported); XCTAssertEqual(complete.reportedAccepted, 5)
        XCTAssertEqual(complete.ackRecordedAt.first, ISO8601DateFormatter().date(from: "2026-11-25T04:05:06Z"))
        XCTAssertFalse(complete.independentlyConfirmed, "Pinned candidate reports are not authenticated importer ACKs")
    }

    func testConflictingReportsAndWrongFingerprintRemainUnconfirmed() throws {
        let dir = try directory(), feedSource = try save(feed(), at: dir.appendingPathComponent("feed.json"))
        let accepted = try save(ack(), at: dir.appendingPathComponent("accepted.json"))
        let rejected = try save(ack(1, receiptID: "10000000-0000-4000-8000-000000000002", outcome: "rejected"), at: dir.appendingPathComponent("rejected.json"))
        let conflict = review(feedSource, [accepted, rejected])
        XCTAssertEqual(conflict.state, .conflicting); XCTAssertFalse(conflict.independentlyConfirmed)
        XCTAssertNil(conflict.reportedAccepted); XCTAssertNil(conflict.reportedRejected); XCTAssertNil(conflict.ignoredNonTargetEntries)
        var wrong = ack(); var entries = wrong["entries"] as! [[String: Any]]
        entries[0]["fingerprint"] = String(repeating: "f", count: 64); wrong["entries"] = entries
        let wrongSource = try save(wrong, at: dir.appendingPathComponent("wrong.json"))
        XCTAssertEqual(review(feedSource, [wrongSource]).state, .conflicting)
    }

    func testWrongConsumerEnvironmentAndSymlinkFailClosed() throws {
        let dir = try directory(), feedSource = try save(feed(), at: dir.appendingPathComponent("feed.json"))
        let wrongConsumer = try save(ack(consumer: "other"), at: dir.appendingPathComponent("consumer.json"))
        let wrongEnvironment = try save(ack(environment: "practice"), at: dir.appendingPathComponent("environment.json"))
        XCTAssertEqual(review(feedSource, [wrongConsumer]).state, .ackUnreadable)
        XCTAssertEqual(review(feedSource, [wrongEnvironment]).state, .ackUnreadable)
        XCTAssertEqual(Adapter.review(feed: feedSource, expectedFeedStatus: "synthetic-hosted-readback", consumer: "synthetic-consumer", environment: "practice", ackSources: [wrongEnvironment]).state, .invalidConfiguration)
        let alias = dir.appendingPathComponent("alias.json")
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: wrongConsumer.path)
        XCTAssertEqual(review(feedSource, [.init(path: alias.path, expectedDigest: wrongConsumer.expectedDigest)]).state, .ackUnreadable)
    }

    func testInvalidFeedCannotYieldAckConclusions() throws {
        let dir = try directory(); var bad = feed()
        var rows = bad["publishedVerifiedRevisions"] as! [[String: Any]]
        rows[1]["sync_id"] = ids[0]; bad["publishedVerifiedRevisions"] = rows
        let feedSource = try save(bad, at: dir.appendingPathComponent("feed.json"))
        let ackSource = try save(ack(), at: dir.appendingPathComponent("ack.json"))
        let result = review(feedSource, [ackSource])
        XCTAssertEqual(result.state, .feedUnreadable); XCTAssertNil(result.reportedAccepted); XCTAssertFalse(result.independentlyConfirmed)
    }

    func testFutureEvidenceIsNotCurrentButEarlierACKIsAllowed() throws {
        let dir = try directory(), feedSource = try save(feed(), at: dir.appendingPathComponent("feed.json"))
        let ackSource = try save(ack(), at: dir.appendingPathComponent("ack.json"))
        let beforeFeed = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-23T00:00:00Z"))
        let beforeACK = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-24T12:00:00Z"))
        let futureFeed = Adapter.review(feed: feedSource, expectedFeedStatus: "synthetic-hosted-readback", consumer: "synthetic-consumer", environment: "production", ackSources: [ackSource], asOf: beforeFeed)
        XCTAssertEqual(futureFeed.state, .feedFuture); XCTAssertTrue(futureFeed.sourceReportedTargetRevisions.isEmpty)
        let futureACK = Adapter.review(feed: feedSource, expectedFeedStatus: "synthetic-hosted-readback", consumer: "synthetic-consumer", environment: "production", ackSources: [ackSource], asOf: beforeACK)
        XCTAssertEqual(futureACK.state, .ackFuture); XCTAssertNil(futureACK.reportedAccepted)
        XCTAssertEqual(futureACK.ackRecordedAt.first, ISO8601DateFormatter().date(from: "2026-11-25T04:05:06Z"))
        var earlier = ack(); earlier["recordedAt"] = "2026-11-23T10:00:00Z"
        let earlierSource = try save(earlier, at: dir.appendingPathComponent("earlier.json"))
        let accepted = review(feedSource, [earlierSource])
        XCTAssertEqual(accepted.state, .allTargetsReported); XCTAssertFalse(accepted.independentlyConfirmed)
        var sameSecond = ack(); sameSecond["recordedAt"] = "2026-11-25T04:05:06.875Z"
        let sameSecondSource = try save(sameSecond, at: dir.appendingPathComponent("same-second.json"))
        let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let preciseCutoff = try XCTUnwrap(fractional.date(from: "2026-11-25T04:05:06.125Z"))
        let precise = Adapter.review(feed: feedSource, expectedFeedStatus: "synthetic-hosted-readback", consumer: "synthetic-consumer", environment: "production", ackSources: [sameSecondSource], asOf: preciseCutoff)
        XCTAssertEqual(precise.state, .ackFuture); XCTAssertNil(precise.reportedAccepted)
    }

    func testSameIDWrongRevisionIsANonTargetNotAnACKOrConflict() throws {
        let dir = try directory(), feedSource = try save(feed(), at: dir.appendingPathComponent("feed.json"))
        var candidate = ack(); var entries = candidate["entries"] as! [[String: Any]]
        entries[0]["revision"] = 2; candidate["entries"] = entries
        let source = try save(candidate, at: dir.appendingPathComponent("ack.json"))
        let result = review(feedSource, [source])
        XCTAssertEqual(result.state, .partialReported)
        XCTAssertEqual(result.reportedAccepted, 4)
        XCTAssertEqual(result.ignoredNonTargetEntries, 1)
        XCTAssertFalse(result.independentlyConfirmed)
    }
}
