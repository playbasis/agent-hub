import AppKit
import BridgeCore
import SwiftUI

/// One targeted read for the promotion check, not a scan of worktrees or the
/// other decisions. Ordinary activity refreshes do not restart the read.
@MainActor struct ProjectMemoryPromotionBaselineSection: View {
    typealias Baseline = ProjectMemoryPromotionBaseline
    let profile: ProjectProfile
    let decisionKey: String
    let overviewRevision: Date
    let isCurrent: @MainActor (ProjectProfile, Date) -> Bool

    @State private var saved: (key: ReadKey, state: Baseline.State)?
    @State private var generation = UUID()
    @State private var revealing = false
    private static let reads = ProjectMemoryReadPool(capacity: 1)

    private struct ReadKey: Equatable, Sendable {
        let profile: ProjectProfile
        let decisionKey: String
        let revision: Date
    }
    private var key: ReadKey { .init(profile: profile, decisionKey: decisionKey, revision: overviewRevision) }

    var body: some View {
        if Baseline.applies(profile: profile, decisionKey: decisionKey) {
            VStack(alignment: .leading, spacing: 4) {
                if let saved, saved.key.profile == profile, saved.key.decisionKey == decisionKey {
                    content(saved.state, stale: saved.key != key)
                }
            }
            .task(id: key) { await refresh() }
            .onDisappear { generation = UUID(); revealing = false; saved = nil }
        }
    }

    @ViewBuilder private func content(_ state: Baseline.State, stale: Bool) -> some View {
        switch state {
        case .notRecorded:
            EmptyView()
        case .unavailable:
            note("Saved schema baseline is unavailable; current compatibility is unknown.")
        case .ambiguous:
            note("The saved schema baselines disagree or cannot be distinguished. Verify the exact candidate and production manifests.")
        case .unverifiedSource:
            note("The saved schema source changed or could not be matched. Current compatibility is unknown.")
        case .observed(let record):
            VStack(alignment: .leading, spacing: 4) {
                Label("Saved schema baseline · \(record.effectiveDay)", systemImage: "clock.arrow.circlepath")
                    .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textPrimary)
                note(record.comparison)
                note(stale ? "Previous read · rechecking the saved source" : "Promotion only · not a live compatibility check")
                Button {
                    Task { await reveal(record) }
                } label: {
                    Label(ProjectOverviewFileAction.wording(live: "Reveal baseline source in Finder", replay: "Open checked historical baseline"), systemImage: "folder")
                }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(stale || revealing)
                .accessibilityHint("Checks the same saved baseline against its approved fingerprint. It does not query production.")
                DisclosureGroup("Saved evidence details") {
                    note("Scope: " + record.scope)
                    note("Learned " + ProjectMemoryAssumptionsSection.timestamp(record.learnedAt, zone: profile.zone))
                    if !record.recheck.isEmpty { note("Recheck: " + record.recheck) }
                }.font(BridgeFont.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("bridge.project.memory.promotion-baseline")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func refresh() async {
        let expected = key, ticket = UUID()
        guard !Task.isCancelled, isCurrent(expected.profile, expected.revision) else { return }
        generation = ticket; revealing = false
        let result = await Self.reads.perform {
            guard ProjectMemoryContextPreview.profileIsCurrent(expected.profile) else { return Baseline.State.unavailable }
            let state = Baseline.read(profile: expected.profile, decisionKey: expected.decisionKey, knownAt: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected.profile) ? state : .unavailable
        }
        guard !Task.isCancelled, generation == ticket, isCurrent(expected.profile, expected.revision) else { return }
        switch result {
        case .success(let state): saved = (expected, state)
        case .incomplete: saved = (expected, .unavailable)
        }
    }

    private func reveal(_ record: Baseline.Observation) async {
        let expected = key, ticket = generation
        guard saved?.key == expected, saved?.state == .observed(record), !revealing,
              isCurrent(expected.profile, expected.revision) else { return }
        revealing = true
        let result = await Self.reads.perform { () -> String? in
            guard ProjectMemoryContextPreview.profileIsCurrent(expected.profile) else { return nil }
            let path = Baseline.revealPath(record, profile: expected.profile, decisionKey: expected.decisionKey, knownAt: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected.profile) ? path : nil
        }
        guard generation == ticket else { return }
        revealing = false
        guard !Task.isCancelled, saved?.key == expected, saved?.state == .observed(record),
              isCurrent(expected.profile, expected.revision) else { return }
        guard case .success(let path?) = result else { saved = (expected, .unverifiedSource); return }
        ProjectOverviewFileAction.reveal(path)
    }
}
