import AppKit
import BridgeCore
import SwiftUI

/// The Bridge: where one project stands, where it is heading, what changed,
/// what needs you and who last worked on it. It reads the project's ship's log
/// (`.agent-hub/log/`), read-only Git and, when the project has one, its
/// profile. Everything on it is a record, not a verdict: a note is shown as
/// its author's account, with its age and the commits that landed after it.
struct ProjectBridgeView: View {
    /// The shared project filter ("all" or a canonical path).
    @Binding var project: String
    /// Other projects the Hub knows about (path, display name), offered when none is chosen.
    var knownProjects: [(path: String, label: String)] = []
    /// The one project list (see `ProjectCatalog`); empty until it is built.
    var catalog: ProjectCatalog = .empty
    /// The Hub's collected sessions, for "active recently" only.
    var sessions: [ActivitySession] = []
    var refreshActivity: () -> Void = {}
    var openOverview: () -> Void = {}
    var openSessions: () -> Void = {}

    @State private var loaded: ProjectProfileStore.Loaded?
    private struct Reading {
        let key: String
        let value: ProjectBridge?
        let readAt: Date
        let brief: CaptainBrief
        let incomplete: Bool
        let reviews: [CommitReview]?
    }
    @State private var bridge: Reading?
    @State private var review: CommitReview?
    @State private var isReading = false
    @State private var contentWidth: CGFloat = 0
    @State private var readTask: Task<Void, Never>?

    private var key: String { ProjectProfileStore.canonical(project) }
    private var profile: ProjectProfile? {
        guard let loaded, project != "all" else { return nil }
        return loaded.profiles[project] ?? loaded.profiles[key]
    }
    private var current: Reading? {
        guard let bridge, bridge.key == key else { return nil }
        return bridge
    }
    private var isWide: Bool { contentWidth >= BridgePageLayout.wide - 160 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if project == "all" {
                    chooser
                } else if let current {
                    header(current)
                    CaptainBriefCard(brief: current.brief, reviews: current.reviews, incomplete: current.incomplete,
                                     loadingGit: current.value == nil, wide: isWide, choose: { review = $0 })
                        .id(current.key)
                    if let value = current.value { columns(value) }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the ship’s log…").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .bridgePageContent()
            .readWidth($contentWidth)
        }
        .accessibilityIdentifier("bridge.project-bridge")
        .sheet(item: $review) { item in
            CommitReviewSheet(item: item, saved: { Task { await read() } })
        }
        .onChange(of: project) { _ in review = nil }
        .task(id: project) { await read() }
        .onDisappear { readTask?.cancel() }
    }

    // MARK: Header

    private func header(_ reading: Reading) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(reading.value?.name ?? profile?.name ?? (reading.key as NSString).lastPathComponent)
                    .font(BridgeFont.title).foregroundStyle(BridgeTheme.textPrimary)
                Text(reading.value == nil ? "Checking the ship’s log and Git…" :
                     "Read \(ProjectBridge.age(reading.readAt, now: Date())) from the ship’s log, Git and the project plan")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
            Spacer(minLength: 8)
            if isReading { ProgressView().controlSize(.small) }
            Button {
                refreshActivity()
                Task { await read() }
            } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .disabled(isReading)
                .accessibilityIdentifier("bridge.project-bridge.refresh")
            if profile != nil {
                Button("Overview", action: openOverview).accessibilityIdentifier("bridge.project-bridge.overview")
            }
        }
    }

    // MARK: Layout

    @ViewBuilder private func columns(_ bridge: ProjectBridge) -> some View {
        if isWide {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 16) { needsYou(bridge); position(bridge); heading(bridge); changes(bridge) }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 16) { watch(bridge); forecast(bridge); reading(bridge) }
                    .frame(width: BridgePageLayout.sideWidth(contentWidth), alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                needsYou(bridge); watch(bridge); position(bridge); heading(bridge); changes(bridge); forecast(bridge); reading(bridge)
            }
        }
    }

    // MARK: Cards

    private func card<Content: View>(_ title: String, icon: String, subtitle: String? = nil, info: String? = nil, id: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: title, icon: icon, subtitle: subtitle, info: info)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .bridgeCard(padding: 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bridge.project-bridge.\(id)")
    }

    private func line(_ text: String, tone: Color = BridgeTheme.textPrimary, font: Font = BridgeFont.body) -> some View {
        Text(verbatim: text).font(font).foregroundStyle(tone).fixedSize(horizontal: false, vertical: true)
    }

    private func needsYou(_ bridge: ProjectBridge) -> some View {
        card("What needs you", icon: "exclamationmark.bubble",
             info: "Decisions an agent proposed and left for you, choices an agent made alone that can’t be undone, and open checks from the project’s plan. Answering means writing a decision entry in the log.",
             id: "needs-you") {
            if bridge.asks.isEmpty {
                line(bridge.reading.entries == 0 ? "No decisions or sign-off checks were found in these sources." : "No open proposals or sign-off checks in what was read.",
                     tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
            }
            ForEach(bridge.asks) { ask in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: ask.kind == .needsLook ? "exclamationmark.triangle" : ask.kind == .gate ? "circle.dashed" : "questionmark.bubble")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ask.kind == .needsLook ? BridgeTheme.warning : BridgeTheme.textSecondary)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            line(ask.title, font: BridgeFont.bodyMedium)
                            line(ask.from, tone: BridgeTheme.textTertiary, font: BridgeFont.caption)
                        }
                    }
                    line(ask.detail, tone: BridgeTheme.textSecondary, font: BridgeFont.secondary).padding(.leading, 24)
                    if !ask.options.isEmpty {
                        line("Options: " + ask.options.joined(separator: " · "), tone: BridgeTheme.textTertiary, font: BridgeFont.caption).padding(.leading, 24)
                    }
                    if let undo = ask.canBeUndone, ask.kind == .proposal {
                        line(undo ? "Can be undone" : "Can’t be undone", tone: undo ? BridgeTheme.textTertiary : BridgeTheme.warning, font: BridgeFont.captionMedium)
                            .padding(.leading, 24)
                    }
                    if let how = ask.howToAnswer {
                        line(how, tone: BridgeTheme.textTertiary, font: BridgeFont.caption).padding(.leading, 24)
                    }
                }
                .accessibilityElement(children: .combine)
                if ask.id != bridge.asks.last?.id { Divider().background(BridgeTheme.separator) }
            }
        }
    }

    private func position(_ bridge: ProjectBridge) -> some View {
        card("Where the work stands", icon: "mappin.and.ellipse", subtitle: "Against the last verified deployment",
             info: "A fix is a recorded production release whose revision Git can find. A commit is covered when a fixed revision contains it. Commits no fix contains may be fine, but nothing recorded has checked them in production yet. Git ancestry is the only test, so a change copied into a release another way still counts as uncovered.",
             id: "position") {
            if let position = bridge.position {
                line(position.headline)
                ForEach(Array(position.lines.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: row.worktree.name).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                            Text(verbatim: row.summary).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                        }
                        if let caveat = row.caveat { line(caveat, tone: BridgeTheme.textTertiary, font: BridgeFont.caption) }
                    }
                    .accessibilityElement(children: .combine)
                }
            } else if isReading && profile != nil {
                line("Comparing checkouts with the last recorded release…", tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
            } else {
                line("This project has no profile, so there is no recorded deployment to measure from. Add a project profile to see commits against the last verified deployment.",
                     tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
            }
        }
    }

    private func heading(_ bridge: ProjectBridge) -> some View {
        card("Where it’s heading", icon: "location.north.line",
             info: "The target comes from the project’s plan and is a date someone chose, not a forecast. The next steps are what each agent’s latest note says; a note is shown with how much has moved since it was written.",
             id: "heading") {
            let heading = bridge.heading
            if heading.isEmpty {
                line("No plan is recorded and no agent has left a next step.", tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
            }
            if let summary = heading.summary { line(summary) }
            if let target = heading.target {
                line("Target: " + target, tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
                if heading.targetPassed { line("The target date has passed and the plan hasn’t been confirmed.", tone: BridgeTheme.warning, font: BridgeFont.secondary) }
            }
            if !heading.targets.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(heading.targets, id: \.self) { line($0, tone: BridgeTheme.textSecondary, font: BridgeFont.secondary) }
                }
            }
            if !heading.agentsSay.isEmpty {
                if heading.summary != nil || heading.target != nil { Divider().background(BridgeTheme.separator) }
                Text("Agents say next").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                ForEach(heading.agentsSay) { next in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            agentMark(next.agent)
                            Text(verbatim: next.agent).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                            Text(verbatim: "note from " + next.age).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                        }
                        if let caveat = next.caveat { currencyLabel(caveat, outOfDate: next.mayBeOutOfDate) }
                        ForEach(next.items, id: \.self) { line("• " + $0, font: BridgeFont.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func changes(_ bridge: ProjectBridge) -> some View {
        let changes = bridge.changes
        return card("What changed", icon: "clock.arrow.circlepath", subtitle: "Last \(changes.days) days",
                    info: "Entries agents and people wrote in the ship’s log. “Said it checked” is the author’s own account of what it checked and how; the Hub hasn’t re-run it.",
                    id: "changes") {
            if changes.total == 0 {
                line("Nothing was logged in the last \(changes.days) days.", tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
            } else {
                line("\(plural(changes.handovers, "hand-over")) · \(plural(changes.decisions, "decision"))", tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
            }
            ForEach(changes.entries) { change in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: change.kind.rawValue).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(BridgeTheme.textTertiary.opacity(0.18), in: Capsule())
                        Text(verbatim: "\(change.agent) · \(change.when)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    }
                    line(change.summary, font: BridgeFont.secondary)
                    if let detail = change.detail { line(detail, tone: BridgeTheme.textSecondary, font: BridgeFont.caption) }
                    ForEach(change.checked, id: \.self) { line("Said it checked: " + $0, tone: BridgeTheme.textTertiary, font: BridgeFont.caption) }
                }
                .accessibilityElement(children: .combine)
            }
            if changes.total > changes.entries.count {
                line("\(changes.total - changes.entries.count) more in the log", tone: BridgeTheme.textTertiary, font: BridgeFont.caption)
            }
        }
    }

    private func watch(_ bridge: ProjectBridge) -> some View {
        card("Who last worked here", icon: "person.2",
             info: "Each agent’s latest end-of-watch note, with its age and the commits that landed after the revision it records. The newest note isn’t necessarily the current state, so a note that work has moved past is marked. Recently active sessions come from the Hub’s last collection, not a live feed.",
             id: "watch") {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                activeRows(ProjectBridge.recentlyObserved(sessions: sessions, project: key, now: timeline.date))
            }
            if bridge.watches.isEmpty {
                line(bridge.reading.entries == 0 ? "No agent has left an end-of-watch note here yet." : "No end-of-watch note was found.", tone: BridgeTheme.textSecondary, font: BridgeFont.secondary)
                if let start = bridge.reading.howToStart { line(start, tone: BridgeTheme.textTertiary, font: BridgeFont.caption).textSelection(.enabled) }
            }
            ForEach(bridge.watches) { watch in
                watchNote(watch)
                if watch.id != bridge.watches.last?.id { Divider().background(BridgeTheme.separator) }
            }
        }
    }

    @ViewBuilder private func activeRows(_ active: [ProjectBridge.Active]) -> some View {
            if !active.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Active recently").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                    ForEach(active) { session in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            agentMark(session.agent)
                            Text(verbatim: session.agent).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                            Text(verbatim: session.title).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(verbatim: session.age).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Button("All sessions", action: openSessions).buttonStyle(.link).font(BridgeFont.caption)
                }
                Divider().background(BridgeTheme.separator)
            }
    }

    private func watchNote(_ watch: ProjectBridge.Watch) -> some View {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        agentMark(watch.agent)
                        Text(verbatim: watch.agent).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                        Text(verbatim: "wrote " + watch.age).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    }
                    line(watch.summary, font: BridgeFont.secondary)
                    currencyLabel(watch.currencyText, outOfDate: watch.mayBeOutOfDate)
                    if !(watch.halfDone.isEmpty && watch.next.isEmpty && watch.unsure.isEmpty) {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                noteList("Half done", watch.halfDone)
                                noteList("Next", watch.next)
                                noteList("Unsure", watch.unsure)
                            }
                            .padding(.top, 4)
                        } label: {
                            Text("What it left open").font(BridgeFont.captionMedium)
                        }
                        .disclosureGroupStyle(BridgeDisclosureStyle())
                    }
                }
                .accessibilityElement(children: .contain)
    }

    private func forecast(_ bridge: ProjectBridge) -> some View {
        card("When it arrives", icon: "calendar.badge.clock", info: bridge.forecast.why, id: "forecast") {
            line(bridge.forecast.headline, tone: BridgeTheme.textSecondary, font: BridgeFont.bodyMedium)
        }
    }

    private func reading(_ bridge: ProjectBridge) -> some View {
        let reading = bridge.reading
        return VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(reading.notes.enumerated()), id: \.offset) { _, note in line(note, tone: BridgeTheme.textTertiary, font: BridgeFont.caption) }
                    if reading.hiddenNotes > 0 { line("\(reading.hiddenNotes) more not shown", tone: BridgeTheme.textTertiary, font: BridgeFont.caption) }
                }
                .padding(.top, 4)
            } label: {
                Text("How this was read · \(plural(reading.entries, "entry", plural: "entries")) from \(plural(reading.worktrees, "folder"))"
                     + (reading.notes.isEmpty ? "" : " · \(plural(reading.notes.count + reading.hiddenNotes, "note"))"))
                    .font(BridgeFont.captionMedium)
            }
            .disclosureGroupStyle(BridgeDisclosureStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("bridge.project-bridge.reading")
    }

    // MARK: Pieces

    @ViewBuilder private func agentMark(_ agent: String) -> some View {
        let key = ["claude", "codex", "gemini", "grok"].first { agent.lowercased().hasPrefix($0) }
        if let key { AgentAvatar(name: key, size: 16) } else { Image(systemName: "person.crop.circle").font(.system(size: 14)).foregroundStyle(BridgeTheme.textTertiary) }
    }

    /// How far the work has moved since a note: amber only when it has, so the
    /// note may be out of date; plain when nothing can be said either way.
    private func currencyLabel(_ text: String, outOfDate: Bool) -> some View {
        Label {
            Text(verbatim: text + (outOfDate ? " · may be out of date" : ""))
        } icon: {
            Image(systemName: outOfDate ? "exclamationmark.triangle" : "info.circle")
        }
        .font(BridgeFont.caption)
        .foregroundStyle(outOfDate ? BridgeTheme.warning : BridgeTheme.textTertiary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func noteList(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                ForEach(items, id: \.self) { item in line("• " + item, tone: BridgeTheme.textSecondary, font: BridgeFont.caption) }
            }
        }
    }

    private func plural(_ count: Int, _ one: String, plural many: String? = nil) -> String {
        "\(count) \(count == 1 ? one : (many ?? one + "s"))"
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a project").font(BridgeFont.title).foregroundStyle(BridgeTheme.textPrimary)
            Text("The Bridge shows one project at a time: where it stands, where it is heading and what needs you.")
                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            let rows = chooserRows
            if rows.projects.isEmpty && rows.scratch.isEmpty {
                Text("No projects are known yet. Open a project in Agent Hub or add a project profile.")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary)
            }
            ProjectChooserView(projects: rows.projects, scratch: rows.scratch, rowIdentifier: "bridge.project-bridge.choose") { project = $0.path }
        }
        .task { if loaded == nil { await loadProfiles() } }
    }

    /// The catalog's rows, with this page's profile names laid over them; before the catalog exists, the profiles and the folders the Hub knows.
    private var chooserRows: (projects: [ProjectCatalog.Entry], scratch: [ProjectCatalog.Entry]) {
        let profiles = loaded?.profiles ?? [:]
        func profile(_ path: String) -> ProjectProfile? { profiles[path] ?? profiles[ProjectProfileStore.canonical(path)] }
        var rows: [ProjectCatalog.Entry] = []
        var seen = Set<String>()
        if catalog.all.isEmpty {
            rows = profiledEntries.map { .placeholder(path: $0.path, name: $0.label, profile: true, showcase: profiles[$0.path]?.showcase != nil) }
            seen = Set(rows.map { ProjectProfileStore.canonical($0.path) })
            rows += knownProjects.filter { !seen.contains(ProjectProfileStore.canonical($0.path)) }.map { .placeholder(path: $0.path, name: $0.label) }
        } else {
            for var entry in catalog.projects {
                if let found = profile(entry.path) { entry.hasProfile = true; entry.hasShowcase = found.showcase != nil; entry.name = found.name; entry.nameSource = .profile }
                else { entry.hasProfile = false; entry.hasShowcase = false }
                seen.insert(ProjectProfileStore.canonical(entry.path)); rows.append(entry)
            }
            rows += profiledEntries.filter { !seen.contains(ProjectProfileStore.canonical($0.path)) }
                .map { .placeholder(path: $0.path, name: $0.label, profile: true, showcase: profiles[$0.path]?.showcase != nil) }
        }
        return (rows.filter(\.hasShowcase) + rows.filter { $0.hasProfile && !$0.hasShowcase } + rows.filter { !$0.hasProfile }, catalog.scratch)
    }

    private var profiledEntries: [(path: String, label: String)] {
        (loaded?.profiles ?? [:]).map { (path: $0.key, label: $0.value.name) }.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    // MARK: Loading

    private func loadProfiles() async {
        loaded = await Task.detached(priority: .utility) { ProjectProfileStore.load() }.value
    }

    /// Reads off the main thread: the log folder, read-only Git and the profile's files.
    private func read() async {
        readTask?.cancel()
        guard project != "all" else { isReading = false; return }
        let path = project, key = key
        let firstRead = current?.value == nil
        isReading = true
        let task = Task {
            let store = await Task.detached(priority: .utility) { ProjectProfileStore.load() }.value
            let profile = store.profiles[path] ?? store.profiles[key]
            guard !Task.isCancelled, project == path else { return }
            let now = Date()
            let (handover, brief) = await Task.detached(priority: .utility) {
                let overview = profile.map { ProjectOverview.build(profile: $0, readings: [], now: now) }
                return (overview?.handover, CaptainBrief(overview: overview, profile: profile, now: now))
            }.value
            guard !Task.isCancelled, project == path else { return }
            // Never blank a previous reading on refresh. On entry, unpin the
            // checkpoint from potentially slow cross-checkout ancestry reads.
            if firstRead, profile != nil {
                loaded = store
                bridge = Reading(key: key, value: nil, readAt: now, brief: brief, incomplete: false, reviews: nil)
            }
            let scope = await ProjectLogScope.resolve(project: key, profile: profile)
            guard !Task.isCancelled else { return }
            async let logs = ProjectBridgeReader().read(scope.worktrees)
            async let reviews = try? CommitReview.recent(project: key, scope: scope)
            let paths = [profile?.project ?? key] + scope.worktrees.map(\.path)
            let (result, items) = await (logs, reviews)
            guard !Task.isCancelled, project == path else { return }
            var value = ProjectBridge.build(name: profile?.name ?? (key as NSString).lastPathComponent, zone: profile?.zone ?? .current, position: nil,
                                            log: result.log, handover: handover, currency: result.currency, sessions: sessions, paths: paths, now: now)
            loaded = store
            if firstRead || profile == nil {
                bridge = Reading(key: key, value: value, readAt: now, brief: brief, incomplete: scope.incomplete, reviews: items)
            }
            if let profile {
                let readings = await PositionFixReader().read(profile)
                guard !Task.isCancelled, project == path else { return }
                value.position = PositionFix.build(profile: profile, readings: readings, now: Date())
                bridge = Reading(key: key, value: value, readAt: now, brief: brief, incomplete: scope.incomplete, reviews: items)
            }
        }
        readTask = task
        await task.value
        if !task.isCancelled { isReading = false }
    }
}
