import AppKit
import BridgeCore
import Charts
import SwiftUI

/// Analysis results for project briefs, kept per project outside the page so
/// leaving the page, refreshing or switching projects can't lose or misplace
/// one. Each result is stored under the project, grouping and records it was
/// built from (`ProjectBriefKey`).
@MainActor
final class ProjectBriefStore: ObservableObject {
    static let shared = ProjectBriefStore()
    @Published private(set) var results = ProjectBriefResults<ProjectAnalysis>()

    func lookup(_ key: ProjectBriefKey) -> ProjectBriefResults<ProjectAnalysis>.Lookup? { results.lookup(key) }
    func isRunning(_ project: String) -> Bool { results.isRunning(project) }

    func analyze(_ key: ProjectBriefKey, sessions: [ActivitySession], repository: ActivityRepository?) {
        let run = results.begin(key)
        Task {
            let value = await Task.detached(priority: .utility) { ProjectAnalyzer.analyze(sessions: sessions, project: key.project, repository: repository) }.value
            results.publish(value, builtFrom: key, run: run)
        }
    }

    /// Screenshots only: an invented analysis shown as current.
    func seed(_ value: ProjectAnalysis, key: ProjectBriefKey) {
        let run = results.begin(key); results.publish(value, builtFrom: key, run: run)
    }
}

/// The project brief: one project, what changed, what still holds, and one
/// click to the evidence. It judges, verifies and finds patterns in work done
/// in Claude Code and Codex; it never starts or steers an agent. Everything
/// shown is read from this Mac's saved records and the operator's own
/// entries, and says how much of the project it covers.
struct ResumeView: View {
    var overview: ActivityOverview
    var isCollecting = false
    /// The one project list (see `ProjectCatalog`); empty until it is built.
    var catalog: ProjectCatalog = .empty
    /// The plan windows providers report, for the forecast runway line.
    var quotas: [AgentName: QuotaEstimate] = [:]
    /// Reads commit history from the project folders (an explicit, local Git read).
    var scanCommits: (() -> Void)? = nil
    var isScanningCommits = false
    /// The project chosen for every report ("all" when none is).
    @Binding var project: String
    /// Opens the exact turn (and tool call) a finding or route step came from.
    var openTurn: ((FindingLocator.Location) -> Void)? = nil
    /// Opens this project's commits.
    var reviewCommits: (() -> Void)? = nil

    @ObservedObject private var store = ProjectBriefStore.shared
    /// Values reused across redraws until the ledger, the project or the snapshot changes.
    @State private var memo = BriefMemo()
    @State private var tick = 0
    @State private var newClaimTitle = ""
    @State private var newClaimCriterion = ""
    @State private var newDecision = ""
    @State private var newDecisionWhy = ""
    @State private var newDecisionReopen = ""
    @State private var evidenceFor: ClaimStatus?
    @State private var criterionFor: ClaimStatus?
    @State private var targetFor: ClaimStatus?
    @State private var importFor: ClaimStatus?
    @State private var copied = false
    @State private var saved = false
    @State private var journeyDone = false
    @State private var saveError: String?
    @State private var message: String?
    /// Forms the operator opened from the brief's "Record" row.
    @State private var showClaims = false
    @State private var showDecisions = false
    @State private var showForecasts = false

    @State private var forecastTitle = ""
    @State private var forecastMetric = GoalForecast.Metric.days
    @State private var forecastLow = ""
    @State private var forecastHigh = ""
    @State private var forecastBasis = ""
    @State private var closing: [String: String] = [:]
    @State private var decisionError: String?
    @State private var forecastError: String?
    @State private var compareByModel = false
    @State private var proofDays = 7
    @State private var route: RouteTrace?
    @State private var proof: ProofDiff?
    /// What `route` and `proof` were built from; they are used only while it still matches.
    @State private var builtFrom: String?
    /// Counts finished rebuilds, so a rebuild for unchanged inputs still refreshes the cached brief.
    @State private var builds = 0
    /// A routine refresh isn't part of this, so the brief doesn't blank every minute; it
    /// is rebuilt in the background and replaced when ready.
    private var inputs: String { "\(selected ?? "")|\(analysis?.analysedAt.timeIntervalSinceReferenceDate ?? 0)|\(proofDays)|\(tick)" }
    /// The comparison and route for what is on screen now, or nil while they are rebuilt.
    private var currentProof: ProofDiff? { builtFrom == inputs ? proof : nil }
    private var currentRoute: RouteTrace? { builtFrom == inputs ? route : nil }
    /// The last route built for the project on screen, kept while a newer one is built.
    private var routeForProject: RouteTrace? { builtFrom?.hasPrefix((selected ?? "\u{0}") + "|") == true ? route : nil }

    init(overview: ActivityOverview, catalog: ProjectCatalog = .empty, isCollecting: Bool = false, quotas: [AgentName: QuotaEstimate] = [:], scanCommits: (() -> Void)? = nil, isScanningCommits: Bool = false,
         project: Binding<String>, openTurn: ((FindingLocator.Location) -> Void)? = nil, reviewCommits: (() -> Void)? = nil) {
        self.overview = overview; self.catalog = catalog; self.isCollecting = isCollecting; self.quotas = quotas; self.scanCommits = scanCommits; self.isScanningCommits = isScanningCommits
        _project = project; self.openTurn = openTurn; self.reviewCommits = reviewCommits
    }

    fileprivate var ledger: OutcomeLedger { OutcomeLedger.shared }

    private var snapshotKey: String { "\(overview.generatedAt.timeIntervalSinceReferenceDate)|\(overview.sessions.count)|\(ProjectIdentity.shared.revision)" }
    private var ledgerKey: String { "\(tick)" }
    fileprivate var claimsNow: [ClaimStatus] { memo.value("claims|\(selected ?? "")", key: ledgerKey) { ledger.statuses(project: selected) } }
    fileprivate var decisionsNow: [ProjectDecision] { memo.value("decisions|\(selected ?? "")", key: ledgerKey) { ledger.decisions(project: selected) } }
    fileprivate var forecastsNow: [GoalForecast] { memo.value("forecasts|\(selected ?? "")", key: ledgerKey) { ledger.forecasts(project: selected) } }

    /// What the list shows: the catalog's projects, then the chats and scratch folders apart, and how many sessions of each
    /// are among the recent ones this page can read.
    private struct Listing {
        var projects: [ProjectCatalog.Entry]
        var scratch: [ProjectCatalog.Entry]
        var recent: [String: Int]
        var all: [ProjectCatalog.Entry] { projects + scratch }
    }

    private var catalogKey: String {
        "\(catalog.all.count)|\(catalog.all.reduce(0) { $0 &+ $1.sessions })|\(catalog.names.values.sorted().joined(separator: "\u{1}").hashValue)"
    }

    private var listing: Listing {
        let recorded = memo.value("recorded", key: ledgerKey) { Set(ledger.statuses().map(\.claim.project) + ledger.decisions().map(\.project)) }
        return memo.value("projects", key: snapshotKey + "|" + ledgerKey + "|" + catalogKey) { Self.listing(catalog, overview, recorded: recorded) }
    }

    /// Projects with sessions among the recent ones, plus any the ledger has records for (opened from Today, say)
    /// even when none of their sessions are shown. Before the catalog is built, only those.
    private static func listing(_ catalog: ProjectCatalog, _ overview: ActivityOverview, recorded: Set<String>) -> Listing {
        let identity = ProjectIdentity.shared
        let recent = Dictionary(overview.sessions.compactMap { identity.canonical($0.projectPath) }.map { ($0, 1) }, uniquingKeysWith: +)
        var projects = catalog.projects, scratch = catalog.scratch
        // Records are kept under the folder they were written in; regrouping must not hide them.
        let known = Set(catalog.all.map(\.path))
        let missing = Set(recorded.map { identity.canonical($0) ?? $0 }).union(catalog.all.isEmpty ? Set(recent.keys) : []).subtracting(known)
        if !missing.isEmpty {
            let labels = ReportScope.labels(for: missing)
            let extra = missing.map { ProjectCatalog.Entry.placeholder(path: $0, name: labels[$0] ?? ($0 as NSString).lastPathComponent) }
            projects += extra.sorted { (recent[$0.path] ?? 0, $1.name) > (recent[$1.path] ?? 0, $0.name) }
        }
        if catalog.all.isEmpty { projects = projects.map { var entry = $0; entry.sessions = recent[$0.path] ?? 0; return entry } }
        scratch = scratch.filter { $0.sessions > 0 || (recent[$0.path] ?? 0) > 0 }
        return Listing(projects: projects, scratch: scratch, recent: recent)
    }

    /// The picker's rows: projects, and any chat that has recent work.
    private var projects: [(path: String, label: String, sessions: Int)] {
        let list = listing
        return (list.projects + list.scratch.filter { (list.recent[$0.path] ?? 0) > 0 }).map { (path: $0.path, label: $0.name, sessions: list.recent[$0.path] ?? 0) }
    }
    /// The shared project, when it is one this page knows.
    fileprivate var selected: String? { project != "all" && listing.all.contains(where: { $0.path == project }) ? project : nil }
    private var name: String { listing.all.first { $0.path == selected }?.name ?? "this project" }
    private var sessionCount: Int { selected.flatMap { listing.recent[$0] } ?? 0 }

    private var briefKey: ProjectBriefKey? {
        guard let selected else { return nil }
        return memo.value("briefKey|\(selected)", key: snapshotKey) { ProjectBriefKey.make(project: selected, sessions: overview.sessions, grouping: ProjectIdentity.shared.revision) }
    }
    private var lookup: ProjectBriefResults<ProjectAnalysis>.Lookup? { briefKey.flatMap { store.lookup($0) } }
    fileprivate var analysis: ProjectAnalysis? {
        switch lookup { case .current(let value)?, .earlier(let value, _)?: return value; case nil: return nil }
    }
    private var analysisIsEarlier: Bool { if case .earlier? = lookup { return true } else { return false } }
    private var analyzing: Bool { selected.map { store.isRunning($0) } ?? false }

    private var start: ProjectBriefStart {
        ProjectBriefStart.build(name: name, sessionCount: sessionCount, repository: selected.flatMap { repository(for: $0) }, analysed: analysis != nil,
                                claims: claimsNow.count, decisions: decisionsNow.count)
    }

    var body: some View {
        _ = tick
        let start = self.start
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if listing.all.isEmpty {
                    if isCollecting { ProgressView().controlSize(.small).padding(.top, 40) }
                    else { HubEmptyState(icon: "doc.text.magnifyingglass", title: "No projects yet", message: "Once Claude Code or Codex sessions are recorded, pick a project here to see its brief.") }
                } else if selected == nil {
                    projectChooser
                } else {
                    header(starting: start.isStarting && !showClaims && !showDecisions && !showForecasts)
                    if start.isStarting && !showClaims && !showDecisions && !showForecasts {
                        startCard(start)
                    } else {
                        briefCard(start)
                        if let route = routeForProject, !route.isEmpty { routeCard(route) }
                        if showClaims || !claimsNow.isEmpty { claimsCard }
                        if showDecisions || !decisionsNow.isEmpty { decisionsCard }
                        if analysis != nil { patternsCard }
                        if let analysis {
                            contextCard(analysis)
                            helpersCard(analysis)
                            comparisonCard(analysis)
                        }
                        if showForecasts || !forecastsNow.isEmpty { forecastsCard }
                    }
                }
            }
            .bridgePageContent()
        }
        .onReceive(NotificationCenter.default.publisher(for: OutcomeLedger.didChange)) { _ in tick += 1 }
        // Results another writer (`bridge verify`) appended while the app was in the background.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in ledger.refreshFromDisk() }
        .onAppear { ledger.refreshFromDisk() }
        .task(id: RouteKey(path: selected, tick: tick, analysedAt: analysis?.analysedAt, source: briefKey?.source, days: proofDays,
                           hour: Int(overview.generatedAt.timeIntervalSinceReferenceDate / 3_600))) { await refreshRoute() }
        .onChange(of: selected) { _ in
            route = nil; proof = nil; builtFrom = nil; decisionError = nil; forecastError = nil; message = nil; saveError = nil
            showClaims = false; showDecisions = false; showForecasts = false
            // A draft typed for one project must not be recorded against the next.
            newClaimTitle = ""; newClaimCriterion = ""; newDecision = ""; newDecisionWhy = ""; newDecisionReopen = ""
            forecastTitle = ""; forecastLow = ""; forecastHigh = ""; forecastBasis = ""; closing = [:]
            evidenceFor = nil; criterionFor = nil; targetFor = nil; importFor = nil; saved = false; copied = false
        }
        .task(id: "\(selected ?? "")|\(analysis?.analysedAt.timeIntervalSinceReferenceDate ?? 0)|\(builtFrom ?? "")") { await previewJourney() }
        .task(id: selected) {
            // Screenshots: BRIDGE_RESUME_DEMO_ANALYSIS seeds an invented analysis for the chosen project.
            guard ProcessInfo.processInfo.environment["BRIDGE_UI_PREVIEW"] == "1", ProcessInfo.processInfo.environment["BRIDGE_RESUME_DEMO_ANALYSIS"] == "1",
                  let key = briefKey, store.lookup(key) == nil else { return }
            store.seed(Self.demoAnalysis(project: key.project, now: overview.generatedAt), key: key)
        }
        .sheet(item: Binding(get: { evidenceFor.map { IdentifiedStatus(status: $0) } }, set: { if $0 == nil { evidenceFor = nil } })) { item in
            EvidenceSheet(status: item.status) { evidenceFor = nil; tick += 1 }
        }
        .sheet(item: Binding(get: { criterionFor.map { IdentifiedStatus(status: $0) } }, set: { if $0 == nil { criterionFor = nil } })) { item in
            CriterionSheet(status: item.status) { criterionFor = nil; tick += 1 }
        }
        .sheet(item: Binding(get: { targetFor.map { IdentifiedStatus(status: $0) } }, set: { if $0 == nil { targetFor = nil } })) { item in
            VerificationTargetSheet(status: item.status) { targetFor = nil; tick += 1 }
        }
        .sheet(item: Binding(get: { importFor.map { IdentifiedStatus(status: $0) } }, set: { if $0 == nil { importFor = nil } })) { item in
            VerificationImportSheet(status: item.status) { importFor = nil; tick += 1 }
        }
        .accessibilityIdentifier("bridge.page.resume")
    }

    /// Preview only (BRIDGE_UI_PREVIEW with BRIDGE_RESUME_JOURNEY): walks the
    /// release journey on real records without a person at the controls —
    /// analyse the chosen project, open the first finding's exact turn, then
    /// press Copy brief — so a snapshot and the pasteboard can be checked.
    private func previewJourney() async {
        let env = ProcessInfo.processInfo.environment
        guard env["BRIDGE_UI_PREVIEW"] == "1", let steps = env["BRIDGE_RESUME_JOURNEY"]?.split(separator: ",").map(String.init), selected != nil else { return }
        if steps.contains("analyze"), analysis == nil, !analyzing { runAnalysis(); return }
        guard let analysis, currentProof != nil, !journeyDone else { return }
        journeyDone = true
        if steps.contains("copy") { copy(brief.markdown) }
        if steps.contains("open-finding"),
           let location = analysis.findings.lazy.compactMap({ FindingLocator.locate($0, in: overview.sessions) }).first {
            openTurn?(location)
        }
    }

    private struct IdentifiedStatus: Identifiable { var status: ClaimStatus; var id: String { status.claim.id } }
    /// `source` is this project's own records, so a refresh that touches only other projects doesn't rebuild.
    /// `hour` moves the comparison window forward at least hourly even when nothing new is recorded.
    private struct RouteKey: Hashable { var path: String?; var tick: Int; var analysedAt: Date?; var source: String?; var days: Int; var hour: Int }

    /// Reconstructs the route off the main thread; it reads the ledger and the project's saved turns only.
    private func refreshRoute() async {
        guard let path = selected else { route = nil; proof = nil; builtFrom = nil; return }
        let key = inputs
        let sessions = overview.sessions, repository = repository(for: path)
        let findings = analysis?.findings, edits = analysis?.edits, analysed = analysis?.analysedSessionIDs, now = overview.generatedAt
        let days = proofDays
        let ledger = ledger
        let result = await Task.detached(priority: .utility) { () -> (RouteTrace, ProofDiff) in
            let since = now.addingTimeInterval(-Double(days) * 86_400)
            let claims = ledger.statuses(project: path)
            return (RouteTrace.build(project: path, sessions: sessions, repository: repository, claims: claims, decisions: ledger.decisions(project: path, includeSuperseded: true),
                                     findings: findings, edits: edits, analysedSessionIDs: analysed, now: now),
                    ProofDiff.build(claimsThen: ledger.statuses(project: path, asOf: since), claimsNow: claims, decisions: ledger.decisions(project: path), findings: findings, since: since, now: now))
        }.value
        // A slower build for a project or window the person has since left must not overwrite the current one.
        guard !Task.isCancelled, selected == path, proofDays == days else { return }
        if route != result.0 { route = result.0 }
        if proof != result.1 { proof = result.1 }
        builtFrom = key; builds &+= 1
    }

    /// The repository record for a project, found by its main checkout, a worktree or a grouped folder.
    private func repository(for path: String) -> ActivityRepository? { ActivityRepository.match(for: path, in: overview.repositories) }

    // MARK: Choosing a project

    private var projectChooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose a project").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                Text("Pick one project. Its brief, Activity, Models, Skills and Credits follow it until you clear it; Tokens and Plans and limits stay account-wide.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            }
            let list = listing
            ProjectChooserView(projects: list.projects, scratch: list.scratch, rowIdentifier: "bridge.brief.project", choose: { project = $0.path }, trailing: { entry in
                let claims = memo.value("claims|\(entry.path)", key: ledgerKey) { ledger.statuses(project: entry.path) }
                if !claims.isEmpty {
                    Text("\(claims.filter(\.hasStandingPass).count) of \(claims.count) claims with passing evidence")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                }
            })
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Header

    private func header(starting: Bool) -> some View {
        HStack(spacing: 12) {
            Picker("Project", selection: $project) {
                Text("All projects").tag("all")
                Divider()
                ForEach(projects, id: \.path) { Text($0.sessions > 0 ? "\($0.label) · \($0.sessions)" : $0.label).tag($0.path) }
                if let selected, !projects.contains(where: { $0.path == selected }) {
                    Text(name).tag(selected)
                }
            }.labelsHidden().frame(maxWidth: 320)
            if !starting {
                Button { runAnalysis() } label: {
                    if analyzing { ProgressView().controlSize(.small) } else { Label(analysis == nil ? "Analyze recent sessions" : "Analyze again", systemImage: "waveform.path.ecg") }
                }.buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(analyzing || selected == nil)
            }
            if starting {
                EmptyView()
            } else if let analysis {
                Text(analysisIsEarlier
                     ? "Analyzed \(analysis.analysedAt.formatted(date: .omitted, time: .shortened)), before this project's newest records. Analyze again to include them."
                     : analysis.coverage)
                    .font(BridgeFont.caption).foregroundStyle(analysisIsEarlier ? BridgeTheme.textSecondary : BridgeTheme.textTertiary).lineLimit(2)
            } else {
                Text("Reads this project's recent session files on this Mac to find checks and patterns. Nothing leaves your Mac.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(2)
            }
            Spacer()
        }
    }

    private func runAnalysis() {
        guard let key = briefKey else { return }
        store.analyze(key, sessions: overview.sessions, repository: repository(for: key.project))
    }

    // MARK: Starting state

    private func startCard(_ start: ProjectBriefStart) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(start.headline).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
            Text(start.detail).font(BridgeFont.body).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(start.actions, id: \.self) { action in
                    let label = action == .readCommits && isScanningCommits ? "Reading commits…" : action.title
                    if action == start.actions.first {
                        Button(label) { perform(action) }.buttonStyle(BridgePrimaryButtonStyle(compact: true)).disabled(action == .analyze && analyzing)
                    } else {
                        Button(label) { perform(action) }.buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(action == .readCommits && isScanningCommits)
                    }
                }
                if analyzing { ProgressView().controlSize(.small) }
            }
            Text("Nothing here is sent anywhere. Analysis reads this project's session files on this Mac; claims and decisions are what you record.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
        }
        .bridgeCard(padding: 18).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("bridge.brief.start")
    }

    private func perform(_ action: ProjectBriefStart.Action) {
        switch action {
        case .analyze: runAnalysis()
        case .readCommits: scanCommits?()
        case .reviewCommits: reviewCommits?()
        case .addClaim: showClaims = true
        }
    }

    // MARK: Brief

    private var brief: ResumeBrief {
        guard let path = selected else { return ResumeBrief(project: "", name: "", generatedAt: Date(), coverage: "", verified: [], changedCourse: [], decisions: [], open: [], nextCheck: nil, changedSinceLastCheck: []) }
        let key = "\(ledgerKey)|\(inputs)|\(builtFrom ?? "")|\(builds)|\(analysisIsEarlier)|\(overview.generatedAt.timeIntervalSinceReferenceDate)"
        return memo.value("brief|\(path)", key: key) {
            var value = ResumeBrief.build(project: path, name: name, claims: claimsNow, decisions: decisionsNow, analysis: analysis, repository: repository(for: path), now: overview.generatedAt)
            if analysisIsEarlier, let analysis {
                // The copy says what the page says: the analysis predates this project's newest records.
                value.coverage = "Analyzed \(analysis.analysedAt.formatted(date: .abbreviated, time: .shortened)), before this project's newest records; " + value.coverage
            }
            value.proofDiff = currentProof
            value.route = currentRoute?.briefLines ?? []
            return value
        }
    }

    /// Sessions by ID, for locating findings without scanning every session per row.
    fileprivate var sessionIndex: [String: ActivitySession] {
        memo.value("sessionIndex", key: snapshotKey) { Dictionary(overview.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
    }

    /// Where an entry's evidence sits, when it came from a finding with a saved turn.
    private func location(forEntry id: String) -> FindingLocator.Location? {
        guard let findings = analysis?.findings else { return nil }
        return FindingLocator.locate(entryID: id, findings: findings, sessions: overview.sessions)
    }

    private func finding(forEntry id: String) -> SessionFinding? {
        guard let bar = id.firstIndex(of: "|") else { return nil }
        let rest = String(id[id.index(after: bar)...])
        return analysis?.findings.first { $0.id == rest }
    }

    // MARK: How we got here

    private func routeSymbol(_ kind: RouteTrace.Kind) -> String {
        switch kind {
        case .criterionChanged: return "arrow.triangle.swap"
        case .decisionReplaced: return "arrow.triangle.2.circlepath"
        case .decisionMade: return "pin"
        case .checkBarMoved: return "slider.horizontal.3"
        case .retriedAfterFailure: return "arrow.counterclockwise"
        case .reverted: return "arrow.uturn.backward"
        case .unlandedWork: return "doc.badge.ellipsis"
        case .oneThreadManyKinds: return "square.stack.3d.up"
        case .repeatedChanges: return "doc.on.doc"
        case .paused: return "pause.circle"
        case .interrupted: return "hand.raised"
        case .repeatedFailure: return "repeat"
        case .rereadAfterCompaction: return "arrow.triangle.2.circlepath.doc.on.clipboard"
        }
    }

    private func routeCard(_ route: RouteTrace) -> some View {
        card("How we got here", "arrow.triangle.turn.up.right.diamond", info: "The golden path is worked out afterwards: starting from a revision your passing evidence names, it keeps the turns that made the last change to each of that revision's files, working back from the latest. It locates the effort that fed a verified result and says nothing about the rest, which may have read, checked or ruled out routes. The places the route bent are signals with the record behind each, never causes. A commit's record doesn't say which branch it reached, and a pause's cause isn't recorded, so neither is guessed.") {
            Label(RouteTrace.label, systemImage: "clock.arrow.circlepath").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
            if let path = route.goldenPath {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Golden path").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                    Text(path.summary).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    Text("Verified revision: " + path.revisions.joined(separator: "; ")).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    ForEach(path.steps.prefix(8)) { step in
                        Button { openTurn?(FindingLocator.Location(sessionID: step.sessionID, turnID: String(step.id.dropFirst(step.sessionID.count + 1)), itemID: nil)) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(step.at.formatted(.dateTime.month(.abbreviated).day().hour().minute())).font(BridgeFont.caption.monospacedDigit()).foregroundStyle(BridgeTheme.textTertiary).frame(width: 96, alignment: .leading)
                                Text("\(TokenHistory.displayName(step.provider))\(step.isHelper ? " helper" : "") · \(step.sessionTitle)").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1)
                                Text(step.files.joined(separator: ", ")).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1)
                                Spacer(minLength: 4)
                                if openTurn != nil { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(openTurn == nil).help("Open this turn")
                    }
                    if path.steps.count > 8 { Text("and \(path.steps.count - 8) more turns").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                    if path.turnsTouchingLandedFiles > path.steps.count {
                        Text("\(path.turnsTouchingLandedFiles - path.steps.count) earlier \(path.turnsTouchingLandedFiles - path.steps.count == 1 ? "turn" : "turns") touched the same files and were treated as superseded by a later one; they may still have shaped it.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    }
                }
            }
            ForEach(RouteTrace.Kind.allCases, id: \.self) { kind in
                let items = route.divergences.filter { $0.kind == kind }
                if !items.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: routeSymbol(kind)).foregroundStyle(BridgeTheme.textTertiary).frame(width: 16)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kind.title + (items.count > 1 ? " · \(items.count)" : "")).font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                            ForEach(items.prefix(3)) { item in
                                if let finding = finding(forEntry: item.id) {
                                    DisclosureGroup { FindingEvidence(finding: finding, index: sessionIndex, openTurn: openTurn).padding(.top, 4) } label: {
                                        Text(item.summary).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                                    }
                                } else {
                                    Text(item.summary).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if items.count > 3 { Text("and \(items.count - 3) more").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                        }
                    }
                }
            }
            if !route.reusable.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.2.squarepath").foregroundStyle(BridgeTheme.success).frame(width: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Still counts from before the route changed").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.success)
                        ForEach(Array(route.reusable.enumerated()), id: \.offset) { Text($0.element).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            if let scanCommits {
                HStack(spacing: 8) {
                    Button(isScanningCommits ? "Reading commits…" : "Read commits") { scanCommits() }.buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(isScanningCommits)
                    Text(repository(for: selected ?? "").map { $0.commitHistoryAvailable == true ? "Commits last read \($0.observedAt.formatted(.dateTime.month(.abbreviated).day()))." : "Commits haven't been read for this project." } ?? "Commits haven't been read for this project.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
            ForEach(route.notes + RouteTrace.limits, id: \.self) { Text($0).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    // MARK: What became true

    private func proofSymbol(_ kind: ProofDiff.Kind) -> String {
        switch kind {
        case .noLongerVerified: return "xmark.seal"
        case .criterionChanged: return "arrow.triangle.swap"
        case .newlyVerified: return "checkmark.seal"
        case .checkMoved: return "slider.horizontal.3"
        case .newClaim: return "plus.circle"
        case .decisionMade: return "pin"
        case .stillUnknown: return "questionmark.circle"
        }
    }

    private func proofTint(_ kind: ProofDiff.Kind) -> Color {
        switch kind {
        case .noLongerVerified: return BridgeTheme.warning
        case .newlyVerified: return BridgeTheme.success
        default: return BridgeTheme.textTertiary
        }
    }

    /// The brief: what changed in the window, what still holds, and the next
    /// useful check. Empty parts are left out; what isn't recorded is one line.
    private func briefCard(_ start: ProjectBriefStart) -> some View {
        let value = brief
        let diff = currentProof
        let holds = value.verified + value.reusable + value.decisions
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(BridgeTheme.brand)
                Text(start.headline).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1)
                InfoButton(title: "Project brief", text: "What the saved records and your own entries show for this project: what changed in the window, what still holds and how far it is verified, and the cheapest check worth running next. Each claim now is set against the same claim at the start of the window, rebuilt from the ledger's own history so nothing recorded later leaks into the earlier picture. It describes evidence and never says the work is right. Copy it into Claude Code or Codex to start the next session from the same facts. This app doesn't start or steer either one.")
                Spacer()
                Button { saveToJournal(value) } label: { Label(saved ? "Saved" : "Save to journal", systemImage: saved ? "checkmark" : "book.closed") }
                    .buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(diff == nil)
                    .help(diff == nil ? "Waiting for what changed to be worked out" : "Keep a dated copy of this brief in Projects → Journal")
                    .accessibilityIdentifier("bridge.resume.save")
                Button { copy(value.markdown) } label: { Label(copied ? "Copied" : "Copy brief", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(BridgePrimaryButtonStyle(compact: true)).disabled(diff == nil).accessibilityIdentifier("bridge.resume.copy")
            }
            if let problem = ledger.readProblem { Label(problem, systemImage: "exclamationmark.triangle").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            if let saveError { Label(saveError, systemImage: "exclamationmark.triangle").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }

            // What changed
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("What changed").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                    Picker("Since", selection: $proofDays) { Text("24 hours").tag(1); Text("3 days").tag(3); Text("7 days").tag(7); Text("30 days").tag(30) }
                        .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 300)
                }
                if let diff {
                    Text(diff.headline).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    ForEach(diff.changes) { changeRow($0) }
                    if !diff.unknowns.isEmpty {
                        DisclosureGroup("Still unknown · \(diff.unknowns.count)") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(diff.unknowns) { entry in Text(entry.text).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true) }
                            }.padding(.top, 4)
                        }.font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    ForEach(diff.notes, id: \.self) { Text($0).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            if !holds.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What still holds").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                    if !value.verified.isEmpty { briefSection("Verified", "checkmark.seal", value.verified, empty: "") }
                    if !value.reusable.isEmpty { briefSection("Evidence worth reusing", "arrow.2.squarepath", value.reusable, empty: "") }
                    if !value.decisions.isEmpty { briefSection("Decisions that still hold", "pin", value.decisions, empty: "") }
                }
            }
            if !value.changedSinceLastCheck.isEmpty { briefSection("Changed since the last verification", "arrow.triangle.branch", value.changedSinceLastCheck, empty: "") }
            if !value.changedCourse.isEmpty { briefSection("Changed course", "arrow.triangle.swap", value.changedCourse, empty: "") }
            if !value.open.isEmpty { briefSection("Open", "circle.dashed", value.open, empty: "") }
            if !value.patterns.isEmpty { briefSection("Patterns observed (not causes)", "waveform.path.ecg", value.patterns, empty: "") }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "scope").foregroundStyle(BridgeTheme.brand).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next useful check").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                    Text(value.nextCheck ?? (analysis == nil ? "Analyze recent sessions to see which checks this project has run." : "No check run in the analyzed sessions stands out as cheap and telling.")).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                }
            }
            HStack(spacing: 8) {
                if let missing = start.missing { Text(missing).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                Spacer(minLength: 0)
                if !showClaims && claimsNow.isEmpty { Button("Add a claim") { showClaims = true }.buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand)) }
                if !showDecisions && decisionsNow.isEmpty { Button("Record a decision") { showDecisions = true }.buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand)) }
                if !showForecasts && forecastsNow.isEmpty { Button("Add a forecast") { showForecasts = true }.buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand)) }
            }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("bridge.brief")
    }

    /// One change in the window. A change that came from a finding opens to
    /// its evidence: the numbers that moved, the edit, the rerun and the turn.
    @ViewBuilder private func changeRow(_ entry: ProofDiff.Entry) -> some View {
        let row = HStack(alignment: .top, spacing: 8) {
            Image(systemName: proofSymbol(entry.kind)).foregroundStyle(proofTint(entry.kind)).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.kind.title).font(BridgeFont.captionMedium).foregroundStyle(proofTint(entry.kind))
                Text(entry.text).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let finding = finding(forEntry: entry.id) {
            DisclosureGroup { FindingEvidence(finding: finding, index: sessionIndex, openTurn: openTurn).padding(.leading, 24).padding(.top, 4) } label: { row }
                .accessibilityIdentifier("bridge.brief.finding")
        } else {
            row
        }
    }

    private func briefSection(_ title: String, _ icon: String, _ lines: [String], empty: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(BridgeTheme.textTertiary).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                if lines.isEmpty { Text(empty).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
                ForEach(lines, id: \.self) { Text($0).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func saveToJournal(_ value: ResumeBrief) {
        guard let path = selected, currentProof != nil else { return }
        do {
            try BriefJournal.shared.save(project: path, name: name, markdown: value.markdown)
            saveError = nil; saved = true
            Task { try? await Task.sleep(for: .seconds(2)); saved = false }
        } catch { saveError = (error as? LocalizedError)?.errorDescription ?? "The brief wasn't saved." }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    // MARK: Claims

    private var claimsCard: some View {
        let statuses = claimsNow
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle").foregroundStyle(BridgeTheme.brand)
                Text("Claims and evidence").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                InfoButton(title: "Claims and evidence", text: "A claim is something you want to be able to say is true, with the standard that would make it so. Evidence is recorded against one step of a ladder: claimed, checked locally, checked independently, merged, deployed, confirmed by others. Each step needs its own evidence, so a green check on one says nothing about the next. A model's opinion is kept and labelled but never raises a step. Changing the standard keeps earlier results and marks them as measured against the old one.")
            }
            if statuses.isEmpty { Text("No claims yet. Add one, such as \"Draft events reach the partner\", with how you would know.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
            ForEach(statuses, id: \.claim.id) { claimRow($0) }
            DisclosureGroup("New claim") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("What should be true?", text: $newClaimTitle).textFieldStyle(.roundedBorder)
                    TextField("How would you know? (the standard)", text: $newClaimCriterion).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Add claim") {
                            guard let path = selected else { return }
                            do { try ledger.addClaim(project: path, title: newClaimTitle, criterion: newClaimCriterion); newClaimTitle = ""; newClaimCriterion = ""; message = nil }
                            catch { message = (error as? LocalizedError)?.errorDescription }
                        }.buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(newClaimTitle.isEmpty || newClaimCriterion.isEmpty)
                        if let message { Text(message).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
                    }
                }.padding(.top, 6)
            }.font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textSecondary)
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func claimRow(_ status: ClaimStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(status.claim.title).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary)
                if status.claim.criterionVersion > 1 { Text("standard v\(status.claim.criterionVersion)").font(BridgeFont.micro).foregroundStyle(BridgeTheme.warning) }
                Spacer()
                Button("Add evidence") { evidenceFor = status }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                Button("Change standard") { criterionFor = status }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
            }
            Text(status.claim.criterion).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            ladder(status)
            VerificationProofSection(status: status, setTarget: { targetFor = status }, importResult: { importFor = status })
            if !status.unevidencedBelow.isEmpty {
                Text("Nothing recorded for: \(status.unevidencedBelow.map { $0.title.lowercased() }.joined(separator: ", ")). A higher step was evidenced, but these weren't.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            }
            if let boundary = status.boundary {
                Text("Evidence stops before: \(boundary.title.lowercased()). \(boundary.missing).").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
            if !status.evidence.isEmpty || !status.setAside.isEmpty || !status.changes.isEmpty {
                DisclosureGroup("History · \(status.evidence.count + status.setAside.count) evidence · \(status.changes.count) standard changes") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(status.changes) { change in
                            Text("Standard changed to v\(change.version): \(change.criterion)\(change.rationale.map { " (\($0))" } ?? "")").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                        }
                        ForEach((status.evidence + status.setAside).sorted { ($0.at, $0.id) < ($1.at, $1.id) }) { item in
                            Text("\(status.setAside.contains(item) ? "Set aside · " : "")\(item.rung.title) · \(item.result.rawValue) · \(item.provenance.rawValue) · v\(item.criterionVersion): \(item.summary)\(item.environment.map { " [\($0)]" } ?? "")")
                                .font(BridgeFont.caption).foregroundStyle(item.criterionVersion == status.claim.criterionVersion ? BridgeTheme.textSecondary : BridgeTheme.textTertiary)
                        }
                    }.padding(.top, 4)
                }.font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
        .padding(12).bridgeWell(cornerRadius: BridgeTheme.radiusWell)
    }

    /// Six rungs: filled where evidence passed, an X where it failed, a ring where nothing was
    /// recorded, a dashed ring where only a model's opinion exists.
    private func ladder(_ status: ClaimStatus) -> some View {
        HStack(spacing: 6) {
            ForEach(OutcomeRung.allCases, id: \.self) { rung in
                let state = status.rungs[rung] ?? .notEvidenced
                VStack(spacing: 3) {
                    rungMark(state)
                    Text(rung.title).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary).lineLimit(1).minimumScaleFactor(0.7)
                }.frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(rung.title): \(stateDescription(state))")
            }
        }
    }

    @ViewBuilder private func rungMark(_ state: ClaimStatus.Rung) -> some View {
        switch state {
        case .passed: Circle().fill(BridgeTheme.success).frame(width: 12, height: 12)
        case .failed: Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(BridgeTheme.danger)
        case .opinionOnly: Circle().strokeBorder(BridgeTheme.brand, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2])).frame(width: 12, height: 12)
        case .notEvidenced: Circle().strokeBorder(BridgeTheme.textTertiary, lineWidth: 1.5).frame(width: 12, height: 12)
        }
    }

    private func stateDescription(_ state: ClaimStatus.Rung) -> String {
        switch state {
        case .passed: return "evidence passed"
        case .failed: return "evidence failed"
        case .opinionOnly: return "only a model's opinion"
        case .notEvidenced: return "no evidence"
        }
    }

    // MARK: Decisions

    private var decisionsCard: some View {
        let decisions = decisionsNow
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "pin").foregroundStyle(BridgeTheme.brand)
                Text("Decisions that still hold").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                InfoButton(title: "Decisions", text: "Calls you made that later work should build on rather than reopen, such as shipping a release separately from a server move. You write them; nothing is inferred. Say what new information would justify reopening one. A decision is replaced, not edited, so the earlier one stays readable.")
            }
            if decisions.isEmpty { Text("None recorded yet.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
            ForEach(decisions) { decision in
                VStack(alignment: .leading, spacing: 2) {
                    Text(decision.title).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                    if let why = decision.rationale { Text(why).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
                    if let reopen = decision.reopenIf { Text("Reopen if: \(reopen)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
                }
            }
            DisclosureGroup("New decision") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("The decision", text: $newDecision).textFieldStyle(.roundedBorder)
                    TextField("Why (optional)", text: $newDecisionWhy).textFieldStyle(.roundedBorder)
                    TextField("Reopen it if… (optional)", text: $newDecisionReopen).textFieldStyle(.roundedBorder)
                    Button("Record decision") {
                        guard let path = selected else { return }
                        do {
                            try ledger.addDecision(project: path, title: newDecision, rationale: newDecisionWhy, reopenIf: newDecisionReopen)
                            newDecision = ""; newDecisionWhy = ""; newDecisionReopen = ""; decisionError = nil
                        } catch { decisionError = (error as? LocalizedError)?.errorDescription ?? "The decision wasn't saved." }
                    }.buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(newDecision.isEmpty)
                    if let decisionError { Text(decisionError).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
                }.padding(.top, 6)
            }.font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textSecondary)
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Patterns

    private var patternsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(BridgeTheme.brand)
                Text("Patterns worth a look").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                InfoButton(title: "Patterns", text: "What the session files show, with the events behind each. A check that passed after its own file was edited (and the numbers that changed), the same check failing again with nothing edited between runs, and files read again after a compaction. The requests, tokens and time shown are what was observed between the events, not the cost of the pattern. Nothing says why it happened, and ordinary work produces many of these.")
            }
            if let analysis {
                if analysis.findings.isEmpty { Text("No patterns found in the sessions analyzed.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
                ForEach(analysis.findings.prefix(14)) { finding in findingRow(finding) }
                if analysis.findings.count > 14 { Text("+ \(analysis.findings.count - 14) more").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary) }
                if !analysis.checks.isEmpty {
                    DisclosureGroup("Checks this project ran · \(analysis.checks.count)") {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(analysis.checks.prefix(20)) { check in
                                Text("\(check.name) · \(check.runs) runs · \(check.passed) passed · \(check.failed) failed\(check.medianSeconds.map { " · about \(ResumeBrief.duration($0))" } ?? "")")
                                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                            }
                        }.padding(.top, 4)
                    }.font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textSecondary)
                }
            } else {
                Text("Choose Analyze recent sessions to read this project's recent session files.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary)
            }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func findingRow(_ finding: SessionFinding) -> some View {
        let icon: String = { switch finding.kind { case .passedAfterCheckChanged: return "slider.horizontal.3"; case .repeatedFailureUnchanged: return "arrow.triangle.2.circlepath"; case .rereadAfterCompaction: return "arrow.counterclockwise" } }()
        return DisclosureGroup {
            FindingEvidence(finding: finding, index: sessionIndex, openTurn: openTurn).padding(.leading, 24).padding(.top, 4)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon).foregroundStyle(finding.numberChanges.isEmpty ? BridgeTheme.textTertiary : BridgeTheme.warning).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(finding.subject): \(finding.summary)").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    Text(observed(finding)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
        }
    }

    private func observed(_ finding: SessionFinding) -> String {
        var parts = [finding.at.formatted(date: .abbreviated, time: .shortened)]
        if let elapsed = finding.elapsedSeconds { parts.append("\(ResumeBrief.duration(elapsed)) between the events") }
        if let requests = finding.modelRequests, requests > 0 { parts.append("\(requests) model requests") }
        if let tokens = finding.tokens, tokens > 0 { parts.append("\(TokenHistory.compact(tokens)) tokens observed") }
        return parts.joined(separator: " · ")
    }
}

// MARK: Preview

extension ResumeView {
    /// Invented, for screenshots only (BRIDGE_UI_PREVIEW with BRIDGE_RESUME_DEMO_ANALYSIS=1).
    fileprivate static func demoAnalysis(project: String, now: Date) -> ProjectAnalysis {
        var sizes: [ContextPoint] = []
        for index in 0 ..< 140 {
            let phase = index < 70 ? index : index - 70
            sizes.append(ContextPoint(at: now.addingTimeInterval(Double(index - 140) * 240), tokens: 90_000 + phase * 9_500 + (index % 7) * 6_000))
        }
        let compaction = now.addingTimeInterval(Double(70 - 140) * 240 - 60)
        let profile = ContextForensics.profile(sessionID: "demo", requests: sizes, compactions: [compaction])
        let stats: [SessionOutcomeStats] = (0 ..< 14).map { index in
            let claude = index % 2 == 0
            return SessionOutcomeStats(sessionID: "s\(index)", provider: claude ? .claude : .codex, model: nil, project: project, kind: "implementation",
                                       tokens: claude ? 2_100_000 + index * 40_000 : 5_800_000 + index * 90_000, turns: 12, checkPasses: claude ? 5 : 6, checkFailures: claude ? 1 : 3, interruptedTurns: claude ? 0 : 1)
        }
        var analysis = ProjectAnalysis(project: project, findings: [], checks: [CheckSummary(key: "cmd:npm run test:payments", runs: 30, failed: 4, passed: 26, lastRunAt: now, lastFailed: false, medianSeconds: 34)],
                                       sessionsConsidered: 14, sessionsAnalysed: 14, sessionsWithoutTranscript: 0, codexSessions: 0, isPartial: false, analysedAt: now)
        analysis.contexts = profile.map { [$0] } ?? []
        analysis.sessionStats = stats
        analysis.helpers = HelperAccounting.Result(rows: [
            .init(outcome: .changedFilesInCommit, helpers: 9, tokens: 61_000_000, share: 0.29), .init(outcome: .changedFilesNoCommit, helpers: 14, tokens: 48_000_000, share: 0.23),
            .init(outcome: .ranChecks, helpers: 22, tokens: 37_000_000, share: 0.18), .init(outcome: .readOnly, helpers: 58, tokens: 52_000_000, share: 0.25),
            .init(outcome: .nothingRecorded, helpers: 11, tokens: 11_000_000, share: 0.05)], totalHelpers: 114, totalTokens: 209_000_000, helpersWithoutTokenCount: 3, commitsAvailable: true)
        return analysis
    }
}

// MARK: Context, helpers, comparison, forecasts

extension ResumeView {
    fileprivate func card<Content: View>(_ title: String, _ icon: String, info: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(BridgeTheme.brand)
                Text(title).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                InfoButton(title: title, text: info)
            }
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).bridgeCard(padding: 16)
    }

    fileprivate func contextCard(_ analysis: ProjectAnalysis) -> some View {
        card("What each request read", "chart.xyaxis.line", info: "Every request in a long thread re-reads its whole context, so the size of that context is where most tokens go. Each line is one session's tokens read per request, with its compactions marked. The what-if is an estimate with its assumptions stated; it ignores the cost of re-establishing what a fresh thread would have dropped.") {
            if analysis.contexts.isEmpty { Text("No session in this analysis has enough requests to draw a curve.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
            else if analysis.contextSessions > analysis.contexts.count {
                Text("The \(analysis.contexts.count) sessions that read the most, of \(analysis.contextSessions) with enough requests to draw.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
            ForEach(analysis.contexts) { profile in
                VStack(alignment: .leading, spacing: 6) {
                    Chart {
                        ForEach(profile.points.indices, id: \.self) { index in
                            LineMark(x: .value("Time", profile.points[index].at), y: .value("Tokens read", profile.points[index].tokens)).foregroundStyle(BridgeTheme.brand).interpolationMethod(.monotone)
                        }
                        ForEach(profile.compactions.indices, id: \.self) { index in
                            RuleMark(x: .value("Compaction", profile.compactions[index].at)).foregroundStyle(BridgeTheme.warning.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }
                        RuleMark(y: .value("Heavy", ContextForensics.heavyThreshold)).foregroundStyle(BridgeTheme.textTertiary.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 0.5, dash: [2, 4]))
                    }
                    .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.white.opacity(0.06))
                        AxisValueLabel { if let raw = value.as(Double.self), let n = Int(exactly: raw.rounded(.towardZero)), n > 0 { Text(TokenHistory.compact(n)).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary) } }
                    } }
                    .frame(height: 96)
                    .accessibilityLabel("Tokens read per request over time, peak \(TokenHistory.compact(profile.peak)), \(profile.compactions.count) compactions")
                    if profile.partial { Text("Only the later part of this session's record was read; the figures cover that part.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
                    Text("\(profile.requests.formatted()) requests · peak \(TokenHistory.compact(profile.peak)) · typical \(TokenHistory.compact(profile.median)) · \(profile.compactions.count) \(profile.compactions.count == 1 ? "compaction" : "compactions") · \(TokenHistory.compact(profile.totalRead)) read in all")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    if profile.heavyRequests > 0 {
                        Text("\(profile.heavyRequests.formatted()) requests read more than \(TokenHistory.compact(ContextForensics.heavyThreshold)); they account for \(Int((Double(profile.readInHeavyRequests) / Double(max(1, profile.totalRead)) * 100).rounded()))% of what the session read.")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    ForEach(profile.compactions.indices, id: \.self) { index in
                        let mark = profile.compactions[index]
                        if let before = mark.before, let after = mark.after {
                            Text("Compaction \(mark.at.formatted(date: .abbreviated, time: .shortened)): requests read about \(TokenHistory.compact(before)) before and \(TokenHistory.compact(after)) after.")
                                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                        }
                    }
                    if let whatIf = profile.whatIf {
                        HStack(alignment: .top, spacing: 6) {
                            Circle().strokeBorder(BridgeTheme.brand, style: StrokeStyle(lineWidth: 1.2, dash: [2, 2])).frame(width: 9, height: 9).padding(.top, 3)
                            Text("About \(TokenHistory.compact(whatIf.estimatedTokensSaved)) tokens (\(Int((whatIf.shareOfRead * 100).rounded()))% of what it read) over \(whatIf.restarts) restarts. \(whatIf.assumption)")
                                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.padding(10).bridgeWell(cornerRadius: BridgeTheme.radiusWell)
            }
        }
    }

    fileprivate func helpersCard(_ analysis: ProjectAnalysis) -> some View {
        card("What helpers left behind", "person.2.wave.2", info: "Each helper (sub-agent) is sorted by what its records show it left: a file change that later appears in a commit, a file change with no matching commit, a check run, only reading, or nothing recorded. A read-only helper may still have informed its lead; this counts recorded changes and checks only, so it shows where tokens went, not what was useful.") {
            if let helpers = analysis.helpers {
                ForEach(helpers.rows) { row in
                    HStack(spacing: 10) {
                        Text(row.outcome.title).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).frame(width: 250, alignment: .leading)
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.07))
                                Capsule().fill(BridgeTheme.brand.opacity(row.outcome == .changedFilesInCommit ? 0.9 : 0.45)).frame(width: max(3, bar.size.width * row.share))
                            }
                        }.frame(height: 6)
                        Text("\(row.helpers.formatted()) helpers · \(TokenHistory.compact(row.tokens)) · \(Int((row.share * 100).rounded()))%").font(BridgeFont.caption.monospacedDigit()).foregroundStyle(BridgeTheme.textSecondary).frame(width: 190, alignment: .trailing)
                    }
                }
                Text("\(helpers.totalHelpers.formatted()) helpers · \(TokenHistory.compact(helpers.totalTokens)) tokens known" + (helpers.helpersWithoutTokenCount > 0 ? " · \(helpers.helpersWithoutTokenCount) with no token count" : "") + (helpers.commitsAvailable ? "" : " · commit history not scanned, so none can show as reaching a commit"))
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            } else { Text("This project has no helper sessions.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
        }
    }

    fileprivate func sideLine(_ side: MatchedComparison.Side) -> String {
        var parts: [String] = ["\(side.label) · \(side.sessions) sessions"]
        if let tokens = side.medianTokens { parts.append("typical \(TokenHistory.compact(tokens)) tokens") }
        if let perPass = side.tokensPerPass { parts.append("\(TokenHistory.compact(perPass)) per passing check run") }
        if let failed = side.failedCheckShare { parts.append("\(Int((failed * 100).rounded()))% of checks failed") }
        if let interrupted = side.interruptedShare { parts.append("\(Int((interrupted * 100).rounded()))% of turns interrupted") }
        parts.append(side.medianAgentSeconds.map { "typical agent time \(ResumeBrief.duration($0))" } ?? "agent time not recorded")
        return parts.joined(separator: " · ")
    }

    fileprivate func comparisonCard(_ analysis: ProjectAnalysis) -> some View {
        let result = MatchedComparison.build(analysis.sessionStats, by: compareByModel ? .model : .provider)
        return card("Like for like", "scale.3d", info: "Only the same kind of work in the same project and the same role is compared (lead sessions with lead sessions, helpers with helpers), and only with at least \(MatchedComparison.minimumSessionsPerSide) sessions on each side; sessions with no dominant kind of work are left out. It describes what was recorded: tokens per passing check run, the share of check runs that failed, the share of turns a person interrupted, and recorded agent time. Passing check runs stand in for results because outcomes in the ledger aren't yet tied to sessions. It is not a ranking: work in a group still differs in difficulty, and provider charges and waits aren't compared here.") {
            Picker("Compare", selection: $compareByModel) { Text("By harness").tag(false); Text("By model").tag(true) }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 220)
            if let note = result.note { Text(note).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
            ForEach(result.groups) { group in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(group.kind.capitalized) work" + (group.helpers ? ", helpers" : ", lead sessions")).font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                    ForEach(group.sides) { side in
                        Text(sideLine(side))
                            .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    fileprivate var forecastsCard: some View {
        let forecasts = forecastsNow
        return card("Goal forecasts", "scope", info: "Write down what you expect (days, tokens or cost) as a range. It is frozen when you save it and never revised; close it with what actually happened and it is scored. A sentence about your habit appears only after three have closed. The plan line shows how much of each limit is left and where an even pace leads; it does not convert a percentage into tokens, because the allowance's size isn't reported.") {
            runwayLines
            if let summary = ForecastCalibration.summary(forecasts) { Text(summary).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary) }
            ForEach(forecasts) { forecast in forecastRow(forecast) }
            newForecastForm
        }
    }

    @ViewBuilder fileprivate var runwayLines: some View {
        let lines: [(text: String, warn: Bool)] = quotas.keys.sorted { $0.rawValue < $1.rawValue }.flatMap { agent -> [(text: String, warn: Bool)] in
            (quotas[agent]?.windows ?? []).compactMap { window in
                ForecastRunway.reading(for: window, now: Date()).map { (text: "\(TokenHistory.displayName(agent)) · \($0.sentence)", warn: $0.runsOutBeforeReset) }
            }
        }
        ForEach(lines.indices, id: \.self) { index in
            Text(lines[index].text).font(BridgeFont.caption).foregroundStyle(lines[index].warn ? BridgeTheme.warning : BridgeTheme.textSecondary)
        }
    }

    fileprivate var newForecastForm: some View {
        DisclosureGroup("New forecast") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("What is it a forecast of?", text: $forecastTitle).textFieldStyle(.roundedBorder)
                Picker("Measured in", selection: $forecastMetric) { ForEach(GoalForecast.Metric.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                HStack {
                    TextField("Low", text: $forecastLow).textFieldStyle(.roundedBorder)
                    TextField("High", text: $forecastHigh).textFieldStyle(.roundedBorder)
                }
                TextField("Basis (optional)", text: $forecastBasis).textFieldStyle(.roundedBorder)
                Button("Freeze forecast") { freezeForecast() }
                    .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                    .disabled(forecastTitle.isEmpty || Double(forecastLow) == nil || Double(forecastHigh) == nil)
                if let forecastError { Text(forecastError).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            }.padding(.top, 6)
        }.font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textSecondary)
    }

    fileprivate func freezeForecast() {
        guard let path = selected, let low = Double(forecastLow), let high = Double(forecastHigh) else { return }
        do {
            try ledger.addForecast(project: path, title: forecastTitle, metric: forecastMetric, low: low, high: high, basis: forecastBasis)
            forecastTitle = ""; forecastLow = ""; forecastHigh = ""; forecastBasis = ""; forecastError = nil
        } catch { forecastError = (error as? LocalizedError)?.errorDescription ?? "The forecast wasn't saved." }
    }

    fileprivate func forecastRow(_ forecast: GoalForecast) -> some View {
        let score = ForecastCalibration.score(forecast)
        let range = "\(forecast.low.formatted()) to \(forecast.high.formatted()) \(forecast.metric.title.lowercased())"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(forecast.title).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                Text("forecast \(forecast.madeAt.formatted(date: .abbreviated, time: .omitted)): \(range)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                Spacer()
                switch score {
                case .pending: Text("open").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                case .within: Text("held").font(BridgeFont.micro).foregroundStyle(BridgeTheme.success)
                case .above(let ratio): Text("ran above · \(String(format: "%.1f", ratio))× the high end").font(BridgeFont.micro).foregroundStyle(BridgeTheme.warning)
                case .below(let ratio): Text("came in below · \(String(format: "%.1f", ratio))× the low end").font(BridgeFont.micro).foregroundStyle(BridgeTheme.warning)
                }
            }
            if let actual = forecast.actual { Text("Actual: \(actual.formatted()) \(forecast.metric.title.lowercased())").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
            else {
                HStack(spacing: 8) {
                    TextField("Actual \(forecast.metric.title.lowercased())", text: Binding(get: { closing[forecast.id] ?? "" }, set: { closing[forecast.id] = $0 })).textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                    if forecast.metric == .days {
                        Button("Use elapsed") { closing[forecast.id] = String(format: "%.1f", Date().timeIntervalSince(forecast.madeAt) / 86_400) }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                    }
                    if forecast.metric == .tokens {
                        // Computed on click, not on every redraw.
                        Button("Use tokens recorded since") {
                            guard let path = selected else { return }
                            let overview = overview, since = forecast.madeAt, id = forecast.id
                            Task {
                                let observed = await Task.detached(priority: .userInitiated) { Self.observedTokens(overview, project: path, since: since) }.value
                                guard selected == path else { return }
                                if let observed { closing[id] = String(observed); forecastError = nil }
                                else { forecastError = "No token counts are recorded for this project since the forecast, so there is nothing to fill in." }
                            }
                        }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                            .help("The project's recorded tokens from the day the forecast was frozen until now")
                    }
                    Button("Close") {
                        guard let value = Double(closing[forecast.id] ?? "") else { return }
                        do { try ledger.closeForecast(id: forecast.id, actual: value); forecastError = nil }
                        catch { forecastError = (error as? LocalizedError)?.errorDescription ?? "The forecast wasn't closed." }
                    }
                        .buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(Double(closing[forecast.id] ?? "") == nil)
                }
            }
        }.padding(10).bridgeWell(cornerRadius: BridgeTheme.radiusWell)
    }

    /// The project's recorded tokens since a date, from the same accounting as everywhere else.
    /// Unknown stays unknown: nil when no token count is recorded, never 0.
    nonisolated fileprivate static func observedTokens(_ overview: ActivityOverview, project path: String, since date: Date) -> Int? {
        let ids = Set(overview.sessions.filter { ProjectIdentity.shared.canonical($0.projectPath) == path }.map(\.id))
        guard !ids.isEmpty else { return nil }
        return ActivityAccounting.build(overview: overview, sessionIDs: ids, from: date, to: overview.generatedAt).totals.usage.tokensKnown
    }
}

private struct EvidenceSheet: View {
    var status: ClaimStatus
    var done: () -> Void
    @State private var rung = OutcomeRung.checkedLocally
    @State private var result = ClaimEvidence.Result.pass
    @State private var summary = ""
    @State private var environment = ""
    @State private var subject = ""
    @State private var reference = ""
    @State private var kind = ClaimEvidence.Kind.receipt
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add evidence").font(BridgeFont.title)
            Text(status.claim.title).font(BridgeFont.secondary).foregroundStyle(.secondary)
            Picker("Step", selection: $rung) { ForEach(OutcomeRung.allCases.filter { $0 != .claimed }, id: \.self) { Text($0.title).tag($0) } }
            Picker("Kind", selection: $kind) {
                Text("A check or receipt").tag(ClaimEvidence.Kind.receipt)
                Text("Accepted by a person").tag(ClaimEvidence.Kind.acceptance)
                Text("Merged").tag(ClaimEvidence.Kind.commit)
                Text("Deployed").tag(ClaimEvidence.Kind.deploy)
            }
            Picker("Result", selection: $result) { Text("Passed").tag(ClaimEvidence.Result.pass); Text("Failed").tag(ClaimEvidence.Result.fail); Text("Inconclusive").tag(ClaimEvidence.Result.inconclusive) }.pickerStyle(.segmented)
            TextField("What was checked, and what it showed", text: $summary).textFieldStyle(.roundedBorder)
            TextField("Revision or build (optional)", text: $subject).textFieldStyle(.roundedBorder)
            TextField("Where it ran (optional): staging, production…", text: $environment).textFieldStyle(.roundedBorder)
            TextField("Where to find it (optional): a link, file or check name", text: $reference).textFieldStyle(.roundedBorder)
            Text("Recorded as declared by you, against standard v\(status.claim.criterionVersion).").font(BridgeFont.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            HStack {
                Spacer()
                Button("Cancel") { done() }
                Button("Add") {
                    do {
                        try OutcomeLedger.shared.addEvidence(claimID: status.claim.id, rung: rung, kind: kind, result: result, provenance: .declared, summary: summary,
                                                             subject: subject.isEmpty ? nil : subject, environment: environment.isEmpty ? nil : environment,
                                                             reference: reference.isEmpty ? nil : reference)
                        done()
                    } catch { self.error = (error as? LocalizedError)?.errorDescription }
                }.keyboardShortcut(.defaultAction).disabled(summary.isEmpty)
            }
        }.padding(20).frame(width: 460)
    }
}

private struct CriterionSheet: View {
    var status: ClaimStatus
    var done: () -> Void
    @State private var criterion = ""
    @State private var rationale = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Change the standard").font(BridgeFont.title)
            Text("Earlier results are kept and marked as measured against the previous standard.").font(BridgeFont.caption).foregroundStyle(.secondary)
            Text("Was: \(status.claim.criterion)").font(BridgeFont.caption).foregroundStyle(.secondary)
            TextField("New standard", text: $criterion).textFieldStyle(.roundedBorder)
            TextField("Why it changed", text: $rationale).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { done() }
                Button("Change") {
                    do { try OutcomeLedger.shared.changeCriterion(claimID: status.claim.id, to: criterion, rationale: rationale.isEmpty ? nil : rationale); done() }
                    catch { self.error = (error as? LocalizedError)?.errorDescription ?? "The change wasn't saved." }
                }
                    .keyboardShortcut(.defaultAction).disabled(criterion.isEmpty)
            }
            if let error { Text(error).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
        }.padding(20).frame(width: 460).onAppear { criterion = status.claim.criterion }
    }
}

/// A finding's evidence, in order: the numbers that moved, then each event
/// (the edit, the rerun, the result) as a link to the exact turn and tool call.
struct FindingEvidence: View {
    var finding: SessionFinding
    var index: [String: ActivitySession]
    var openTurn: ((FindingLocator.Location) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(finding.numberChanges.enumerated()), id: \.offset) { _, change in
                Label("Changed from \(change.from) to \(change.to) in \(finding.subject)", systemImage: "arrow.right.circle")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            }
            ForEach(Array(finding.evidence.enumerated()), id: \.offset) { _, ref in
                let location = FindingLocator.locate(ref, index: index)
                Button { if let location { openTurn?(location) } } label: {
                    HStack(spacing: 6) {
                        Text(ref.at.formatted(.dateTime.month(.abbreviated).day().hour().minute())).font(BridgeFont.caption.monospacedDigit()).foregroundStyle(BridgeTheme.textTertiary).frame(width: 96, alignment: .leading)
                        Text(ref.note).font(BridgeFont.caption).foregroundStyle(location == nil ? BridgeTheme.textTertiary : BridgeTheme.textPrimary).lineLimit(2)
                        Spacer(minLength: 4)
                        if location != nil && openTurn != nil { Text("Open turn").font(BridgeFont.caption).foregroundStyle(BridgeTheme.brand) }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(location == nil || openTurn == nil)
                .help(location == nil ? "This event's turn isn't in the saved records shown now" : "Open the turn\(ref.recordID == nil ? "" : " at this tool call"), with its measured usage")
            }
            if finding.evidence.isEmpty { Text("No event was kept for this finding.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
        }
    }
}

/// Per-name values with the key they were built for; a changed key rebuilds.
/// A reference held in `@State`, so filling it never redraws the page.
final class BriefMemo {
    private var entries: [String: (key: String, value: Any)] = [:]
    func value<T>(_ name: String, key: String, _ build: () -> T) -> T {
        if let entry = entries[name], entry.key == key, let value = entry.value as? T { return value }
        let value = build()
        if entries.count > 256 { entries.removeAll() }
        entries[name] = (key, value)
        return value
    }
}
