import BridgeCore
import Foundation
import SwiftUI

/// Keeps a `LiveTail` running only while someone can see its result.
///
/// It follows the session files of the work the Sessions page lists as working
/// or quiet, about every two seconds, and publishes an immutable snapshot. It
/// never starts a provider, never calls a model, and stops (and forgets what it
/// held) the moment the view is hidden or nothing is being followed.
@MainActor
final class LiveTraceController: ObservableObject {
    enum Mode: Equatable {
        /// Not following anything: the view is hidden or nothing is active.
        case idle
        /// Following provider files; lanes update about every two seconds.
        case live
        /// The files can't be reached from here (another process owns the
        /// runtime) or live following is switched off. Lanes fall back to the
        /// once-a-minute snapshot and say so.
        case snapshotOnly
    }

    /// Published only when something a reader can see has changed. A poll that
    /// finds nothing new would otherwise re-render the whole page every cycle.
    @Published private(set) var snapshot = LiveTailSnapshot()
    @Published private(set) var mode = Mode.idle
    /// When each session file was last looked at. Deliberately not published:
    /// lanes read it on their own once-a-second redraw, so "checked 2s ago"
    /// stays true without waking anything else.
    private(set) var checkedAt: [String: Date] = [:]

    /// Maps session IDs to their files; nil means they can't be reached here.
    typealias SourceProvider = @MainActor ([String]) async -> [LiveTailSource]?

    private let tail: LiveTail
    private let sources: SourceProvider
    private let enabled: Bool
    private let interval: Duration
    private let slowInterval: Duration
    private var task: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var followed: [String] = []
    private var slow = false
    private var generation = 0

    init(tail: LiveTail = LiveTail(), enabled: Bool = LiveTraceController.liveFollowingAllowed,
         interval: Duration = .seconds(2), slowInterval: Duration = .seconds(5),
         sources: @escaping SourceProvider) {
        self.tail = tail; self.enabled = enabled; self.interval = interval
        self.slowInterval = slowInterval; self.sources = sources
    }

    /// Previews, screenshots and the acceptance runner must never read the
    /// user's real provider files; they own their own datasets. The one
    /// exception is an explicit invented-data directory (see `fixtureDirectory`).
    nonisolated static var liveFollowingAllowed: Bool {
        if fixtureDirectory != nil { return true }
        return !AcceptanceProbe.isActive && ProcessInfo.processInfo.environment["BRIDGE_UI_PREVIEW"] != "1"
    }

    /// A directory of invented session files for screenshots and previews.
    /// Honoured only in preview mode, and only as an absolute path.
    nonisolated static var fixtureDirectory: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["BRIDGE_UI_PREVIEW"] == "1", let path = environment["BRIDGE_LIVE_TRACE_FIXTURE"],
              path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Fixture file for a session: `<dir>/<id with ":" as "_">.jsonl`. A file
    /// that doesn't exist is how a fixture shows a session that can't be read.
    nonisolated static func fixtureSources(_ ids: [String], in directory: URL) -> [LiveTailSource] {
        ids.compactMap { id in
            let provider: AgentName = id.hasPrefix("claude:") ? .claude : id.hasPrefix("codex:") ? .codex : .none
            guard provider != .none else { return nil }
            let name = id.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
            return LiveTailSource(sessionID: id, provider: provider, url: directory.appendingPathComponent(name + ".jsonl"))
        }
    }

    /// Idempotent. Call whenever the visible set or visibility changes.
    /// - Parameter sessionIDs: newest and most important first; the tail keeps
    ///   at most its own limit.
    func update(sessionIDs: [String], visible: Bool, reduceMotion: Bool) {
        slow = reduceMotion
        guard visible, !sessionIDs.isEmpty else { stop(); return }
        guard enabled else { mode = .snapshotOnly; return }
        if task != nil, followed == sessionIDs { return }
        followed = sessionIDs
        restartLoop()
    }

    func stop() {
        generation &+= 1
        task?.cancel(); task = nil
        followed = []
        if mode != .idle { mode = .idle }
        if !snapshot.lanes.isEmpty { snapshot = LiveTailSnapshot() }
        checkedAt = [:]
        let tail = tail
        let previous = resetTask
        resetTask = Task {
            await previous?.value
            await tail.reset()
        }
    }

    private func restartLoop() {
        generation &+= 1
        let mine = generation
        task?.cancel()
        task = Task { [weak self] in
            // A reset requested by a previous hide must finish before the new
            // generation follows files, or it can erase freshly read events.
            await self?.resetTask?.value
            while !Task.isCancelled {
                guard let self, self.generation == mine else { return }
                guard await self.pollOnce(generation: mine) else { return }
                try? await Task.sleep(for: self.slow ? self.slowInterval : self.interval)
            }
        }
    }

    /// Returns false only when this generation is no longer current. A
    /// temporarily unavailable runtime may recover without changing the set
    /// of followed sessions, so keep retrying at the normal bounded interval.
    private func pollOnce(generation mine: Int) async -> Bool {
        let ids = followed
        // A runtime can be reachable before its first collection has mapped
        // any files. An empty list is not evidence of a live trace.
        guard let list = await sources(ids), !list.isEmpty else {
            guard generation == mine else { return false }
            mode = .snapshotOnly
            if !snapshot.lanes.isEmpty { snapshot = LiveTailSnapshot() }
            checkedAt = [:]
            return !Task.isCancelled
        }
        // Source resolution suspends. The view may have been hidden or a new
        // generation started while it was away; don't enqueue a stale poll
        // after stop() has already reset the tail.
        guard generation == mine, !Task.isCancelled else { return false }
        let result = await tail.poll(sources: list, now: Date())
        guard generation == mine, !Task.isCancelled else { return false }
        checkedAt = Dictionary(result.lanes.compactMap { lane in lane.lastCheckedAt.map { (lane.sessionID, $0) } }, uniquingKeysWith: { first, _ in first })
        // Reduced motion draws a still lane, so it redraws only when published.
        if slow || !result.sameContent(as: snapshot) { snapshot = result }
        if mode != .live { mode = .live }
        return true
    }
}
