import BridgeCore
import SwiftUI

/// Navigation mutates AppKit and published SwiftUI state. Explicitly hop to
/// the main actor after checking a receipt off-thread, even when this action
/// was initiated by a SwiftUI button.
@MainActor
enum RelatedSessionNavigation {
    static func ifMatched<T>(_ evidence: ProjectWorkstreamAccounting.AliasEvidence, action: @MainActor () -> T) -> T? {
        guard evidence == .matched else { return nil }
        return action()
    }
}

/// A project-only accounting view: assignment is the explicit profile's
/// worktree mapping; costs are never reverse-engineered from subscription usage.
struct ProjectWorkstreamSection: View {
    var profile: ProjectProfile
    var sessions: [ActivitySession]
    var activityIsPartial: Bool = false
    var snapshotAt: Date
    var snapshotRevision: UInt64 = 0
    var sources: [ActivitySourceHealth] = []
    var from: Date?
    var to: Date
    var openSession: @MainActor (String, WorkstreamNavigationContext) -> Void = { _, _ in }
    @Binding var frozenAccounting: ProjectWorkstreamSnapshot?
    @Binding var relatedExpanded: Bool
    @ObservedObject var preparation: WorkstreamPreparation
    var windowSelection: String
    @State private var owner = UUID()
    @State private var drilldown: Drilldown?
    @State private var relatedUpdates: [Int: ProjectWorkstreamAccounting.AliasEvidence] = [:]
    @State private var checkingRelated: Set<Int> = []
    @StateObject private var relatedGate = RelatedEvidenceGate()

    private struct Drilldown: Identifiable {
        var id: String { name }
        let name: String
        let sessions: [ActivitySession]
        let expected: Int
        let from: Date?
        let to: Date
        let context: WorkstreamNavigationContext
    }

    private var key: WorkstreamPreparation.Key {
        WorkstreamPreparation.Key(profile: profile, windowSelection: windowSelection, snapshotAt: snapshotAt,
                                  snapshotRevision: snapshotRevision, sessionCount: sessions.count, from: from, to: to)
    }
    private var navigationContext: WorkstreamNavigationContext {
        WorkstreamNavigationContext(profile: profile, snapshotAt: snapshotAt,
                                    snapshotRevision: snapshotRevision, from: from, to: to)
    }
    private struct TaskKey: Equatable { let key: WorkstreamPreparation.Key; let partial: Bool }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            OverviewHeader(title: "Workstreams", icon: "point.3.connected.trianglepath.dotted",
                           count: preparation.displayed(for: key)?.result.rows.count)
            if activityIsPartial {
                Text("Activity is still loading; workstream accounting is pending.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    .accessibilityIdentifier("bridge.project.workstreams.pending-activity")
            } else if let displayed = preparation.displayed(for: key) {
                let result = displayed.result
                let updating = displayed.key != key
                if updating {
                    Text("Updating · showing the previous snapshot through \(ProjectSourceReviewSection.displayDate(result.periodEnd, zone: profile.zone)).")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("bridge.project.workstreams.updating")
                }
                Text("Saved sessions in the selected window, grouped by worktree folders and operator-confirmed history paths. A history path doesn't establish a current worktree.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                if result.rows.isEmpty {
                    Text("No worktree or history folder is listed for this project, so no sessions are grouped here.")
                        .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    workstreamTable(result.rows, periodStart: result.periodStart, periodEnd: result.periodEnd, updating: updating)
                }
                let partial = result.rows.filter { $0.report.sourceCoverageIsPartial || $0.report.totals.tokensArePartial }.count
                if partial > 0 {
                    Label(partial == result.rows.count ? "Partial local history for every workstream; measured totals are a lower bound."
                          : "Partial local history for \(partial) of \(result.rows.count) workstreams (marked); their totals are a lower bound.",
                          systemImage: "exclamationmark.triangle")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if !result.unassignedSessionIDs.isEmpty || !result.ambiguousSessionIDs.isEmpty {
                    Text("\(result.unassignedSessionIDs.count) unassigned · \(result.ambiguousSessionIDs.count) ambiguous project sessions across saved history; excluded from workstream totals.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if !result.unavailableAliasSessionIDs.isEmpty || !result.missingAliasSessionIDs.isEmpty {
                    Text("\(result.unavailableAliasSessionIDs.count) linked sessions have missing or changed source evidence · \(result.missingAliasSessionIDs.count) linked sessions are not in this snapshot.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
                if !result.relatedLinks.isEmpty {
                    relatedLinks(result.relatedLinks, updating: updating)
                }
                Text("Token and time figures are from local native records, not subscription charges. Cost by workstream isn't reported here; shared bills cannot be allocated from tokens.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Preparing workstream accounting…").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            }
            if !(profile.transcriptApprovals ?? []).isEmpty {
                ProjectTranscriptInspectionSection(profile: profile).id(profile.project)
            }
            if !(profile.recurringRuns ?? []).isEmpty {
                ProjectRecurringRunsSection(profile: profile, revision: to).id(profile.project)
            }
        }
        .bridgeCard(padding: 16)
        .task(id: TaskKey(key: key, partial: activityIsPartial)) { @MainActor in
            let requested = key
            frozenAccounting = nil
            relatedUpdates = [:]
            checkingRelated = []
            guard !activityIsPartial else { preparation.suspend(owner: owner); return }
            preparation.request(.init(key: requested, overview: ActivityOverview(generatedAt: snapshotAt, sessions: sessions, sources: sources)), owner: owner)
            syncFrozenAccounting()
        }
        .sheet(item: $drilldown) { scope in
            sessionList(scope)
        }
        .onChange(of: key) { _ in
            relatedGate.cancel()
            checkingRelated = []
            relatedUpdates = [:]
            syncFrozenAccounting()
        }
        .onChange(of: preparation.prepared?.key) { _ in syncFrozenAccounting() }
        .onChange(of: profile.project) { _ in drilldown = nil }
        .onDisappear { relatedGate.cancel(); preparation.suspend(owner: owner) }
        .accessibilityIdentifier("bridge.project.workstreams")
    }

    /// Link provenance is checked off the UI thread again before navigation.
    /// The historical link never supplies a workstream's accounting scope.
    private func syncFrozenAccounting() {
        frozenAccounting = !activityIsPartial && preparation.prepared?.key == key ? preparation.prepared?.frozen : nil
    }

    private func relatedLinks(_ links: [ProjectWorkstreamAccounting.RelatedLink], updating: Bool) -> some View {
        DisclosureGroup("Related sessions · usage not allocated", isExpanded: $relatedExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("You listed these threads as related. The Hub checks the cited file's bytes and session ID, not whether it supports the relationship or which turns belong here. Evidence is checked again before opening; links are excluded from saved accounting snapshots.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(links.enumerated()), id: \.offset) { index, link in
                    let evidence = relatedUpdates[index] ?? link.evidence
                    let available = evidence == .matched && link.sessionAvailable && link.providerMatches
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(link.alias.workstream).font(BridgeFont.captionMedium)
                            Spacer()
                            Button(checkingRelated.contains(index) ? "Checking…" : "Open session") {
                                let alias = link.alias, scope = navigationContext
                                checkingRelated.insert(index)
                                relatedGate.begin(check: {
                                    await Task.detached(priority: .utility) { ProjectWorkstreamAccounting.aliasEvidence(alias) }.value
                                }) { status in
                                    checkingRelated.remove(index)
                                    relatedUpdates[index] = status
                                    _ = RelatedSessionNavigation.ifMatched(status) { openSession(alias.sessionID, scope) }
                                }
                            }
                            .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                            .disabled(updating || !available || !checkingRelated.isEmpty)
                        }
                        Text(relatedLabel(link, evidence: evidence))
                            .font(BridgeFont.caption).foregroundStyle(available ? BridgeTheme.textSecondary : BridgeTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        if link.sessionAvailable, link.providerMatches,
                           let session = sessions.first(where: { $0.id == link.alias.sessionID }) {
                            Text(session.title).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(2)
                        }
                        Text("Source: \((link.alias.source.path as NSString).lastPathComponent)")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    }
                }
            }.padding(.top, 6)
        }
        .font(BridgeFont.caption)
        .accessibilityIdentifier("bridge.project.related-sessions")
    }

    private func relatedLabel(_ link: ProjectWorkstreamAccounting.RelatedLink, evidence: ProjectWorkstreamAccounting.AliasEvidence) -> String {
        if evidence == .changed { return "Evidence changed since review; refresh and review it before use." }
        if evidence == .unavailable { return "Evidence unavailable; this link cannot be opened." }
        if evidence == .unverified { return "Could not match the recorded session ID in the evidence." }
        if !link.sessionAvailable { return "The linked session is not present in this activity snapshot." }
        if !link.providerMatches { return "The saved provider conflicts with this link." }
        return "Related thread · evidence matched at refresh · usage not allocated"
    }

    /// One row per workstream: name, measured usage, and the exact sessions behind it.
    private func workstreamTable(_ rows: [ProjectWorkstreamAccounting.Row], periodStart: Date?, periodEnd: Date, updating: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 0) {
            GridRow {
                Text("Workstream")
                Text("Tokens").gridColumnAlignment(.trailing)
                Text("Agent time").gridColumnAlignment(.trailing)
                Text("Records").gridColumnAlignment(.trailing)
                Text("Sessions").gridColumnAlignment(.trailing)
            }
            .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary).padding(.bottom, 6)
            ForEach(rows, id: \.name) { row in
                Divider().overlay(BridgeTheme.separator).gridCellUnsizedAxes(.horizontal)
                workstream(row, periodStart: periodStart, periodEnd: periodEnd, updating: updating)
            }
        }
        .padding(.vertical, 4)
    }

    private func workstream(_ row: ProjectWorkstreamAccounting.Row, periodStart: Date?, periodEnd: Date, updating: Bool) -> some View {
        let totals = row.report.totals
        let prefix = totals.tokensArePartial ? "≥" : ""
        let tokens = totals.tokensKnown.map { prefix + ActivityFormat.compact($0) } ?? "—"
        let hours = ActivityFormat.duration(totals.agentSeconds)
        let partial = row.report.sourceCoverageIsPartial || totals.tokensArePartial
        return GridRow(alignment: .firstTextBaseline) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.name).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if partial {
                    Text("partial").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                        .help("Partial local history; measured totals are a lower bound.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(tokens)
            Text(hours)
            Text(totals.nativeRecords.formatted())
            Button("\(totals.sessions.formatted())") {
                let found = ProjectWorkstreamAccounting.participatingSessions(row: row, in: sessions)
                drilldown = Drilldown(name: row.name, sessions: found, expected: totals.sessions,
                                      from: periodStart, to: periodEnd, context: navigationContext)
            }
            .buttonStyle(.plain).foregroundStyle(totals.sessions == 0 ? BridgeTheme.textTertiary : BridgeTheme.brand)
            .help("Show the exact sessions counted for \(row.name)")
            .accessibilityLabel("\(totals.sessions.formatted()) \(totals.sessions == 1 ? "session" : "sessions") for \(row.name)")
            .accessibilityIdentifier("bridge.project.workstream.sessions")
            .disabled(updating || totals.sessions == 0)
        }
        .font(BridgeFont.secondary).monospacedDigit().foregroundStyle(BridgeTheme.textSecondary)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name): \(tokens) tokens, \(hours) agent time, \(totals.nativeRecords.formatted()) native records\(partial ? ", partial local history" : "")")
    }

    private func sessionList(_ scope: Drilldown) -> some View {
        let isCurrent = scope.context == navigationContext
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(scope.name) sessions").font(BridgeFont.heading)
                Spacer()
                Button("Done") { drilldown = nil }.keyboardShortcut(.cancelAction)
            }
            Text("The \(scope.expected.formatted()) sessions counted in this workstream’s selected window. Opening one shows its full history in Activity; your project and other filters are preserved.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(scope.from.map { ProjectSourceReviewSection.displayDate($0, zone: scope.context.profile.zone) } ?? "All earlier history") – \(ProjectSourceReviewSection.displayDate(scope.to, zone: scope.context.profile.zone)) · \(scope.context.profile.zone.identifier)")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            if !isCurrent {
                Text("Activity has updated since this list was opened. Close it and reopen the workstream to view the latest sessions.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bridge.project.workstream.session-list.stale")
            }
            if scope.sessions.count != scope.expected {
                Text("\(scope.expected - scope.sessions.count) counted sessions are no longer present in this snapshot.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(scope.sessions) { session in
                        Button {
                            Task { @MainActor in openSession(session.id, scope.context) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(session.title).font(BridgeFont.secondaryMedium).lineLimit(2)
                                    Text("\(session.provider.rawValue.capitalized) · \(session.projectPath ?? "Folder unavailable")")
                                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.right")
                            }.padding(8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!isCurrent)
                        .help(isCurrent ? "Open this session in Activity" : "Close and reopen this list to use the latest activity")
                    }
                }
            }
        }
        .padding(20).frame(minWidth: 520, minHeight: 360)
        .accessibilityIdentifier("bridge.project.workstream.session-list")
    }
}
