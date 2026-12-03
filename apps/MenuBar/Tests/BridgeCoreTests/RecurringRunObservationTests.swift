import XCTest
@testable import BridgeCore

final class RecurringRunObservationTests: XCTestCase {
    typealias Adapter = RecurringRunObservation
    private func location() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("receipt.json")
    }
    private func expectation(_ url: URL, run: String = "run-1", environment: Adapter.Environment = .practice) -> Adapter.Expectation {
        .init(path: url.path, environment: environment, runID: run, dueAt: Date(timeIntervalSince1970: 100), nextExpectedAt: Date(timeIntervalSince1970: 300))
    }
    private func receipt(run: String = "run-1", environment: Adapter.Environment = .practice,
                         coverage: Adapter.Coverage = .complete, listings: [String]? = [], additions: [String]? = [], holds: Int? = 0) -> Adapter.Receipt {
        .init(runID: run, environment: environment, observedAt: "2026-11-21T12:00:00Z", succeeded: true,
              coverage: coverage, listingIDs: listings, newCandidateIDs: additions, holds: holds)
    }
    private func save(_ receipt: Adapter.Receipt, at url: URL) throws { try JSONEncoder().encode(receipt).write(to: url) }

    func testFourDistinctReadingsAndStableEvidenceDate() throws {
        let url = try location(), expected = expectation(url)
        XCTAssertEqual(Adapter.review(expected, now: Date(timeIntervalSince1970: 101)).state, .missedExpected)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(Adapter.review(expected, now: Date(timeIntervalSince1970: 101)).state, .unreadable)
        try save(receipt(), at: url)
        let first = Adapter.review(expected, now: Date(timeIntervalSince1970: 101))
        XCTAssertEqual(first.state, .observedSuccessZero)
        let original = try XCTUnwrap(first.candidate)
        XCTAssertEqual(Adapter.review(expected, lastAccepted: original, now: Date(timeIntervalSince1970: 999)).candidate?.observedAt, original.observedAt)
        try save(receipt(additions: ["new-1"]), at: url)
        let changed = Adapter.review(expected, lastAccepted: original, now: Date(timeIntervalSince1970: 999))
        XCTAssertEqual(changed.state, .changed)
        XCTAssertNotEqual(changed.candidate?.digest, original.digest)
        XCTAssertEqual(changed.lastAccepted, original)
        XCTAssertEqual(changed.expectation.nextExpectedAt, Date(timeIntervalSince1970: 300))
    }

    func testRepeatedPracticeSweepsCountUniqueListingsAndSeparateProduction() throws {
        let firstURL = try location(), secondURL = try location(), productionURL = try location()
        let ids = (1...93).map { "listing-\($0)" }
        try save(receipt(listings: ids), at: firstURL)
        try save(receipt(run: "run-2", listings: ids), at: secondURL)
        try save(receipt(environment: .production, listings: ["production-only"]), at: productionURL)
        let first = try XCTUnwrap(Adapter.review(expectation(firstURL)).candidate)
        let second = try XCTUnwrap(Adapter.review(expectation(secondURL, run: "run-2")).candidate)
        let production = try XCTUnwrap(Adapter.review(expectation(productionURL, environment: .production)).candidate)
        let total = Adapter.uniqueListings([first, second, production], environment: .practice)
        XCTAssertEqual(total.coverage, .complete)
        XCTAssertEqual(total.exactCount, 93)
        XCTAssertEqual(total.knownUniqueCount, 93)
        XCTAssertEqual(Adapter.uniqueListings([first, second, production], environment: .production).exactCount, 1)
    }

    func testPartialUnknownMissingAndOldRunAreNotZero() throws {
        let url = try location(), expected = expectation(url)
        XCTAssertEqual(Adapter.review(expected, now: Date(timeIntervalSince1970: 99)).state, .awaitingExpected)
        try save(receipt(coverage: .partial, listings: ["one"], additions: []), at: url)
        let partial = Adapter.review(expected)
        XCTAssertEqual(partial.state, .observedIncomplete)
        let partialTotal = Adapter.uniqueListings([try XCTUnwrap(partial.candidate)], environment: .practice)
        XCTAssertEqual(partialTotal.coverage, .partial)
        XCTAssertNil(partialTotal.exactCount)
        XCTAssertEqual(partialTotal.knownUniqueCount, 1)
        try save(receipt(coverage: .unknown, listings: nil, additions: nil, holds: nil), at: url)
        let unknown = Adapter.review(expected)
        XCTAssertEqual(unknown.state, .observedIncomplete)
        let unknownTotal = Adapter.uniqueListings([try XCTUnwrap(unknown.candidate)], environment: .practice)
        XCTAssertEqual(unknownTotal.coverage, .unknown)
        XCTAssertNil(unknownTotal.exactCount)
        try save(receipt(run: "old-run"), at: url)
        let missed = Adapter.review(expected, now: Date(timeIntervalSince1970: 101))
        XCTAssertEqual(missed.state, .missedExpected)
        XCTAssertEqual(missed.candidate?.runID, "old-run")
    }

    func testRejectsSymlinksAndWrongEnvironment() throws {
        let url = try location(), target = url.deletingLastPathComponent().appendingPathComponent("target.json")
        try save(receipt(), at: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertEqual(Adapter.review(expectation(url)).state, .unreadable)
        XCTAssertEqual(Adapter.review(expectation(target, environment: .production)).state, .unreadable)
    }
}
