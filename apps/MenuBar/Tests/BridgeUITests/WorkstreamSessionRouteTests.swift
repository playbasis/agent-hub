import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class WorkstreamSessionRouteTests: XCTestCase {
    func testInspectorAndReportPickSameNewestDuplicateInEitherInputOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func session(_ title: String, observed: Date, updated: Date) -> ActivitySession {
            ActivitySession(id: "codex:duplicate", provider: .codex, nativeID: "duplicate", title: title,
                projectPath: "/synthetic", createdAt: now.addingTimeInterval(-100), updatedAt: updated,
                observedAt: observed, turns: [], historyComplete: true, source: "fixture")
        }
        let old = session("old", observed: now.addingTimeInterval(-1), updated: now)
        let latest = session("latest", observed: now, updated: now.addingTimeInterval(-5))
        let olderUpdate = session("older update", observed: now, updated: now.addingTimeInterval(-10))
        let key = ReportScope.Key(generatedAt: now, sessionCount: 3, pinnedSessionID: nil,
            provider: "all", project: "all", query: "", cutoff: nil, now: now)
        for candidates in [[old, latest, olderUpdate], [olderUpdate, latest, old]] {
            let inspector = ActivityAccounting.canonicalSession(id: "codex:duplicate", in: candidates)
            let report = ReportScope.build(overview: ActivityOverview(generatedAt: now, sessions: candidates), key: key)
            XCTAssertEqual(inspector?.title, "latest")
            XCTAssertEqual(report.matchingSessions.first?.title, inspector?.title)
            XCTAssertEqual(ReportScope.sessionTree(candidates, pinnedID: nil).roots.first?.title, inspector?.title)
        }
    }

    func testInspectorRetargetFollowsChildAndSurvivesBackAndForward() {
        var route = WorkstreamSessionRoute()
        let project = "/synthetic/catalog"
        route.retarget(sessionID: "ignored")
        XCTAssertNil(route.sessionID)
        route.open(sessionID: "parent", project: project)
        route.retarget(sessionID: "child")
        XCTAssertEqual(route.activeSession(page: .now, project: project), "child")
        route.transition(page: .projectOverview, project: project)
        route.transition(page: .now, project: project)
        XCTAssertEqual(route.activeSession(page: .now, project: project), "child")
        route.clear()
        XCTAssertNil(route.activeSession(page: .now, project: project))
    }

    func testBackForwardRetainsProjectAndTargetUntilExplicitNavigationOrProjectChange() {
        var route = WorkstreamSessionRoute()
        let project = "/synthetic/catalog"
        route.open(sessionID: "codex:one", project: project)
        XCTAssertNil(route.activeSession(page: .projectOverview, project: project))
        route.transition(page: .now, project: project)
        XCTAssertEqual(route.activeSession(page: .now, project: project), "codex:one")
        route.transition(page: .projectOverview, project: project) // Back
        XCTAssertNil(route.activeSession(page: .projectOverview, project: project))
        route.transition(page: .now, project: project) // Forward
        XCTAssertEqual(route.activeSession(page: .now, project: project), "codex:one")
        route.transition(page: .projectOverview, project: "/synthetic/other")
        XCTAssertNil(route.sessionID, "A different project cannot inherit the old drill-down")
        route.open(sessionID: "codex:two", project: project)
        route.transition(page: .models, project: project)
        XCTAssertNil(route.sessionID, "An unrelated destination closes the transient route")
        route.open(sessionID: "codex:three", project: project)
        route.clear()
        XCTAssertNil(route.activeSession(page: .now, project: project))
    }

    func testExactSessionScopeCannotHydrateFromAnotherSessionOrProject() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func session(_ id: String, path: String) -> ActivitySession {
            let turn = ActivityTurn(id: "turn-" + id, startedAt: now.addingTimeInterval(-10),
                                    completedAt: now.addingTimeInterval(-1), status: "completed",
                                    usage: TokenUsage(total: 10, provenance: .providerReported))
            return ActivitySession(id: id, provider: .codex, nativeID: id, title: "Same title",
                                   projectPath: path, createdAt: now.addingTimeInterval(-100),
                                   updatedAt: now, observedAt: now, turns: [turn],
                                   historyComplete: true, source: "fixture")
        }
        let overview = ActivityOverview(generatedAt: now, sessions: [
            session("codex:exact", path: "/synthetic/other"),
            session("codex:exact-longer", path: "/synthetic/catalog")
        ])
        var key = ReportScope.Key(generatedAt: now, sessionCount: 2, pinnedSessionID: nil,
                                  provider: "all", project: "all", query: "", cutoff: nil, now: now,
                                  targetSessionID: "codex:exact")
        let report = ReportScope.build(overview: overview, key: key)
        XCTAssertEqual(report.matchingSessions.map(\.id), ["codex:exact"])
        XCTAssertEqual(report.accounting.scope.sessionIDs, ["codex:exact"])
        var other = key
        other.targetSessionID = "codex:exact-longer"
        XCTAssertFalse(ReportScopeCache.sameSelection(key, other))
        let first = PreparedReportScope.Key(scope: key, chartCutoff: now.addingTimeInterval(-86_400), hourly: false, period: .all)
        let second = PreparedReportScope.Key(scope: other, chartCutoff: now.addingTimeInterval(-86_400), hourly: false, period: .all)
        XCTAssertFalse(first.hasSameSelection(as: second), "A prior prepared report can't hydrate another session")
        key.targetSessionID = nil
        XCTAssertEqual(Set(ReportScope.build(overview: overview, key: key).matchingSessions.map(\.id)),
                       ["codex:exact", "codex:exact-longer"])
    }
}
