import AppKit
import BridgeCore
import SwiftUI

/// Reviewed changes are a read-only explanation alongside the curated checks.
/// They neither set decision status nor enter copied model context.
struct ProjectMemoryReviewedChangesSection: View {
    typealias Changes = ProjectMemoryReviewedChanges
    let key: ProjectMemoryReadbackKey
    let isCurrent: @MainActor (ProjectMemoryReadbackKey) -> Bool
    @State private var result: (key: ProjectMemoryReadbackKey, snapshot: Snapshot)?
    @State private var checking = true
    @State private var error: String?
    @State private var selection = UUID()
    @State private var refresh = UUID()
    @State private var revealing: UUID?
    // Existing source scans have their own pool and can fill all of its slots.
    private static let reads = ProjectMemoryReadPool(capacity: 1)

    private struct Row: Sendable, Identifiable {
        let reference: Changes.Reference
        let title: String
        let report: Changes.Report
        var id: String { reference.id }
    }
    private struct Snapshot: Sendable {
        let cutoff: Date
        let validAt: String
        let rows: [Row]
    }
    private struct Request: Equatable {
        let key: ProjectMemoryReadbackKey
        let refresh: UUID
    }
    private var request: Request { .init(key: key, refresh: refresh) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Reviewed decision changes", systemImage: "doc.text.magnifyingglass")
                .font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
            Text("Explains what changed and what to verify. It does not approve a decision.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let result, result.key.profile == key.profile {
                message(Self.cutoffLabel(result.snapshot.cutoff))
                if checking {
                    message("Rechecking · showing the previous review")
                } else if result.key != key || error != nil {
                    message("Showing the previous review; the current review may be unavailable.")
                }
                ForEach(result.snapshot.rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title).font(BridgeFont.bodyMedium)
                        if let summary = Self.summary(row.report) { message(summary) }
                        if let ledger = Self.ledgerSummary(row.report.resolutionLedger) { message(ledger) }
                        ForEach(row.report.issues.filter { !$0.isResolved }) { issue in
                            issueRow(issue, reference: row.reference, canReveal: result.key == key && !checking && error == nil && revealing == nil)
                        }
                        let resolved = row.report.issues.filter(\.isResolved)
                        if !resolved.isEmpty {
                            DisclosureGroup("Resolved at this cutoff (\(resolved.count))") {
                                ForEach(resolved) { issue in
                                    issueRow(issue, reference: row.reference, canReveal: result.key == key && !checking && error == nil && revealing == nil)
                                }
                            }.font(BridgeFont.caption)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).bridgeCard(padding: 12)
                }
            } else if checking {
                message("Checking approved change evidence…")
            }
            if let error { Text(error).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            Button("Recheck change evidence") {
                // Invalidate any queued reveal before SwiftUI schedules the read.
                selection = UUID(); revealing = nil; checking = true; refresh = UUID()
            }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(checking)
                .accessibilityIdentifier("bridge.project.memory.changes.refresh")
        }
        .task(id: request) {
            let expected = key, ticket = UUID()
            selection = ticket; revealing = nil; checking = true; error = nil
            let response = await Self.reads.perform { Self.rows(expected.profile) }
            guard !Task.isCancelled, selection == ticket, isCurrent(expected) else { return }
            checking = false
            switch response {
            case .incomplete(let failure): error = "Change review incomplete (\(ProjectMemoryReadbackCheck.reason(failure)))."
            case .success(nil): error = "The approved profile changed or its time zone is unavailable. Refresh the project."
            case .success(let snapshot?): result = (expected, snapshot)
            }
        }
        .onDisappear { selection = UUID(); revealing = nil }
        .accessibilityIdentifier("bridge.project.memory.changes")
    }

    private static func rows(_ profile: ProjectProfile) -> Snapshot? {
        func stillCurrent() -> Bool {
            let loaded = ProjectProfileStore.load()
            return loaded.profiles[ProjectProfileStore.canonical(profile.project)] == profile
        }
        guard stillCurrent(), let zone = profile.timeZone.flatMap(TimeZone.init(identifier:)) else { return nil }
        let cutoff = Date()
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        format.timeZone = zone
        let day = format.string(from: cutoff)
        let result = (profile.reviewedDecisionChanges ?? []).map { ref in
            let title = profile.memoryDecisions?.first(where: { $0.decisionKey == ref.decisionKey })?.title ?? ref.decisionKey
            return Row(reference: ref, title: title,
                       report: Changes.inspect(profile: profile, decisionKey: ref.id, validAt: day, knownAt: cutoff))
        }
        return stillCurrent() ? Snapshot(cutoff: cutoff, validAt: day, rows: result) : nil
    }

    private func issueRow(_ issue: Changes.Issue, reference: Changes.Reference, canReveal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.label(issue.kind)).font(BridgeFont.captionMedium)
                .foregroundStyle(issue.isResolved ? BridgeTheme.textSecondary : BridgeTheme.textPrimary)
            if !issue.isResolved { message("Next: \(issue.nextCheck)") }
            let history = issue.resolutionHistory.isEmpty ? issue.resolutions : issue.resolutionHistory
            DisclosureGroup(history.isEmpty ? "Inputs" : "Inputs and resolution history") {
                ForEach(issue.input) { citation in citationRow(citation, reference: reference, canReveal: canReveal) }
                if !history.isEmpty { Text("Resolution evidence").font(BridgeFont.captionMedium) }
                ForEach(history) { citation in citationRow(citation, reference: reference, canReveal: canReveal) }
            }.font(BridgeFont.caption)
        }.padding(.vertical, 4)
    }

    private func citationRow(_ citation: Changes.Citation, reference: Changes.Reference, canReveal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(citation.source.label) { Task { @MainActor in await reveal(citation, in: reference) } }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(!canReveal)
                .accessibilityHint(ProjectOverviewFileAction.wording(live: "Rechecks the approved file, then reveals it in Finder.", replay: "Opens the checked historical source."))
            let learned = ProjectSourceReviewSection.displayDate(citation.learnedAt, zone: key.profile.zone)
            let effective = citation.effective.until.map { "\(citation.effective.from) to \($0) (exclusive)" } ?? citation.effective.from
            let scope = citation.environment.map { "\($0) · " } ?? ""
            message("\(scope)Effective \(effective) · Learned \(learned)")
        }
    }
    @MainActor private func reveal(_ citation: Changes.Citation, in reference: Changes.Reference) async {
        let expected = key, ticket = selection, token = UUID()
        guard isCurrent(expected), let result, result.key == expected, !checking, error == nil, revealing == nil else { return }
        let cutoff = result.snapshot.cutoff, validAt = result.snapshot.validAt
        revealing = token
        defer { if revealing == token { revealing = nil } }
        let response = await Self.reads.perform {
            let profiles = ProjectProfileStore.load()
            guard let fresh = profiles.profiles[ProjectProfileStore.canonical(expected.profile.project)], fresh == expected.profile else { return false }
            return Changes.mayReveal(citation, reference: reference, in: fresh, validAt: validAt, knownAt: cutoff)
        }
        guard !Task.isCancelled, isCurrent(expected), self.result?.key == expected, selection == ticket,
              revealing == token, !checking, error == nil else { return }
        guard case .success(true) = response else {
            error = "Could not recheck the approved source. Recheck change evidence before opening it."
            return
        }
        ProjectOverviewFileAction.reveal(citation.source.path)
    }

    private func message(_ value: String) -> some View {
        Text(value).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func label(_ kind: ProjectMemoryChangeEvaluator.Kind) -> String {
        switch kind {
        case .supersededPlan: return "Superseded plan"
        case .prerequisiteMismatch: return "Prerequisite mismatch"
        case .missingProof: return "Missing proof"
        case .failedProof: return "Recorded check failed"
        case .unresolvedContradiction: return "Incompatible evidence"
        }
    }
    static func cutoffLabel(_ value: Date) -> String {
        "As of \(ISO8601DateFormatter().string(from: value)) · saved inputs, not a live status"
    }
    static func ledgerSummary(_ state: Changes.LedgerState) -> String? {
        switch state {
        case .notConfigured, .checked: return nil
        case .legacy: return "This register has no resolution ledger; this review shows bundle evidence only."
        case .unavailable: return "Resolution history is unavailable. Findings were not hidden using the bundle’s older resolutions."
        case .incompleteEvidence: return "Some resolution records could not be verified. The affected findings remain visible."
        }
    }
    static func summary(_ report: Changes.Report) -> String? {
        switch report.state {
        case .bundleUnavailable: return "The approved bundle changed or is unavailable. No conclusion was drawn."
        case .sourceUnavailable: return "An approved input changed or is unavailable. No conclusion was drawn."
        case .invalid: return "This bundle does not match the selected decision or its approvals."
        case .noInputsAtCutoff: return "No approved inputs were known at this cutoff."
        case .evaluated:
            if report.incomplete != nil { return "The review is incomplete. Missing findings do not mean the decision is clear." }
            if report.issues.isEmpty { return "No differences found in these inputs. This is not a readiness check." }
            return nil
        }
    }
}
