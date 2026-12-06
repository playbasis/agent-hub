import AppKit
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

@MainActor
final class HandoverReaderPresenterTests: XCTestCase {
    private func waitUntil(_ predicate: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return predicate()
    }

    func testPinnedReadRechecksBytesAndRestoresInvokingFocus() async throws {
        _ = NSApplication.shared
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("handover.md")
        let bytes = Data("# Verified\nComplete source text.\n".utf8)
        try bytes.write(to: file)
        let plan = ProjectHandover(recordedAt: "2026-12-04", targetDate: "2026-12-31",
                                   summary: "Review", documentPath: file.path,
                                   documentSHA256: TraceCrypto.digest(bytes), evidence: [], openGates: [])
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let button = NSButton(title: "Read handover", target: nil, action: nil)
        button.frame = NSRect(x: 20, y: 200, width: 150, height: 32)
        parent.contentView?.addSubview(button)
        parent.orderFront(nil)
        defer { parent.orderOut(nil) }
        let presenter = HandoverReaderPresenter()
        presenter.configure(project: root.path, plan: plan)
        presenter.read(from: button)
        XCTAssertTrue(presenter.checking)
        XCTAssertEqual(button.title, "Read handover", "Fast reads do not immediately relayout the button")
        let opened = await waitUntil { presenter.presentedPopover != nil }
        XCTAssertTrue(opened)
        let popover = try XCTUnwrap(presenter.presentedPopover)
        let content = try XCTUnwrap(popover.contentViewController?.view)
        let text = try XCTUnwrap(content.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first)
        XCTAssertEqual(text.string, String(decoding: bytes, as: UTF8.self))
        let done = try XCTUnwrap(content.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(done.keyEquivalent, "\u{1b}")
        let popoverWindow = try XCTUnwrap(content.window)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: popoverWindow.windowNumber,
                                                   context: nil, characters: "\u{1b}",
                                                   charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertTrue(popoverWindow.performKeyEquivalent(with: escape))
        XCTAssertNil(presenter.presentedPopover)
        XCTAssertTrue(parent.firstResponder === button)
        XCTAssertEqual(text.string, "", "The cached view must not retain stale document bytes")

        try Data("Untrusted replacement".utf8).write(to: file)
        presenter.read(from: button)
        let rejected = await waitUntil { !presenter.checking }
        XCTAssertTrue(rejected)
        XCTAssertNil(presenter.presentedPopover)
        XCTAssertEqual(button.title, "Document changed · Try again")
        XCTAssertTrue(button.isEnabled)

        try bytes.write(to: file)
        presenter.read(from: button)
        let reopened = await waitUntil { presenter.presentedPopover != nil }
        XCTAssertTrue(reopened)
        XCTAssertTrue(presenter.presentedPopover === popover, "Only the reader hierarchy is reused")
        XCTAssertEqual((presenter.presentedPopover?.contentViewController?.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first)?.string,
                       String(decoding: bytes, as: UTF8.self))
        popover.performClose(nil) // The same delegate cleanup handles a click outside.
        XCTAssertNil(presenter.presentedPopover)
        XCTAssertEqual(text.string, "")

        presenter.read(from: button)
        presenter.configure(project: root.appendingPathComponent("other").path, plan: plan)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(presenter.presentedPopover, "A pending read must not open in a different project")
        XCTAssertFalse(presenter.checking)

        presenter.configure(project: root.path, plan: plan)
        presenter.read(from: button)
        let other = NSWindow(contentRect: parent.frame, styleMask: [.titled], backing: .buffered, defer: false)
        other.contentView?.addSubview(button)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(presenter.presentedPopover, "A read started in another window must not present here")
        XCTAssertFalse(presenter.checking)
    }

    func testPopoverBelongsToAnchorAndDoesNotReuseText() throws {
        _ = NSApplication.shared
        let first = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                             styleMask: [.titled], backing: .buffered, defer: false)
        let second = NSWindow(contentRect: first.frame, styleMask: [.titled], backing: .buffered, defer: false)
        let firstButton = NSButton(frame: NSRect(x: 20, y: 200, width: 150, height: 32))
        let secondButton = NSButton(frame: firstButton.frame)
        first.contentView?.addSubview(firstButton)
        second.contentView?.addSubview(secondButton)
        first.orderFront(nil)
        second.orderFront(nil)
        defer { first.orderOut(nil); second.orderOut(nil) }
        let presenter = HandoverReaderPresenter()
        XCTAssertFalse(presenter.present(text: "unattached", filename: "a.md"))
        presenter.attach(to: first)
        XCTAssertTrue(presenter.present(text: "first verified text", filename: "a.md", invoking: firstButton))
        let firstPopover = try XCTUnwrap(presenter.presentedPopover)
        let firstText = try XCTUnwrap(firstPopover.contentViewController?.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first)
        XCTAssertEqual(firstText.string, "first verified text")
        XCTAssertFalse(presenter.present(text: "must not replace", filename: "b.md"))
        let done = try XCTUnwrap(firstPopover.contentViewController?.view.subviews.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(done.title, "Done")
        XCTAssertEqual(done.keyEquivalent, "\u{1b}")
        presenter.attach(to: second)
        XCTAssertNil(presenter.presentedPopover)
        XCTAssertTrue(presenter.present(text: "second verified text", filename: "b.md", invoking: secondButton))
        let secondPopover = try XCTUnwrap(presenter.presentedPopover)
        let secondText = try XCTUnwrap(secondPopover.contentViewController?.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first)
        XCTAssertEqual(secondText.string, "second verified text")
        presenter.dismiss()
        XCTAssertNil(presenter.presentedPopover)
    }
}
