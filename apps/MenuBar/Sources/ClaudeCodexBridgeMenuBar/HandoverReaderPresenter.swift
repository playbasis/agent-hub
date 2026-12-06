import AppKit
import BridgeCore
import SwiftUI

struct HandoverReadButton: NSViewRepresentable {
    let presenter: HandoverReaderPresenter
    let project: String
    let plan: ProjectHandover
    let missing: Bool

    func makeCoordinator() -> Coordinator { Coordinator(presenter: presenter) }
    func makeNSView(context: Context) -> NSButton {
        let button = ReadButton(title: "Read handover", target: context.coordinator, action: #selector(Coordinator.read(_:)))
        button.presenter = presenter
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel(button.title)
        button.setAccessibilityIdentifier("bridge.project-handover.read")
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        presenter.configure(project: project, plan: plan)
        button.isEnabled = !missing
        button.setAccessibilityHelp(missing ? "The pinned local document is missing." : "Checks the saved document and reads its exact text inside the Hub.")
    }
    @MainActor final class Coordinator: NSObject {
        let presenter: HandoverReaderPresenter
        init(presenter: HandoverReaderPresenter) { self.presenter = presenter }
        @objc func read(_ button: NSButton) { presenter.read(from: button) }
    }

    // Otherwise AppKit can expose the SF Symbol's description ("plain text
    // document") rather than the action's title, including after a retry.
    private final class ReadButton: HandoverActionButton {
        weak var presenter: HandoverReaderPresenter?
        override var title: String {
            didSet { setAccessibilityLabel(title) }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            presenter?.senderMoved(self)
        }
    }
}

/// An anchored native reader avoids rebuilding the surrounding Overview.
/// Only freshly verified bytes are supplied to its reusable view hierarchy.
@MainActor
final class HandoverReaderPresenter: NSObject, ObservableObject, NSPopoverDelegate {
    private static let readLane = ProjectMemoryReadPool(capacity: 2, enqueue: { work in
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    })
    private weak var parent: NSWindow?
    private var cachedPopover: NSPopover?
    var presentedPopover: NSPopover? { cachedPopover?.isShown == true ? cachedPopover : nil }
    private weak var cachedDocument: NSTextView?
    private weak var cachedSubtitle: NSTextField?
    private(set) var attachmentGeneration = 0
    private var project: String?
    private var plan: ProjectHandover?
    private var pending: Task<Void, Never>?
    private var indicator: Task<Void, Never>?
    private var requestID: UUID?
    private weak var activeButton: NSButton?
    private weak var invokingButton: NSButton?
    var checking: Bool { pending != nil }

    func configure(project: String, plan: ProjectHandover) {
        guard self.project != project || self.plan != plan else { return }
        invalidate()
        self.project = project
        self.plan = plan
    }

    func read(from button: NSButton) {
        PerfTrace.mark("handover-read-action")
        guard pending == nil, presentedPopover == nil, let project, let plan, let owner = button.window else { return }
        attach(to: owner)
        let generation = attachmentGeneration
        let id = UUID()
        requestID = id
        activeButton = button
        indicator = Task { [weak self, weak button] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self, self.requestID == id, self.pending != nil, let button else { return }
            button.title = "Checking handover…"
            button.setAccessibilityHelp("Checking the pinned local document.")
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let tracing = PerfTrace.isActive
        pending = Task { [weak self, weak button, weak owner] in
            let result = await Self.readLane.perform {
                let workerStart = tracing ? DispatchTime.now().uptimeNanoseconds : 0
                let text = plan.readDocument(project: project)
                let workerNanos = tracing ? DispatchTime.now().uptimeNanoseconds - workerStart : 0
                return (text, workerNanos)
            }
            guard let self, !Task.isCancelled, self.attachmentGeneration == generation, self.requestID == id else { return }
            guard let button, let owner, button.window === owner, self.parent === owner else {
                self.invalidate()
                return
            }
            if PerfTrace.isActive {
                if case .success((let value?, let workerNanos)) = result {
                    let total = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    PerfTrace.mark("handover-read-verified", detail: "bytes=\(value.utf8.count) worker=\(workerNanos / 1_000_000)ms elapsed=\(total)ms")
                } else {
                    PerfTrace.mark("handover-read-verified", detail: "unavailable")
                }
            }
            self.pending = nil
            self.requestID = nil
            self.indicator?.cancel()
            self.indicator = nil
            self.activeButton = nil
            switch result {
            case .success((let body?, _)):
                if button.title != "Read handover" { button.title = "Read handover" }
                button.setAccessibilityHelp("Checks the saved document and reads its exact text inside the Hub.")
                if !self.present(text: body, filename: URL(fileURLWithPath: plan.documentPath).lastPathComponent, invoking: button) {
                    button.title = "Couldn’t open · Try again"
                    button.setAccessibilityHelp("Close any other dialog and try again.")
                }
                PerfTrace.mark("handover-reader-presented")
            case .success((nil, _)):
                button.title = "Document changed · Try again"
                button.setAccessibilityHelp("The handover is missing, changed, or unreadable. Review the local source before opening it.")
            case .incomplete:
                button.title = "Check failed · Try again"
                button.setAccessibilityHelp("Couldn’t finish checking the handover. Try again.")
            }
        }
    }

    func senderMoved(_ button: NSButton) {
        if button.window !== parent && (activeButton === button || invokingButton === button) { invalidate() }
    }

    func invalidate() {
        pending?.cancel()
        pending = nil
        requestID = nil
        indicator?.cancel()
        indicator = nil
        if let button = activeButton, button.title != "Read handover" { button.title = "Read handover" }
        activeButton = nil
        dismiss(restoreFocus: false)
        cachedDocument?.string = ""
        cachedPopover = nil
        cachedDocument = nil
        cachedSubtitle = nil
    }

    func attach(to window: NSWindow?) {
        guard parent !== window else { return }
        invalidate()
        parent = window
        attachmentGeneration &+= 1
    }

    @discardableResult
    func present(text: String, filename: String, invoking button: NSButton? = nil) -> Bool {
        guard let parent, let button, button.window === parent, presentedPopover == nil, parent.attachedSheet == nil else { return false }
        if let popover = cachedPopover, let document = cachedDocument, let subtitle = cachedSubtitle {
            show(popover: popover, document: document, subtitle: subtitle, text: text, filename: filename, parent: parent, button: button)
            return popover.isShown
        }
        let popover = NSPopover()
        popover.animates = false
        popover.behavior = .transient
        popover.delegate = self
        let container = NSView()
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.group)
        container.setAccessibilityLabel("Operating handover")
        container.setAccessibilityIdentifier("bridge.project-handover.document")
        let heading = NSTextField(labelWithString: "Operating handover")
        heading.font = .preferredFont(forTextStyle: .title2)
        let subtitle = NSTextField(wrappingLabelWithString: "Checked local document · " + filename)
        subtitle.font = .preferredFont(forTextStyle: .caption1)
        subtitle.textColor = .secondaryLabelColor
        let done = NSButton(title: "Done", target: self, action: #selector(donePressed))
        done.keyEquivalent = "\u{1b}"
        let divider = NSBox()
        divider.boxType = .separator
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let document = scroll.documentView as? NSTextView else { return false }
        document.drawsBackground = false
        document.isRichText = false
        document.isEditable = false
        document.isSelectable = true
        document.isAutomaticLinkDetectionEnabled = false
        document.usesFindBar = true
        document.font = .preferredFont(forTextStyle: .body)
        document.textColor = .labelColor
        document.layoutManager?.allowsNonContiguousLayout = true
        document.setAccessibilityLabel("Checked handover document")
        document.setAccessibilityIdentifier("bridge.project-handover.document-text")

        for view in [heading, subtitle, done, divider, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            heading.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -12),
            done.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
            done.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            subtitle.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: done.trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: done.trailingAnchor),
            divider.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: done.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18)
        ])
        let controller = ReaderController()
        controller.presenter = self
        controller.view = container
        popover.contentViewController = controller
        cachedPopover = popover
        cachedDocument = document
        cachedSubtitle = subtitle
        show(popover: popover, document: document, subtitle: subtitle, text: text, filename: filename, parent: parent, button: button)
        return popover.isShown
    }

    private func show(popover: NSPopover, document: NSTextView, subtitle: NSTextField, text: String,
                      filename: String, parent: NSWindow, button: NSButton) {
        document.string = text
        document.setSelectedRange(NSRange(location: 0, length: 0))
        document.scrollRangeToVisible(NSRange(location: 0, length: 0))
        subtitle.stringValue = "Checked local document · " + filename
        invokingButton = button
        let visible = (parent.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 720, height: 600)
        popover.contentSize = NSSize(width: max(280, min(680, visible.width - 40)),
                                    height: max(240, min(540, visible.height - 70)))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        guard popover.isShown else {
            document.string = ""
            invokingButton = nil
            return
        }
        if let body = popover.contentViewController?.view {
            button.setAccessibilityLinkedUIElements([body])
        }
        document.window?.makeFirstResponder(document)
    }

    @objc private func donePressed() { dismiss() }

    func dismiss(restoreFocus: Bool = true) {
        guard let popover = presentedPopover else { return }
        let owner = parent
        let button = invokingButton
        button?.setAccessibilityLinkedUIElements([])
        invokingButton = nil
        popover.close()
        cachedDocument?.string = ""
        if restoreFocus, let owner, let button, button.window === owner {
            owner.makeFirstResponder(button)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === cachedPopover else { return }
        invokingButton?.setAccessibilityLinkedUIElements([])
        cachedDocument?.string = ""
        invokingButton = nil
    }

    private final class ReaderController: NSViewController {
        weak var presenter: HandoverReaderPresenter?
        override func cancelOperation(_ sender: Any?) { presenter?.dismiss() }
    }
}
