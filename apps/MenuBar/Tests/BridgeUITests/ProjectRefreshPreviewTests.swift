import BridgeCore
import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class ProjectRefreshPreviewTests: XCTestCase {
    private let environment = ["BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                               "BRIDGE_PROJECT_REFRESH_TEST": "1", "BRIDGE_REFRESH_FIXTURE": "/tmp/synthetic.json",
                               "BRIDGE_PROJECT_PROFILES": "/tmp/profiles"]

    func testRequiresAllIsolationGatesAndBoundedSettings() {
        XCTAssertEqual(ProjectRefreshPreview.Configuration.read(environment)?.cycles, 6)
        for key in ["BRIDGE_UI_PREVIEW", "BRIDGE_GOAL_REPLAY_PREVIEW", "BRIDGE_PROJECT_REFRESH_TEST",
                    "BRIDGE_REFRESH_FIXTURE", "BRIDGE_PROJECT_PROFILES"] {
            var missing = environment
            missing.removeValue(forKey: key)
            XCTAssertNil(ProjectRefreshPreview.Configuration.read(missing), key)
        }
        for (key, value) in [("BRIDGE_REFRESH_FIXTURE", "relative.json"), ("BRIDGE_PROJECT_PROFILES", "relative"),
                             ("BRIDGE_PROJECT_REFRESH_CYCLES", "21"), ("BRIDGE_PROJECT_REFRESH_CYCLES", "1"),
                             ("BRIDGE_PROJECT_REFRESH_DELAY", "0"), ("BRIDGE_PROJECT_REFRESH_INTERVAL", "nan")] {
            var invalid = environment
            invalid[key] = value
            XCTAssertNil(ProjectRefreshPreview.Configuration.read(invalid), key)
        }
    }

    @MainActor func testReplayAdvancesOnlyCollectionTimestampAndMakesDistinctModelRevisions() {
        let stamp = Date().addingTimeInterval(-30)
        let fixture = ActivityOverview(generatedAt: stamp)
        let model = BridgeViewModel(automaticallyConnect: false, eagerActivityProjection: false)
        model.restoreSavedActivity(fixture)
        let initialRevision = model.activityRevision
        let projectRevision = model.projectActivity.revision
        let first = ProjectRefreshPreview.next(fixture, after: model.activityOverview.generatedAt)
        XCTAssertGreaterThan(first.generatedAt, stamp)
        XCTAssertTrue(model.acceptRuntimeActivity(first))
        XCTAssertEqual(model.activityRevision, initialRevision + 1)
        let second = ProjectRefreshPreview.next(fixture, after: model.activityOverview.generatedAt)
        XCTAssertGreaterThan(second.generatedAt, first.generatedAt)
        XCTAssertTrue(model.acceptRuntimeActivity(second))
        XCTAssertEqual(model.activityRevision, initialRevision + 2)
        XCTAssertEqual(model.projectActivity.revision, projectRevision)
        XCTAssertEqual(model.projectActivity.asOf, stamp, "Keep the original date on retained evidence")
        XCTAssertEqual(second.sessions, fixture.sessions)
        XCTAssertEqual(second.sources, fixture.sources)
        XCTAssertEqual(fixture.generatedAt, stamp)
    }

    func testProjectKeepsRawObservationDatesAndInvalidatesRealCorrections() {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let later = first.addingTimeInterval(60)
        let s = ActivitySession(id: "codex:a", provider: .codex, nativeID: "a", title: "Fixture", projectPath: "/example",
                                createdAt: first, updatedAt: first, observedAt: first, models: ["m1"], source: "fixture")
        var data = ActivityOverview(generatedAt: first, sessions: [s],
                        sources: [.init(id: "src", status: "ready", checkedAt: first, lastSuccessAt: first, message: "ok")])
        var project = ProjectActivityInputs()
        project.accept(data)
        data.generatedAt = later
        data.sessions[0].observedAt = later
        data.sources[0].checkedAt = later
        data.sources[0].lastSuccessAt = later
        project.accept(data)
        XCTAssertEqual(project.revision, 1)
        XCTAssertEqual(project.sessions.first?.observedAt, first)
        XCTAssertEqual(project.sources.first?.checkedAt, first)
        data.sessions[0].models = ["m2"]
        project.accept(data)
        XCTAssertEqual(project.revision, 2)
        XCTAssertEqual(project.asOf, later)
        data.sources[0].status = "partial"
        project.accept(data)
        XCTAssertEqual(project.revision, 3)
        data.sources[0].checkedAt = later.addingTimeInterval(2)
        data.sources[0].lastSuccessAt = data.sources[0].checkedAt
        project.accept(data)
        XCTAssertEqual(project.revision, 3, "A still-partial bounded source can report a successful re-poll")
        data.sessions.append(s)
        project.accept(data)
        data.sessions[1].observedAt = later
        project.accept(data)
        XCTAssertEqual(project.revision, 5, "Duplicate-session observation dates can select a different authoritative receipt")
    }

    @MainActor func testProjectOverviewContinuesPollingAfterDetailOptIn() {
        for page: BridgePage in [.projectOverview, .projects] {
            XCTAssertFalse(ActivityReportsController.collectsActivity(page: page, projectDetail: false))
            XCTAssertTrue(ActivityReportsController.collectsActivity(page: page, projectDetail: true))
        }
        XCTAssertTrue(ActivityReportsController.collectsActivity(page: .now, projectDetail: false))
        XCTAssertFalse(ActivityReportsController.collectsActivity(page: .settings, projectDetail: true))
    }
}
