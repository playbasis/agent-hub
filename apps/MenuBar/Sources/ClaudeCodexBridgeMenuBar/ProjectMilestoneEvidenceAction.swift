import BridgeCore
import SwiftUI

/// Verifies the pinned relationship on demand before resolving any route.
struct ProjectMilestoneEvidenceAction: View {
    let reference: ProjectMilestoneEvidence.Reference
    let scope: WorkstreamNavigationContext
    let sessions: [ActivitySession]
    let open: @MainActor (ProjectMilestoneEvidence.Finding, WorkstreamNavigationContext) -> Bool
    @State private var reading = false
    @State private var note: String?
    @State private var related = false
    @State private var generation = UUID()

    private static let reads = ProjectMemoryReadPool(capacity: 1)
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(reading ? "Checking work link…" : "Inspect linked work") {
                Task { @MainActor in await inspect() }
            }
            .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
            .disabled(reading)
            .accessibilityIdentifier("bridge.project.milestone-work." + reference.id)
            if let note {
                Text(note).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if related {
                Button("Open related session") {
                    Task { @MainActor in await inspect(openRelated: true) }
                }.buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(reading)
            }
        }
        .onChange(of: scope) { _ in invalidate() }
        .onDisappear { invalidate() }
    }

    private func invalidate() { generation = UUID(); reading = false; note = nil; related = false }

    @MainActor private func inspect(openRelated: Bool = false) async {
        guard !reading else { return }
        let ticket = generation
        reading = true; note = nil; related = false
        let result = await Self.reads.perform {
            let key = ProjectProfileStore.canonical(scope.profile.project)
            let profiles = ProjectProfileStore.load()
            guard let saved = profiles.profiles[key], saved == scope.profile else { return ProjectMilestoneEvidence.Finding.unavailable }
            return ProjectMilestoneEvidence.assess(reference, profile: saved, sessions: sessions)
        }
        guard generation == ticket, !Task.isCancelled else { return }
        reading = false
        guard case let .success(finding) = result else {
            note = "The local link check did not finish. Try again."; return
        }
        switch finding {
        case .unavailable: note = "The approved work link or milestone source changed or could not be read."
        case .notInSavedSnapshot: note = "The named session isn’t in this saved snapshot."
        case .turnNotInSavedSnapshot: note = "The named turn isn’t in this saved snapshot. No other turn was substituted."
        case .ambiguous: note = "The saved session or turn identity is ambiguous. No work was linked."
        case .relatedSession:
            if openRelated {
                note = open(finding, scope) ? nil : "The selected snapshot changed. Check the work link again."
            } else {
                note = "Related session only. No exact turn or artifact was established."
                related = true
            }
        case .recordedTurn:
            if !open(finding, scope) { note = "The selected snapshot changed. Check the work link again." }
        }
    }
}
