import BridgeCore
import SwiftUI

/// Uses the local decision route, not the provider session navigator.
@MainActor struct ProjectMemoryMilestoneDecisionAction: View {
    typealias Link = ProjectMemoryMilestoneDecisionLink
    let target: Link.Target
    let profile: ProjectProfile
    let revision: Date
    let open: @MainActor (Link.Target, ProjectProfile, Date) -> Bool
    @State private var pending: UUID?
    @State private var note: String?
    private static let reads = ProjectMemoryReadPool(capacity: 1)

    private struct Snapshot: Equatable, Sendable {
        let profile: ProjectProfile
        let revision: Date
        let target: Link.Target
    }
    private var snapshot: Snapshot { .init(profile: profile, revision: revision, target: target) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                Task { await inspect() }
            } label: {
                Label(pending == nil ? "Open decision evidence" : "Checking the decision link…", systemImage: "checklist")
            }
            .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
            .disabled(pending != nil)
            .accessibilityIdentifier("bridge.project.milestone-decision." + target.decisionKey)
            .accessibilityHint("Checks the shared plan source before opening the decision. No agent run is attributed.")
            if let note {
                Text(note).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: snapshot) { _ in invalidate() }
        .onDisappear { invalidate() }
    }

    private func invalidate() { pending = nil; note = nil }

    private func inspect() async {
        guard pending == nil else { return }
        let ticket = UUID(), expected = snapshot
        pending = ticket; note = nil
        let result = await Self.reads.perform {
            ProjectMemoryContextPreview.profileIsCurrent(expected.profile) &&
            Link.isVerified(expected.target, in: expected.profile) &&
            ProjectMemoryContextPreview.profileIsCurrent(expected.profile)
        }
        guard pending == ticket, !Task.isCancelled else { return }
        pending = nil
        switch result {
        case .incomplete:
            note = "The decision link check did not finish. Try again."
        case .success(false):
            note = "The approved plan or its exact line changed or could not be read."
        case .success(true):
            if !open(expected.target, expected.profile, expected.revision) {
                note = "The selected Overview changed. Open the decision from the current milestone."
            }
        }
    }
}
