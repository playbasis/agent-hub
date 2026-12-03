import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryAcceptanceDisplayTests: XCTestCase {
    private let key = "test-search"
    private func profile() -> ProjectProfile {
        let row = ProjectProfile.MemoryDecision(kind: "searchDemo", title: "Search demo", outcome: "Not yet verified",
            owner: "Owner", environment: "local", observedAt: "2026-11-29", deadline: nil, nextProof: "Check the exact target",
            source: nil, sourceDigest: nil, decisionKey: key)
        let approval = ProjectMemoryAcceptance.Binding(projectID: "example", decisionKey: key,
            contract: .init(path: "/nonexistent/test-contract.json", sha256: String(repeating: "a", count: 64)),
            knownAt: "2026-11-29T10:00:00+07:00", receipts: [])
        return .init(schema: ProjectProfile.schemaName, project: "/nonexistent/test-project", name: "Example",
            timeZone: "Asia/Bangkok", migrations: nil, production: [], decisionAcceptance: [approval],
            memoryDecisions: [row], memoryProjectID: "example")
    }

    func testOnlyExactBoundDecisionCanDisplayPositiveResult() {
        let proof = ProjectMemoryAcceptance.Report(decisionKey: key, state: .evaluated, status: .ready)
        let other = ProjectMemoryAcceptance.Report(decisionKey: "other-key", state: .evaluated, status: .ready)
        let configuration = profile()
        let noResult = ProjectMemoryWidgetModel.from(profile: configuration)
        XCTAssertEqual(noResult.orderedRows.first?.status, .unconfirmed)
        XCTAssertEqual(noResult.orderedRows.first?.acceptancePending, true)
        XCTAssertEqual(ProjectMemoryWidgetModel.from(profile: configuration, acceptance: [key: other]).orderedRows.first?.status, .unconfirmed)
        XCTAssertEqual(ProjectMemoryWidgetModel.from(profile: configuration, acceptance: [key: proof]).orderedRows.first?.status, .ready)
        var unset = configuration
        unset.decisionAcceptance = nil
        XCTAssertEqual(ProjectMemoryWidgetModel.from(profile: unset, acceptance: [key: proof]).orderedRows.first?.status, .unconfirmed)
    }

    @MainActor func testAcceptanceIsNotRetainedAcrossRefreshProjectSwitchOrBangkokMidnight() throws {
        let configuration = profile()
        let captured = try XCTUnwrap(ISO8601.date("2026-11-29T23:59:58+07:00"))
        let sameDay = captured.addingTimeInterval(1)
        let nextDay = captured.addingTimeInterval(2)
        let snapshot = ProjectMemoryReadbackKey(profile: configuration, activityRevision: 3, overviewRevision: captured)
        let proof = ProjectMemoryAcceptance.Report(decisionKey: key, state: .evaluated, status: .ready)
        let cache = ProjectMemoryReadbackCache(key: snapshot, value: [key: proof], checkedAt: captured)
        XCTAssertEqual(ProjectMemoryProfileSection.currentAcceptance(cache, key: snapshot, now: sameDay)[key]?.status, .ready)
        XCTAssertTrue(ProjectMemoryProfileSection.currentAcceptance(cache, key: snapshot, now: nextDay).isEmpty)
        var refreshed = snapshot
        refreshed.activityRevision += 1
        XCTAssertTrue(ProjectMemoryProfileSection.currentAcceptance(cache, key: refreshed, now: sameDay).isEmpty)
        refreshed = snapshot
        refreshed.overviewRevision = sameDay
        XCTAssertTrue(ProjectMemoryProfileSection.currentAcceptance(cache, key: refreshed, now: sameDay).isEmpty)
        refreshed = snapshot
        refreshed.profile.project = "/nonexistent/other-project"
        XCTAssertTrue(ProjectMemoryProfileSection.currentAcceptance(cache, key: refreshed, now: sameDay).isEmpty)
    }
}
