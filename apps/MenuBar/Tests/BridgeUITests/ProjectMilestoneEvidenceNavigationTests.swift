import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMilestoneEvidenceNavigationTests: XCTestCase {
    @MainActor
    func testBackAndForwardRestoreTheFrozenExactOutcomeTurnWithoutLeavingProjects() throws {
        let name = "milestone-navigation-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = ActivityReportsController(defaults: defaults, presentsWindows: false)
        controller.navigate(to: .projectOverview)
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let recorded = "codex:turn:recorded"
        let session = ActivitySession(id: "codex:native-session", provider: .codex, nativeID: "native-session",
            title: "Saved", createdAt: now, updatedAt: now, turns: [.init(id: recorded), .init(id: "codex:turn:other")], source: "synthetic")
        let overview = ActivityOverview(generatedAt: now, sessions: [session])
        let pin = ProjectMilestoneEvidence.Pin(path: "/example/file", sha256: String(repeating: "a", count: 64))
        let ref = ProjectMilestoneEvidence.Reference(id: "link", projectID: "pilot", milestoneTitle: "Demo",
            milestoneDue: "2026-12-01", milestoneSource: pin, manifest: pin)
        let target = ProjectMilestoneEvidence.Target(reference: ref, provider: .codex, sessionID: session.id,
            tool: .init(turnID: recorded, nativeItemID: "output", callID: "call", payloadSHA256: pin.sha256,
                        output: pin, outputKind: .artifact))

        XCTAssertFalse(controller.inspectOutcomeTurn(overview: .init(generatedAt: now, sessions: []),
            target: target, originProject: "/pilot", snapshotRevision: 16))
        XCTAssertTrue(controller.inspectOutcomeTurn(overview: overview, target: target, originProject: "/pilot", snapshotRevision: 17))
        let frozen = try XCTUnwrap(controller.turnInspection)
        XCTAssertEqual(frozen.focusItemID, "output")
        XCTAssertEqual(frozen.outcomeOriginProject, "/pilot")
        controller.focusTurn("codex:turn:other")
        XCTAssertEqual(controller.turnInspection?.turnID, recorded)
        controller.goBack()
        XCTAssertEqual(controller.page, .projectOverview)
        XCTAssertNil(controller.turnInspection)
        XCTAssertTrue(controller.canGoForward)
        controller.goForward()
        XCTAssertEqual(controller.page, .projectOverview)
        XCTAssertEqual(controller.turnInspection, frozen)
        controller.goBack()
        controller.invalidateOutcomeInspection()
        controller.goForward()
        XCTAssertNil(controller.turnInspection)
    }

    func testUnconfirmedToolResultCopyDoesNotDescribeAcceptance() {
        XCTAssertTrue(TurnDrawer.milestoneResultMessage(.notInPage).contains("No file"))
        XCTAssertTrue(TurnDrawer.milestoneResultMessage(.differentResult).contains("No file"))
        XCTAssertTrue(TurnDrawer.milestoneResultMessage(.matched).contains("does not establish acceptance"))
    }
}
