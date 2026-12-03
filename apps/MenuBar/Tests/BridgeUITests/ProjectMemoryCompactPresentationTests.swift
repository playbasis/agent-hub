import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryCompactPresentationTests: XCTestCase {
    private func decision(_ kind: String, key: String?, rank: Int? = nil) -> [String: Any] {
        var value: [String: Any] = ["kind": kind, "title": "Synthetic \(kind)", "outcome": "Not assessed",
            "owner": "Operator", "environment": "local", "observedAt": "2026-11-28", "nextProof": "Check evidence"]
        if let key { value["decisionKey"] = key }
        if let rank { value["recheckRank"] = rank }
        return value
    }

    private func profile(_ decisions: [[String: Any]], project: String = "/synthetic/one") throws -> ProjectProfile {
        let value: [String: Any] = ["schema": "project-profile/1", "project": project, "name": "Synthetic",
            "production": [], "timeZone": "UTC", "memoryDecisions": decisions]
        return try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testDisclosureStateIsScopedByProjectAndDecision() {
        var state = ProjectOverviewPresentation()
        let first = "/synthetic/one", second = "/synthetic/two"
        XCTAssertFalse(state.evidenceExpanded(project: first, decisionKey: "demo"))
        state.setEvidenceExpanded(true, project: first, decisionKey: "demo")
        XCTAssertTrue(state.evidenceExpanded(project: first, decisionKey: "demo"))
        XCTAssertFalse(state.evidenceExpanded(project: first, decisionKey: "practice"))
        XCTAssertFalse(state.evidenceExpanded(project: second, decisionKey: "demo"))
        XCTAssertEqual(state.entry(for: first).expandedDecisionKeys, ["demo"])
        state.setEvidenceExpanded(true, project: second, decisionKey: "demo")
        state.setEvidenceExpanded(false, project: first, decisionKey: "demo")
        XCTAssertFalse(state.evidenceExpanded(project: first, decisionKey: "demo"))
        XCTAssertTrue(state.evidenceExpanded(project: second, decisionKey: "demo"))
    }

    func testUnknownAndFailureHaveDistinctNonColorSymbols() {
        let symbol = ProjectMemoryDecisionWidget.statusSymbol
        XCTAssertNotEqual(symbol(.unconfirmed), symbol(.failed))
        XCTAssertNotEqual(symbol(.unresolved), symbol(.ready))
        XCTAssertFalse(symbol(.unconfirmed).isEmpty)
    }

    func testTwoDeliverablesUseExplicitUniqueDecisionKeysAndStayUnconfirmed() throws {
        let p = try profile([decision("practiceIndependent", key: "practice"), decision("searchDemo", key: "demo")])
        let rows = ProjectMemoryWidgetModel.from(profile: p).orderedRows
        XCTAssertEqual(rows.map(\.deliverable), [.searchDemo, .practiceIndependent])
        XCTAssertEqual(rows.map(\.disclosureKey), ["demo", "practice"])
        XCTAssertTrue(rows.allSatisfy { $0.status == .unconfirmed })
        XCTAssertTrue(rows.allSatisfy { $0.acceptedEvidence == nil })
    }

    func testMissingAndDuplicateDecisionKeysCannotShareDisclosureState() throws {
        let p = try profile([decision("searchDemo", key: "same", rank: 1),
                             decision("practiceIndependent", key: "same", rank: 2)])
        let model = ProjectMemoryWidgetModel.from(profile: p)
        XCTAssertEqual(model.orderedRows.count, 2)
        XCTAssertTrue(model.orderedRows.allSatisfy { $0.disclosureKey == nil })
        XCTAssertTrue(model.rankedRechecks.allSatisfy { $0.disclosureKey == nil })
        let missing = try profile([decision("searchDemo", key: nil, rank: 1),
                                   decision("practiceIndependent", key: "", rank: 2)])
        let missingModel = ProjectMemoryWidgetModel.from(profile: missing)
        XCTAssertTrue(missingModel.orderedRows.allSatisfy { $0.disclosureKey == nil })
        XCTAssertTrue(missingModel.rankedRechecks.allSatisfy { $0.disclosureKey == nil })
    }

    func testConflictingKindsRetainEveryUnconfirmedEntryWithoutOpeningSources() throws {
        var first = decision("searchDemo", key: "demo-a", rank: 1)
        first["outcome"] = "First planned outcome"; first["owner"] = "Owner A"; first["nextProof"] = "First proof"
        var second = decision("searchDemo", key: "demo-b", rank: 2)
        second["outcome"] = "Second planned outcome"; second["owner"] = "Owner B"; second["nextProof"] = "Second proof"
        var p = try profile([first, second, decision("practiceIndependent", key: "practice")])
        p.memoryProjectID = "synthetic"
        for index in 0..<2 {
            let key = try XCTUnwrap(p.memoryDecisions?[index].decisionKey)
            p.memoryDecisions?[index].source = .init(path: "/synthetic/\(key).json")
            p.memoryDecisions?[index].sourceDigest = String(repeating: "a", count: 64)
            p.memoryDecisions?[index].freshnessBinding = .init(projectID: "synthetic", decisionKey: key)
        }
        let model = ProjectMemoryWidgetModel.from(profile: p)
        XCTAssertEqual(model.orderedRows.map(\.deliverable), [.practiceIndependent])
        XCTAssertEqual(model.conflictingRows.map(\.outcome), ["First planned outcome", "Second planned outcome"])
        XCTAssertEqual(model.conflictingRows.map(\.owner), ["Owner A", "Owner B"])
        XCTAssertEqual(model.conflictingRows.map(\.nextProof), ["First proof", "Second proof"])
        XCTAssertTrue(model.conflictingRows.allSatisfy { $0.status == .unconfirmed })
        XCTAssertEqual(model.conflictingContextIndices, [0, 1])
        XCTAssertTrue(ProjectMemoryFreshnessSelection.plan(p).primaryIndices.isEmpty, "Conflicting deliverables must not open sources")
    }

    func testEveryOmittedRankedAndUnrankedDecisionRemainsDiscoverable() throws {
        let p = try profile((0..<5).map { i in decision("kind-\(i)", key: "decision-\(i)", rank: i < 4 ? i + 1 : nil) })
        let model = ProjectMemoryWidgetModel.from(profile: p)
        XCTAssertEqual(model.rankedRechecks.map(\.id), ["0:kind-0", "1:kind-1", "2:kind-2"])
        XCTAssertEqual(model.additionalRechecks.map(\.id), ["3:kind-3", "4:kind-4"])
        XCTAssertTrue(model.additionalSourceAlerts.isEmpty, "No source alert does not hide a decision")
        let onlyUnranked = ProjectMemoryWidgetModel.from(profile: try profile([decision("kind", key: "one")]))
        XCTAssertTrue(onlyUnranked.rankedRechecks.isEmpty)
        XCTAssertEqual(onlyUnranked.additionalRechecks.count, 1)
    }

    func testOverviewAssemblyDateNeverClaimsFreshEvidence() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-28T10:00:00Z"))
        let label = OverviewAnswerPolicy.assembledLabel(date, zone: try XCTUnwrap(TimeZone(identifier: "Asia/Bangkok")))
        XCTAssertTrue(label.contains("Overview assembled"))
        XCTAssertTrue(label.contains("2026")); XCTAssertFalse(label.contains("2569"))
        XCTAssertTrue(label.contains("Bangkok time")); XCTAssertTrue(label.contains("source dates vary"))
    }

    func testTopThreeKeepOmittedAndUnrankedSourceAlertsVisible() throws {
        let items = (0..<5).map { i in decision("kind-\(i)", key: "decision-\(i)", rank: i < 4 ? i + 1 : nil) }
        let p = try profile(items)
        func missing(_ key: String) -> ProjectMemorySourceFreshness.Review {
            .init(decisionKey: key, label: "Decision reference", expectedDigest: String(repeating: "a", count: 64),
                  state: .missing, recordedAt: nil, dateBasis: .profile, checkedAt: Date(timeIntervalSince1970: 100))
        }
        let model = ProjectMemoryWidgetModel.from(profile: p, sourceChecks: [3: [missing("decision-3")], 4: [missing("decision-4")]])
        XCTAssertEqual(model.rankedRechecks.count, 3)
        XCTAssertEqual(model.additionalSourceAlerts.count, 2)
        XCTAssertEqual(Set(model.additionalSourceAlerts.compactMap(\.disclosureKey)), ["decision-3", "decision-4"])
        XCTAssertEqual(model.additionalSourceAlerts.filter(\.isUnranked).count, 1)
    }
}
