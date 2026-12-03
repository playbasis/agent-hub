import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryReviewedChangesPresentationTests: XCTestCase {
    func testChangeLabelsDistinguishMissingFailedAndIncompatible() {
        typealias Section = ProjectMemoryReviewedChangesSection
        XCTAssertEqual(Set(ProjectMemoryChangeEvaluator.Kind.allCases.map(Section.label)).count, 5)
        XCTAssertEqual(Section.label(.missingProof), "Missing proof")
        XCTAssertEqual(Section.label(.failedProof), "Recorded check failed")
    }

    func testAnEmptyReviewDoesNotAssertReadiness() throws {
        typealias Section = ProjectMemoryReviewedChangesSection
        typealias Report = ProjectMemoryReviewedChanges.Report
        let partial = Report(state: .evaluated, issues: [], incomplete: .authorityUnknown)
        let empty = Report(state: .evaluated, issues: [], incomplete: nil)
        let changed = Report(state: .sourceUnavailable, issues: [], incomplete: nil)
        XCTAssertTrue(try XCTUnwrap(Section.summary(partial)).contains("incomplete"))
        XCTAssertTrue(try XCTUnwrap(Section.summary(empty)).contains("not a readiness check"))
        XCTAssertTrue(try XCTUnwrap(Section.summary(changed)).contains("No conclusion"))
    }

    func testCutoffLabelPresentsTheSavedReviewTime() {
        XCTAssertEqual(ProjectMemoryReviewedChangesSection.cutoffLabel(Date(timeIntervalSince1970: 0)),
                       "As of 1970-01-01T00:00:00Z · saved inputs, not a live status")
    }

    func testUnavailableLedgerDoesNotLookLikeEmptyLedger() throws {
        typealias Section = ProjectMemoryReviewedChangesSection
        XCTAssertNil(Section.ledgerSummary(.checked))
        XCTAssertTrue(try XCTUnwrap(Section.ledgerSummary(.legacy)).contains("no resolution ledger"))
        XCTAssertTrue(try XCTUnwrap(Section.ledgerSummary(.unavailable)).contains("unavailable"))
        XCTAssertTrue(try XCTUnwrap(Section.ledgerSummary(.incompleteEvidence)).contains("remain visible"))
    }
}
