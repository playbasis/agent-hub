import AppKit
import BridgeCore
import SwiftUI

enum ProjectMemoryPartnerFeedEvidencePreview {
    static func isRequested(_ env: [String: String]) -> Bool {
        OverviewEvidencePreview.isIsolatedSnapshot(env) &&
        env["BRIDGE_REPORTS_SECTION"] == "Project Overview" &&
        env["BRIDGE_PROJECT_DEPLOYMENT_RECEIPT_PREVIEW"] != "1" &&
        env["BRIDGE_PROJECT_PARTNER_RECEIPT_PREVIEW"] == "1"
    }
}

/// An explicit receipt read and a separately revalidated Finder action.
/// The read result cannot advance the partner decision or mutate either feed.
@MainActor struct ProjectMemoryPartnerFeedEvidenceButton: View {
    typealias Evidence = ProjectMemoryPartnerFeedEvidence
    let key: ProjectMemoryReadbackKey
    let decisionKey: String
    // This evidence is tied to the project profile and Overview, not to the
    // independently refreshing telemetry snapshot.
    let isCurrent: @MainActor (ProjectProfile, Date) -> Bool
    @State private var preview: Preview?
    @State private var pending: UUID?
    @State private var error: String?
    @State private var didRunPreview = false
    private static let reads = ProjectMemoryReadPool(capacity: 1)

    private struct Preview: Identifiable {
        let id = UUID()
        let value: Evidence.Receipt
    }

    var body: some View {
        if let request = Evidence.request(profile: key.profile, decisionKey: decisionKey) {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    Task { await show(request) }
                } label: {
                    Label("View feed receipt", systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(pending != nil)
                .accessibilityIdentifier("bridge.project.memory.partner-feed-receipt")
                .accessibilityHint("Opens the saved production feed observation. Does not query either endpoint or the importer.")
                if let error, preview == nil { note(error) }
            }
            .sheet(item: $preview) { item in sheet(item) }
            .task(id: key.overviewRevision) {
                guard !didRunPreview,
                      ProjectMemoryPartnerFeedEvidencePreview.isRequested(ProcessInfo.processInfo.environment) else { return }
                // The isolated snapshot first builds from the saved profile,
                // then refreshes its local worktree readings. Let that second
                // revision settle instead of pinning the initial view task.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await show(request)
                if preview != nil { didRunPreview = true }
            }
            .onChange(of: key.profile) { _ in reset() }
            .onChange(of: decisionKey) { _ in reset() }
            .onDisappear { reset() }
        }
    }

    private func sheet(_ item: Preview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Saved partner feed receipt").font(BridgeFont.heading).accessibilityAddTraits(.isHeader)
            note("Production · Observed \(ProjectMemoryAssumptionsSection.timestamp(item.value.observedAt, zone: key.profile.zone))")
            Text("\(item.value.reportedTargets) exact revisions reported in both feed views")
                .font(BridgeFont.bodyMedium).fixedSize(horizontal: false, vertical: true)
            note("The retained readback reports successful GETs for the pending and catalog feeds with the same target revisions. The Hub did not independently fetch either feed.")
            Divider()
            Label("Import count is not established by this receipt", systemImage: "questionmark.circle")
                .font(BridgeFont.captionMedium)
            note("To establish an import, look for a separate acknowledgement from the authorized importer for each exact revision.")
            if let error { note(error).foregroundStyle(BridgeTheme.warning) }
            HStack {
                Button(ProjectOverviewFileAction.wording(live: "Reveal receipt in Finder", replay: "Open checked historical receipt")) { Task { await reveal(item) } }
                    .disabled(pending != nil || error != nil)
                Spacer()
                Button("Done") { reset() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .accessibilityIdentifier("bridge.project.memory.partner-receipt-sheet")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func show(_ request: Evidence.Request) async {
        let expected = key, ticket = UUID()
        guard pending == nil, isCurrent(expected.profile, expected.overviewRevision) else { return }
        pending = ticket; error = nil
        let result = await Self.reads.perform { () -> Evidence.Receipt? in
            guard ProjectMemoryContextPreview.profileIsCurrent(expected.profile) else { return nil }
            let receipt = Evidence.inspect(request, profile: expected.profile, asOf: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected.profile) ? receipt : nil
        }
        guard pending == ticket else { return }
        pending = nil
        guard !Task.isCancelled, isCurrent(expected.profile, expected.overviewRevision) else { return }
        guard case .success(let value?) = result else {
            error = "The approved feed receipt changed, is missing, or did not match this decision."
            return
        }
        preview = .init(value: value)
    }

    private func reveal(_ item: Preview) async {
        let expected = key, ticket = UUID()
        guard isCurrent(expected.profile, expected.overviewRevision), pending == nil, preview?.id == item.id else { return }
        pending = ticket; error = nil
        let result = await Self.reads.perform { () -> String? in
            guard ProjectMemoryContextPreview.profileIsCurrent(expected.profile) else { return nil }
            let path = Evidence.revealPath(item.value, profile: expected.profile, asOf: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected.profile) ? path : nil
        }
        guard pending == ticket else { return }
        pending = nil
        guard !Task.isCancelled, isCurrent(expected.profile, expected.overviewRevision), preview?.id == item.id else { return }
        guard case .success(let path?) = result else { error = "The feed receipt changed or is no longer available."; return }
        ProjectOverviewFileAction.reveal(path)
    }

    private func reset() { pending = nil; preview = nil; error = nil }
}
