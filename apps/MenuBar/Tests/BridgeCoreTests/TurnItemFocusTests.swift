import Foundation
import XCTest
@testable import BridgeCore

/// A trace mark names the provider's own item ID; the drawer finds that
/// operation in the page it read, or says it is not there.
final class TurnItemFocusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func call(_ native: String, title: String = "Bash", at offset: TimeInterval, status: String = "completed") -> WorkEvidenceItem {
        WorkEvidenceItem(id: "claude:item:" + native, nativeID: native, kind: .toolCall, title: title, status: status,
                         timestamp: now.addingTimeInterval(offset))
    }
    private func result(_ native: String, at offset: TimeInterval) -> WorkEvidenceItem {
        WorkEvidenceItem(id: "claude:item:" + native + ":result", nativeID: native + ":result", kind: .toolResult, title: "Tool result",
                         status: "completed", timestamp: now.addingTimeInterval(offset), relatedID: native)
    }
    private func handoff(_ id: String, at offset: TimeInterval) -> WorkEvidenceItem {
        WorkEvidenceItem(id: "codex:item:" + id, nativeID: id, kind: .handoff, title: "Handed off", status: "completed",
                         timestamp: now.addingTimeInterval(offset))
    }
    private func items(_ values: [WorkEvidenceItem]) -> [TurnTimeline.DisplayItem] {
        TurnTimeline.fold(TurnTimeline.build(steps: nil, items: values, now: now))
    }

    func testFindsTheOperationByTheProvidersOwnID() throws {
        let rows = items([call("tu1", at: 1), result("tu1", at: 2), call("tu2", title: "Edit", at: 3), result("tu2", at: 4)])
        let place = try XCTUnwrap(TurnTimeline.locate(nativeItemID: "tu2", in: rows))
        XCTAssertNil(place.runID)
        XCTAssertEqual(place.rowID, place.entryID)
        XCTAssertNotEqual(place.entryID, TurnTimeline.locate(nativeItemID: "tu1", in: rows)?.entryID)
    }

    func testFindsAnOperationFoldedIntoARunOfRepeatsAndNamesTheRun() throws {
        let rows = items([handoff("h1", at: 1), handoff("h2", at: 2), handoff("h3", at: 3)])
        XCTAssertEqual(rows.count, 1, "back-to-back hand-offs fold into one run")
        let place = try XCTUnwrap(TurnTimeline.locate(nativeItemID: "h2", in: rows))
        XCTAssertNotNil(place.runID)
        XCTAssertEqual(place.rowID, place.runID, "the run is what scrolls into view")
    }

    func testNothingIsGuessedWhenTheIDIsMissingOrNotOnThePage() {
        let rows = items([call("tu1", at: 1), result("tu1", at: 2)])
        XCTAssertNil(TurnTimeline.locate(nativeItemID: nil, in: rows))
        XCTAssertNil(TurnTimeline.locate(nativeItemID: "", in: rows))
        XCTAssertNil(TurnTimeline.locate(nativeItemID: "tu9", in: rows))
        XCTAssertNil(TurnTimeline.locate(nativeItemID: "tu", in: rows), "a prefix is not a match")
        XCTAssertNil(TurnTimeline.locate(nativeItemID: "tu1", in: []))
    }

    func testAResultRecordIsPartOfItsCallsOperation() throws {
        let rows = items([call("tu1", at: 1), result("tu1", at: 2)])
        let byCall = try XCTUnwrap(TurnTimeline.locate(nativeItemID: "tu1", in: rows))
        let byResult = try XCTUnwrap(TurnTimeline.locate(nativeItemID: "tu1:result", in: rows))
        XCTAssertEqual(byCall.entryID, byResult.entryID)
    }
}
