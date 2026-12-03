import AppKit
import BridgeCore
import SwiftUI

enum ProjectMemoryDeploymentEvidencePreview {
    static func isRequested(_ env: [String: String]) -> Bool {
        OverviewEvidencePreview.isIsolatedSnapshot(env) &&
        env["BRIDGE_REPORTS_SECTION"] == "Project Overview" &&
        env["BRIDGE_PROJECT_PARTNER_RECEIPT_PREVIEW"] != "1" &&
        env["BRIDGE_PROJECT_DEPLOYMENT_RECEIPT_PREVIEW"] == "1"
    }
}

/// A focused, redacted receipt preview. Nothing contacts a live server or
/// opens another app until the operator explicitly asks to reveal the file.
@MainActor struct ProjectMemoryDeploymentEvidenceButton: View {
    typealias Evidence = ProjectMemoryDeploymentEvidence
    let profile: ProjectProfile
    let displayed: [ProjectProfile.Release]
    let isCurrent: @MainActor (ProjectProfile, [ProjectProfile.Release]) -> Bool
    @State private var preview: Preview?
    @State private var pending: UUID?
    @State private var error: String?
    @State private var didRunPreview = false
    private static let reads = ProjectMemoryReadPool(capacity: 1)

    private struct Preview: Identifiable {
        let id = UUID()
        let receipt: Evidence.Receipt
    }

    var body: some View {
        if let request = Evidence.request(profile: profile, displayed: displayed) {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    Task { await show(request) }
                } label: {
                    Label("Database evidence", systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(pending != nil)
                .accessibilityIdentifier("bridge.project.overview.database-evidence")
                .accessibilityHint("Opens the dated production receipt for this recorded build. No live service is checked.")
                if let error, preview == nil { note(error) }
            }
            .sheet(item: $preview) { data in
                sheet(data)
            }
            .task {
                let env = ProcessInfo.processInfo.environment
                guard !didRunPreview, ProjectMemoryDeploymentEvidencePreview.isRequested(env) else { return }
                didRunPreview = true
                await show(request)
            }
            .onChange(of: profile) { _ in reset() }
            .onChange(of: displayed) { _ in reset() }
            .onDisappear { reset() }
        }
    }

    private func sheet(_ data: Preview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recorded database authority").font(BridgeFont.heading).accessibilityAddTraits(.isHeader)
            note("Production deployment · \(ProjectMemoryAssumptionsSection.timestamp(data.receipt.recordedAt, zone: profile.zone))")
            Text(data.receipt.authority).font(BridgeFont.bodyMedium)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if data.receipt.moveWasDeferred {
                Label("Database move deferred in this receipt", systemImage: "pause.circle")
                    .font(BridgeFont.captionMedium)
            }
            Divider()
            note("Revision \(data.receipt.revision)").textSelection(.enabled)
            note("Learned \(ProjectMemoryAssumptionsSection.timestamp(data.receipt.learnedAt, zone: profile.zone))")
            note("This was the recorded location at deployment. It is not a live database check or permission to release.")
            if let error { note(error).foregroundStyle(BridgeTheme.warning) }
            HStack {
                Button(ProjectOverviewFileAction.wording(live: "Reveal receipt in Finder", replay: "Open checked historical receipt")) { Task { await reveal(data) } }
                    .disabled(pending != nil || error != nil)
                Spacer()
                Button("Done") { pending = nil; error = nil; preview = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .accessibilityIdentifier("bridge.project.overview.database-receipt")
    }

    private func note(_ value: String) -> some View {
        Text(value).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func show(_ request: Evidence.Request) async {
        guard pending == nil, isCurrent(profile, displayed) else { return }
        let ticket = UUID(), expected = profile, releases = displayed
        pending = ticket; error = nil
        let result = await Self.reads.perform { () -> Evidence.Receipt? in
            guard ProjectMemoryContextPreview.profileIsCurrent(expected) else { return nil }
            let receipt = Evidence.inspect(request, profile: expected, displayed: releases, knownAt: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected) ? receipt : nil
        }
        guard pending == ticket else { return }
        pending = nil
        guard !Task.isCancelled, isCurrent(expected, releases) else { return }
        guard case .success(let receipt?) = result else {
            error = "The approved receipt could not be matched to this recorded deployment."
            return
        }
        preview = .init(receipt: receipt)
    }

    private func reveal(_ data: Preview) async {
        guard pending == nil, preview?.id == data.id, isCurrent(profile, displayed) else { return }
        let ticket = UUID(), expected = profile, releases = displayed
        pending = ticket; error = nil
        let result = await Self.reads.perform { () -> String? in
            guard ProjectMemoryContextPreview.profileIsCurrent(expected) else { return nil }
            let path = Evidence.revealPath(data.receipt, profile: expected, displayed: releases, knownAt: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected) ? path : nil
        }
        guard pending == ticket else { return }
        pending = nil
        guard !Task.isCancelled, preview?.id == data.id, isCurrent(expected, releases) else { return }
        guard case .success(let path?) = result else { error = "The receipt changed or is no longer available."; return }
        ProjectOverviewFileAction.reveal(path)
    }

    private func reset() { pending = nil; preview = nil; error = nil }
}
