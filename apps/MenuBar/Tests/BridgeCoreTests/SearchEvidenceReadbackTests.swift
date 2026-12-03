import XCTest
import CryptoKit
import Darwin
@testable import BridgeCore

final class SearchEvidenceReadbackTests: XCTestCase {
    private typealias Adapter = SearchEvidenceReadback
    private func directory() throws -> URL {
        let raw = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(raw) }
        let dir = URL(fileURLWithPath: String(cString: raw)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func source(_ object: [String: Any], at url: URL, artifact: String? = nil) throws -> Adapter.Source {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return .init(path: url.path, sha256: digest,
                     scope: .init(project: "synthetic-project", environment: "operator-selected scope", requestedArtifact: artifact))
    }
    private func handoff(browser: String = "AI-disabled isolated local runtime: Harbor search returned two current cards; details opened and Save showed Saved. No live map/geocoder check.") -> [String: Any] {
        ["task": "Local ChatKit read-only partner catalog takeover", "date": "2020-05-07 UTC", "base": "synthetic-base",
         "verification": ["browser": browser], "remaining": ["Mobile and responsive testing remain."]]
    }
    private func smoke(method: String = "GET", status: Int = 200) -> [String: Any] {
        let check: [String: Any] = ["status": status, "sha256": String(repeating: "a", count: 64), "ms": 15]
        return ["utc": "2020-05-08T10:30:00Z", "method": method, "apiVersion": "test-version",
                "openapi": check, "feed": check, "catalogFirstPage": check, "catalogPageShape": ["data": 7]]
    }

    func testHandoffRemainsHistoricalBrowserAssertionNotCurrentDesktopProof() throws {
        let dir = try directory()
        let input = try source(handoff(), at: dir.appendingPathComponent("handoff.json"), artifact: "synthetic-base")
        let review = Adapter.desktop(input)
        XCTAssertEqual(review.state, .observed)
        let value = try XCTUnwrap(review.observation)
        XCTAssertEqual(value.recordedDay, .day(year: 2020, month: 5, day: 7))
        XCTAssertEqual(value.timeZone, "UTC")
        XCTAssertEqual(value.recordedEnvironment, .localIsolated)
        XCTAssertEqual(value.browserJourney, .reportedPass)
        XCTAssertEqual(value.desktop, .unknown, "The handoff does not state viewport dimensions")
        XCTAssertEqual(value.phone, .unknown)
        XCTAssertEqual(value.testedArtifact, .unrecorded, "A base revision is not a tested final artifact")
        XCTAssertEqual(value.scope.requestedArtifact, "synthetic-base")
    }

    func testUnrecognizedOrNegatedBrowserLanguageNeverBecomesPass() throws {
        let dir = try directory()
        let input = try source(handoff(browser: "Desktop validation failed; retry later."), at: dir.appendingPathComponent("handoff.json"))
        let review = Adapter.desktop(input)
        XCTAssertEqual(review.state, .observed)
        XCTAssertEqual(review.observation?.browserJourney, .unknown)
        XCTAssertEqual(review.observation?.recordedEnvironment, .unrecorded)
        XCTAssertEqual(review.observation?.phone, .unknown)
    }

    func testAPISmokeIsTimestampedGETOnlyNotUIAcceptance() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("smoke.json")
        let input = try source(smoke(), at: url, artifact: "synthetic-head")
        let review = Adapter.apiSmoke(input)
        XCTAssertEqual(review.state, .observed)
        let value = try XCTUnwrap(review.observation)
        XCTAssertEqual(value.observedAt, .timestamp(try XCTUnwrap(ISO8601DateFormatter().date(from: "2020-05-08T10:30:00Z"))))
        XCTAssertEqual(value.openAPIStatus, 200)
        XCTAssertEqual(value.recordedEnvironment, .unrecorded)
        XCTAssertEqual(value.firstPageRecordCount, 7)
        XCTAssertEqual(value.uiAcceptance, .unknown)
        XCTAssertEqual(value.testedArtifact, .unrecorded)
        let badMethod = try source(smoke(method: "POST"), at: url)
        XCTAssertEqual(Adapter.apiSmoke(badMethod).state, .unreadable)
        let failure = try source(smoke(status: 503), at: url)
        XCTAssertEqual(Adapter.apiSmoke(failure).observation?.feedStatus, 503)
        XCTAssertEqual(Adapter.apiSmoke(failure).observation?.uiAcceptance, .unknown)
    }

    func testChangedMissingMalformedAndSymlinkNeverYieldObservation() throws {
        let dir = try directory()
        let url = dir.appendingPathComponent("handoff.json")
        let input = try source(handoff(), at: url)
        try Data("changed".utf8).write(to: url)
        XCTAssertEqual(Adapter.desktop(input).state, .changed)
        XCTAssertNil(Adapter.desktop(input).observation)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(Adapter.desktop(input).state, .missing)
        let malformed = try source(["task": "not the expected shape"], at: url)
        XCTAssertEqual(Adapter.desktop(malformed).state, .unreadable)
        try FileManager.default.removeItem(at: url)
        let target = dir.appendingPathComponent("target.json")
        _ = try source(handoff(), at: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertEqual(Adapter.desktop(input).state, .unreadable)
    }

    func testDateOnlyAndInvalidDatesAreNotConvertedToInstants() throws {
        let dir = try directory(), url = dir.appendingPathComponent("handoff.json")
        var object = handoff()
        object["date"] = "2020-02-30 UTC"
        let input = try source(object, at: url)
        XCTAssertEqual(Adapter.desktop(input).state, .unreadable)
        object["date"] = "2020-05-07T10:00:00Z"
        let timestampInDayField = try source(object, at: url)
        XCTAssertEqual(Adapter.desktop(timestampInDayField).state, .unreadable)
    }

    /// Explicit local acceptance only. Paths, fingerprints and expected
    /// source readings are injected by the operator, never embedded or logged.
    /// This performs no network access and never modifies either source.
    func testExplicitLocalSourcesWhenRequested() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["BRIDGE_TEST_SEARCH_READBACK"] == "1" else {
            throw XCTSkip("Explicit local Search readback not requested")
        }
        guard let handoffPath = env["BRIDGE_TEST_SEARCH_HANDOFF_PATH"],
              let handoffHash = env["BRIDGE_TEST_SEARCH_HANDOFF_SHA256"],
              let smokePath = env["BRIDGE_TEST_SEARCH_SMOKE_PATH"],
              let smokeHash = env["BRIDGE_TEST_SEARCH_SMOKE_SHA256"],
              let day = env["BRIDGE_TEST_SEARCH_EXPECT_DAY"].flatMap(ProjectSourceObservation.ObservedDate.parse),
              let zone = env["BRIDGE_TEST_SEARCH_EXPECT_ZONE"],
              let timestamp = env["BRIDGE_TEST_SEARCH_EXPECT_UTC"].flatMap(ProjectSourceObservation.ObservedDate.parse),
              let count = env["BRIDGE_TEST_SEARCH_EXPECT_FIRST_PAGE"].flatMap(Int.init),
              let expectedStatus = env["BRIDGE_TEST_SEARCH_EXPECT_STATUS"].flatMap(Int.init) else {
            XCTFail("Local acceptance configuration is incomplete or invalid")
            return
        }
        let scope = Adapter.Scope(project: "operator-approved", environment: "operator-declared")
        let handoff = Adapter.desktop(.init(path: handoffPath, sha256: handoffHash, scope: scope))
        guard handoff.state == .observed, let browser = handoff.observation else {
            XCTFail("Local browser handoff did not yield an observed pinned source")
            return
        }
        XCTAssertTrue(browser.recordedDay == day && browser.timeZone == zone, "Browser observation date or zone differed")
        XCTAssertTrue(browser.browserJourney == .reportedPass, "Historical browser assertion was not recognized")
        XCTAssertTrue(browser.desktop == .unknown && browser.phone == .unknown && browser.testedArtifact == .unrecorded,
                      "Unrecorded viewport or artifact must remain unknown")
        let api = Adapter.apiSmoke(.init(path: smokePath, sha256: smokeHash, scope: scope))
        guard api.state == .observed, let smoke = api.observation else {
            XCTFail("Local API smoke did not yield an observed pinned source")
            return
        }
        XCTAssertTrue(smoke.observedAt == timestamp, "API observation timestamp differed")
        XCTAssertTrue(smoke.openAPIStatus == expectedStatus && smoke.feedStatus == expectedStatus && smoke.catalogStatus == expectedStatus,
                      "One or more historical endpoint statuses differed")
        XCTAssertTrue(smoke.firstPageRecordCount == count, "Historical first-page count differed")
        XCTAssertTrue(smoke.uiAcceptance == .unknown && smoke.testedArtifact == .unrecorded && smoke.recordedEnvironment == .unrecorded,
                      "Missing UI, artifact, or source-environment proof must remain unknown")
    }
}
