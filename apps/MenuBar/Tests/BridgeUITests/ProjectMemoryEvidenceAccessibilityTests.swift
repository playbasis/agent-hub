import Foundation
import XCTest

final class ProjectMemoryEvidenceAccessibilityTests: XCTestCase {
    /// SwiftPM's in-process NSHostingView does not expose SwiftUI's AX children
    /// in this test host. These are source-structure regressions, not a claim
    /// about the OS accessibility tree: validate that separately in a running app.
    func testEvidenceAccessibilityModifiersRemainOnDisclosureLabels() throws {
        let source = try widgetSource()
        for (label, visible) in [
            (#".accessibilityLabel("Evidence for \(row.customTitle ?? title(row.deliverable))")"#,
             #"Text(row.deliverable == .searchDemo ? "Local demo evidence" : "Practice evidence")"#),
            (#".accessibilityLabel("Evidence for \(check.decision)")"#, #"Text("Evidence")"#)
        ] {
            guard let labelRange = source.range(of: label),
                  let sectionStart = source[..<labelRange.lowerBound].range(of: "} label: {", options: .backwards),
                  let sectionEnd = source[labelRange.upperBound...].range(of: "}.font(BridgeFont.caption)") else {
                return XCTFail("Each evidence disclosure needs a decision-specific label")
            }
            let labelBody = source[sectionStart.upperBound..<sectionEnd.lowerBound]
            XCTAssertTrue(labelBody.contains(visible))
            XCTAssertTrue(labelBody.contains(".accessibilityHint("))
            XCTAssertTrue(labelBody.contains(".accessibilityIdentifier("))
            XCTAssertFalse(labelBody.contains("evidenceView("), "Do not apply the label to evidence children")
        }
        XCTAssertEqual(source.components(separatedBy: "DisclosureGroup(isExpanded: evidenceBinding(key))").count - 1, 2)
        XCTAssertEqual(source.components(separatedBy: ".accessibilityLabel(\"Evidence for ").count - 1, 2,
                       "Do not also apply an evidence label to the enclosing disclosure")
    }

    func testEvidenceActionsRetainDistinctAccessibleNames() throws {
        let source = try widgetSource()
        XCTAssertTrue(source.contains(#".accessibilityLabel("Preview reference: \(evidence.summary), line \(line)")"#))
        XCTAssertTrue(source.contains(#".accessibilityLabel(ProjectOverviewFileAction.wording(live: "Show source in Finder: \(evidence.summary), \(evidence.scope), \(evidence.date)", replay: "Open checked historical source: \(evidence.summary), \(evidence.scope), \(evidence.date)"))"#))
        XCTAssertTrue(source.contains(#"Text("\(evidence.summary) · \(evidence.scope) · \(evidence.date)")"#))
    }

    func testReferenceShortcutRequiresTheExpandedRankedDecisionAndAvailableSource() throws {
        let source = try widgetSource()
        XCTAssertTrue(source.contains("keyboardPreview: key == model.keyboardEvidenceDecisionKey && evidenceExpanded(key)"))
        XCTAssertTrue(source.contains("let hasShortcut = keyboardPreview && evidence.sourceStatus == .available"))
        XCTAssertTrue(source.contains(".keyboardShortcut(hasShortcut ? OverviewKeyboardShortcut.previewReference.shortcut : nil)"))
    }

    func testMissingViewportIsScopedToTheHandoff() throws {
        let source = try widgetSource()
        XCTAssertTrue(source.contains("This handoff does not record the desktop or phone viewport."))
        XCTAssertFalse(source.contains("Desktop or phone proof is not recorded."))
    }

    func testRecheckShortcutTargetsTheSameDecisionDisclosure() throws {
        let source = try widgetSource()
        XCTAssertTrue(source.contains(".id(OverviewDecisionEvidenceAnchor(decisionKey: key))"))
        guard let label = source.range(of: #"Text("Show deliverable evidence")"#),
              let action = source[..<label.lowerBound].range(of: "Button {", options: .backwards),
              let end = source[action.upperBound..<label.lowerBound].range(of: "} label: {") else {
            return XCTFail("The recheck needs an actionable evidence link")
        }
        let body = source[action.upperBound..<end.lowerBound]
        XCTAssertTrue(body.contains("setEvidenceExpanded(key, true)"))
        XCTAssertTrue(body.contains("jumpToDeliverableEvidence(key)"))
    }

    private func widgetSource() throws -> String {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let package = tests.deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: package.appendingPathComponent("Sources/ClaudeCodexBridgeMenuBar/ProjectMemoryDecisionWidget.swift"), encoding: .utf8)
    }
}
