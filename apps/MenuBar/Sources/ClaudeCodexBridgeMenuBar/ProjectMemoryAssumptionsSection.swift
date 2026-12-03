import AppKit
import BridgeCore
import SwiftUI

/// Loaded only while its decision's evidence is expanded. An old read cannot
/// replace the active project or authorize a source reveal after refresh.
@MainActor struct ProjectMemoryAssumptionsSection: View {
    typealias Readback = ProjectMemoryAssumptionReadback
    let key: ProjectMemoryReadbackKey
    let decisionKey: String
    let isCurrent: @MainActor (ProjectMemoryReadbackKey) -> Bool
    @State private var snapshot: ProjectMemoryReadbackCache<Readback.Report>?
    @State private var loadError: (key: ProjectMemoryReadbackKey, message: String)?
    @State private var generation = UUID()
    @State private var revealing = false
    @State private var expanded = false
    @State private var plannedExpanded = false
    private static let reads = ProjectMemoryReadPool(capacity: 2)

    var body: some View {
        if Readback.selection(key.profile, decisionKey: decisionKey) != nil {
            VStack(alignment: .leading, spacing: 6) {
                Label("Saved assumptions", systemImage: "bookmark")
                    .font(BridgeFont.captionMedium)
                    .accessibilityAddTraits(.isHeader)
                if let report = snapshot, report.key.profile == key.profile {
                    details(report.value, isCurrent: report.key == key && loadError?.key != key)
                } else if loadError?.key != key {
                    caption("Reading the approved register…")
                }
                if let error = loadError, error.key == key { caption(error.message) }
            }
            .foregroundStyle(BridgeTheme.textSecondary)
            .padding(.vertical, 5)
            .accessibilityIdentifier("bridge.project.memory.assumptions." + decisionKey)
            .task(id: key) { await refresh() }
            .onDisappear { generation = UUID(); revealing = false; snapshot = nil }
        }
    }

    @ViewBuilder private func details(_ report: Readback.Report, isCurrent: Bool) -> some View {
        if !isCurrent { caption("Previous read · rechecking before sources can be opened") }
        caption("Applies on \(report.current.day) · Known as of \(Self.timestamp(report.knownAt, zone: key.profile.zone))")
        period(report.current, report: report, canReveal: isCurrent, showAll: false)
        if let planned = report.planned {
            DisclosureGroup("Planned for \(planned.day)", isExpanded: $plannedExpanded) {
                caption("Based on what was known at the same cutoff. These are not observed future outcomes.")
                period(planned, report: report, canReveal: isCurrent, showAll: true)
            }.font(BridgeFont.caption)
        }
    }

    @ViewBuilder private func period(_ period: Readback.Period, report: Readback.Report, canReveal: Bool, showAll: Bool) -> some View {
        switch period.state {
        case .unavailable: caption("The approved register is unavailable. No assumptions were verified.")
        case .noScopedRecords: caption("No approved assumptions are available for this decision at this date.")
        case .reviewed:
            caption("Saved records, not proof that a check passed.")
            ForEach(period.rows.prefix(showAll ? period.rows.count : 3)) { row in record(row, report, canReveal: canReveal) }
            if !showAll, period.rows.count > 3 {
                DisclosureGroup("More assumptions", isExpanded: $expanded) {
                    ForEach(period.rows.dropFirst(3)) { row in record(row, report, canReveal: canReveal) }
                }.font(BridgeFont.caption)
            }
            if period.incompleteCoverage { caption("This view may not cover all of the decision's dependencies.") }
        }
    }

    private func record(_ row: Readback.Row, _ report: Readback.Report, canReveal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(Self.title(row.key)).font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textPrimary)
            Text(row.value).font(BridgeFont.caption).textSelection(.enabled)
            caption("\(Self.basis(row.basis)) · \(row.scope)")
            caption("Effective \(row.effective) · Learned \(Self.timestamp(row.learned, zone: key.profile.zone))")
            if !row.recheck.isEmpty { caption("Recheck: " + row.recheck) }
            if let citation = row.citation {
                Button {
                    Task { await reveal(citation, displayed: report) }
                } label: {
                    Label(ProjectOverviewFileAction.wording(live: "Reveal \(row.sourceKind) in Finder", replay: "Open checked historical \(row.sourceKind)"), systemImage: "folder")
                }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(!canReveal || revealing)
                .accessibilityLabel(ProjectOverviewFileAction.wording(live: "Reveal source for " + Self.title(row.key) + " in Finder", replay: "Open checked historical source for " + Self.title(row.key)))
                .accessibilityHint("Checks that the saved evidence still matches before revealing it.")
            } else {
                caption("Source link unavailable")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(BridgeFont.caption).fixedSize(horizontal: false, vertical: true)
    }

    static func title(_ key: String) -> String {
        let label = key.replacingOccurrences(of: #"[._-]+"#, with: " ", options: .regularExpression)
        return label.prefix(1).uppercased() + label.dropFirst()
    }

    static func basis(_ value: Readback.Row.Basis) -> String {
        switch value {
        case .recorded: return "Applicable record"
        case .historical: return "Historical only"
        case .conflicting: return "Conflicting records · verify before using"
        }
    }

    static func timestamp(_ date: Date, zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "d MMM yyyy, HH:mm z"
        return formatter.string(from: date)
    }

    private func refresh() async {
        let expected = key, ticket = UUID(), decision = decisionKey
        guard !Task.isCancelled, isCurrent(expected) else { return }
        generation = ticket; revealing = false; loadError = nil
        let result = await Self.reads.perform { () -> Readback.Report? in
            guard ProjectMemoryContextPreview.profileIsCurrent(expected.profile) else { return nil }
            let report = Readback.inspect(expected.profile, decisionKey: decision, knownAt: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected.profile) ? report : nil
        }
        guard !Task.isCancelled, generation == ticket, isCurrent(expected) else { return }
        switch result {
        case .success(let report?): snapshot = .init(key: expected, value: report, checkedAt: report.knownAt)
        case .success(nil): loadError = (expected, "The approved profile changed. Refresh this project to read its current assumptions.")
        case .incomplete(let failure): loadError = (expected, "Register check incomplete (\(ProjectMemoryReadbackCheck.reason(failure))).")
        }
    }

    private func reveal(_ citation: Readback.Citation, displayed: Readback.Report) async {
        let expected = key, ticket = generation, decision = decisionKey
        guard isCurrent(expected), snapshot?.key == expected, snapshot?.value == displayed, !revealing, loadError == nil else { return }
        revealing = true
        let result = await Self.reads.perform { () -> String? in
            guard ProjectMemoryContextPreview.profileIsCurrent(expected.profile) else { return nil }
            let path = Readback.revealPath(citation, for: decision, profile: expected.profile, displayed: displayed, now: ProjectOverviewDatedReplay.now)
            return ProjectMemoryContextPreview.profileIsCurrent(expected.profile) ? path : nil
        }
        guard generation == ticket else { return }
        revealing = false
        guard !Task.isCancelled, isCurrent(expected), snapshot?.key == expected, snapshot?.value == displayed else { return }
        guard case .success(let path?) = result else {
            snapshot = nil
            loadError = (expected, "The saved record or source changed, or could not be checked. Refresh this project before opening it.")
            return
        }
        ProjectOverviewFileAction.reveal(path)
    }
}
