import AppKit
import BridgeCore
import Charts
import SwiftUI

/// The page to read before resuming a long goal. It judges, verifies and finds
/// patterns in work done in Claude Code and Codex; it never starts or steers an
/// agent. Everything shown is read from this Mac's saved records and the
/// operator's own entries, and says how much of the project it covers.
struct ResumeView: View {
    var overview: ActivityOverview
    var isCollecting = false
    /// The plan windows providers report, for the forecast runway line.
    var quotas: [AgentName: QuotaEstimate] = [:]

    @State private var project: String?
    @State private var analysis: ProjectAnalysis?
    @State private var analyzing = false
    @State private var tick = 0
    @State private var newClaimTitle = ""
    @State private var newClaimCriterion = ""
    @State private var newDecision = ""
    @State private var newDecisionWhy = ""
    @State private var newDecisionReopen = ""
    @State private var evidenceFor: ClaimStatus?
    @State private var criterionFor: ClaimStatus?
    @State private var copied = false
    @State private var message: String?

    @State private var forecastTitle = ""
    @State private var forecastMetric = GoalForecast.Metric.days
    @State private var forecastLow = ""
    @State private var forecastHigh = ""
    @State private var forecastBasis = ""
    @State private var closing: [String: String] = [:]
    @State private var decisionError: String?
    @State private var forecastError: String?
    @State private var compareByModel = false

    init(overview: ActivityOverview, isCollecting: Bool = false, quotas: [AgentName: QuotaEstimate] = [:]) {
        self.overview = overview; self.isCollecting = isCollecting; self.quotas = quotas
        // Previews can open on a named project with BRIDGE_RESUME_PROJECT.
        if ProcessInfo.processInfo.environment["BRIDGE_UI_PREVIEW"] == "1", let path = ProcessInfo.processInfo.environment["BRIDGE_RESUME_PROJECT"] {
            _project = State(initialValue: path)
            if ProcessInfo.processInfo.environment["BRIDGE_RESUME_DEMO_ANALYSIS"] == "1" { _analysis = State(initialValue: Self.demoAnalysis(project: path, now: overview.generatedAt)) }
        }
    }

    fileprivate var ledger: OutcomeLedger { OutcomeLedger.shared }

    private var projects: [(path: String, label: String, sessions: Int)] {
        let counts = Dictionary(overview.sessions.compactMap { ProjectIdentity.shared.canonical($0.projectPath) }.map { ($0, 1) }, uniquingKeysWith: +)
        let labels = ReportScope.labels(for: Set(counts.keys))
        return counts.map { (path: $0.key, label: labels[$0.key] ?? ($0.key as NSString).lastPathComponent, sessions: $0.value) }
            .sorted { $0.sessions == $1.sessions ? $0.label < $1.label : $0.sessions > $1.sessions }
    }
    fileprivate var selected: String? { project ?? projects.first?.path }
    private var name: String { projects.first { $0.path == selected }?.label ?? "this project" }

    var body: some View {
        _ = tick
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if projects.isEmpty {
                    if isCollecting { ProgressView().controlSize(.small).padding(.top, 40) }
                    else { HubEmptyState(icon: "arrow.uturn.forward.circle", title: "No projects yet", message: "Once Claude Code or Codex sessions are recorded, you can review a project here before you resume it.") }
                } else {
                    header
                    briefCard
                    claimsCard
                    decisionsCard
                    patternsCard
                    if let analysis {
                        contextCard(analysis)
                        helpersCard(analysis)
                        comparisonCard(analysis)
                    }
                    forecastsCard
                }
            }
            .padding(24).frame(maxWidth: 1_040, alignment: .leading).frame(maxWidth: .infinity)
        }
        .onReceive(NotificationCenter.default.publisher(for: OutcomeLedger.didChange)) { _ in tick += 1 }
        .sheet(item: Binding(get: { evidenceFor.map { IdentifiedStatus(status: $0) } }, set: { if $0 == nil { evidenceFor = nil } })) { item in
            EvidenceSheet(status: item.status) { evidenceFor = nil; tick += 1 }
        }
        .sheet(item: Binding(get: { criterionFor.map { IdentifiedStatus(status: $0) } }, set: { if $0 == nil { criterionFor = nil } })) { item in
            CriterionSheet(status: item.status) { criterionFor = nil; tick += 1 }
        }
        .accessibilityIdentifier("bridge.page.resume")
    }

    private struct IdentifiedStatus: Identifiable { var status: ClaimStatus; var id: String { status.claim.id } }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Picker("Project", selection: Binding(get: { selected ?? "" }, set: { project = $0; analysis = nil; decisionError = nil; forecastError = nil; message = nil })) {
                ForEach(projects, id: \.path) { Text("\($0.label) · \($0.sessions)").tag($0.path) }
            }.labelsHidden().frame(maxWidth: 320)
            Button { runAnalysis() } label: {
                if analyzing { ProgressView().controlSize(.small) } else { Label(analysis == nil ? "Analyze sessions" : "Analyze again", systemImage: "waveform.path.ecg") }
            }.buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(analyzing || selected == nil)
            if let analysis {
                Text(analysis.coverage).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(2)
            } else {
                Text("Reads this project's recent session files on this Mac to find checks and patterns. Nothing leaves your Mac.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(2)
            }
            Spacer()
        }
    }

    private func runAnalysis() {
        guard let path = selected else { return }
        analyzing = true
        let sessions = overview.sessions
        Task {
            let repository = overview.repositories.first { $0.root == path }
            let result = await Task.detached(priority: .utility) { ProjectAnalyzer.analyze(sessions: sessions, project: path, repository: repository) }.value
            await MainActor.run { analysis = result; analyzing = false }
        }
    }

    // MARK: Brief

    private var brief: ResumeBrief {
        guard let path = selected else { return ResumeBrief(project: "", name: "", generatedAt: Date(), coverage: "", verified: [], changedCourse: [], decisions: [], open: [], nextCheck: nil, changedSinceLastCheck: []) }
        let repository = overview.repositories.first { $0.root == path }
        return ResumeBrief.build(project: path, name: name, claims: ledger.statuses(project: path), decisions: ledger.decisions(project: path), analysis: analysis, repository: repository, now: overview.generatedAt)
    }

    private var briefCard: some View {
        let value = brief
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.uturn.forward.circle").foregroundStyle(BridgeTheme.brand)
                Text("Before you resume").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                InfoButton(title: "Before you resume", text: "A short brief of what the saved records and your own entries show: what is verified and how far, what changed course, which decisions still hold, what is open, and the cheapest check worth running first. It describes evidence and never says the work is right. Copy it into Claude Code or Codex to start the next session from the same facts. This app doesn't start or steer either one.")
                Spacer()
                Button { copy(value.markdown) } label: { Label(copied ? "Copied" : "Copy brief", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(BridgeSecondaryButtonStyle(compact: true)).accessibilityIdentifier("bridge.resume.copy")
            }
            briefSection("Verified", "checkmark.seal", value.verified, empty: "Nothing is recorded as verified yet.")
            if let problem = ledger.readProblem { Label(problem, systemImage: "exclamationmark.triangle").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            if !value.reusable.isEmpty { briefSection("Evidence worth reusing", "arrow.2.squarepath", value.reusable, empty: "") }
            if !value.changedSinceLastCheck.isEmpty { briefSection("Changed since the last verification", "arrow.triangle.branch", value.changedSinceLastCheck, empty: "") }
            briefSection("Changed course", "arrow.triangle.swap", value.changedCourse, empty: "No change of criteria or route recorded.")
            briefSection("Decisions that still hold", "pin", value.decisions, empty: "No decisions recorded. Add the ones later work shouldn't reopen.")
            briefSection("Open", "circle.dashed", value.open, empty: "Nothing recorded as open.")
            if !value.patterns.isEmpty { briefSection("Patterns observed (not causes)", "waveform.path.ecg", value.patterns, empty: "") }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "scope").foregroundStyle(BridgeTheme.brand).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cheapest useful check").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                    Text(value.nextCheck ?? "Analyze sessions to see which checks this project has run.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                }
            }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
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

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    // MARK: Claims

    private var claimsCard: some View {
        let statuses = ledger.statuses(project: selected)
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
            if !status.unevidencedBelow.isEmpty {
                Text("Nothing recorded for: \(status.unevidencedBelow.map { $0.title.lowercased() }.joined(separator: ", ")). A higher step was evidenced, but these weren't.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            }
            if let boundary = status.boundary {
                Text("Evidence stops before: \(boundary.title.lowercased()). \(boundary.missing).").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
            if !status.evidence.isEmpty || !status.changes.isEmpty {
                DisclosureGroup("History · \(status.evidence.count) evidence · \(status.changes.count) standard changes") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(status.changes) { change in
                            Text("Standard changed to v\(change.version): \(change.criterion)\(change.rationale.map { " (\($0))" } ?? "")").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                        }
                        ForEach(status.evidence) { item in
                            Text("\(item.rung.title) · \(item.result.rawValue) · \(item.provenance.rawValue) · v\(item.criterionVersion): \(item.summary)\(item.environment.map { " [\($0)]" } ?? "")")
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
        let decisions = ledger.decisions(project: selected)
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
                if analysis.findings.isEmpty { Text("No patterns found in the sessions analysed.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary) }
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
                Text("Choose Analyze sessions to read this project's recent session files.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary)
            }
        }.bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func findingRow(_ finding: SessionFinding) -> some View {
        let icon: String = { switch finding.kind { case .passedAfterCheckChanged: return "slider.horizontal.3"; case .repeatedFailureUnchanged: return "arrow.triangle.2.circlepath"; case .rereadAfterCompaction: return "arrow.counterclockwise" } }()
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon).foregroundStyle(finding.numberChanges.isEmpty ? BridgeTheme.textTertiary : BridgeTheme.warning).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(finding.subject): \(finding.summary)").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    Text(observed(finding)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
        }
        .help(finding.evidence.map { "\($0.note) · \($0.at.formatted(date: .abbreviated, time: .shortened))" }.joined(separator: "\n"))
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
        let forecasts = ledger.forecasts(project: selected)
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
                            if let observed = observedTokens(since: forecast.madeAt) { closing[forecast.id] = String(observed); forecastError = nil }
                            else { forecastError = "No token counts are recorded for this project since the forecast, so there is nothing to fill in." }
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
    fileprivate func observedTokens(since date: Date) -> Int? {
        guard let path = selected else { return nil }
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
