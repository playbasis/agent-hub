import BridgeCore
import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class ProjectOverviewPresentationTests: XCTestCase {
    func testInitialWindowUsesBriefAvailabilityWithoutOverwritingUserChoice() {
        var state = ProjectOverviewPresentation()
        state.resolveDefault(hasSavedBrief: false, for: "/a")
        state.resolveDefault(hasSavedBrief: true, for: "/b")
        XCTAssertEqual(state.entry(for: "/a").window, .thisWeek)
        XCTAssertEqual(state.entry(for: "/b").window, .sinceLastBrief)

        // The user can act while the brief lookup is still in flight.
        state.setWindow(.today, for: "/c")
        state.resolveDefault(hasSavedBrief: false, for: "/c")
        XCTAssertEqual(state.entry(for: "/c").window, .today)
        state.setWindow(.sinceLastBrief, for: "/a")
        state.resolveDefault(hasSavedBrief: false, for: "/a")
        XCTAssertEqual(state.entry(for: "/a").window, .sinceLastBrief)
    }

    func testProjectSwitchAndNavigationKeepIndependentChoices() {
        var state = ProjectOverviewPresentation()
        state.setWindow(.today, for: "/a")
        state.setRelatedExpanded(true, for: "/a")
        state.setWindow(.thisWeek, for: "/b")
        XCTAssertEqual(state.entry(for: "/a").window, .today)
        XCTAssertTrue(state.entry(for: "/a").relatedExpanded)
        XCTAssertEqual(state.entry(for: "/b").window, .thisWeek)
        XCTAssertFalse(state.entry(for: "/b").relatedExpanded)
        state.setRelatedExpanded(false, for: "/a")
        XCTAssertFalse(state.entry(for: "/a").relatedExpanded)
        XCTAssertEqual(state.entry(for: "/a").window, .today)
    }

    func testStateIsBoundedAndDoesNotPersistAllProjectsAsAProject() {
        var state = ProjectOverviewPresentation()
        state.setWindow(.today, for: "all")
        XCTAssertNil(state.entry(for: "all").window)
        for index in 0..<129 { state.setWindow(.today, for: "/\(index)") }
        XCTAssertNil(state.entry(for: "/0").window)
        XCTAssertEqual(state.entry(for: "/128").window, .today)
    }

    func testDeferredDetailsPreservePerProjectChoiceAcrossRefresh() {
        var state = ProjectOverviewPresentation()
        state.setFactsExpanded(true, for: "/a")
        state.setHistoryExpanded(true, for: "/a")
        state.setSnapshotsExpanded(true, for: "/a")
        state.resolveDefault(hasSavedBrief: true, for: "/a")
        XCTAssertTrue(state.entry(for: "/a").factsExpanded)
        XCTAssertTrue(state.entry(for: "/a").historyExpanded)
        XCTAssertTrue(state.entry(for: "/a").snapshotsExpanded)
        XCTAssertFalse(state.entry(for: "/b").factsExpanded)
        XCTAssertFalse(state.entry(for: "/b").historyExpanded)
        XCTAssertFalse(state.entry(for: "/b").snapshotsExpanded)
        state.setFactsExpanded(false, for: "/a")
        XCTAssertTrue(state.entry(for: "/a").historyExpanded)
    }
}
