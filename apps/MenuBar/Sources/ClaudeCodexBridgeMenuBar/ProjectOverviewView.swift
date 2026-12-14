import AppKit
import BridgeCore
import SwiftUI

/// Project overview: what people can use today, what moved or is in
/// development, and what needs attention before the next milestone. Facts come
/// from the operator's private profile; every statement shows its source and
/// the date it was observed. Read-only: the only side effects are reading the
/// profile folder and read-only Git in the profile's worktrees.
struct ProjectOverviewView: View {
    /// The shared project filter ("all" or a canonical path).
    @Binding var project: String
    /// Kept by the Hub, so a temporary trip to Activity does not reset it.
    @Binding var presentation: ProjectOverviewPresentation
    var scrollMemory: ProjectOverviewScrollMemory
    var workstreamPreparation: WorkstreamPreparation
    /// Other projects the Hub knows about (path, display name), offered after the profiled ones.
    var knownProjects: [(path: String, label: String)] = []
    /// The one project list (see `ProjectCatalog`). Empty until it is built, and for a dated replay, which shows only its own profile.
    var catalog: ProjectCatalog = .empty
    var openBrief: () -> Void = {}
    /// The Hub's sessions, for "nearby work" on the timeline only.
    var sessions: [ActivitySession] = []
    /// When `sessions` was collected; keys the timeline's nearby-work count.
    var sessionsCollectedAt: Date = .distantPast
    var activityRevision: UInt64 = 0
    var isCurrentActivityRevision: @MainActor (UInt64) -> Bool = { _ in false }
    var activitySources: [ActivitySourceHealth] = []
    /// The initial activity snapshot may intentionally be deferred at startup.
    var activityIsPartial: Bool = false
    var openSessions: () -> Void = {}
    /// Opens one explicitly selected native session; the caller makes its
    /// Activity scope broad enough to show historical and orphan sessions.
    var openSession: @MainActor (String, WorkstreamNavigationContext) -> Void = { _, _ in }
    var openOutcomeTurn: @MainActor (ProjectMilestoneEvidence.Target, WorkstreamNavigationContext) -> Bool = { _, _ in false }

    @State private var loaded: ProjectProfileStore.Loaded?
    @State private var datedReplayProblem = false
    /// Worktree readings by project path, so a slow read can never show under another project.
    @State private var readings: [String: [WorktreeReading]] = [:]
    @State private var readingsRevision = 0
    @State private var loadRevision = 0
    @State private var readTask: Task<Void, Never>?
    @State private var isReading = false
    @State private var built: (key: String, overview: ProjectOverview)?
    @State private var revealError: String?
    @State private var lastBrief: (key: String, date: Date?)?
    @State private var nearby: (key: String, value: NearbyWork)?
    @State private var frozenWorkstreams: ProjectWorkstreamSnapshot?
    @State private var reviewedSources: (project: String, revision: Date)?
    @State private var contentWidth: CGFloat = 0
    @State private var didPreviewEvidence = false

    /// The profile's key for the shared project, when it has one.
    private var selectedKey: String? {
        guard let loaded, project != "all" else { return nil }
        if loaded.profiles[project] != nil { return project }
        let canonical = ProjectProfileStore.canonical(project)
        return loaded.profiles[canonical] != nil ? canonical : nil
    }
    private var profile: ProjectProfile? { selectedKey.flatMap { loaded?.profiles[$0] } }
    private var presentationKey: String { project == "all" ? "all" : ProjectProfileStore.canonical(project) }
    private var window: ProjectOverview.Window { presentation.entry(for: presentationKey).window ?? .sinceLastBrief }
    private var windowBinding: Binding<ProjectOverview.Window> {
        let key = presentationKey
        return Binding(get: { presentation.entry(for: key).window ?? .sinceLastBrief },
                       set: { presentation.setWindow($0, for: key) })
    }
    private var relatedExpandedBinding: Binding<Bool> {
        let key = presentationKey
        return Binding(get: { presentation.entry(for: key).relatedExpanded },
                       set: { presentation.setRelatedExpanded($0, for: key) })
    }
    private var overview: ProjectOverview? {
        guard let selectedKey, let built, built.key == selectedKey else { return nil }
        return built.overview
    }
    private var readAt: Date? { selectedKey.flatMap { readings[$0] }?.map(\.readAt).max() }
    private var scrollContentReady: Bool {
        if ProjectOverviewDatedReplay.isRequested { return overview != nil }
        guard let key = selectedKey, let profile, let overview,
              lastBrief?.key == key else { return false }
        guard ProjectOverviewScrollState.sourcesReady(required: !(profile.sourceObservers ?? []).isEmpty,
                project: key, revision: overview.builtAt, reviewedProject: reviewedSources?.project,
                reviewedRevision: reviewedSources?.revision) else { return false }
        // The partial layout can be shorter than the saved full layout. Do
        // not clamp and commit its offset before accounting has arrived.
        if activityIsPartial { return false }
        guard let frozenWorkstreams else { return false }
        let from = overview.windowStart(window, lastBrief: lastBrief?.date)
        return frozenWorkstreams.matches(profile: profile, from: from, to: overview.builtAt,
                                         sourceSnapshotAt: sessionsCollectedAt, sourceRevision: activityRevision)
    }

    private struct BuildKey: Hashable { var path: String?; var load: Int; var read: Int }
    private struct NearbyKey: Hashable { var path: String?; var built: Date?; var sessions: Int; var newest: Date?; var revision: UInt64; var partial: Bool }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let profile, let cutoff = ProjectOverviewDatedReplay.cutoff {
                    Label("Dated replay · " + ProjectMemoryAssumptionsSection.timestamp(cutoff, zone: profile.zone),
                          systemImage: "clock.arrow.circlepath")
                        .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
                }
                if let overview, let profile {
                    // Put the recorded deployment before the decision rows.
                    // Profiles without these deliverables retain their four-answer summary.
                    let first = OverviewAnswerPolicy.decisionFirst(kinds: (profile.memoryDecisions ?? []).map(\.kind))
                    OverviewAnswers(overview: overview, columns: answerColumns, jump: { jump($0, proxy) }, decisionFirst: first,
                                    sideWidth: isWide ? BridgePageLayout.sideWidth(contentWidth) : 0,
                                    databaseEvidence: first ? databaseEvidenceControl(profile, overview) : nil,
                                    banner: profile.showcase.map { AnyView(ProjectShowcaseView(showcase: $0, wide: contentWidth >= 980)) }) { heroControls }
                } else {
                    header
                }
                if datedReplayProblem {
                    Label("This dated fixture did not match its approved inputs. No Overview was rendered.", systemImage: "exclamationmark.triangle")
                        .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.warning)
                } else if loaded == nil {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading profiles…").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary) }
                } else if project == "all" {
                    chooser
                } else if profile == nil {
                    emptyState
                } else if let overview, let profile {
                    if let handover = overview.handover {
                        let key = presentationKey
                        ProjectHandoverSection(project: profile.project, handover: handover, zone: overview.zone,
                                               wide: contentWidth >= 800,
                                               checksExpanded: Binding(
                                                get: { presentation.entry(for: key).handoverChecksExpanded },
                                                set: { presentation.setHandoverChecksExpanded($0, for: key) }
                                               )) { jump(.milestones, proxy) }
                            .id([key, handover.plan.documentPath, handover.plan.documentSHA256])
                    }
                    // Tier 2: what is being delivered and what moved, side by side on a wide page.
                    let changes = OverviewChangesSection(overview: overview, lastBrief: lastBrief?.key == selectedKey ? lastBrief?.date : nil,
                                                         openBrief: { if !ProjectOverviewDatedReplay.isRequested { openBrief() } }, window: windowBinding)
                    // The side column carries what moved, what could go wrong and
                    // how the project got here, so the deliverables never stand
                    // beside an empty column.
                    let memory = hasMemory(profile)
                    if memory && !isWide {
                        // One column: what moved comes first, it is short.
                        changes
                        memorySection(profile, overview, proxy: proxy)
                    } else if memory {
                        columns { memorySection(profile, overview, proxy: proxy) } side: {
                            changes
                            if isWide {
                                OpenRisksSection(risks: overview.risks).id(OverviewAnchor.risks)
                                historyGroup(overview, visible: 4)
                            }
                        }
                    } else {
                        changes
                    }
                    // Tier 3: the evidence. Wide: how things stand on the left,
                    // what is due and what could go wrong on the right.
                    OverviewDetailsBar(anchors: anchors(overview)) { jump($0, proxy) }
                    if isWide {
                        columns {
                            productionGroup(overview)
                            autonomyGroup(overview, editorial: false)
                            developmentSection(overview).id(OverviewAnchor.development)
                            if !ProjectOverviewDatedReplay.isRequested { workstreamsGroup(profile, overview, costs: false) }
                        } side: {
                            watchlistSection(overview, proxy: proxy).id(OverviewAnchor.milestones)
                            if !memory {
                                OpenRisksSection(risks: overview.risks).id(OverviewAnchor.risks)
                            }
                            editorialGroup(overview)
                            if !memory { historyGroup(overview) }
                            if !overview.costs.isEmpty { ProjectCostContextSection(rows: overview.costs) }
                        }
                    } else {
                        productionGroup(overview)
                        watchlistSection(overview, proxy: proxy).id(OverviewAnchor.milestones)
                        autonomyGroup(overview)
                        OpenRisksSection(risks: overview.risks).id(OverviewAnchor.risks)
                        developmentSection(overview).id(OverviewAnchor.development)
                        if !ProjectOverviewDatedReplay.isRequested { workstreamsGroup(profile, overview) }
                        historyGroup(overview)
                    }
                    if !ProjectOverviewDatedReplay.isRequested {
                        let key = presentationKey
                        DisclosureGroup(isExpanded: Binding(get: { presentation.entry(for: key).snapshotsExpanded },
                                                            set: { presentation.setSnapshotsExpanded($0, for: key) })) {
                            if presentation.entry(for: key).snapshotsExpanded && activityIsPartial {
                                Text("Activity is still loading; snapshot comparison will be available when accounting is ready.")
                                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                            } else if presentation.entry(for: key).snapshotsExpanded {
                                OverviewSnapshotsView(project: selectedKey ?? project, overview: overview, profile: profile,
                                          accountingFrom: overview.windowStart(window, lastBrief: lastBrief?.key == selectedKey ? lastBrief?.date : nil),
                                          accountingSnapshotAt: sessionsCollectedAt, accountingRevision: activityRevision,
                                          workstreams: $frozenWorkstreams)
                            }
                        } label: {
                            Label("Saved overviews", systemImage: "clock.arrow.circlepath")
                                .font(BridgeFont.heading)
                        }
                        .id(OverviewAnchor.snapshots)
                    }
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Building the overview…").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary) }
                }
                problemsList
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disclosureGroupStyle(BridgeDisclosureStyle())
            .readWidth($contentWidth)
            .bridgePageContent()
            .background(ProjectOverviewScrollProbe(project: project == "all" ? nil : presentationKey,
                                                   ready: scrollContentReady, memory: scrollMemory))
        }
        .task(id: overview?.builtAt) { @MainActor in
            let env = ProcessInfo.processInfo.environment
            if let key = OverviewEvidencePreview.milestoneDecisionKey(in: env) {
                await previewMilestoneDecision(key, returnToMilestone: env["BRIDGE_PROJECT_MILESTONE_RETURN_PREVIEW"] == "1", proxy: proxy)
                return
            }
            guard !didPreviewEvidence, let profile, overview != nil,
                  let key = OverviewEvidencePreview.decisionKey(in: env),
                  ProjectMemoryWidgetModel.from(profile: profile).orderedRows.contains(where: { $0.disclosureKey == key }) else { return }
            await Task.yield()
            guard !Task.isCancelled, self.profile == profile else { return }
            didPreviewEvidence = true
            presentation.setEvidenceExpanded(true, project: presentationKey, decisionKey: key)
            jump(OverviewDecisionEvidenceAnchor(decisionKey: key), proxy)
        }
        }
        .task { await loadProfiles() }
        .task(id: selectedKey) { startReading() }
        .task(id: BuildKey(path: selectedKey, load: loadRevision, read: readingsRevision)) { await rebuild() }
        .task(id: NearbyKey(path: selectedKey, built: built?.overview.builtAt, sessions: sessions.count, newest: sessionsCollectedAt, revision: activityRevision, partial: activityIsPartial)) { await rebuildNearby() }
        // Switching projects abandons a read in flight: startReading cancels it
        // (cancelling here too could race the new read and leave rows unread).
        .onChange(of: selectedKey) { _ in built = nil }
        .onDisappear { readTask?.cancel(); isReading = false }
        .accessibilityIdentifier("bridge.page.project-overview")
        .acceptanceProbe("page.project-overview")
    }

    // MARK: Layout

    private var isWide: Bool { contentWidth >= BridgePageLayout.wide }
    private var answerColumns: Int { isWide ? 4 : contentWidth >= BridgePageLayout.medium ? 2 : 1 }

    /// A flexible main column and a fixed side column on a wide page; one column otherwise.
    @ViewBuilder private func columns<Main: View, Side: View>(@ViewBuilder _ main: () -> Main, @ViewBuilder side: () -> Side) -> some View {
        if isWide {
            HStack(alignment: .top, spacing: 24) {
                // Each column keeps its own height; a short column never
                // stretches its rows to match the taller one.
                VStack(alignment: .leading, spacing: 28) { main() }.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 28) { side() }.fixedSize(horizontal: false, vertical: true)
                    .frame(width: BridgePageLayout.sideWidth(contentWidth), alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: 28) { main(); side() }
        }
    }

    private func hasMemory(_ profile: ProjectProfile) -> Bool {
        !(profile.memoryDecisions ?? []).isEmpty || profile.practiceSweepReadback != nil || profile.searchBrowserHandoff != nil
            || profile.searchAPISmoke != nil || profile.partnerImportEvidence != nil
    }

    @MainActor private func databaseEvidenceControl(_ profile: ProjectProfile, _ overview: ProjectOverview) -> ProjectMemoryDeploymentEvidenceButton {
        let releases = overview.production.prefix(2).map(\.release)
        return ProjectMemoryDeploymentEvidenceButton(profile: profile, displayed: releases) { expected, rows in
            selectedKey == ProjectProfileStore.canonical(expected.project) && self.profile == expected &&
                self.overview?.production.prefix(2).map(\.release) == rows
        }
    }

    private func memorySection(_ profile: ProjectProfile, _ overview: ProjectOverview, proxy: ScrollViewProxy) -> some View {
        let link = activeMilestoneReturn(profile, overview)
        return ProjectMemoryProfileSection(profile: profile, presentation: $presentation, presentationProjectKey: presentationKey,
            activityRevision: activityRevision, overviewRevision: overview.builtAt, sourceRefreshRevision: UInt64(loadRevision),
            jumpToChecks: { jump(.decisionChecks, proxy) },
            jumpToDeliverableEvidence: { jump(OverviewDecisionEvidenceAnchor(decisionKey: $0), proxy) },
            isCurrentProfile: { expected in
                selectedKey == ProjectProfileStore.canonical(expected.project) && self.profile == expected
            }, isCurrentSourceRevision: { expected in
                UInt64(loadRevision) == expected
            }, isCurrentReadbackKey: { expected in
                selectedKey == ProjectProfileStore.canonical(expected.profile.project) && self.profile == expected.profile &&
                isCurrentActivityRevision(expected.activityRevision) && self.overview?.builtAt == expected.overviewRevision
            }, isCurrentOverview: { expected, revision in
                selectedKey == ProjectProfileStore.canonical(expected.project) && self.profile == expected &&
                self.overview?.builtAt == revision
            }, milestoneReturnKey: link?.decisionKey, returnToMilestone: { key in
                returnToMilestone(fromDecision: key, proxy: proxy)
            })
    }

    private func activeMilestoneReturn(_ profile: ProjectProfile, _ overview: ProjectOverview) -> ProjectMemoryMilestoneDecisionLink.Target? {
        guard let link = presentation.entry(for: presentationKey).milestoneReturn,
              overview.watchlist.contains(where: { $0.milestone == link.milestone }),
              ProjectMemoryMilestoneDecisionLink.candidate(for: link.milestone, in: profile) == link else { return nil }
        return link
    }

    @MainActor private func openMilestoneDecision(_ link: ProjectMemoryMilestoneDecisionLink.Target,
                                                  profile expected: ProjectProfile, revision: Date, proxy: ScrollViewProxy) -> Bool {
        guard selectedKey == ProjectProfileStore.canonical(expected.project), profile == expected,
              let overview, overview.builtAt == revision,
              overview.watchlist.contains(where: { $0.milestone == link.milestone }),
              ProjectMemoryMilestoneDecisionLink.candidate(for: link.milestone, in: expected) == link else { return false }
        let project = presentationKey
        presentation.followMilestone(link, project: project)
        guard presentation.entry(for: project).milestoneReturn == link else { return false }
        jump(OverviewDecisionEvidenceAnchor(decisionKey: link.decisionKey), proxy)
        return true
    }

    @MainActor private func returnToMilestone(fromDecision key: String, proxy: ScrollViewProxy) {
        guard let profile, let overview, let link = activeMilestoneReturn(profile, overview), link.decisionKey == key else { return }
        presentation.setMilestoneExpanded(true, for: presentationKey, key: ProjectOverviewMilestoneDetailKey(link.milestone))
        presentation.clearMilestoneReturn(project: presentationKey)
        jump(to: link.anchor, proxy)
    }

    /// Isolated capture uses the same pinned line and scoped navigation path
    /// as the button. It never opens Finder or an agent session.
    @MainActor private func previewMilestoneDecision(_ decisionKey: String, returnToMilestone: Bool, proxy: ScrollViewProxy) async {
        guard !didPreviewEvidence, let expected = profile, let overview else { return }
        let revision = overview.builtAt
        let links = overview.watchlist.compactMap { ProjectMemoryMilestoneDecisionLink.candidate(for: $0.milestone, in: expected) }
            .filter { $0.decisionKey == decisionKey }
        guard links.count == 1, let link = links.first else { return }
        try? await Task.sleep(for: .milliseconds(750))
        guard !Task.isCancelled else { return }
        let verified = await ProjectMemoryReadPool.shared.perform {
            ProjectMemoryContextPreview.profileIsCurrent(expected) &&
            ProjectMemoryMilestoneDecisionLink.isVerified(link, in: expected) &&
            ProjectMemoryContextPreview.profileIsCurrent(expected)
        }
        guard !Task.isCancelled, case .success(true) = verified,
              openMilestoneDecision(link, profile: expected, revision: revision, proxy: proxy) else { return }
        didPreviewEvidence = true
        if returnToMilestone {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, profile == expected, self.overview?.builtAt == revision else { return }
            self.returnToMilestone(fromDecision: decisionKey, proxy: proxy)
        }
    }

    private func productionGroup(_ overview: ProjectOverview) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            productionSection(overview)
            if let sources = profile?.sourceObservers, !sources.isEmpty {
                ProjectSourceReviewSection(project: selectedKey ?? project, observers: sources, revision: overview.builtAt,
                                           timeZone: overview.zone, onReviewed: { key, revision in
                    guard selectedKey == key, self.overview?.builtAt == revision else { return }
                    reviewedSources = (key, revision)
                })
            }
        }.id(OverviewAnchor.production)
    }

    private func autonomyGroup(_ overview: ProjectOverview, editorial: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if !overview.stages.isEmpty { AutonomyStagesSection(stages: overview.stages) }
            if editorial { editorialGroup(overview) }
        }.id(OverviewAnchor.autonomy)
    }

    @ViewBuilder private func editorialGroup(_ overview: ProjectOverview) -> some View {
        if let profile, !overview.editorial.isEmpty {
            EditorialFlowSection(rows: overview.editorial, profile: profile, revision: overview.builtAt)
        }
    }

    private func workstreamsGroup(_ profile: ProjectProfile, _ overview: ProjectOverview, costs: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            ProjectWorkstreamSection(profile: profile, sessions: sessions, activityIsPartial: activityIsPartial, snapshotAt: sessionsCollectedAt, snapshotRevision: activityRevision,
                                     sources: activitySources,
                                     from: overview.windowStart(window, lastBrief: lastBrief?.key == selectedKey ? lastBrief?.date : nil),
                                     to: overview.builtAt, openSession: openScopedSession, frozenAccounting: $frozenWorkstreams,
                                     relatedExpanded: relatedExpandedBinding, preparation: workstreamPreparation, windowSelection: window.rawValue)
            if costs, !overview.costs.isEmpty { ProjectCostContextSection(rows: overview.costs) }
        }.id(OverviewAnchor.workstreams)
    }

    @ViewBuilder private func historyGroup(_ overview: ProjectOverview, visible: Int? = 4) -> some View {
        if !overview.timeline.isEmpty {
            let key = presentationKey
            HowWeGotHereSection(overview: overview, nearby: !activityIsPartial && nearby?.key == selectedKey ? nearby?.value : nil,
                                openSessions: openSessions, visible: visible, includesNearbyActivity: !ProjectOverviewDatedReplay.isRequested,
                                showsAll: Binding(get: { presentation.entry(for: key).historyExpanded },
                                                  set: { presentation.setHistoryExpanded($0, for: key) }))
                .id(OverviewAnchor.history)
        }
    }

    @MainActor private func jump(_ anchor: OverviewAnchor, _ proxy: ScrollViewProxy) {
        if anchor == .snapshots {
            presentation.setSnapshotsExpanded(true, for: presentationKey)
        }
        jump(to: anchor, proxy)
    }

    @MainActor private func jump(_ anchor: OverviewDecisionEvidenceAnchor, _ proxy: ScrollViewProxy) {
        jump(to: anchor, proxy)
    }

    @MainActor private func jump<ID: Hashable>(to anchor: ID, _ proxy: ScrollViewProxy) {
        scrollMemory.cancelPending(project: presentationKey)
        if BridgeTheme.reduceMotion { proxy.scrollTo(anchor, anchor: .top) }
        else { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(anchor, anchor: .top) } }
    }

    /// SwiftUI view values can be captured before an async evidence read.
    /// Read the live @State/@Binding storage again before forwarding the
    /// request, so an old project or selected window cannot open a session.
    @MainActor
    private func openScopedSession(_ id: String, _ expected: WorkstreamNavigationContext) {
        guard scopeIsCurrent(expected) else { return }
        openSession(id, expected)
    }
    @MainActor
    private func scopeIsCurrent(_ expected: WorkstreamNavigationContext) -> Bool {
        guard selectedKey == ProjectProfileStore.canonical(expected.profile.project),
              let currentProfile = profile, currentProfile == expected.profile,
              let currentOverview = overview,
              currentOverview.builtAt == expected.to,
              currentOverview.windowStart(window, lastBrief: lastBrief?.key == selectedKey ? lastBrief?.date : nil) == expected.from
        else { return false }
        return true
    }

    /// The details present for this profile, in reading order.
    private func anchors(_ overview: ProjectOverview) -> [OverviewAnchor] {
        OverviewAnchor.allCases.filter { anchor in
            switch anchor {
            case .decisionChecks: return profile.map(hasMemory) ?? false
            case .history: return !overview.timeline.isEmpty
            case .snapshots: return !ProjectOverviewDatedReplay.isRequested
            case .workstreams: return profile != nil && !ProjectOverviewDatedReplay.isRequested
            default: return true
            }
        }
    }

    // MARK: Loading

    private func loadProfiles() async {
        let value = await Task.detached(priority: .utility) { () -> ProjectProfileStore.Loaded? in
            switch ProjectOverviewDatedReplay.mode {
            case .live: return ProjectProfileStore.load()
            case .invalid: return nil
            case .fixture(let checkpoint):
                let path = checkpoint.manifest.profile.path
                let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
                let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.filter { $0.hasSuffix(".json") }
                guard names == [(path as NSString).lastPathComponent], let expected = checkpoint.verifiedProfile() else { return nil }
                let result = ProjectProfileStore.load(from: directory)
                guard result.problems.isEmpty, result.profiles.count == 1, result.profiles.values.first == expected,
                      ProjectOverviewDatedReplay.matchesPin(checkpoint.manifest.profile) else { return nil }
                return result
            }
        }.value
        guard !Task.isCancelled else { return }
        datedReplayProblem = value == nil
        loaded = value; loadRevision += 1
        if ProjectOverviewDatedReplay.isRequested {
            PerfTrace.mark("dated-replay-profile", detail: value == nil ? "rejected" : "admitted")
        }
    }

    private func startReading() {
        readTask?.cancel()
        guard !ProjectOverviewDatedReplay.isRequested, let key = selectedKey, let profile else { isReading = false; return }
        isReading = true
        readTask = Task {
            let result = await WorktreeReader().read(profile)
            guard !Task.isCancelled else { return }
            readings[key] = result; readingsRevision += 1; isReading = false
        }
    }

    private func refresh() {
        guard !ProjectOverviewDatedReplay.isRequested else { return }
        readTask?.cancel()
        isReading = true
        readTask = Task {
            let value = await Task.detached(priority: .utility) { ProjectProfileStore.load() }.value
            guard !Task.isCancelled else { return }
            loaded = value; loadRevision += 1
            guard let key = selectedKey, let fresh = value.profiles[key] else { isReading = false; return }
            let result = await WorktreeReader().read(fresh)
            guard !Task.isCancelled else { return }
            readings[key] = result; readingsRevision += 1; isReading = false
        }
    }

    /// Builds off the main thread: the model stats every source file.
    private func rebuild() async {
        guard let key = selectedKey, let profile else { return }
        let current = readings[key] ?? []
        let value = await Task.detached(priority: .utility) { ProjectOverview.build(profile: profile, readings: current, now: ProjectOverviewDatedReplay.now) }.value
        guard !Task.isCancelled else { return }
        built = (key, value)
        if ProjectOverviewDatedReplay.isRequested {
            PerfTrace.mark("dated-replay-overview", detail: "built releaseRows=\(value.production.count) timelineRows=\(value.timeline.count)")
        }
        let saved: Date? = ProjectOverviewDatedReplay.isRequested ? nil :
            await Task.detached(priority: .utility) { BriefJournal.shared.entries(project: key).map(\.savedAt).max() }.value
        guard !Task.isCancelled, selectedKey == key else { return }
        // Resolve only an unset default. A user can choose a window while
        // the brief lookup is in flight, and that choice must survive it.
        presentation.resolveDefault(hasSavedBrief: saved != nil, for: key)
        lastBrief = (key, saved)
    }

    /// Sessions per day for the timeline, off the main thread.
    private func rebuildNearby() async {
        guard !activityIsPartial, !ProjectOverviewDatedReplay.isRequested, let key = selectedKey, let profile,
              let overview, let first = overview.timeline.first?.date else { return }
        let paths = [profile.project] + (profile.worktrees ?? []).map(\.path)
        let sessions = sessions, zone = overview.zone
        let range = first.addingTimeInterval(-2 * 86_400)...max(overview.builtAt, overview.timeline.last?.date ?? first).addingTimeInterval(86_400)
        let value = await Task.detached(priority: .utility) { NearbyWork.build(sessions: sessions, paths: paths, zone: zone, range: range) }.value
        guard !Task.isCancelled else { return }
        nearby = (key, value)
    }

    // MARK: Header

    private var profiledEntries: [(path: String, label: String)] {
        (loaded?.profiles ?? [:]).map { (path: $0.key, label: $0.value.name) }.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }
    private var otherEntries: [(path: String, label: String)] {
        let profiled = Set(profiledEntries.map(\.path))
        func isProfiled(_ path: String) -> Bool { profiled.contains(path) || profiled.contains(ProjectProfileStore.canonical(path)) }
        if catalog.all.isEmpty { return knownProjects.filter { !isProfiled($0.path) } }
        return catalog.projects.filter { !isProfiled($0.path) }.map { (path: $0.path, label: $0.name) }
    }

    /// The chooser's rows: the catalog's projects with this page's profiles laid over them, then the chats and scratch folders apart.
    /// Before the catalog exists, the profiles and the folders the Hub already knows.
    private var chooserRows: (projects: [ProjectCatalog.Entry], scratch: [ProjectCatalog.Entry]) {
        let profiles = loaded?.profiles ?? [:]
        func profile(_ path: String) -> ProjectProfile? { profiles[path] ?? profiles[ProjectProfileStore.canonical(path)] }
        var rows: [ProjectCatalog.Entry] = []
        var seen = Set<String>()
        for var entry in catalog.projects {
            if let found = profile(entry.path) {
                entry.hasProfile = true; entry.hasShowcase = found.showcase != nil; entry.name = found.name; entry.nameSource = .profile
                seen.insert(ProjectProfileStore.canonical(entry.path))
            } else { entry.hasProfile = false; entry.hasShowcase = false }
            rows.append(entry)
        }
        for item in profiledEntries where !seen.contains(ProjectProfileStore.canonical(item.path)) {
            rows.append(.placeholder(path: item.path, name: item.label, profile: true, showcase: profiles[item.path]?.showcase != nil))
        }
        if catalog.all.isEmpty {
            rows += otherEntries.map { .placeholder(path: $0.path, name: $0.label) }
        }
        let ordered = rows.filter(\.hasShowcase) + rows.filter { $0.hasProfile && !$0.hasShowcase } + rows.filter { !$0.hasProfile }
        return (ordered, catalog.scratch)
    }

    /// The profile's own key when the shared project is spelled differently (symlinks), so the menu shows its name.
    private var pickerSelection: Binding<String> {
        Binding(get: { selectedKey ?? project }, set: { project = $0 })
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Picker("Project", selection: pickerSelection) {
                    Text("All projects").tag("all")
                    if !profiledEntries.isEmpty {
                        Divider()
                        ForEach(profiledEntries, id: \.path) { Text($0.label).tag($0.path) }
                    }
                    if !otherEntries.isEmpty {
                        Divider()
                        ForEach(otherEntries, id: \.path) { Text("\($0.label) · no profile").tag($0.path) }
                    }
                    if project != "all", !profiledEntries.contains(where: { $0.path == project }), !otherEntries.contains(where: { $0.path == project }) {
                        Divider()
                        Text(catalog.entry(for: project)?.name ?? (project as NSString).lastPathComponent).tag(project)
                    }
                }.labelsHidden().frame(maxWidth: 280)
                Spacer(minLength: 8)
                if profile != nil { refreshControl }
            }
            Text("Read-only. Facts come from your profile’s sources; dates are when each was observed, not when this page refreshed.")
                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Project picker, copy and refresh, stacked at the hero's trailing edge.
    private var heroControls: some View {
        HStack(spacing: 8) {
            projectPicker.frame(width: 200)
            refreshControl
        }
    }

    private var projectPicker: some View {
        Picker("Project", selection: pickerSelection) {
            Text("All projects").tag("all")
            if !profiledEntries.isEmpty {
                Divider()
                ForEach(profiledEntries, id: \.path) { Text($0.label).tag($0.path) }
            }
            if !otherEntries.isEmpty {
                Divider()
                ForEach(otherEntries, id: \.path) { Text("\($0.label) · no profile").tag($0.path) }
            }
            if project != "all", !profiledEntries.contains(where: { $0.path == pickerSelection.wrappedValue }), !otherEntries.contains(where: { $0.path == pickerSelection.wrappedValue }) {
                Divider()
                Text(catalog.entry(for: project)?.name ?? (project as NSString).lastPathComponent).tag(project)
            }
        }.labelsHidden()
    }

    private var refreshControl: some View {
        HStack(spacing: 8) {
            if isReading { ProgressView().controlSize(.mini) }
            if let overview {
                Button {
                    let text = ProjectOverviewDatedReplay.overviewText(overview.text, asOf: ProjectOverviewDatedReplay.cutoff, zone: overview.zone)
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                } label: { Label("Copy overview", systemImage: "doc.on.doc").lineLimit(1).fixedSize() }
                    .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                    .help("Copies this overview as text, with the basis, observation age and source on every line.")
            }
            if !ProjectOverviewDatedReplay.isRequested {
                Button { refresh() } label: { Label("Refresh worktrees", systemImage: "arrow.clockwise").lineLimit(1).fixedSize() }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(isReading)
                .help("Re-reads the profile file and runs read-only Git in each worktree. Nothing is fetched or changed."
                      + (readAt.map { " Last read \($0.formatted(date: .omitted, time: .shortened))." } ?? ""))
            }
        }
    }

    // MARK: Chooser and empty state

    private var chooser: some View {
        let rows = chooserRows
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose a project").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                Text(profiledEntries.isEmpty ? "No project has a profile yet. Pick one to see how to add it."
                     : "Projects with a profile come first. One-off chats and temporary folders are kept apart below.")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            }
            ProjectChooserView(projects: rows.projects, scratch: rows.scratch) { project = $0.path }
            if rows.projects.isEmpty && rows.scratch.isEmpty { emptyFolderHelp }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No profile for this project").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
            Text("The overview reads a private profile file that you write: what is deployed, which worktrees carry development, and what is due. Nothing is guessed from activity, and nothing leaves this Mac.")
                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            emptyFolderHelp
            if !ProjectOverviewDatedReplay.isRequested {
                HStack(spacing: 8) {
                    Button { revealFolder() } label: { Label("Reveal folder", systemImage: "folder") }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                    Button("Open project brief") { openBrief() }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                }
            }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyFolderHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Profiles folder").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
            Text(ProjectProfileStore.directory.path).font(BridgeFont.mono).foregroundStyle(BridgeTheme.textPrimary).textSelection(.enabled)
            if let revealError { Text(revealError).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
        }
    }

    private func revealFolder() {
        guard !ProjectOverviewDatedReplay.isRequested else { return }
        let directory = ProjectProfileStore.directory
        do {
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            revealError = nil
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } catch {
            revealError = "Couldn’t create the folder: \(error.localizedDescription)"
        }
    }

    @ViewBuilder private var problemsList: some View {
        if let problems = loaded?.problems, !problems.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("Profile files with problems", systemImage: "exclamationmark.triangle.fill").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.warning)
                ForEach(problems.keys.sorted(), id: \.self) { name in
                    Text("\(name): \(problems[name] ?? "")").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func dueColor(_ days: Int) -> Color? { days < 0 ? BridgeTheme.danger : days <= 2 ? BridgeTheme.warning : nil }

    // MARK: In production

    private func productionSection(_ overview: ProjectOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("In production", icon: "shippingbox", count: overview.production.count)
            if overview.production.isEmpty {
                Text("The profile records no production release.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(Array(overview.production.enumerated()), id: \.offset) { _, card in
                        VStack(alignment: .leading, spacing: 6) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(card.release.service).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                                    Spacer(minLength: 4)
                                    Text(String(card.release.revision.prefix(8))).font(BridgeFont.mono).foregroundStyle(BridgeTheme.textSecondary)
                                }
                                Text(card.release.summary).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 6) {
                                    Tag(text: card.release.environment)
                                    if let migration = card.release.migration { Tag(text: "Migration \(migration)") }
                                }
                            }
                            .accessibilityElement(children: .combine)
                            EvidenceLine(evidence: card.evidence, lead: card.release.basis?.label ?? "Source")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .bridgeCard(padding: 12)
                    }
                }
            }
            if !overview.facts.isEmpty {
                OverviewSubheader(title: "What has been checked", count: overview.facts.count).padding(.top, 12)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(overview.facts.prefix(presentation.entry(for: presentationKey).factsExpanded ? overview.facts.count : 5).enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().overlay(BridgeTheme.separator) }
                        factRow(row).padding(.vertical, 9)
                    }
                    if overview.facts.count > 5 {
                        Divider().overlay(BridgeTheme.separator)
                        Button(presentation.entry(for: presentationKey).factsExpanded ? "Show fewer checks" : "Show all \(overview.facts.count) checks") {
                            let key = presentationKey
                            presentation.setFactsExpanded(!presentation.entry(for: key).factsExpanded, for: key)
                        }
                        .buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.textSecondary))
                        .padding(.vertical, 10)
                    }
                }.padding(.horizontal, 14).bridgeCard(padding: 0)
            }
        }
    }

    private func factRow(_ row: ProjectOverview.FactRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StatusBadge(status: row.fact.status)
                Text(row.fact.title).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
            }
            if let detail = row.fact.detail { Text(detail).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true) }
            if let environment = row.fact.environment { Tag(text: environment) }
            EvidenceLine(evidence: row.evidence, lead: row.fact.basis.label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    // MARK: In development

    private func developmentSection(_ overview: ProjectOverview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("In development", icon: "hammer", count: overview.development.count)
            if overview.development.isEmpty {
                Text("The profile lists no worktrees.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(overview.development.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().overlay(BridgeTheme.separator) }
                        worktreeRow(row, releases: overview.production.count).padding(.vertical, 9)
                    }
                }.padding(.horizontal, 12).bridgeCard(padding: 0)
            }
            Text(schemaCaption(overview)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
        }
    }

    /// "2 of 4 worktrees end before production's migration 0099. Worktrees never change what's in production."
    private func schemaCaption(_ overview: ProjectOverview) -> String {
        let coverage = OverviewSchemaCoverage.counts(overview.development.map { row -> Bool? in
            guard overview.productionMigration != nil, let reading = row.reading, reading.problem == nil,
                  let migration = reading.latestMigration, migration.first?.isNumber == true else { return nil }
            return row.migrationGap != nil
        })
        var parts: [String] = []
        if let migration = overview.productionMigration, coverage.comparable > 0 {
            parts.append("\(coverage.behind) of \(coverage.comparable) worktrees end before production’s migration \(migration).")
        }
        if coverage.unknown > 0 { parts.append("\(coverage.unknown) couldn’t be compared.") }
        parts.append("Worktrees never change what’s in production.")
        return parts.joined(separator: " ")
    }

    private func worktreeRow(_ row: ProjectOverview.WorktreeRow, releases: Int) -> some View {
        let relation: (String, String, Color) = {
            switch row.relation {
            case .includesProduction: return ("Built on the production commit", "checkmark.circle", BridgeTheme.success)
            case .missing(let services):
                // Naming every service only helps when some, not all, are missing.
                let which = services.count == releases ? "" : " (\(services.joined(separator: ", ")))"
                // A branch without the production commit is normal work in progress, not an alert.
                return ("Not built on the production commit\(which)", "arrow.triangle.branch", BridgeTheme.textSecondary)
            case .unknown: return ("Can’t compare with production yet", "questionmark.circle", BridgeTheme.textSecondary)
            }
        }()
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.worktree.name).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary)
                if let workstream = row.worktree.workstream { Text(workstream).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary) }
            }
            Text(row.summary).font(BridgeFont.mono).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            Label(relation.0, systemImage: relation.1).font(BridgeFont.secondaryMedium).foregroundStyle(relation.2)
            if let gap = row.migrationGap {
                Label(gap, systemImage: "arrow.triangle.branch").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Watchlist

    private func watchlistSection(_ overview: ProjectOverview, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Milestones", icon: "flag", count: overview.watchlist.count)
            if overview.watchlist.isEmpty {
                Text("The profile records no milestone.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            }
            ForEach(Array(overview.watchlist.enumerated()), id: \.offset) { index, row in
                let link = profile.flatMap { ProjectMemoryMilestoneDecisionLink.candidate(for: row.milestone, in: $0) }
                let detailKey = ProjectOverviewMilestoneDetailKey(row.milestone)
                let expanded = presentation.entry(for: presentationKey).expandedMilestones.contains(detailKey)
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(row.milestone.title).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                            Tag(text: row.dueText, color: row.isPlanningTarget ? BridgeTheme.textSecondary : dueColor(row.daysLeft))
                            if let owner = row.milestone.owner { Text("Owner: \(owner)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
                        }
                        Text(row.milestone.due).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                    Button {
                        presentation.setMilestoneExpanded(!expanded, for: presentationKey, key: detailKey)
                    } label: {
                        Label(expanded ? "Hide details" : "Show details", systemImage: expanded ? "chevron.down" : "chevron.right")
                    }
                    .buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.textSecondary))
                    .accessibilityLabel("\(expanded ? "Hide" : "Show") details for \(row.milestone.title)")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityHint("Includes commitments, outstanding proof, and source actions.")
                    if expanded {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.milestone.promises).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                        if let not = row.milestone.notPromised {
                            Text("Not promised: \(not)").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if let proof = row.milestone.missingProof, !proof.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Still to prove").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
                                ForEach(Array(proof.enumerated()), id: \.offset) { _, item in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text("•").foregroundStyle(BridgeTheme.textTertiary)
                                        Text(item).fixedSize(horizontal: false, vertical: true)
                                    }.font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                                }
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    EvidenceLine(evidence: row.evidence, lead: nil, showsAge: false)
                    if let profile {
                        if let link {
                            ProjectMemoryMilestoneDecisionAction(target: link, profile: profile, revision: overview.builtAt) {
                                openMilestoneDecision($0, profile: $1, revision: $2, proxy: proxy)
                            }
                        }
                        let scope = WorkstreamNavigationContext(profile: profile, snapshotAt: sessionsCollectedAt,
                            snapshotRevision: activityRevision,
                            from: overview.windowStart(window, lastBrief: lastBrief?.key == selectedKey ? lastBrief?.date : nil),
                            to: overview.builtAt)
                        ForEach(ProjectMilestoneEvidence.references(for: row.milestone, profile: profile)) { reference in
                            ProjectMilestoneEvidenceAction(reference: reference, scope: scope, sessions: sessions) { finding, expected in
                                guard scopeIsCurrent(expected), isCurrentActivityRevision(expected.snapshotRevision) else { return false }
                                switch finding {
                                case .relatedSession(let id): openSession(id, expected); return true
                                case .recordedTurn(let target): return openOutcomeTurn(target, expected)
                                default: return false
                                }
                            }
                            .disabled(activityIsPartial)
                        }
                    }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .bridgeCard(padding: 12)
                .id(link?.anchor ?? .unlinked(index))
            }
        }
    }

    private func sectionTitle(_ text: String, icon: String, count: Int? = nil) -> some View {
        OverviewHeader(title: text, icon: icon, count: count)
    }
}

/// A status with its words: never colour alone.
struct StatusBadge: View {
    var status: ProjectProfile.Status
    var body: some View {
        let style: (String, String, Color) = {
            switch status {
            case .verified: return ("Verified", "checkmark.circle.fill", BridgeTheme.success)
            case .unconfirmed: return ("Unconfirmed", "questionmark.circle.fill", BridgeTheme.warning)
            case .contradicted: return ("Contradicted", "xmark.octagon.fill", BridgeTheme.danger)
            case .held: return ("Held", "pause.circle.fill", BridgeTheme.textSecondary)
            }
        }()
        Label(style.0, systemImage: style.1).font(BridgeFont.micro).foregroundStyle(style.2)
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(style.2.opacity(0.14)))
            .fixedSize()
    }
}

/// "<basis> · observed 7 days ago · retro.md:3", as a button that opens the
/// source file. Opening is read-only; a missing file disables it and says so.
struct EvidenceLine: View {
    var evidence: ProjectOverview.Evidence
    var lead: String?
    var showsAge = true
    /// Off in summaries: the file name moves to the tooltip, the line still opens it.
    var showsReference = true

    private var isMissing: Bool { if case .missing = evidence.state { return true } else { return false } }
    private var reference: String {
        let file = (evidence.source.path as NSString).lastPathComponent
        return evidence.source.line.map { "\(file):\($0)" } ?? file
    }
    private var fullReference: String { evidence.source.line.map { "\(evidence.source.path):\($0)" } ?? evidence.source.path }

    var body: some View {
        Button { ProjectOverviewFileAction.open(evidence.source.path, line: evidence.source.line) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isMissing ? "exclamationmark.triangle.fill" : "doc.text").font(.system(size: 10))
                    .foregroundStyle(isMissing ? BridgeTheme.warning : BridgeTheme.textTertiary)
                text.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(isMissing)
        .help(isMissing ? "Source file missing: \(fullReference)" : ProjectOverviewFileAction.wording(live: "Show \(fullReference) in Finder", replay: "Open checked historical source: \(fullReference)"))
        .accessibilityLabel(Text(accessibilityText))
        .accessibilityHint(isMissing ? "" : ProjectOverviewFileAction.wording(live: "Shows the source in Finder", replay: "Opens the checked historical source"))
    }

    private var line: String { [lead, showsAge ? evidence.age : nil, showsReference ? reference : nil].compactMap { $0 }.joined(separator: " · ") }
    private var accessibilityText: String {
        line + (isMissing ? ". Source file missing" : "") + (evidence.changedSinceObserved ? ". Source edited since" : "")
    }
    private var text: Text {
        var result = Text(line).font(BridgeFont.caption).foregroundColor(BridgeTheme.textSecondary)
        if isMissing { result = result + Text(" · Source file missing").font(BridgeFont.captionMedium).foregroundColor(BridgeTheme.warning) }
        else if evidence.changedSinceObserved { result = result + Text(" · Source edited since").font(BridgeFont.caption).foregroundColor(BridgeTheme.textTertiary) }
        return result
    }
}
