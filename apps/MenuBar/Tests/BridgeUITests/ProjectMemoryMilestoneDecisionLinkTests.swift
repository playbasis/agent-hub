import Darwin
import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryMilestoneDecisionLinkTests: XCTestCase {
    private typealias Link = ProjectMemoryMilestoneDecisionLink

    private func fixture() throws -> ProjectProfile {
        let raw = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(raw) }
        let root = URL(fileURLWithPath: String(cString: raw), isDirectory: true).appendingPathComponent("milestone-decision-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("weekly-plan.md")
        let bytes = Data("Header\r\nReview search\r\nPractice sweep Practice\r\n".utf8)
        try bytes.write(to: file)
        let pin = TraceCrypto.digest(bytes)
        func milestone(title: String, due: String, line: Int) -> ProjectProfile.Milestone {
            .init(title: title, due: due, owner: "Operator", promises: "Planned scope", notPromised: "Production",
                  missingProof: nil, source: .init(path: file.path, line: line))
        }
        func decision(kind: String, key: String, line: Int, due: String) -> ProjectProfile.MemoryDecision {
            .init(kind: kind, title: "Different presentation title", outcome: "Not yet demonstrated",
                  owner: "Operator", environment: "Local", observedAt: "2026-11-28", deadline: due, nextProof: "Read receipt",
                  source: .init(path: file.path, line: line, label: "Pinned source"), sourceDigest: pin,
                  freshnessBinding: .init(projectID: "fixture", decisionKey: key), decisionKey: key)
        }
        return .init(schema: ProjectProfile.schemaName, project: root.path, name: "Fixture", timeZone: "Asia/Bangkok",
            migrations: nil, production: [], milestones: [
                milestone(title: "Local preview", due: "2026-12-01", line: 2),
                milestone(title: "Practice", due: "2026-12-02", line: 3)
            ], memoryDecisions: [
                decision(kind: "searchDemo", key: "search", line: 2, due: "2026-12-01"),
                decision(kind: "practiceIndependent", key: "practice", line: 3, due: "2026-12-02")
            ], memoryProjectID: "fixture")
    }

    func testBothConfiguredLinesRouteDespiteDifferentDisplayTitles() throws {
        let profile = try fixture(), rows = try XCTUnwrap(profile.milestones)
        let search = try XCTUnwrap(Link.candidate(for: rows[0], in: profile))
        let practice = try XCTUnwrap(Link.candidate(for: rows[1], in: profile))
        XCTAssertEqual(search.decisionKey, "search")
        XCTAssertEqual(practice.decisionKey, "practice")
        XCTAssertNotEqual(search.anchor, practice.anchor)
        XCTAssertTrue(Link.isVerified(search, in: profile), "CRLF must preserve the same document line numbers")
        XCTAssertTrue(Link.isVerified(practice, in: profile))
        var reordered = profile; reordered.milestones = Array(rows.reversed())
        XCTAssertEqual(Link.candidate(for: rows[0], in: reordered), search)
        reordered.milestones = [rows[1]]
        XCTAssertFalse(Link.isVerified(search, in: reordered), "Never return to a milestone that was removed")
    }

    func testDateLineBindingAndAmbiguityFailClosed() throws {
        let profile = try fixture(), rows = try XCTUnwrap(profile.milestones)
        var date = profile; date.memoryDecisions?[0].deadline = rows[1].due
        XCTAssertNil(Link.candidate(for: rows[0], in: date))
        var line = profile; line.memoryDecisions?[0].source?.line = nil
        XCTAssertNil(Link.candidate(for: rows[0], in: line))
        line.memoryDecisions?[0].source?.line = 3
        XCTAssertNil(Link.candidate(for: rows[0], in: line))
        var unbound = profile; unbound.memoryDecisions?[0].freshnessBinding?.projectID = "unrelated"
        XCTAssertNil(Link.candidate(for: rows[0], in: unbound))
        var duplicate = profile; duplicate.milestones?.append(rows[0])
        XCTAssertNil(Link.candidate(for: rows[0], in: duplicate))
        duplicate = profile
        var rival = try XCTUnwrap(profile.memoryDecisions?.first)
        rival.kind = "searchPromotion"; rival.decisionKey = "promote"
        rival.freshnessBinding?.decisionKey = "promote"
        duplicate.memoryDecisions?.append(rival)
        XCTAssertNil(Link.candidate(for: rows[0], in: duplicate))
        duplicate.memoryDecisions = [rival]
        XCTAssertNil(Link.candidate(for: rows[0], in: duplicate), "A decision without a rendered evidence anchor cannot be opened")
    }

    func testTimelyPinnedBytesAndExistingLineAreBothRequired() throws {
        let profile = try fixture(), rows = try XCTUnwrap(profile.milestones)
        let accepted = try XCTUnwrap(Link.candidate(for: rows[0], in: profile))
        var nonexistent = profile
        nonexistent.milestones?[0].source.line = 17
        nonexistent.memoryDecisions?[0].source?.line = 17
        let outOfBounds = try XCTUnwrap(Link.candidate(for: try XCTUnwrap(nonexistent.milestones?.first), in: nonexistent))
        XCTAssertFalse(Link.isVerified(outOfBounds, in: nonexistent))
        try Data("New unrelated evidence".utf8).write(to: URL(fileURLWithPath: rows[0].source.path))
        XCTAssertFalse(Link.isVerified(accepted, in: profile))
        try FileManager.default.removeItem(at: URL(fileURLWithPath: rows[0].source.path))
        XCTAssertFalse(Link.isVerified(accepted, in: profile))
    }

    func testReturnRemainsPerProjectAndDoesNotCollapseEvidenceOrOtherSelections() throws {
        let profile = try fixture(), rows = try XCTUnwrap(profile.milestones)
        let link = try XCTUnwrap(Link.candidate(for: rows[1], in: profile))
        var presentation = ProjectOverviewPresentation()
        presentation.setWindow(.today, for: profile.project)
        presentation.setEvidenceExpanded(true, project: "other", decisionKey: "search")
        presentation.followMilestone(link, project: profile.project)
        XCTAssertEqual(presentation.entry(for: profile.project).milestoneReturn, link)
        XCTAssertTrue(presentation.evidenceExpanded(project: profile.project, decisionKey: "practice"))
        XCTAssertNil(presentation.entry(for: "other").milestoneReturn)
        presentation.clearMilestoneReturn(project: profile.project)
        XCTAssertNil(presentation.entry(for: profile.project).milestoneReturn)
        XCTAssertEqual(presentation.entry(for: profile.project).window, .today)
        XCTAssertTrue(presentation.evidenceExpanded(project: profile.project, decisionKey: "practice"))
        XCTAssertTrue(presentation.evidenceExpanded(project: "other", decisionKey: "search"))
    }

    func testMilestoneDetailsStayScopedAcrossRefreshAndReordering() throws {
        let profile = try fixture(), rows = try XCTUnwrap(profile.milestones)
        let key = ProjectOverviewMilestoneDetailKey(rows[1])
        let otherKey = ProjectOverviewMilestoneDetailKey(rows[0])
        var state = ProjectOverviewPresentation()
        state.setMilestoneExpanded(true, for: profile.project, key: key)
        state.resolveDefault(hasSavedBrief: true, for: profile.project)
        XCTAssertTrue(state.entry(for: profile.project).expandedMilestones.contains(ProjectOverviewMilestoneDetailKey(rows.reversed().first!)))
        XCTAssertFalse(state.entry(for: profile.project).expandedMilestones.contains(otherKey))
        XCTAssertFalse(state.entry(for: "other").expandedMilestones.contains(key))
        state.setMilestoneExpanded(false, for: profile.project, key: key)
        XCTAssertFalse(state.entry(for: profile.project).expandedMilestones.contains(key))
    }

    func testPreviewModeCannotOpenAnUnscopedDecision() {
        var env = ["BRIDGE_PROJECT_MILESTONE_DECISION_PREVIEW": "practice", "BRIDGE_REPORTS_SECTION": "Project Overview",
                   "BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                   "BRIDGE_REFRESH_FIXTURE": "/tmp/fixture.json", "BRIDGE_PROJECT_PROFILES": "/tmp/profiles",
                   "BRIDGE_REPORTS_SNAPSHOT": "/tmp/decision.png"]
        XCTAssertEqual(OverviewEvidencePreview.milestoneDecisionKey(in: env), "practice")
        env["BRIDGE_PROJECT_EVIDENCE_PREVIEW"] = "search"
        XCTAssertNil(OverviewEvidencePreview.milestoneDecisionKey(in: env))
        env["BRIDGE_PROJECT_EVIDENCE_PREVIEW"] = nil
        env["BRIDGE_GOAL_REPLAY_PREVIEW"] = nil
        XCTAssertNil(OverviewEvidencePreview.milestoneDecisionKey(in: env))
    }
}
