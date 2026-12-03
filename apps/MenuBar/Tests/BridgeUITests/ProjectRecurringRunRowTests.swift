import SwiftUI
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectRecurringRunRowTests: XCTestCase {
    func testCriticalStatesHaveDifferentPlainLabels() {
        typealias Row = ProjectRecurringRunRow
        let labels = [Row.status(.missed), Row.status(.unreadable), Row.status(.changed), Row.status(.successZero)]
        XCTAssertEqual(Set(labels).count, 4)
        XCTAssertTrue(Row.status(.successZero).contains("zero"))
        XCTAssertFalse(Row.status(.missed).contains("zero"))
        XCTAssertFalse(Row.status(.pendingReview).contains("success"))
        XCTAssertNotEqual(Row.environment(.practice), Row.environment(.production))
        XCTAssertTrue(Row.environment(.branch).contains("not deployment proof"))
    }

    @MainActor
    func testReceiptRowRendersAtNarrowAndWideWidths() throws {
        let due = Date(timeIntervalSince1970: 1_793_000_000)
        let binding = ProjectRecurringRuns.Binding(runID: "practice-discovery-long-scope-retained-import",
            path: "/private/tmp/not-opened-by-render.json", dueAt: "2026-11-28T02:00:00Z", approvedSHA256: nil)
        let track = ProjectRecurringRuns.Track(projectID: "example", workstream: "discovery", environment: .practice,
            title: "Practice discovery across multiple source pages", expected: binding, history: nil, nextExpectedAt: nil)
        let last = ProjectRecurringRuns.RecordedRun(runID: binding.runID, receiptAt: due, succeeded: true, coverage: .complete,
            newCandidates: 0, holds: 2, source: binding)
        let report = ProjectRecurringRuns.Report(track: track, expectedDueAt: due, nextExpectedAt: due.addingTimeInterval(3600),
            state: .successZero, lastRecorded: last, distinctListings: 93, exactAcrossMatchingRuns: true,
            listingRunCount: 2, excludedHistoryCount: 0)
        for width in [CGFloat(290), CGFloat(620)] {
            let root = ProjectRecurringRunRow(report: report, zone: TimeZone(secondsFromGMT: 0)!, canReveal: false)
                .frame(width: width, alignment: .leading).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: root)
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            let image = try XCTUnwrap(renderer.nsImage)
            XCTAssertEqual(image.size.width, width, accuracy: 1)
            XCTAssertGreaterThan(image.size.height, 110)
            XCTAssertLessThan(image.size.height, 380)
        }
    }
}
