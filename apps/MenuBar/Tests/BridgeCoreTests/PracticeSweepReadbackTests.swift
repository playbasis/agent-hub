import XCTest
@testable import BridgeCore

final class PracticeSweepReadbackTests: XCTestCase {
    private typealias Adapter = PracticeSweepReadback
    private let sourceDigest = String(repeating: "a", count: 64)
    private func path() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("readback.json")
    }
    /// Synthetic values only: the shape, not the private source data, is retained.
    private func fixture(environment: String = "synthetic Practice PostgreSQL", includeHolds: Bool = true,
                         count: Int = 93, addedCandidate: Bool = false) -> [String: Any] {
        let ids = (0..<93).map { ["showId": "synthetic-show-\($0)"] }
        func run(_ id: String, _ observed: String) -> [String: Any] {
            ["operationId": id, "status": "observed", "dueAt": "2026-01-01T00:00:00Z",
             "capture": ["observedAt": observed, "bodySha256": sourceDigest],
             "decision": ["operationId": id, "count": count, "decisions": ids],
             "refresh": ["operation_id": id, "status": "succeeded"]]
        }
        func firing(_ id: String, _ observed: String, hold: Bool) -> [String: Any] {
            let outcome: [String: Any] = includeHolds ? ["receipt": ["holds": hold ? [["reason": "synthetic hold"]] : []]] : [:]
            return ["operationId": id, "status": "observed", "observedAt": observed,
                    "bodySha256": sourceDigest, "showOutcome": outcome]
        }
        let a = "2026-01-02T10:00:00Z", b = "2026-01-02T10:01:00Z"
        return ["environment": environment, "runs": [run("synthetic-run-a", a), run("synthetic-run-b", b)],
                "firings": [firing("synthetic-run-a", a, hold: false), firing("synthetic-run-b", b, hold: true)],
                "candidateIds": addedCandidate ? ["synthetic-candidate-a", "synthetic-candidate-b"] : ["synthetic-candidate-a"],
                "taskIds": ["synthetic-task-a"]]
    }
    private func write(_ value: [String: Any], _ url: URL) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: url)
    }
    func testTwoSweepsUnionAndExplicitHold() throws {
        let url = try path(); try write(fixture(), url)
        let result = Adapter.review(.init(path: url.path))
        XCTAssertEqual(result.state, .observed)
        let observation = try XCTUnwrap(result.candidate)
        XCTAssertEqual(observation.runs.map(\.observedShowCount), [93, 93])
        XCTAssertEqual(observation.uniqueShowCount, 93)
        XCTAssertEqual(observation.holds, 1)
        XCTAssertEqual(observation.candidateIDs, ["synthetic-candidate-a"])
        XCTAssertEqual(observation.taskIDs, ["synthetic-task-a"])
        XCTAssertEqual(observation.lastObservedAt, ISO8601DateFormatter().date(from: "2026-01-02T10:01:00Z"))
        let later = Adapter.review(.init(path: url.path), lastAccepted: observation, now: Date(timeIntervalSince1970: 4_000_000_000))
        XCTAssertEqual(later.candidate?.lastObservedAt, observation.lastObservedAt)
        XCTAssertEqual(later.state, .observed)
    }
    func testMissingUnreadableChangedAndExplicitDeadline() throws {
        let url = try path(), noSchedule = Adapter.Expectation(path: url.path)
        XCTAssertEqual(Adapter.review(noSchedule).state, .missing)
        let expected = Adapter.Expectation(path: url.path, operationID: "future-operation", dueAt: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(Adapter.review(expected, now: Date(timeIntervalSince1970: 199)).state, .awaitingExpected)
        XCTAssertEqual(Adapter.review(expected, now: Date(timeIntervalSince1970: 201)).state, .missedExpected)
        try Data("invalid".utf8).write(to: url)
        XCTAssertEqual(Adapter.review(noSchedule).state, .unreadable)
        try write(fixture(), url)
        let original = try XCTUnwrap(Adapter.review(noSchedule).candidate)
        try write(fixture(addedCandidate: true), url)
        let changed = Adapter.review(noSchedule, lastAccepted: original)
        XCTAssertEqual(changed.state, .changed)
        XCTAssertEqual(changed.lastAccepted, original)
        XCTAssertEqual(Adapter.review(expected, now: Date(timeIntervalSince1970: 201)).state, .missedExpected)
    }
    func testUnknownHoldsAndStrictScopeAndCount() throws {
        let url = try path(), expected = Adapter.Expectation(path: url.path)
        try write(fixture(includeHolds: false), url)
        XCTAssertNil(Adapter.review(expected).candidate?.holds)
        try write(fixture(environment: "production"), url)
        XCTAssertEqual(Adapter.review(expected).state, .unreadable)
        try write(fixture(count: 92), url)
        XCTAssertEqual(Adapter.review(expected).state, .unreadable)
    }
    func testNoFollow() throws {
        let url = try path(), target = url.deletingLastPathComponent().appendingPathComponent("target.json")
        try write(fixture(), target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertEqual(Adapter.review(.init(path: url.path)).state, .unreadable)
    }

    /// Explicit local acceptance only. Never runs in a normal public test run,
    /// never writes the source, and does not emit its path or contents.
    func testExplicitLocalReadbackWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["BRIDGE_TEST_TEMPE_READBACK"] == "1",
              let path = ProcessInfo.processInfo.environment["BRIDGE_TEST_TEMPE_PATH"], path.hasPrefix("/")
        else { throw XCTSkip("Explicit local readback not requested") }
        let result = Adapter.review(.init(path: path))
        XCTAssertEqual(result.state, .observed)
        let candidate = try XCTUnwrap(result.candidate)
        XCTAssertEqual(candidate.runs.count, 2)
        XCTAssertEqual(candidate.uniqueShowCount, 93)
        XCTAssertEqual(candidate.candidateIDs.count, 1)
        XCTAssertEqual(candidate.taskIDs.count, 1)
        XCTAssertEqual(candidate.holds, 1)
    }
}
