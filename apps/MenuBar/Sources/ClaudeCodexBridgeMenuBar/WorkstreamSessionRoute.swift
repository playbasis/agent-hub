import BridgeCore
import Foundation
import Combine

/// Captures the exact scope a user saw when initiating a workstream action.
/// Parents compare it to their live state immediately before navigation.
struct WorkstreamNavigationContext: Equatable {
    let profile: ProjectProfile
    let snapshotAt: Date
    let snapshotRevision: UInt64
    let from: Date?
    let to: Date
}

/// A result can navigate only while its specific user request is still
/// current. Cancellation is advisory for the reader, so the generation check
/// also rejects a late result from a non-cooperative task.
@MainActor
final class RelatedEvidenceGate: ObservableObject {
    private var generation = UUID()
    private var task: Task<Void, Never>?

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
    }

    func begin(check: @escaping @Sendable () async -> ProjectWorkstreamAccounting.AliasEvidence,
               completion: @escaping @MainActor (ProjectWorkstreamAccounting.AliasEvidence) -> Void) {
        cancel()
        let ticket = generation
        task = Task { @MainActor [weak self] in
            let evidence = await check()
            guard !Task.isCancelled, let self, self.generation == ticket else { return }
            self.task = nil
            completion(evidence)
        }
    }
}

/// A reversible session-only Activity view, independent of the user's saved
/// project, provider, search and period filters.
struct WorkstreamSessionRoute: Equatable {
    private(set) var sessionID: String?
    private(set) var originProject: String?

    mutating func open(sessionID: String, project: String) {
        self.sessionID = sessionID
        originProject = project
    }

    /// The inspector can follow a parent or child. Keep the temporary
    /// accounting scope on the same exact session that it displays.
    mutating func retarget(sessionID: String) {
        guard self.sessionID != nil else { return }
        self.sessionID = sessionID
    }

    func activeSession(page: BridgePage, project: String) -> String? {
        guard page == .now, project == originProject else { return nil }
        return sessionID
    }

    /// Keep the override across Back and Forward between the overview and the
    /// inspector. A different page, project, or explicit navigation clears it.
    mutating func transition(page: BridgePage, project: String) {
        if project != originProject || (page != .now && page != .projectOverview) { clear() }
    }

    mutating func clear() { sessionID = nil; originProject = nil }
}
