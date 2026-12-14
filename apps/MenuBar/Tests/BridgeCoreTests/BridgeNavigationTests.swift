import XCTest
@testable import BridgeCore

final class BridgeNavigationTests: XCTestCase {
    func testTokenHistoryIsRestorableWithoutActivityFilters() {
        XCTAssertEqual(BridgePage.restored("token history"), .tokenHistory)
        XCTAssertEqual(BridgePage.tokenHistory.destination, .usage)
        XCTAssertTrue(BridgePage.tokenHistory.needsActivityCollection, "It reads the collected activity, so opening it first must collect")
        XCTAssertFalse(BridgePage.tokenHistory.showsActivityFilters)
    }
    func testSidebarCatalogIncludesEachPageExactlyOnce() {
        let pages = BridgeDestination.allCases.flatMap(\.pages)
        XCTAssertEqual(Set(pages), Set(BridgePage.allCases))
        XCTAssertEqual(pages.count, BridgePage.allCases.count)
        XCTAssertEqual(Set(pages.map(\.id)).count, pages.count)
        XCTAssertTrue([BridgePage.teamChat, .logs, .settings, .accounts].allSatisfy { pages.contains($0) })
    }
    func testSidebarHasFourJobsThenToolsAndUtilities() {
        XCTAssertEqual(BridgeDestination.primary.map(\.rawValue), ["Today", "Projects", "Activity", "Usage"])
        XCTAssertEqual(BridgeDestination.utility, [.settings, .diagnostics])
        XCTAssertEqual(BridgePage.resume.destination, .projects)
        XCTAssertEqual(BridgeDestination.projects.pages, [.bridge, .projectOverview, .resume, .projects, .journal], "The Bridge is the Projects home")
        XCTAssertEqual(BridgeDestination.projects.pages.first, .bridge, "The sidebar opens a destination on its first page")
        XCTAssertEqual(BridgePage.bridge.destination, .projects)
        XCTAssertEqual(BridgePage.bridge.title, "Bridge")
        XCTAssertNil(BridgePage.bridge.shortcutNumber, "The Bridge takes no ⌘-number, so the documented shortcuts keep their pages")
        XCTAssertEqual(BridgePage.projectOverview.tabTitle, "Overview")
        XCTAssertEqual(BridgePage.resume.title, "Project brief")
        XCTAssertEqual(Set(BridgeDestination.activity.pages), [.overview, .now, .team, .goals])
        XCTAssertEqual(Set(BridgeDestination.usage.pages), [.models, .skills, .tokenHistory, .accounts, .credits])
        XCTAssertEqual(BridgeDestination.tools.pages, [.teamChat, .glmChat])
        XCTAssertEqual(BridgePage.providerProof.destination, .diagnostics)
        XCTAssertEqual(BridgePage.providerProof.title, "Which provider answered?")
        for destination in BridgeDestination.allCases { XCTAssertTrue(destination.pages.allSatisfy { $0.destination == destination }) }
    }
    func testShortcutNumbersKeepTheirPagesAfterRegrouping() {
        let numbered: [BridgePage] = [.overview, .now, .goals, .team, .projects, .models, .skills, .journal, .providerProof]
        XCTAssertEqual(numbered.map(\.shortcutNumber), (1...9).map(Optional.some))
        XCTAssertEqual(BridgePage.allCases.compactMap(\.shortcutNumber).sorted(), Array(1...9))
        XCTAssertNil(BridgePage.today.shortcutNumber)
        XCTAssertNil(BridgePage.resume.shortcutNumber)
    }
    func testRestoresLegacyAndCurrentNamesWithSafeFallback() {
        XCTAssertEqual(BridgePage.restored("Team"), .team)
        XCTAssertEqual(BridgePage.restored("Agents"), .team)
        XCTAssertEqual(BridgePage.restored("team-chat"), .teamChat)
        XCTAssertEqual(BridgePage.restored("unknown-future-page"), .today)
        XCTAssertEqual(BridgePage.restored(nil), .today)
        // Old saved pages and titles still open the same page.
        XCTAssertEqual(BridgePage.restored("Resume"), .resume)
        XCTAssertEqual(BridgePage.restored("resume"), .resume)
        XCTAssertEqual(BridgePage.restored("Provider Proof"), .providerProof)
        XCTAssertEqual(BridgePage.restored("Overview"), .overview)
        XCTAssertEqual(BridgePage.restored("projects"), .projects)
    }
    func testHistoryIgnoresReselectionAndBranchesAfterBack() {
        var state = BridgeNavigationState()
        state.navigate(to: .logs); state.navigate(to: .logs); state.navigate(to: .settings)
        XCTAssertEqual(state.backHistory, [.today, .logs])
        state.goBack(); XCTAssertEqual(state.page, .logs)
        state.goForward(); XCTAssertEqual(state.page, .settings)
        state.goBack(); state.navigate(to: .teamChat)
        XCTAssertFalse(state.canGoForward)
        state.goBack(); state.goBack(); state.goBack()
        XCTAssertEqual(state.page, .today)
    }
    func testSessionSelectionSurvivesPageNavigationWithoutLeakingInspector() {
        var state = BridgeNavigationState()
        state.openSession("codex:native-id")
        XCTAssertEqual(state.page, .goals)
        for page in [BridgePage.teamChat, .settings, .logs, .accounts, .glmChat, .providerProof, .journal] {
            state.navigate(to: page)
            XCTAssertFalse(page.supportsSessionInspector)
            XCTAssertEqual(state.selectedSessionID, "codex:native-id")
        }
        state.goBack(); state.selectSession(nil)
        XCTAssertNil(state.selectedSessionID)
    }
    func testOnlyActivityPagesRequestNativeHistoryCollection() {
        XCTAssertTrue(BridgePage.journal.needsActivityCollection)
        XCTAssertTrue(BridgePage.bridge.needsActivityCollection)
        XCTAssertFalse(BridgePage.journal.showsActivityFilters)
        for page in [BridgePage.teamChat, .glmChat, .logs, .settings, .accounts, .providerProof] {
            XCTAssertFalse(page.needsActivityCollection)
            XCTAssertFalse(page.showsActivityFilters)
        }
        XCTAssertEqual(BridgeEntryPoint.settings.destination, .settings)
        XCTAssertEqual(BridgeEntryPoint.logs.destination, .logs)
        XCTAssertEqual(BridgeEntryPoint.teamChat.destination, .teamChat)
    }
    func testHistoryIsBoundedWithoutLosingCurrentPage() {
        var state = BridgeNavigationState()
        for index in 0..<120 { state.navigate(to: index.isMultiple(of: 2) ? .logs : .settings) }
        XCTAssertEqual(state.backHistory.count, 50)
        XCTAssertEqual(state.page, .settings)
    }

    func testCreditReportsShareFrameWithoutRenumberingExistingActivityShortcuts() {
        XCTAssertEqual(BridgePage.restored("credits"),.credits)
        XCTAssertEqual(BridgePage.credits.destination, .usage)
        XCTAssertTrue(BridgePage.credits.needsActivityCollection)
        XCTAssertTrue(BridgePage.credits.showsActivityFilters)
        XCTAssertFalse(BridgePage.credits.supportsSessionInspector)
        XCTAssertNil(BridgePage.credits.shortcutNumber)
    }

    func testSkillsIsAReportingPageBesideModels() {
        let usage = BridgeDestination.usage.pages
        XCTAssertEqual(usage.firstIndex(of: .skills), usage.firstIndex(of: .models).map { $0 + 1 })
        XCTAssertEqual(BridgePage.restored("skills"), .skills)
        XCTAssertTrue(BridgePage.skills.showsActivityFilters)
        XCTAssertTrue(BridgePage.skills.supportsSessionInspector)
        XCTAssertEqual(BridgePage.skills.shortcutNumber, 7)
        // Reporting pages keep ⌘1–⌘9; Team Chat is reached from the sidebar.
        XCTAssertEqual(BridgePage.providerProof.shortcutNumber, 9)
        XCTAssertNil(BridgePage.teamChat.shortcutNumber)
    }
}
