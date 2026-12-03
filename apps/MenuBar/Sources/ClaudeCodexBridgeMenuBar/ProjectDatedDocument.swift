import AppKit
import BridgeCore

/// Read the bytes shown to the participant, not a URL for an editor or Finder
/// to resolve later. Only source inputs, never the profile or scoring data.
struct ProjectDatedDocument: Sendable {
    let name: String
    let digest: String
    let text: String

    static func read(path: String, checkpoint: ProjectOverviewDatedReplay.Checkpoint) -> Self? {
        let manifest = checkpoint.manifest
        let allowed = manifest.sources.filter { $0.path == path }
        guard allowed.count == 1, let pin = allowed.first,
              !([manifest.profile, manifest.activity] + [manifest.register].compactMap { $0 })
                .contains(where: { $0.path == path || $0.sha256 == pin.sha256 }),
              let bytes = ProjectMemoryReviewedChanges.datedSourceBytes(path: path, sha256: pin.sha256),
              let text = String(data: bytes, encoding: .utf8),
              !text.unicodeScalars.contains(where: {
                  (0..<32).contains($0.value) && ![9, 10, 13].contains($0.value) || (127...159).contains($0.value)
              }) else { return nil }
        return Self(name: URL(fileURLWithPath: path).lastPathComponent, digest: pin.sha256, text: text)
    }
}

/// Live references are shown in Finder, never launched. The dated trial
/// stays in the Hub even on verification or decoding failure.
@MainActor enum ProjectOverviewFileAction {
    nonisolated static func wording(live: String, replay: String) -> String {
        ProjectOverviewDatedReplay.isRequested ? replay : live
    }
    static func open(_ path: String, line: Int? = nil) { present(path, line: line) }
    static func reveal(_ path: String) { present(path, line: nil) }

    private static func present(_ path: String, line: Int?) {
        switch ProjectOverviewDatedReplay.mode {
        case .live:
            guard ProjectMemoryWidgetModel.safeLocalPath(path) == path else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .invalid: DatedDocumentReader.shared.unavailable()
        case .fixture(let checkpoint):
            DatedDocumentReader.shared.open(path: path, line: line, checkpoint: checkpoint)
        }
    }
}

/// One transient, non-restorable window. Closing or changing the reference
/// cancels stale completions. No document is executed, exported or cached.
@MainActor final class DatedDocumentReader: NSObject, NSWindowDelegate {
    static let shared = DatedDocumentReader()
    private(set) var panel: NSPanel?
    private var ticket = UUID()
    private var task: Task<Void, Never>?
    private let reads = ProjectMemoryReadPool(capacity: 2)

    func open(path: String, line: Int?, checkpoint: ProjectOverviewDatedReplay.Checkpoint) {
        let nonce = reset()
        let target = showWindow()
        showNote("Checking the source against this checkpoint…", in: target)
        task = Task {
            let result = await reads.perform { () -> ProjectDatedDocument? in
                guard checkpoint.contextInputsMatch(),
                      let document = ProjectDatedDocument.read(path: path, checkpoint: checkpoint),
                      checkpoint.contextInputsMatch() else { return nil }
                return document
            }
            guard !Task.isCancelled, ticket == nonce, panel === target else { return }
            guard case .success(let document?) = result else { showUnavailable(in: target); return }
            target.title = document.name
            target.subtitle = "Dated source · " + checkpoint.manifest.cutoff + " · SHA-256 " + String(document.digest.prefix(12))
            let scroll = NSTextView.scrollableTextView()
            guard let view = scroll.documentView as? NSTextView else { showUnavailable(in: target); return }
            view.isEditable = false; view.isSelectable = true; view.isRichText = false; view.importsGraphics = false
            view.isAutomaticLinkDetectionEnabled = false; view.usesFindBar = true; view.allowsUndo = false
            view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            view.textContainerInset = NSSize(width: 12, height: 12)
            view.setAccessibilityLabel("Original source at this checkpoint")
            view.setAccessibilityHelp("SHA-256: " + document.digest)
            view.string = document.text
            target.contentView = scroll
            if let range = Self.selection(for: line, in: document.text) {
                view.setSelectedRange(range); view.scrollRangeToVisible(range)
            } else if line != nil {
                target.subtitle += " · Cited line not found"
            }
            target.makeFirstResponder(view)
        }
    }

    func unavailable() { _ = reset(); showUnavailable(in: showWindow()) }
    private func showUnavailable(in window: NSPanel) {
        showNote("Source unavailable. The file is missing, changed, unreadable, or not approved for this checkpoint.", in: window)
    }
    private func showNote(_ message: String, in window: NSPanel) {
        window.title = "Historical evidence"; window.subtitle = ""
        let container = NSView(), label = NSTextField(wrappingLabelWithString: message)
        container.addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 16)])
        window.contentView = container
    }
    private func showWindow() -> NSPanel {
        if let panel { panel.makeKeyAndOrderFront(nil); return panel }
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 320, height: 180); window.isReleasedWhenClosed = false
        window.isRestorable = false; window.isExcludedFromWindowsMenu = true; window.worksWhenModal = true
        window.sharingType = .none; window.delegate = self; window.center(); panel = window
        if let origin = NSApp.keyWindow { (origin.attachedSheet ?? origin).addChildWindow(window, ordered: .above) }
        window.makeKeyAndOrderFront(nil)
        return window
    }
    private func reset() -> UUID { task?.cancel(); task = nil; ticket = UUID(); return ticket }
    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === panel else { return }
        _ = reset(); closing.parent?.removeChildWindow(closing); closing.contentView = nil; panel = nil
    }

    /// NSTextView uses UTF-16 offsets. Treat CRLF as one line ending.
    static func selection(for line: Int?, in text: String) -> NSRange? {
        guard let line, (1...100_000).contains(line) else { return nil }
        let string = text as NSString
        var start = 0
        for _ in 1..<line {
            guard start < string.length else { return nil }
            start = NSMaxRange(string.lineRange(for: NSRange(location: start, length: 0)))
        }
        guard start < string.length else { return nil }
        return string.lineRange(for: NSRange(location: start, length: 0))
    }
}
