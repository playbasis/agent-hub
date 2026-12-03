import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectDatedClickTests: XCTestCase {
    /// Exercises the actual SwiftUI action only when the entire dated replay was
    /// configured before process launch. Never fall through to the live action.
    @MainActor func testEvidenceButtonOpensVerifiedDatedSourceInReadOnlyPanel() async throws {
        guard ProcessInfo.processInfo.environment["BRIDGE_DATED_CLICK_TEST"] == "1" else {
            throw XCTSkip("Opt-in dated click test not enabled.")
        }
        guard case let .fixture(checkpoint) = ProjectOverviewDatedReplay.mode else {
            return XCTFail("A valid, preconfigured dated replay is required; no action was invoked.")
        }
        guard checkpoint.contextInputsMatch(), let profile = checkpoint.verifiedProfile(),
              !checkpoint.manifest.sources.isEmpty else { return XCTFail("No valid checkpoint.") }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        DatedDocumentReader.shared.panel?.close()
        let page = ProjectOverview.build(profile: profile, readings: [], now: checkpoint.cutoff)
        var citations = page.production.map(\.evidence)
        citations += page.facts.map(\.evidence)
        citations += page.timeline.compactMap(\.evidence)
        citations += page.watchlist.map(\.evidence)
        citations += page.risks.map(\.evidence)
        citations += page.stages.compactMap(\.evidence)
        for pin in checkpoint.manifest.sources {
            if let evidence = citations.first(where: { $0.source.path == pin.path }) {
                try await exerciseLink(evidence, pin: pin)
            } else {
                // Decision details use the shared reveal action after their
                // own authority checks. This tests the action, not the sheet.
                guard (profile.memoryDecisions ?? []).contains(where: { $0.source?.path == pin.path }) else {
                    return XCTFail("Admitted source lacks a tested entry point in this profile.")
                }
                ProjectOverviewFileAction.reveal(pin.path)
                try await verifyReader(pin)
            }
        }
        // The profile itself is hashed, but it is not participant evidence.
        ProjectOverviewFileAction.open(checkpoint.manifest.profile.path)
        defer { DatedDocumentReader.shared.panel?.close() }
        for _ in 0..<100 {
            let content = DatedDocumentReader.shared.panel?.contentView
            if let label = content?.subviews.compactMap({ $0 as? NSTextField }).first,
               label.stringValue.hasPrefix("Source unavailable.") { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Unadmitted source did not show an explicit refusal.")
    }

    @MainActor private func exerciseLink(_ evidence: ProjectOverview.Evidence, pin: ProjectOverviewDatedReplay.Pin) async throws {
        // A test-only key equivalent dispatches the hosted SwiftUI Button;
        // no synthetic pointer input, OS Accessibility grant or global shortcut.
        let controller = NSHostingController(rootView: EvidenceLine(evidence: evidence, lead: "Evidence", showsAge: false)
            .keyboardShortcut("e", modifiers: [.command]).fixedSize().frame(width: 640, height: 80))
        let host = controller.view
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 640, height: 80))
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { DatedDocumentReader.shared.panel?.close(); window.close() }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "e", charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14))
        XCTAssertTrue(window.performKeyEquivalent(with: key))
        try await verifyReader(pin)
    }

    @MainActor private func verifyReader(_ pin: ProjectOverviewDatedReplay.Pin) async throws {
        defer { DatedDocumentReader.shared.panel?.close() }
        var textView: NSTextView?
        for _ in 0..<100 {
            if let scroll = DatedDocumentReader.shared.panel?.contentView as? NSScrollView,
               let view = scroll.documentView as? NSTextView { textView = view; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let panel = DatedDocumentReader.shared.panel, let view = textView else {
            let state = DatedDocumentReader.shared.panel == nil ? "did not open" : "opened without verified text"
            return XCTFail("The reader \(state).")
        }
        XCTAssertFalse(view.isEditable)
        XCTAssertTrue(view.isSelectable)
        // Boolean assertions deliberately avoid printing private source contents on failure.
        XCTAssertTrue(TraceCrypto.digest(Data(view.string.utf8)) == pin.sha256, "Rendered bytes differ from the source pin.")
        XCTAssertTrue(panel.subtitle.contains(String(pin.sha256.prefix(12))), "Reader provenance does not match the source pin.")
        panel.close()
        XCTAssertNil(DatedDocumentReader.shared.panel, "Closing must release the reader panel.")
    }
}
