import AppKit
import BridgeCore
import SwiftUI
import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class HandoverChecksSwitcherTests: XCTestCase {
    @MainActor func testCheckCountUsesSingularAndPlural() {
        XCTAssertEqual(HandoverChecksSwitcher.checksTitle(count: 1), "1 open check before sign-off")
        XCTAssertEqual(HandoverChecksSwitcher.checksTitle(count: 2), "2 open checks before sign-off")
        XCTAssertEqual(HandoverChecksSwitcher.checksTitle(count: 0), "0 open checks before sign-off")
    }

    @MainActor func testSwitcherKeepsParentHeightAndMakesEveryCheckScrollableAtNarrowWidth() throws {
        let json = (1...6).map { #"{"title":"Check \#($0)","owner":"Lead","nextProof":"Proof \#($0): restore and read back the exact revision at a narrow width."}"# }.joined(separator: ",")
        let gates = try JSONDecoder().decode([ProjectHandover.Gate].self, from: Data("[\(json)]".utf8))
        let memory = ProjectOverviewPresentation()
        let root = VStack(alignment: .leading, spacing: 0) {
            HandoverChecksSwitcher(project: "/a", gates: gates, expanded: false,
                                   remember: { memory.setHandoverChecksExpanded($0, for: "/a") },
                                   summary: HandoverSummary(evidence: [.init("Evidence", .heading)],
                                                            targets: [.init("Decision targets", .heading)], hasMilestones: false),
                                   wide: false, jumpToMilestones: {})
            Text("Sentinel")
        }.frame(width: 180).fixedSize(horizontal: false, vertical: true)
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 500),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 180, height: 500)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func settle() -> CGFloat {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
            let height = host.fittingSize.height
            host.frame.size = NSSize(width: 180, height: height)
            host.layoutSubtreeIfNeeded()
            return height
        }
        let closedHeight = settle()
        let switcher = try XCTUnwrap(descendants(host).compactMap { $0 as? HandoverChecksSwitcher.SwitcherView }.first)
        let button = try XCTUnwrap(switcher.subviews.compactMap { $0 as? NSButton }.first)
        let scroll = try XCTUnwrap(switcher.subviews.compactMap { $0 as? NSScrollView }.first {
            $0.accessibilityIdentifier() == "bridge.project-handover.checks-content"
        })
        XCTAssertEqual(button.accessibilityRole(), .disclosureTriangle)
        XCTAssertFalse(button.isAccessibilityExpanded())
        XCTAssertTrue(scroll.isHidden)
        button.performClick(nil)
        XCTAssertEqual(settle(), closedHeight, accuracy: 1)
        XCTAssertTrue(button.isAccessibilityExpanded())
        XCTAssertEqual((button.accessibilityValue() as? NSNumber)?.boolValue, true)
        XCTAssertFalse(scroll.isHidden)
        XCTAssertTrue(memory.entry(for: "/a").handoverChecksExpanded)
        XCTAssertFalse(memory.entry(for: "/b").handoverChecksExpanded)
        let document = try XCTUnwrap(scroll.documentView)
        document.layoutSubtreeIfNeeded()
        let fields = document.subviews.compactMap { $0 as? NSTextField }
        XCTAssertEqual(fields.count, 18)
        let last = try XCTUnwrap(fields.last)
        XCTAssertTrue(last.stringValue.contains("Proof 6"))
        XCTAssertGreaterThan(document.bounds.height, scroll.contentSize.height)
        last.scrollToVisible(last.bounds)
        XCTAssertTrue(scroll.contentView.documentVisibleRect.intersects(last.frame))
        button.performClick(nil)
        XCTAssertEqual(settle(), closedHeight, accuracy: 1)
        XCTAssertTrue(scroll.isHidden)
        XCTAssertFalse(button.isAccessibilityExpanded())
        XCTAssertFalse(memory.entry(for: "/a").handoverChecksExpanded)
        withExtendedLifetime(window) {}
    }
}
