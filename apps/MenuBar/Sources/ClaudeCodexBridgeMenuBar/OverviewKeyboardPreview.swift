import AppKit

/// Isolated native key-equivalent replay. Sends no global input, never
/// activates the window, and never directly calls an Overview action.
enum OverviewKeyboardPreview {
    static func enabled(_ env: [String: String]) -> Bool {
        OverviewEvidencePreview.isIsolatedSnapshot(env) &&
        env["BRIDGE_REPORTS_SECTION"] == "Project Overview" &&
        env["BRIDGE_PROJECT_KEYBOARD_PREVIEW"] == "1" &&
        env["BRIDGE_PROJECT_EVIDENCE_PREVIEW"]?.isEmpty != false &&
        env["BRIDGE_REPORTS_SCROLL"]?.isEmpty != false
    }
    static func opensReference(_ env: [String: String]) -> Bool {
        enabled(env) && env["BRIDGE_PROJECT_KEYBOARD_REFERENCE"] == "1"
    }

    @MainActor static func run(window: NSWindow, captureDelay: TimeInterval, openReference: Bool) async {
        guard captureDelay.isFinite, (5...30).contains(captureDelay) else { return }
        try? await Task.sleep(for: .seconds(captureDelay - (openReference ? 3.6 : 2.6)))
        guard !Task.isCancelled, let before = offset(window) else { return }
        let checks = send(.nextChecks, to: window)
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, let middle = offset(window) else { return }
        let movedDown = middle > before + 40
        trace("checks handled=\(checks) movedDown=\(movedDown)")
        guard checks, movedDown else { return }
        let evidence = send(.deliverableEvidence, to: window)
        try? await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, let after = offset(window) else { return }
        let movedUp = after + 40 < middle
        trace("evidence handled=\(evidence) movedUp=\(movedUp)")
        guard openReference, evidence, movedUp else { return }
        let reference = send(.previewReference, to: window)
        try? await Task.sleep(for: .milliseconds(800))
        guard !Task.isCancelled else { return }
        trace("reference handled=\(reference) sheet=\(window.attachedSheet != nil)")
    }

    @MainActor private static func send(_ shortcut: OverviewKeyboardShortcut, to window: NSWindow) -> Bool {
        let key = String(shortcut.character)
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: shortcut.keyCode) else { return false }
        return window.performKeyEquivalent(with: event)
    }

    @MainActor private static func offset(_ window: NSWindow) -> Double? {
        guard let root = window.contentView else { return nil }
        var stack = [root]
        var scrolls: [NSScrollView] = []
        while let view = stack.popLast() {
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.frame.height > scroll.contentView.bounds.height {
                scrolls.append(scroll)
            }
            stack += view.subviews
        }
        guard let scroll = scrolls.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let document = scroll.documentView else { return nil }
        let y = scroll.contentView.bounds.minY
        return document.isFlipped ? y : document.frame.height - scroll.contentView.bounds.height - y
    }

    private static func trace(_ message: String) {
        FileHandle.standardError.write(Data("[overview-keyboard-preview] \(message)\n".utf8))
    }
}
