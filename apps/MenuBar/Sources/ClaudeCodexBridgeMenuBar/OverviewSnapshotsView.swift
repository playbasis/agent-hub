import BridgeCore
import SwiftUI

/// Project-scoped, deliberately saved observations. No source or agent is run.
struct OverviewSnapshotsView: View {
    let project: String
    let overview: ProjectOverview
    let profile: ProjectProfile
    let accountingFrom: Date?
    let accountingSnapshotAt: Date
    let accountingRevision: UInt64
    @Binding var workstreams: ProjectWorkstreamSnapshot?
    @State private var entries: [BriefJournal.Entry] = []
    @State private var message: String?
    @State private var period: OverviewSnapshot.Period = .daily

    private var currentAccounting: ProjectWorkstreamSnapshot? {
        guard let workstreams, accountingSnapshotAt != .distantPast, workstreams.rows.allSatisfy(\.valid),
              workstreams.matches(profile: profile, from: accountingFrom, to: overview.builtAt,
                                  sourceSnapshotAt: accountingSnapshotAt, sourceRevision: accountingRevision) else { return nil }
        return workstreams
    }
    private var current: OverviewSnapshot { .capture(overview, period: period, workstreams: currentAccounting) }
    private var previous: OverviewSnapshot? {
        entries.first { $0.overviewSnapshot?.version == 1 && $0.overviewSnapshot?.period == period }?.overviewSnapshot
    }
    private var changes: [OverviewSnapshot.Change] {
        previous.map { current.changes(from: $0) } ?? []
    }
    private func reload() {
        entries = BriefJournal.shared.entries(project: project)
    }
    private func stamp(_ snapshot: OverviewSnapshot) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: snapshot.timeZone) ?? .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: snapshot.cutoff)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Saved overview", systemImage: "clock.arrow.circlepath")
                    .font(BridgeFont.heading)
                Spacer()
                Picker("Snapshot period", selection: $period) {
                    Text("Daily").tag(OverviewSnapshot.Period.daily)
                    Text("Weekly").tag(OverviewSnapshot.Period.weekly)
                }.labelsHidden().frame(width: 115)
                Button("Save snapshot") {
                    do {
                        let frozen = current
                        try BriefJournal.shared.save(project: project, name: overview.name, markdown: frozen.markdown + "\n\n" + overview.text,
                                                     at: frozen.cutoff, overviewSnapshot: frozen)
                        reload()
                        message = "Saved this overview to the project journal."
                    } catch {
                        message = error.localizedDescription
                    }
                }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                .disabled(currentAccounting == nil)
                .help(currentAccounting == nil ? "Wait for this project's current workstream accounting before saving." : "Save this source-backed overview and its exact accounting scope.")
                .accessibilityIdentifier("bridge.overview.save-snapshot")
            }
            Text("Save a point-in-time view to compare later. Missing sources and absent items are not evidence of resolution.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if currentAccounting == nil {
                Text("Waiting for this project's current workstream accounting before saving.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
            if let previous {
                Text("Compared with \(stamp(previous)) · \(previous.timeZone)")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                if previous.cutoff > current.cutoff {
                    Text("Current overview is older than the saved snapshot; refresh before comparing.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                } else if changes.isEmpty {
                    Text("No differences in captured source-backed facts, costs, stages, or cohorts.").font(BridgeFont.caption)
                } else {
                    ForEach(Array(changes.prefix(8).enumerated()), id: \.offset) { _, change in
                        Text("\(change.kind == .added ? "Added" : change.kind == .changed ? "Changed" : "Absent from current view") · \(change.item.title)")
                            .font(BridgeFont.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    if changes.count > 8 { Text("+\(changes.count - 8) more changes").font(BridgeFont.caption) }
                }
                workstreamComparison(previous: previous.workstreams, current: currentAccounting)
            } else {
                Text("No saved overview yet. Save one to compare future changes.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
            if let message { Text(message).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
        }
        .padding(16).bridgeCard(padding: 0)
        .onAppear(perform: reload)
        .onChange(of: period) { _ in message = nil }
        .onChange(of: project) { _ in message = nil; reload() }
        .onReceive(NotificationCenter.default.publisher(for: BriefJournal.didChange)) { _ in reload() }
        .accessibilityIdentifier("bridge.overview.snapshots")
    }

    @ViewBuilder private func workstreamComparison(previous: ProjectWorkstreamSnapshot?, current: ProjectWorkstreamSnapshot?) -> some View {
        if let current {
            if let previous {
                if previous.includesLegacySessionAllocation {
                    Text("The earlier snapshot included entire related threads in workstream totals. Its figures aren't comparable; the original remains in the journal.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true)
                } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Workstream accounting").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textPrimary)
                    Text(current.hasSameScope(as: previous)
                         ? "Same exact window, folder mapping, and session IDs; the local source snapshot may have changed."
                         : "Windows, folder mappings, or sessions differ. Values are separate observations, not a like-for-like change.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    Text("Earlier: \(window(previous)) · source snapshot \(sourceDate(previous))")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    Text("Current: \(window(current)) · source snapshot \(sourceDate(current))")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    ForEach(current.rows) { row in
                        let old = previous.rows.first { $0.name == row.name }
                        Text("\(row.name): earlier \(old.map(tokens) ?? "not recorded") · current \(tokens(row))")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    Text("Time and detailed scope are retained in each saved snapshot. Workstream cost is unavailable.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
                }
            } else {
                Text("The earlier snapshot has no frozen workstream accounting; no comparison is inferred.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
    }

    private func tokens(_ row: ProjectWorkstreamSnapshot.Row) -> String {
        guard row.valid else { return "invalid scope" }
        guard let count = row.tokens else { return "tokens unavailable" }
        return "\(row.tokensPartial || row.sourcePartial ? "≥" : "")\(ActivityFormat.compact(count)) tokens"
    }
    private func window(_ value: ProjectWorkstreamSnapshot) -> String {
        let start = value.periodStart.map(formatAccountingDate) ?? "all earlier history"
        return "\(start) – \(formatAccountingDate(value.periodEnd))"
    }
    private func sourceDate(_ value: ProjectWorkstreamSnapshot) -> String {
        formatAccountingDate(value.sourceSnapshotAt)
    }
    private func formatAccountingDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = overview.zone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date) + " · " + overview.zone.identifier
    }
}
