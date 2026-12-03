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
        let first = ProjectRefreshPreview.next(fixture, after: model.activityOverview.generatedAt)
        XCTAssertGreaterThan(first.generatedAt, stamp)
        XCTAssertTrue(model.acceptRuntimeActivity(first))
        XCTAssertEqual(model.activityRevision, initialRevision + 1)
        let second = ProjectRefreshPreview.next(fixture, after: model.activityOverview.generatedAt)
        XCTAssertGreaterThan(second.generatedAt, first.generatedAt)
        XCTAssertTrue(model.acceptRuntimeActivity(second))
        XCTAssertEqual(model.activityRevision, initialRevision + 2)
        XCTAssertEqual(second.sessions, fixture.sessions)
        XCTAssertEqual(second.sources, fixture.sources)
        XCTAssertEqual(fixture.generatedAt, stamp)
    }
}
