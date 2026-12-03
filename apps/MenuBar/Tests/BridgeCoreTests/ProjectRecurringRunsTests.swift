import Darwin
import Foundation
import XCTest
@testable import BridgeCore

final class ProjectRecurringRunsTests: XCTestCase {
    private typealias Runs = ProjectRecurringRuns
    private let beforeDue = ISO8601.date("2026-11-28T01:00:00Z")!
    private let afterDue = ISO8601.date("2026-11-29T01:00:00Z")!
    private let due = "2026-11-28T06:00:00Z"
    private let next = "2026-11-29T06:00:00Z"

    private func location() throws -> URL {
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        let dir = URL(fileURLWithPath: String(cString: physical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func bytes(run: String = "expected", project: String = "pilot", workstream: String = "practice-sweep",
                       environment: String = "practice", schema: String = "recurring-run/2",
                       at: String = "2026-11-28T05:00:00Z", succeeded: Bool = true,
                       coverage: String = "complete", listings: [String]? = [],
                       additions: [String]? = [], holds: Int? = 0) throws -> Data {
        var json: [String: Any] = [
            "schema": schema, "runID": run, "projectID": project, "workstream": workstream, "environment": environment,
            "observedAt": at, "succeeded": succeeded, "coverage": coverage
        ]
        json["listingIDs"] = listings
        json["newCandidateIDs"] = additions
        json["holds"] = holds
        return try JSONSerialization.data(withJSONObject: json, options: .sortedKeys)
    }
    private func binding(_ url: URL, run: String = "expected", dueAt: String? = nil, pin: Data? = nil) -> Runs.Binding {
        .init(runID: run, path: url.path, dueAt: dueAt ?? due, approvedSHA256: pin.map(TraceCrypto.digest))
    }
    private func track(_ expected: Runs.Binding, history: [Runs.Binding]? = nil, workstream: String = "practice-sweep",
                       environment: Runs.Environment = .practice) -> Runs.Track {
        .init(projectID: "pilot", workstream: workstream, environment: environment, title: "Synthetic run",
              expected: expected, history: history, nextExpectedAt: next)
    }
    private func profile(_ tracks: [Runs.Track]) -> ProjectProfile {
        var profile = ProjectProfile(schema: ProjectProfile.schemaName, project: "/synthetic", name: "Synthetic", production: [])
        profile.memoryProjectID = "pilot"
        profile.recurringRuns = tracks
        return profile
    }
    private func read(_ track: Runs.Track, now: Date? = nil) throws -> Runs.Report {
        try XCTUnwrap(Runs.inspect(profile: profile([track]), now: now ?? afterDue).first)
    }

    func testTrueZeroMissedUnreadableAndChangedRemainDifferent() throws {
        let url = try location().appendingPathComponent("expected.json")
        let missing = track(binding(url))
        XCTAssertEqual(try read(missing, now: beforeDue).state, .awaiting)
        let missed = try read(missing)
        XCTAssertEqual(missed.state, .missed)
        XCTAssertNil(missed.lastRecorded)
        XCTAssertNil(missed.distinctListings)
        try Data("unreadable".utf8).write(to: url)
        XCTAssertEqual(try read(missing).state, .unreadable)
        let zero = try bytes()
        try zero.write(to: url)
        XCTAssertEqual(try read(missing).state, .pendingReview)
        let approved = track(binding(url, pin: zero))
        let recorded = try read(approved)
        XCTAssertEqual(recorded.state, .successZero)
        XCTAssertEqual(recorded.lastRecorded?.newCandidates, 0)
        XCTAssertEqual(recorded.lastRecorded?.holds, 0)
        XCTAssertEqual(recorded.distinctListings, 0)
        XCTAssertEqual(recorded.nextExpectedAt, ISO8601.date(next))
        XCTAssertEqual(try read(approved, now: afterDue.addingTimeInterval(3600)), recorded)
        try bytes(additions: ["new"]).write(to: url)
        let changed = try read(approved)
        XCTAssertEqual(changed.state, .changed)
        XCTAssertNil(changed.lastRecorded)
        XCTAssertNil(changed.distinctListings)
    }

    func testTwoRunsCountNinetyThreeAndDifferentScopeNeverEntersTheTotal() throws {
        let dir = try location()
        let first = dir.appendingPathComponent("first.json")
        let second = dir.appendingPathComponent("second.json")
        let other = dir.appendingPathComponent("other.json")
        let listings = (1...93).map { "listing-\($0)" }
        let early = "2026-11-27T05:00:00Z"
        let old = try bytes(run: "prior", at: early, listings: listings + listings)
        let current = try bytes(listings: listings, additions: ["new", "new"])
        let wrong = try bytes(run: "unrelated", workstream: "not-practice-sweep", at: early, listings: ["other"])
        try old.write(to: first); try current.write(to: second); try wrong.write(to: other)
        let configured = track(binding(second, pin: current), history: [
            binding(first, run: "prior", dueAt: early, pin: old),
            binding(other, run: "unrelated", dueAt: early, pin: wrong)
        ])
        let row = try read(configured)
        XCTAssertEqual(row.state, .success)
        XCTAssertEqual(row.distinctListings, 93)
        XCTAssertTrue(row.exactAcrossMatchingRuns)
        XCTAssertEqual(row.listingRunCount, 2)
        XCTAssertEqual(row.excludedHistoryCount, 1)
        XCTAssertEqual(row.lastRecorded?.newCandidates, 1)
        XCTAssertEqual(row.lastRecorded?.receiptAt, ISO8601.date("2026-11-28T05:00:00Z"))
        let productionReading = try read(track(binding(second, pin: current), environment: .production))
        XCTAssertEqual(productionReading.state, .scopeMismatch)
        XCTAssertNil(productionReading.distinctListings)
        try bytes(listings: ["not-reviewed"], additions: ["not-reviewed"]).write(to: second)
        let changed = try read(configured)
        XCTAssertEqual(changed.state, .changed)
        XCTAssertEqual(changed.lastRecorded?.runID, "prior")
        XCTAssertEqual(changed.lastRecorded?.receiptAt, ISO8601.date(early))
        XCTAssertEqual(changed.distinctListings, 93)
        XCTAssertEqual(changed.listingRunCount, 1)
    }

    func testPartialOrFailedCountsAreNotSuccessZero() throws {
        let url = try location().appendingPathComponent("expected.json")
        let cases: [(Data, Runs.State, Int?)] = [
            (try bytes(coverage: "partial", listings: ["one"]), .incomplete, 1),
            (try bytes(listings: ["one"], additions: nil), .incomplete, 1),
            (try bytes(succeeded: false, listings: ["one"]), .failed, nil),
            (try bytes(schema: "recurring-run/1"), .unreadable, nil),
            (try bytes(holds: -1), .unreadable, nil),
            (try bytes(at: "2026-02-30T00:00:00Z"), .unreadable, nil),
            (try bytes(at: "2027-01-01T00:00:00Z"), .unreadable, nil)
        ]
        for (input, state, count) in cases {
            try input.write(to: url)
            let report = try read(track(binding(url, pin: input)))
            XCTAssertEqual(report.state, state)
            XCTAssertEqual(report.distinctListings, count)
            XCTAssertNil(report.lastRecorded?.newCandidates)
        }
    }

    func testWrongRunAndSymlinksAreRejectedAndDuplicateBindingsFailValidation() throws {
        let dir = try location(), path = dir.appendingPathComponent("old.json")
        let archived = try bytes(run: "older")
        try archived.write(to: path)
        let evidence = track(binding(path, pin: archived))
        XCTAssertEqual(try read(evidence).state, .scopeMismatch)
        let link = dir.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        XCTAssertEqual(try read(track(binding(link, pin: archived))).state, .unreadable)
        let wrongProject = try bytes(project: "other")
        try wrongProject.write(to: path)
        XCTAssertEqual(try read(track(binding(path, pin: wrongProject))).state, .scopeMismatch)
        XCTAssertThrowsError(try profile([evidence, evidence]).validate())
        XCTAssertThrowsError(try profile([track(binding(path, dueAt: "2026-11-28T24:00:00Z"))]).validate())
        XCTAssertThrowsError(try profile([track(binding(path), history: [
            binding(dir.appendingPathComponent("unreviewed.json"), run: "prior", dueAt: "2026-11-27T01:00:00Z")
        ])]).validate())
    }
}
