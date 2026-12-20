import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class OverviewAnswerPolicyTests: XCTestCase {
    func testHeadlineRiskCount() {
        XCTAssertEqual(OverviewAnswerPolicy.riskCount(1), "1 open risk")
        XCTAssertEqual(OverviewAnswerPolicy.riskCount(3), "3 open risks")
    }
    func testDashboardUsesTwoColumnsExceptAtNarrowWidth() {
        XCTAssertEqual([1, 2, 4].map(OverviewAnswerPolicy.dashboardColumns), [1, 2, 2])
    }
    func testMissingAndChangedSourcesRemainQualified() {
        XCTAssertEqual(OverviewAnswerPolicy.recordedEvidence(age: "observed 7 days ago", missing: false, changed: false), "observed 7 days ago")
        XCTAssertEqual(OverviewAnswerPolicy.recordedEvidence(age: "observed 7 days ago", missing: true, changed: true), "observed 7 days ago · source unavailable")
        XCTAssertEqual(OverviewAnswerPolicy.recordedEvidence(age: "observed 7 days ago", missing: false, changed: true), "observed 7 days ago · source changed since observation")
    }

    func testMissingOwnershipAndUnrankedRiskUseConservativeWording() {
        XCTAssertEqual(OverviewAnswerPolicy.noHumanStage, "No human decision recorded")
        XCTAssertEqual(OverviewAnswerPolicy.riskTitle, "Open risk")
    }

    func testRecordedDeploymentRetainsItsAuthorityScopeWithoutInventingOne() {
        XCTAssertEqual(OverviewAnswerPolicy.recordedScope("  Region A remains the recorded database authority  "),
                       "Region A remains the recorded database authority")
        XCTAssertNil(OverviewAnswerPolicy.recordedScope("  \n "))
    }

    func testRecordedDeploymentUsesSourceTimeNotOverviewRefreshTime() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Bangkok"))
        XCTAssertEqual(OverviewAnswerPolicy.recordedDate("2026-11-21T15:13:58Z", zone: zone), "Recorded 21 Nov 2026, 22:13")
        XCTAssertEqual(OverviewAnswerPolicy.recordedDate("2026-11-21", zone: zone), "Recorded 21 Nov 2026")
        XCTAssertNil(OverviewAnswerPolicy.recordedDate("not a source date", zone: zone))
    }

    func testDecisionFirstModeDoesNotInferDeliverablesFromOtherKindsOrDuplicates() {
        XCTAssertTrue(OverviewAnswerPolicy.decisionFirst(kinds: ["searchDemo", "practiceIndependent", "partnerImport"]))
        XCTAssertFalse(OverviewAnswerPolicy.decisionFirst(kinds: ["searchPromotion", "partnerImport"]))
        XCTAssertFalse(OverviewAnswerPolicy.decisionFirst(kinds: ["searchDemo", "searchDemo"]))
        XCTAssertEqual(OverviewAnchor.decisionChecks.title, "Next checks")
    }

    func testEvidencePreviewRequiresIsolatedSnapshotAndExactSafeKey() {
        let env = ["BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                   "BRIDGE_REFRESH_FIXTURE": "/private/tmp/fixture.json", "BRIDGE_PROJECT_PROFILES": "/private/tmp/profiles",
                   "BRIDGE_REPORTS_SNAPSHOT": "/private/tmp/snapshot.png", "BRIDGE_PROJECT_EVIDENCE_PREVIEW": "search-demo"]
        XCTAssertEqual(OverviewEvidencePreview.decisionKey(in: env), "search-demo")
        for key in env.keys {
            var incomplete = env
            incomplete.removeValue(forKey: key)
            XCTAssertNil(OverviewEvidencePreview.decisionKey(in: incomplete), key)
        }
        var bad = env; bad["BRIDGE_PROJECT_EVIDENCE_PREVIEW"] = "search-demo\n"
        XCTAssertNil(OverviewEvidencePreview.decisionKey(in: bad))
    }

    func testKeyboardPreviewOnlyRunsInIsolatedOverviewWithoutAnotherNavigationPreset() {
        let env = ["BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1", "BRIDGE_PROJECT_KEYBOARD_PREVIEW": "1",
                   "BRIDGE_REPORTS_SECTION": "Project Overview", "BRIDGE_REFRESH_FIXTURE": "/private/tmp/fixture.json",
                   "BRIDGE_PROJECT_PROFILES": "/private/tmp/profiles", "BRIDGE_REPORTS_SNAPSHOT": "/private/tmp/snapshot.png"]
        XCTAssertTrue(OverviewKeyboardPreview.enabled(env))
        XCTAssertFalse(OverviewKeyboardPreview.opensReference(env))
        var reference = env
        reference["BRIDGE_PROJECT_KEYBOARD_REFERENCE"] = "1"
        XCTAssertTrue(OverviewKeyboardPreview.opensReference(reference))
        reference.removeValue(forKey: "BRIDGE_UI_PREVIEW")
        XCTAssertFalse(OverviewKeyboardPreview.opensReference(reference))
        for key in env.keys {
            var incomplete = env; incomplete.removeValue(forKey: key)
            XCTAssertFalse(OverviewKeyboardPreview.enabled(incomplete), key)
        }
        for (key, value) in [("BRIDGE_REPORTS_SCROLL", "500"), ("BRIDGE_PROJECT_EVIDENCE_PREVIEW", "search-demo")] {
            var conflict = env; conflict[key] = value
            XCTAssertFalse(OverviewKeyboardPreview.enabled(conflict))
        }
    }
}
