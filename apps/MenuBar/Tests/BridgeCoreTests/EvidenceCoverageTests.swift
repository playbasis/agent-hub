import XCTest
@testable import BridgeCore

final class EvidenceCoverageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testEightToolsFromOneTurnOfAHundredAndEightNeverReadAsAHundredPercent() {
        let headline = EvidenceCoverage.tools(success: 8, failed: 0, unknown: 0, interrupted: 0, inspectedTurns: 1, totalTurns: 108)
        XCTAssertEqual(headline.headline, "8 tools completed")
        XCTAssertEqual(headline.detail, "Goal outcome not assessed · from 1 of 108 turns")
        XCTAssertFalse((headline.headline + headline.detail).contains("%"))
    }

    func testFailuresAndMissingResultsAreStatedPlainly() {
        let headline = EvidenceCoverage.tools(success: 1, failed: 2, unknown: 3, interrupted: 1, inspectedTurns: 10, totalTurns: 10)
        XCTAssertEqual(headline.headline, "1 tool completed · 2 failed")
        XCTAssertTrue(headline.detail.hasSuffix("4 without a result"))
        XCTAssertEqual(EvidenceCoverage.tools(success: 0, failed: 0, unknown: 0, interrupted: 0, inspectedTurns: 0, totalTurns: 5).headline, "No tool results opened")
        XCTAssertEqual(EvidenceCoverage.turnTools(success: 8, failed: 0, partial: true), "8 tools completed · partial")
    }

    func testAStaleScanCannotSayThereWereNoCommits() {
        let twentyDaysAgo = now.addingTimeInterval(-20 * 86_400)
        XCTAssertEqual(EvidenceCoverage.noCommitsHeadline(scanAt: twentyDaysAgo, now: now, period: "the last 7 days"), "Delivery evidence out of date")
        XCTAssertEqual(EvidenceCoverage.noCommitsHeadline(scanAt: nil, now: now, period: "the last 7 days"), "Delivery not scanned yet")
        XCTAssertEqual(EvidenceCoverage.noCommitsHeadline(scanAt: now.addingTimeInterval(-3_600), now: now, period: "the last 7 days"), "No commits found in the last 7 days")
        XCTAssertEqual(EvidenceCoverage.delivery(scanAt: now.addingTimeInterval(-86_400), now: now), .current(scannedAt: now.addingTimeInterval(-86_400)), "Exactly a day is still current")
    }

    func testOpenedEmptyAndUnfinishedEvidenceAreNotTheUnopenedState() {
        let empty = EvidenceCoverage.tools(success: 0, failed: 0, unknown: 0, interrupted: 0, inspectedTurns: 2, totalTurns: 5)
        XCTAssertEqual(empty.headline, "No tools recorded in opened turns")
        XCTAssertTrue(empty.detail.contains("2 of 5 turns"))
        let unfinished = EvidenceCoverage.tools(success: 0, failed: 0, unknown: 1, interrupted: 2, inspectedTurns: 2, totalTurns: 5)
        XCTAssertEqual(unfinished.headline, "No finished tool results recorded")
        XCTAssertTrue(unfinished.detail.contains("3 without a result"))
        let failed = EvidenceCoverage.tools(success: 0, failed: 1, unknown: 0, interrupted: 0, inspectedTurns: 1, totalTurns: 5)
        XCTAssertEqual(failed.headline, "1 failed")
    }
}
