import AppKit
import BridgeCore
import SwiftUI

/// Local inventory of observed runs; deliberately separate from decisions and
/// usage accounting. Viewing or refreshing cannot execute a job.
struct ProjectRecurringRunsSection: View {
    let profile: ProjectProfile
    let revision: Date
    @State private var request = UUID()
    @State private var latest: (query: Query, result: Result)?

    private struct Scope: Equatable, Sendable {
        let project: String
        let memoryID: String?
        let tracks: [ProjectRecurringRuns.Track]
    }
    private struct Query: Equatable {
        let scope: Scope
        let revision: Date
        let request: UUID
    }
    private enum Result: Sendable {
        case reports([ProjectRecurringRuns.Report]), unavailable
    }
    private var query: Query {
        Query(scope: Scope(project: profile.project, memoryID: profile.memoryProjectID, tracks: profile.recurringRuns ?? []),
              revision: revision, request: request)
    }

    var body: some View {
        let selected = query
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading
                    Spacer(minLength: 8)
                    refreshButton
                }
                VStack(alignment: .leading, spacing: 6) { heading; refreshButton }
            }
            Text("Saved run receipts only. This does not verify publication or partner import.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let latest, latest.query.scope == selected.scope {
                if latest.query != selected {
                    Text("Rechecking · showing the previous read")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                }
                switch latest.result {
                case .unavailable:
                    Text("Run receipt settings changed or are unavailable. Refresh the project.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                case .reports(let reports):
                    ForEach(reports) { report in
                        Divider().overlay(BridgeTheme.separator)
                        ProjectRecurringRunRow(report: report, zone: profile.zone, canReveal: latest.query == selected)
                    }
                }
            } else {
                Text("Checking saved run receipts…")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            }
        }
        .task(id: selected) {
            let scope = selected.scope
            let job = Task.detached(priority: .utility) { () -> Result in
                func current() -> ProjectProfile? {
                    let profiles = ProjectProfileStore.load()
                    let key = ProjectProfileStore.canonical(scope.project)
                    guard let saved = profiles.profiles[key], saved.project == scope.project,
                          saved.memoryProjectID == scope.memoryID, saved.recurringRuns == scope.tracks else { return nil }
                    return saved
                }
                guard !Task.isCancelled, let saved = current() else { return .unavailable }
                let reports = ProjectRecurringRuns.inspect(profile: saved)
                guard !Task.isCancelled, current() != nil else { return .unavailable }
                return .reports(reports)
            }
            let result = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            guard !Task.isCancelled else { return }
            latest = (selected, result)
        }
        .accessibilityIdentifier("bridge.project.recurring-runs")
    }

    private var heading: some View {
        Label("Recurring runs", systemImage: "clock.arrow.circlepath")
            .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textPrimary)
    }
    private var refreshButton: some View {
        Button("Recheck receipts") { request = UUID() }
            .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
            .disabled(latest?.query != query)
            .fixedSize()
            .accessibilityIdentifier("bridge.project.recurring-runs.recheck")
    }
}

struct ProjectRecurringRunRow: View {
    var report: ProjectRecurringRuns.Report
    var zone: TimeZone
    var canReveal: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(report.track.title).font(BridgeFont.secondaryMedium)
                .foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
            Text(Self.environment(report.track.environment))
                .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
            Text(Self.status(report.state))
                .font(BridgeFont.captionMedium).foregroundStyle(attention ? BridgeTheme.warning : BridgeTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bridge.project.recurring-runs.state")
            detail("Expected: \(report.track.expected.runID) · \(date(report.expectedDueAt))")
            if let last = report.lastRecorded {
                detail("Last matching receipt: \(last.runID) · \(date(last.receiptAt)) · \(last.succeeded ? "Reported success" : "Reported unsuccessful")")
                detail("Listing coverage: \(last.coverage.rawValue) · New candidates: \(count(last.newCandidates)) · Holds: \(count(last.holds))")
                Button("Reveal last read file in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: last.source.path)])
                }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(!canReveal)
            } else {
                detail("No matching reviewed receipt yet.")
            }
            if let distinct = report.distinctListings {
                let qualifier = report.exactAcrossMatchingRuns ? "" : "At least "
                let unit = report.listingRunCount == 1 ? "run" : "runs"
                detail("\(qualifier)\(distinct) distinct listings across \(report.listingRunCount) matching successful \(unit).")
            }
            if report.excludedHistoryCount > 0 { detail("Saved receipts excluded: \(report.excludedHistoryCount)") }
            detail("Next expected receipt: \(report.nextExpectedAt.map(date) ?? "not configured")")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func date(_ value: Date) -> String { ProjectSourceReviewSection.displayDate(value, zone: zone) }
    private func count(_ value: Int?) -> String { value.map { String($0) } ?? "not recorded" }
    private var attention: Bool {
        switch report.state {
        case .awaiting, .success, .successZero: return false
        default: return true
        }
    }

    static func environment(_ environment: ProjectRecurringRuns.Environment) -> String {
        switch environment {
        case .practice: return "Practice · separate from production"
        case .production: return "Production · retained receipt"
        case .branch: return "Branch · not deployment proof"
        case .historical: return "Historical · not a live check"
        }
    }
    static func status(_ state: ProjectRecurringRuns.State) -> String {
        switch state {
        case .awaiting: return "Waiting for the expected receipt"
        case .missed: return "No expected receipt · past due"
        case .unreadable: return "Receipt could not be read or validated"
        case .changed: return "Receipt changed since review"
        case .scopeMismatch: return "Receipt belongs to a different run or scope"
        case .pendingReview: return "Receipt found · review required"
        case .failed: return "Receipt reports an unsuccessful run"
        case .incomplete: return "Run reported success · results incomplete"
        case .successZero: return "Run reported success · zero new candidates"
        case .success: return "Run reported success · new candidates found"
        }
    }
}
