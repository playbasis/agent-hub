import AppKit
import BridgeCore
import SwiftUI

/// Explicit, local checks only. Select the decision and document range before
/// inspecting. Keep a single page of navigation hints in memory.
struct ProjectMemoryDocumentSection: View {
    typealias Inspection = ProjectMemoryDocumentInspection
    let profile: ProjectProfile
    let isCurrent: @MainActor (ProjectProfile) -> Bool
    @State private var expanded = false
    @State private var selected: String?
    @State private var page: (profile: ProjectProfile, choice: Choice, reading: Inspection.Reading)?
    @State private var busy = false
    @State private var notice: String?
    @State private var generation = UUID()
    private static let reads = ProjectMemoryReadPool(capacity: 1)

    struct Choice: Identifiable, Equatable, Sendable {
        let title: String
        let approval: Inspection.Approval
        var id: String { approval.id }
        var decision: String { approval.decisionKey }
    }
    static func choices(_ profile: ProjectProfile) -> [Choice] {
        (profile.memoryDecisions ?? []).flatMap { row in
            guard let key = row.decisionKey else { return [Choice]() }
            return Inspection.approvals(for: key, profile: profile).map { Choice(title: row.title, approval: $0) }
        }
    }
    private var choices: [Choice] { Self.choices(profile) }
    private var choice: Choice? { choices.first { $0.id == selected } ?? choices.first }

    var body: some View {
        DisclosureGroup("Document wording", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                note("Local line locations and wording hints, not proof of a decision. Nothing is indexed or sent.")
                Picker("Decision and source", selection: Binding(get: { choice?.id ?? "" }, set: { selected = $0 })) {
                    ForEach(choices) { item in Text("\(item.title) · \(item.approval.displayName)").tag(item.id) }
                }
                .accessibilityIdentifier("bridge.project.memory.documents.source")
                if let choice {
                    let current = page?.profile == profile && page?.choice == choice ? page?.reading : nil
                    let lines = choice.approval.firstLine == choice.approval.lastLine ?
                        "Approved line \(choice.approval.firstLine)" :
                        "Approved lines \(choice.approval.firstLine)–\(choice.approval.lastLine)"
                    note(lines)
                    if let current { reading(current) }
                    Button(busy ? "Checking approved source…" : (current?.cursor == nil ? "Inspect approved lines" : "Read next lines")) {
                        Task { @MainActor in await inspect(choice, after: current?.cursor) }
                    }
                    .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                    .disabled(busy)
                    .accessibilityIdentifier("bridge.project.memory.documents.inspect")
                    if current?.firstInspectedLine != nil {
                        Button(ProjectOverviewFileAction.wording(live: "Reveal checked document", replay: "Open checked historical document")) { Task { @MainActor in await reveal(choice) } }
                            .buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(busy)
                    }
                }
                if let notice { note(notice) }
            }
        }
        .font(BridgeFont.caption)
        .disclosureGroupStyle(BridgeSectionDisclosureStyle())
        .onChange(of: choice) { _ in clear() }
        .onChange(of: profile) { _ in clear() }
        .onChange(of: expanded) { if !$0 { clear() } }
        .onDisappear { clear() }
        .accessibilityIdentifier("bridge.project.memory.documents")
    }

    private func clear() { generation = UUID(); busy = false; page = nil; notice = nil }

    private func reading(_ report: Inspection.Reading) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let first = report.firstInspectedLine, let last = report.lastInspectedLine {
                note(first == last ? "Checked line \(first)" : "Checked lines \(first)–\(last)")
                if report.mentions.isEmpty { note("No wording hints in these lines.") }
                ForEach(report.mentions) { item in
                    let role = item.reportedSpeaker.map(Self.speakerName) ?? "Speaker not recorded"
                    note("Line \(item.line) · \(Self.hintName(item.hint)) · \(role)")
                }
            } else {
                note(Self.status(report.state))
            }
        }
    }
    private func note(_ text: String) -> some View {
        Text(text).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @MainActor private func inspect(_ choice: Choice, after: Inspection.Cursor?) async {
        guard !busy, self.choice == choice, isCurrent(profile) else { return }
        let captured = profile, ticket = generation
        busy = true; notice = nil
        let result = await Self.reads.perform { () -> Inspection.Reading? in
            guard ProjectMemoryContextPreview.profileIsCurrent(captured) else { return nil }
            let report = Inspection.inspect(profile: captured, decisionKey: choice.decision, approvalID: choice.id, after: after)
            return ProjectMemoryContextPreview.profileIsCurrent(captured) ? report : nil
        }
        guard generation == ticket, !Task.isCancelled, isCurrent(captured), self.choice == choice else { return }
        busy = false
        switch result {
        case .success(let report?): page = (captured, choice, report)
        case .success(nil): page = nil; notice = "The project profile changed. Refresh the project before inspecting."
        case .incomplete: notice = "The local document check did not finish. Try again."
        }
    }

    @MainActor private func reveal(_ choice: Choice) async {
        guard !busy, page?.profile == profile, page?.choice == choice, page?.reading.firstInspectedLine != nil,
              self.choice == choice, isCurrent(profile) else { return }
        let captured = profile, ticket = generation
        busy = true; notice = nil
        let result = await Self.reads.perform { () -> String? in
            guard ProjectMemoryContextPreview.profileIsCurrent(captured) else { return nil }
            let path = Inspection.revealPath(profile: captured, decisionKey: choice.decision, approval: choice.approval)
            return ProjectMemoryContextPreview.profileIsCurrent(captured) ? path : nil
        }
        guard generation == ticket, !Task.isCancelled, isCurrent(captured), self.choice == choice else { return }
        busy = false
        guard case let .success(path?) = result else {
            notice = "The approved source could not be rechecked."; return
        }
        ProjectOverviewFileAction.reveal(path)
    }

    static func hintName(_ hint: Inspection.Hint) -> String {
        switch hint {
        case .proposal: return "Proposal wording"
        case .observation: return "Observation wording"
        case .decisionLanguage: return "Decision wording"
        case .quotation: return "Quotation"
        case .unclassified: return "Unclassified"
        }
    }
    private static func speakerName(_ speaker: Inspection.ReportedSpeaker) -> String {
        switch speaker {
        case .author: return "Reported author"
        case .operatorNote: return "Reported operator"
        case .reviewer: return "Reported reviewer"
        case .assistant: return "Reported assistant"
        }
    }
    static func status(_ state: Inspection.State) -> String {
        switch state {
        case .allRead, .moreToRead: return "Approved lines checked."
        case .unauthorized: return "The decision or document approval no longer matches."
        case .unavailable: return "The pinned document changed or could not be read."
        case .outsideDocument: return "The configured line range isn’t in this document."
        }
    }
}
