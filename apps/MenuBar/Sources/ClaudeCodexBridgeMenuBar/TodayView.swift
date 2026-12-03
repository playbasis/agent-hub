import BridgeCore
import SwiftUI

/// Today: live work, what changed since the last visit, what needs a
/// decision, and a capacity warning when one is relevant. Account-wide and
/// the last 24 hours, whatever the filters on other pages say.
struct TodayView: View {
    var overview: ActivityOverview
    var prepared: PreparedReportScope?
    var quotas: [AgentName: QuotaEstimate]
    var lastVisit: Date?
    var isCollecting: Bool
    var openProject: (String) -> Void
    var openPage: (BridgePage) -> Void

    @State private var digest: TodayDigest?
    @State private var tick = 0

    /// Project display names, built off the main thread with the digest.
    @State private var names: [String: String] = [:]
    @State private var upcoming: [UpcomingMilestone] = []
    @State private var width: CGFloat = 0

    var body: some View {
        ScrollView {
            Group {
                // Wide windows: live work and what is due in the main column;
                // capacity and what changed beside it.
                if width >= BridgePageLayout.wide {
                    HStack(alignment: .top, spacing: 20) {
                        VStack(alignment: .leading, spacing: 16) {
                            liveCard
                            comingUpCard
                            attentionCard
                        }.frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 16) {
                            capacity
                            changedCard
                        }.frame(width: BridgePageLayout.sideWidth(width) + 60, alignment: .topLeading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        capacity
                        liveCard
                        comingUpCard
                        changedCard
                        attentionCard
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .readWidth($width)
            .bridgePageContent()
        }
        .onReceive(NotificationCenter.default.publisher(for: OutcomeLedger.didChange)) { _ in tick += 1 }
        // The digest reads the ledger only, so it follows ledger changes and the last visit, not every activity refresh.
        // Only a first visit's window (the last 24 hours) moves with time; one fixed by a last visit doesn't.
        .task(id: DigestKey(tick: tick, since: lastVisit, hour: lastVisit == nil ? Int(overview.generatedAt.timeIntervalSinceReferenceDate / 3_600) : 0)) {
            let since = lastVisit
            let value = await Task.detached(priority: .utility) {
                TodayDigest.build(ledger: OutcomeLedger.shared, since: since, now: Date(), names: { ReportScope.labels(for: Set($0)) })
            }.value
            guard !Task.isCancelled else { return }
            digest = value
        }
        .task(id: overview.generatedAt) {
            // Names for the live rows, built off the main thread once per snapshot.
            let sessions = overview.sessions
            let value = await Task.detached(priority: .utility) { ReportScope.labels(for: Set(sessions.compactMap { ProjectIdentity.shared.canonical($0.projectPath) })) }.value
            guard !Task.isCancelled else { return }
            names = value
        }
        .task(id: Calendar.current.startOfDay(for: overview.generatedAt)) {
            // Milestones from private project profiles; read off the main thread, once a day or on open.
            let value = await Task.detached(priority: .utility) { UpcomingMilestone.list(ProjectProfileStore.load().profiles, now: Date()) }.value
            guard !Task.isCancelled else { return }
            upcoming = value
        }
        .accessibilityIdentifier("bridge.page.today")
        .acceptanceProbe("page.today")
    }

    /// `hour` keeps a first visit's 24-hour window moving while the page stays open.
    private struct DigestKey: Hashable { var tick: Int; var since: Date?; var hour: Int }

    private var sinceText: String {
        guard let lastVisit else { return "in the last 24 hours" }
        return "since you last looked, \(lastVisit.formatted(.relative(presentation: .named)))"
    }

    // MARK: Capacity

    @ViewBuilder private var capacity: some View {
        let warnings: [String] = quotas.keys.sorted { $0.rawValue < $1.rawValue }.flatMap { agent -> [String] in
            (quotas[agent]?.windows ?? []).compactMap { window in
                guard let reading = ForecastRunway.reading(for: window, now: Date()), reading.runsOutBeforeReset || reading.leftPercent <= 15 else { return nil }
                return "\(TokenHistory.displayName(agent)) · \(reading.sentence)"
            }
        }
        if !warnings.isEmpty {
            Button { openPage(.accounts) } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(BridgeTheme.warning).frame(width: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Plan capacity").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.warning)
                        ForEach(warnings, id: \.self) { Text($0).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary) }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).bridgeCard(padding: 14).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("bridge.today.capacity")
        }
    }

    // MARK: Live work

    private var liveCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Live work", "dot.radiowaves.left.and.right", trailing: "Activity") { openPage(.now) }
            if let live = prepared?.liveWork {
                let active = live.active.sorted { $0.lastActivity > $1.lastActivity }
                if active.isEmpty {
                    Text(live.lastActivity.map { "No agent is working now. Last recorded activity \($0.formatted(.relative(presentation: .named)))." } ?? "No agent activity recorded in the last 24 hours.")
                        .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                } else {
                    Text("\(live.workingAgents) \(live.workingAgents == 1 ? "agent" : "agents") with recent activity across \(live.workingProjects) \(live.workingProjects == 1 ? "project" : "projects")")
                        .font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                    ForEach(active.prefix(6)) { job in
                        Button { openPage(.now) } label: {
                            HStack(spacing: 8) {
                                Circle().fill(job.state == .working ? BridgeTheme.success : BridgeTheme.textTertiary).frame(width: 6, height: 6)
                                Text(TokenHistory.displayName(job.lead.provider)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).frame(width: 52, alignment: .leading)
                                Text(job.lead.title).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1)
                                if job.helpers.count > 0 { Text("+\(job.helpers.count) helpers").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                                Spacer(minLength: 6)
                                Text(projectName(job.lead.projectPath)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1)
                                Text(job.lastActivity.formatted(.relative(presentation: .named))).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if active.count > 6 { Text("and \(active.count - 6) more in Activity").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                }
            } else {
                // The 24-hour report is being prepared (or the first read is still running).
                ProgressView().controlSize(.small)
            }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func projectName(_ path: String?) -> String {
        guard let canonical = ProjectIdentity.shared.canonical(path) else { return "No project" }
        return names[canonical] ?? (canonical as NSString).lastPathComponent
    }

    // MARK: Changed since the last visit

    private var changedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("What changed \(sinceText)", "plusminus.circle")
            if let digest {
                if digest.projectsRecorded == 0 {
                    HStack(spacing: 10) {
                        Text("No project has claims or decisions recorded yet. Choose a project to start its brief; changes to what you record show here.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary)
                        Spacer(minLength: 8)
                        Button("Choose a project") { openPage(.resume) }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                    }
                } else if digest.changed.isEmpty {
                    Text("No claim, standard or decision changed in the \(digest.projectsRecorded) \(digest.projectsRecorded == 1 ? "project" : "projects") with records. Analyze a project's recent sessions in its brief to see checks that moved.")
                        .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(digest.changed) { change in
                    Button { openProject(change.project) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(change.name).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary)
                                ForEach(change.changes.prefix(3)) { entry in
                                    Text("\(entry.kind.title): \(entry.text)").font(BridgeFont.caption).foregroundStyle(entry.kind == .noLongerVerified ? BridgeTheme.warning : BridgeTheme.textSecondary).lineLimit(2)
                                }
                                if change.changes.count > 3 { Text("and \(change.changes.count - 3) more").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                            }
                            Spacer()
                            Text("Open brief").font(BridgeFont.caption).foregroundStyle(BridgeTheme.brand)
                        }.padding(10).contentShape(Rectangle())
                    }.buttonStyle(.plain).bridgeWell(cornerRadius: BridgeTheme.radiusWell)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Needs a decision

    @ViewBuilder private var comingUpCard: some View {
        if !upcoming.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading("Coming up", "flag")
                ForEach(Array(upcoming.prefix(5).enumerated()), id: \.offset) { _, item in
                    Button { openProject(item.project) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(item.dueText).font(BridgeFont.micro).monospacedDigit()
                                .foregroundStyle(item.daysLeft < 0 ? BridgeTheme.danger : item.daysLeft <= 7 ? BridgeTheme.warning : BridgeTheme.textSecondary)
                                .padding(.horizontal, 6).padding(.vertical, 2.5)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill((item.daysLeft <= 7 ? (item.daysLeft < 0 ? BridgeTheme.danger : BridgeTheme.warning) : Color.white).opacity(item.daysLeft <= 7 ? 0.14 : 0.07)))
                                .frame(minWidth: 84, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.milestone.title).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                                Text([item.projectName, item.milestone.owner.map { "Owner: \($0)" }, item.milestone.notPromised].compactMap { $0 }.joined(separator: " · "))
                                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityElement(children: .combine)
                }
                if upcoming.count > 5 {
                    Text("and \(upcoming.count - 5) more in project overviews").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
            }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var attentionCard: some View {
        if let digest, !digest.attention.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading(digest.needsDecision.isEmpty ? "Reopen conditions to watch" : "Needs a decision", "exclamationmark.bubble")
                ForEach(digest.needsDecision.prefix(8)) { item in attentionRow(item) }
                if digest.needsDecision.count > 8 { Text("and \(digest.needsDecision.count - 8) more in the project briefs").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                if !digest.needsDecision.isEmpty && !digest.watching.isEmpty {
                    Text("Reopen conditions to watch").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary).padding(.top, 4)
                }
                ForEach(digest.watching.prefix(5)) { item in attentionRow(item) }
                if digest.watching.count > 5 { Text("and \(digest.watching.count - 5) more in the project briefs").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
            }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func attentionRow(_ item: TodayDigest.Attention) -> some View {
        Button { openProject(item.project) } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon(item.kind)).foregroundStyle(item.kind == .failedEvidence ? BridgeTheme.warning : BridgeTheme.textTertiary).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    Text(item.name).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func icon(_ kind: TodayDigest.Attention.Kind) -> String {
        switch kind {
        case .failedEvidence: return "xmark.seal"
        case .uncheckedStandard: return "arrow.triangle.swap"
        case .reopenCondition: return "pin"
        }
    }

    private func heading(_ title: String, _ icon: String, trailing: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(BridgeTheme.brand)
            Text(title).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
            Spacer()
            if let trailing, let action { Button(trailing, action: action).buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand)) }
        }
    }
}

/// The menu bar's preview of Today: what changed since the last visit and
/// what needs a decision, one click from the page itself.
struct TodayPreviewRow: View {
    var open: () -> Void
    @ObservedObject private var panel = MenuBarController.shared
    @AppStorage("bridge.today.lastVisit") private var lastVisitRaw: Double = 0
    @State private var digest: TodayDigest?
    @State private var tick = 0

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sun.max").font(.system(size: 14, weight: .medium)).foregroundStyle(BridgeTheme.brand).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Today").font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary)
                    Text(summary).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .bridgeCard(padding: 12)
        .onReceive(NotificationCenter.default.publisher(for: OutcomeLedger.didChange)) { _ in tick += 1 }
        .task(id: "\(tick)|\(lastVisitRaw)|\(panel.isOpen)") {
            // The panel's hosting view outlives each opening; read only while it is on screen.
            guard panel.isOpen || ProcessInfo.processInfo.environment["BRIDGE_UI_PREVIEW"] == "1" else { return }
            let since = lastVisitRaw > 0 ? Date(timeIntervalSince1970: lastVisitRaw) : nil
            let value = await Task.detached(priority: .utility) {
                TodayDigest.build(ledger: OutcomeLedger.shared, since: since, now: Date(), names: { ReportScope.labels(for: Set($0)) })
            }.value
            guard !Task.isCancelled else { return }
            digest = value
        }
        .accessibilityIdentifier("bridge.panel.today")
        .help("Open Today: live work, what changed since you last looked, and what needs a decision")
    }

    private var summary: String {
        guard let digest else { return "Live work, what changed and what needs a decision" }
        var parts: [String] = []
        if digest.changed.isEmpty { parts.append(digest.projectsRecorded == 0 ? "No claims or decisions recorded yet" : "No recorded claim or decision changed") }
        else { parts.append("Changed: " + digest.changed.prefix(3).map(\.name).joined(separator: ", ") + (digest.changed.count > 3 ? " and \(digest.changed.count - 3) more" : "")) }
        if !digest.needsDecision.isEmpty { parts.append("\(digest.needsDecision.count) \(digest.needsDecision.count == 1 ? "item needs" : "items need") a decision") }
        return parts.joined(separator: " · ")
    }
}
