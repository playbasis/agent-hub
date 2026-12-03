import AppKit
import Combine
import SwiftUI

/// For diagnostic captures, scroll from the logical top of the document
/// without leaving the legal range of the clip view.
enum OverviewSnapshotScrollGeometry {
    static func origin(offset: CGFloat, document: CGRect, viewportHeight: CGFloat, isFlipped: Bool) -> CGFloat? {
        guard offset.isFinite, document.minY.isFinite, document.height.isFinite,
              viewportHeight.isFinite, viewportHeight > 0, document.height >= 0 else { return nil }
        let travel = max(0, document.height - viewportHeight)
        let distance = min(travel, max(0, offset))
        return document.minY + (isFlipped ? distance : travel - distance)
    }
}

/// Ephemeral offsets are intentionally separate from the project's accounting
/// and persisted preferences. A generation prevents a disappearing view or a
/// delayed layout callback from changing the next project.
struct ProjectOverviewScrollState {
    private struct Entry { let offset: Double }
    private var saved: [String: Entry] = [:]
    private var order: [String] = []
    private(set) var generation: UInt64 = 0
    private(set) var project: String?
    private(set) var pendingOffset: Double?
    private let capacity = 128

    static func sourcesReady(required: Bool, project: String, revision: Date,
                             reviewedProject: String?, reviewedRevision: Date?) -> Bool {
        !required || (project == reviewedProject && revision == reviewedRevision)
    }

    @discardableResult
    mutating func mount(_ project: String?) -> UInt64 {
        generation &+= 1
        self.project = project
        pendingOffset = project.flatMap { saved[$0]?.offset }
        return generation
    }

    mutating func unmount(_ token: UInt64) {
        guard token == generation else { return }
        generation &+= 1
        project = nil
        pendingOffset = nil
    }

    mutating func cancel(_ token: UInt64) {
        guard token == generation else { return }
        pendingOffset = nil
    }

    /// Restoring is allowed only for the exact mounted generation, after the
    /// matching contents have hydrated and there is a valid laid-out viewport.
    func target(_ token: UInt64, ready: Bool, documentHeight: Double, viewportHeight: Double) -> Double? {
        guard token == generation, project != nil, ready, let pendingOffset,
              documentHeight.isFinite, viewportHeight.isFinite,
              documentHeight > 0, viewportHeight > 0 else { return nil }
        return min(max(0, pendingOffset), max(0, documentHeight - viewportHeight))
    }

    mutating func finish(_ token: UInt64, at offset: Double) {
        guard token == generation, pendingOffset != nil else { return }
        pendingOffset = nil
        record(token, offset: offset)
    }

    mutating func record(_ token: UInt64, offset: Double) {
        guard token == generation, pendingOffset == nil, let project,
              !project.isEmpty, project != "all", offset.isFinite else { return }
        saved[project] = Entry(offset: max(0, offset))
        order.removeAll { $0 == project }
        order.append(project)
        if order.count > capacity { saved.removeValue(forKey: order.removeFirst()) }
    }
}

@MainActor
final class ProjectOverviewScrollMemory: ObservableObject {
    fileprivate var state = ProjectOverviewScrollState()

    /// Called before a deliberate section jump, so delayed hydration never
    /// moves the user back to the older stored position afterwards.
    func cancelPending(project: String) {
        guard state.project == project else { return }
        state.cancel(state.generation)
    }
}

/// An anchor inserted *inside* the project's ScrollView content. Its own
/// enclosingScrollView identifies the correct viewport without searching the
/// window (which also contains a sidebar and sometimes an inspector).
struct ProjectOverviewScrollProbe: NSViewRepresentable {
    let project: String?
    let ready: Bool
    let memory: ProjectOverviewScrollMemory

    func makeNSView(context: Context) -> Probe {
        let view = Probe(memory: memory)
        view.configure(project: project, ready: ready)
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.configure(project: project, ready: ready)
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.detach() }

    @MainActor
    final class Probe: NSView {
        private let memory: ProjectOverviewScrollMemory
        private var token: UInt64 = 0
        private var currentProject: String?
        private var ready = false
        private weak var scroll: NSScrollView?
        private var observers: [NSObjectProtocol] = []
        private var inputMonitor: Any?
        private var scheduled = false
        private var lastSize: NSSize?
        private var lastOffset: Double = 0
        private var applying = false

        init(memory: ProjectOverviewScrollMemory) {
            self.memory = memory
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); attachLater() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attachLater() }

        func configure(project: String?, ready: Bool) {
            let wasReady = self.ready
            if token == 0 || project != currentProject {
                currentProject = project
                token = memory.state.mount(project)
                lastSize = nil
                lastOffset = scroll.map { offset(in: $0) } ?? 0
            }
            self.ready = ready
            if ready && !wasReady, memory.state.pendingOffset == nil, let scroll {
                // If the user moved while hydration was pending, keep their
                // position as the next stored value, not the old target.
                memory.state.record(token, offset: offset(in: scroll))
            }
            attachLater()
            scheduleRestore()
        }

        private func attachLater() {
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard let scroll = enclosingScrollView, scroll.window != nil else { return }
            guard self.scroll !== scroll else { scheduleRestore(); return }
            removeObservers()
            self.scroll = scroll
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.boundsChanged() }
            })
            if let document = scroll.documentView {
                document.postsFrameChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: document, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.scheduleRestore() }
                })
            }
            observers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.cancelForInput() }
            })
            inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .leftMouseDown, .leftMouseDragged]) { [weak self] event in
                guard let self, let scroll = self.scroll, event.window === scroll.window,
                      self.memory.state.generation == self.token, self.memory.state.pendingOffset != nil else { return event }
                if event.type == .keyDown || scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
                    self.cancelForInput()
                }
                return event
            }
            lastOffset = offset(in: scroll)
            scheduleRestore()
        }

        private func boundsChanged() {
            guard let scroll, memory.state.generation == token else { return }
            let value = offset(in: scroll)
            if !applying, memory.state.pendingOffset != nil, abs(value - lastOffset) > 1 {
                // Includes accessibility scroll actions that may not send an
                // NSEvent. When uncertain, never override the new position.
                memory.state.cancel(token)
            }
            lastOffset = value
            if ready && !applying { memory.state.record(token, offset: value) }
            scheduleRestore()
        }

        private func cancelForInput() {
            memory.state.cancel(token)
        }

        private func scheduleRestore() {
            guard !scheduled, ready, memory.state.generation == token,
                  memory.state.pendingOffset != nil, scroll != nil else { return }
            scheduled = true
            let expected = token
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                guard self.token == expected, self.memory.state.generation == expected else {
                    self.scheduleRestore()
                    return
                }
                guard self.ready, let scroll = self.scroll, let document = scroll.documentView else { return }
                scroll.layoutSubtreeIfNeeded()
                document.layoutSubtreeIfNeeded()
                let size = NSSize(width: document.frame.width, height: document.frame.height)
                guard size.width > 0, size.height > 0 else { return }
                guard self.lastSize == size else {
                    self.lastSize = size
                    self.scheduleRestore()
                    return
                }
                guard let target = self.memory.state.target(expected, ready: self.ready,
                    documentHeight: Double(size.height), viewportHeight: Double(scroll.contentView.bounds.height)) else { return }
                self.applying = true
                let y = document.isFlipped ? target : max(0, Double(size.height - scroll.contentView.bounds.height) - target)
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: CGFloat(y)))
                scroll.reflectScrolledClipView(scroll.contentView)
                self.lastOffset = self.offset(in: scroll)
                self.memory.state.finish(expected, at: self.lastOffset)
                self.applying = false
            }
        }

        private func offset(in scroll: NSScrollView) -> Double {
            let clip = scroll.contentView
            guard let document = scroll.documentView else { return 0 }
            if document.isFlipped { return max(0, Double(clip.bounds.origin.y)) }
            return max(0, Double(document.frame.height - clip.bounds.height - clip.bounds.origin.y))
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            if let inputMonitor { NSEvent.removeMonitor(inputMonitor); self.inputMonitor = nil }
            scroll = nil
        }

        func detach() {
            removeObservers()
            memory.state.unmount(token)
        }
    }
}
