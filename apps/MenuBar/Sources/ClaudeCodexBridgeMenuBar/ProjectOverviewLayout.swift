import BridgeCore
import SwiftUI

// The overview's reading order. Tier 1 answers the four questions a newcomer
// asks (what is live, what is due, who decides, what could go wrong); tier 2
// is what changed; tier 3 holds the evidence, in the same order as the
// answers, with a jump bar. Every answer links down to its detail.

/// Anchors for the details below the fold.
enum OverviewAnchor: String, CaseIterable, Identifiable {
    case production, decisionChecks, milestones, autonomy, risks, development, workstreams, history, snapshots
    var id: String { rawValue }
    var title: String {
        switch self {
        case .production: return "In production"
        case .decisionChecks: return "Next checks"
        case .milestones: return "Milestones"
        case .autonomy: return "Who decides"
        case .risks: return "Open risks"
        case .development: return "In development"
        case .workstreams: return "Workstreams and cost"
        case .history: return "How we got here"
        case .snapshots: return "Saved overviews"
        }
    }
}

/// A pinned decision's evidence disclosure, distinct from the high-level
/// overview sections. Titles and rank are never used as scroll identities.
struct OverviewDecisionEvidenceAnchor: Hashable {
    let decisionKey: String
}

/// Rendering-only evidence route for an explicitly isolated snapshot. It
/// expands the same disclosure as the native button; it never opens a file.
enum OverviewEvidencePreview {
    static func isIsolatedSnapshot(_ env: [String: String]) -> Bool {
        env["BRIDGE_UI_PREVIEW"] == "1" && env["BRIDGE_GOAL_REPLAY_PREVIEW"] == "1" &&
        env["BRIDGE_REFRESH_FIXTURE"]?.hasPrefix("/") == true &&
        env["BRIDGE_PROJECT_PROFILES"]?.hasPrefix("/") == true &&
        env["BRIDGE_REPORTS_SNAPSHOT"]?.hasPrefix("/") == true
    }

    static func decisionKey(in env: [String: String]) -> String? {
        guard isIsolatedSnapshot(env),
              let key = env["BRIDGE_PROJECT_EVIDENCE_PREVIEW"],
              key.utf8.count <= 120,
              key.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:-]*$"#, options: .regularExpression) != nil,
              !key.contains("\n"), !key.contains("\r") else { return nil }
        return key
    }

    static func milestoneDecisionKey(in env: [String: String]) -> String? {
        guard isIsolatedSnapshot(env), env["BRIDGE_REPORTS_SECTION"] == "Project Overview",
              env["BRIDGE_PROJECT_EVIDENCE_PREVIEW"]?.isEmpty != false,
              let key = env["BRIDGE_PROJECT_MILESTONE_DECISION_PREVIEW"], ProjectMemoryAssumptionReadback.validID(key)
        else { return nil }
        return key
    }
}

/// Keyboard alternatives to the same visible controls. No project-wide or
/// host-wide shortcut is registered.
enum OverviewKeyboardShortcut {
    case nextChecks, deliverableEvidence, previewReference
    var character: Character {
        switch self { case .nextChecks: return "k"; case .deliverableEvidence: return "e"; case .previewReference: return "p" }
    }
    var keyCode: UInt16 {
        switch self { case .nextChecks: return 40; case .deliverableEvidence: return 14; case .previewReference: return 35 }
    }
    var glyphs: String { "⌥⌘" + String(character).uppercased() }
    var shortcut: KeyboardShortcut { KeyboardShortcut(KeyEquivalent(character), modifiers: [.option, .command]) }
}

/// Words for incomplete source evidence. Presentation never infers a live
/// service, a human approval boundary, or a risk ranking from missing fields.
enum OverviewAnswerPolicy {
    static func riskCount(_ count: Int) -> String { count == 1 ? "1 open risk" : "\(count) open risks" }
    static func dashboardColumns(_ available: Int) -> Int { available >= 2 ? 2 : 1 }
    static let noHumanStage = "No human decision recorded"
    static let riskTitle = "Open risk"
    static func decisionFirst(kinds: [String]) -> Bool {
        ["searchDemo", "practiceIndependent"].contains { type in kinds.filter { $0 == type }.count == 1 }
    }
    static func recordedDate(_ raw: String, zone: TimeZone) -> String? {
        guard let date = ProjectProfile.date(raw, in: zone) else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = zone
        format.dateFormat = raw.contains("T") ? "d MMM yyyy, HH:mm" : "d MMM yyyy"
        return "Recorded " + format.string(from: date)
    }
    static func assembledLabel(_ date: Date, zone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted).weekday(.abbreviated)
        style.locale = Locale(identifier: "en_US_POSIX")
        style.timeZone = zone
        style.calendar = Calendar(identifier: .gregorian)
        let city = zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone.identifier
        return "Overview assembled \(date.formatted(style)) · \(city) time · source dates vary"
    }
    static func recordedScope(_ summary: String) -> String? {
        let value = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    static func recordedEvidence(age: String, missing: Bool, changed: Bool) -> String {
        if missing { return "\(age) · source unavailable" }
        if changed { return "\(age) · source changed since observation" }
        return age
    }
}

/// Tier 1: the project and its "as of" line on the page, then four answers
/// in one card — four across on a wide page, 2×2 on a medium one, stacked
/// when narrow — read left to right, top to bottom.
struct OverviewAnswers<Controls: View>: View {
    var overview: ProjectOverview
    /// 4, 2 or 1, chosen by the page from its width.
    var columns: Int = 2
    var jump: (OverviewAnchor) -> Void
    var decisionFirst = false
    /// The page's side-column width, so the headline's last cell lines up with it.
    var sideWidth: CGFloat = 0
    var databaseEvidence: ProjectMemoryDeploymentEvidenceButton? = nil
    /// Optional showcase between the title and the answers.
    var banner: AnyView? = nil
    @ViewBuilder var controls: Controls

    private var asOf: String {
        OverviewAnswerPolicy.assembledLabel(overview.builtAt, zone: overview.zone)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    title
                    Spacer(minLength: 16)
                    controls
                }
                VStack(alignment: .leading, spacing: 12) {
                    title
                    controls
                }
            }
            if let banner { banner.padding(.bottom, 6) }
            Group {
                if !overview.stages.isEmpty && (decisionFirst || banner != nil) {
                    dashboard
                } else if decisionFirst {
                    headline
                } else {
                    switch columns {
                    case 4...: answersRow
                    case 2, 3: answersGrid
                    default: answersStack
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: BridgeTheme.radiusCard, style: .continuous).fill(BridgeTheme.surface))
            .overlay(RoundedRectangle(cornerRadius: BridgeTheme.radiusCard, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(overview.name).font(.system(size: 22, weight: .semibold)).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1)
            Text(asOf).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private var vRule: some View { Rectangle().fill(BridgeTheme.separator).frame(width: 1).gridCellUnsizedAxes(.vertical) }

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if OverviewAnswerPolicy.dashboardColumns(columns) == 2 {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { liveCell; vRule; automationCell }
                    Rectangle().fill(BridgeTheme.separator).frame(height: 1).gridCellColumns(3).gridCellUnsizedAxes(.horizontal)
                    GridRow { blockedCell; vRule; nextCell }
                }
            } else {
                liveCell; Divider(); automationCell; Divider(); blockedCell; Divider(); nextCell
            }
            Divider()
            HStack {
                Text("Recorded evidence · Not a live health check")
                Spacer(minLength: 0)
                if let databaseEvidence { databaseEvidence }
            }.font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .padding(.horizontal, 20).padding(.vertical, 10)
        }
    }

    private var liveCell: some View {
        AnswerCell(question: "What’s live", anchor: .production, jump: jump, status: BridgeTheme.textSecondary) {
            if let card = overview.production.first {
                answer(card.release.service + " · " + String(card.release.revision.prefix(8)))
                support(OverviewAnswerPolicy.recordedEvidence(
                    age: OverviewAnswerPolicy.recordedDate(card.release.observedAt, zone: overview.zone) ?? card.evidence.age,
                    missing: card.evidence.state == .missing, changed: card.evidence.changedSinceObserved))
                if let summary = OverviewAnswerPolicy.recordedScope(card.release.summary) { support(summary) }
            } else { answer("No deployment recorded") }
        }
    }

    private var automationCell: some View {
        AnswerCell(question: "Automation", anchor: .autonomy, jump: jump, status: BridgeTheme.textSecondary) {
            let stages = overview.stages.map(\.stage)
            let people = stages.filter { $0.state == .humanOwned }.map(\.name)
            let automated = stages.filter { $0.state == .demonstrated }.map(\.name)
            let partial = stages.filter { $0.state == .partial }.map(\.name)
            let pending = stages.filter { $0.state == .notDemonstrated }.map(\.name)
            if !pending.isEmpty { line("Not demonstrated", list(pending)) }
            if !automated.isEmpty { line("Demonstrated", list(automated)) }
            if !partial.isEmpty { line("Partial", list(partial)) }
            if !people.isEmpty { line("Human decisions", list(people)) }
            if let proof = stages.first?.demonstrated { support(proof) }
        }
    }

    private var blockedCell: some View {
        AnswerCell(question: "What’s blocked", anchor: .risks, jump: jump, status: overview.risks.isEmpty ? nil : BridgeTheme.warning) {
            if let top = overview.risks.first {
                answer(top.risk.title)
                if let detail = top.risk.detail { support(detail) }
                note(OverviewAnswerPolicy.riskCount(overview.risks.count) + " · " + top.evidence.age)
            } else { answer("No open risk recorded") }
        }
    }

    private var nextCell: some View {
        AnswerCell(question: "What’s next", anchor: .milestones, jump: jump, status: BridgeTheme.textSecondary) {
            if let next = overview.watchlist.first(where: { $0.daysLeft >= 0 }) {
                answer(next.milestone.title)
                support(dueDate(next.due) + " · " + next.dueText + (next.milestone.owner.map { " · " + $0 } ?? ""))
                support(next.milestone.promises)
            } else { answer("No upcoming milestone recorded") }
        }
    }

    private var answersRow: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { production; vRule; milestone; vRule; autonomy; vRule; risk }
        }
    }

    private var answersGrid: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { production; vRule; milestone }
            Rectangle().fill(BridgeTheme.separator).frame(height: 1).gridCellColumns(3).gridCellUnsizedAxes(.horizontal)
            GridRow { autonomy; vRule; risk }
        }
    }

    /// Decision-first headline: what is deployed, what is due and the top
    /// risk. Who decides is answered by the deliverables below it.
    @ViewBuilder private var headline: some View {
        switch columns {
        case 4...:
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    production
                    vRule
                    milestone.frame(width: max(260, sideWidth * 0.82))
                    vRule
                    risk.frame(width: max(300, sideWidth + 12))
                }
            }
        case 2, 3:
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { production.gridCellColumns(3) }
                Rectangle().fill(BridgeTheme.separator).frame(height: 1).gridCellColumns(3).gridCellUnsizedAxes(.horizontal)
                GridRow { milestone; vRule; risk }
            }
        default:
            VStack(alignment: .leading, spacing: 0) {
                production
                Divider().overlay(BridgeTheme.separator)
                milestone
                Divider().overlay(BridgeTheme.separator)
                risk
            }
        }
    }

    private var answersStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            production
            Divider().overlay(BridgeTheme.separator)
            milestone
            Divider().overlay(BridgeTheme.separator)
            autonomy
            Divider().overlay(BridgeTheme.separator)
            risk
        }
    }

    // MARK: The four answers

    private var production: some View {
        let cards = decisionFirst ? Array(overview.production.prefix(2)) : overview.production
        let evidence = cards.map {
            let date = decisionFirst ? OverviewAnswerPolicy.recordedDate($0.release.observedAt, zone: overview.zone) : nil
            return OverviewAnswerPolicy.recordedEvidence(age: date ?? $0.evidence.age,
                missing: $0.evidence.state == .missing, changed: $0.evidence.changedSinceObserved)
        }
        // One date line when every record shares it; otherwise each says its own.
        let shared = !decisionFirst && Set(evidence).count == 1 ? evidence.first : nil
        return AnswerCell(question: "Last recorded deployment", anchor: .production, jump: jump, status: BridgeTheme.textTertiary) {
            if cards.isEmpty {
                answer("Nothing recorded as deployed")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(cards.enumerated()), id: \.offset) { index, card in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(card.release.service).font(.system(size: 15, weight: .semibold)).foregroundStyle(BridgeTheme.textPrimary)
                                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                                Text(String(card.release.revision.prefix(8))).font(BridgeFont.mono).foregroundStyle(BridgeTheme.textSecondary)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(BridgeTheme.control))
                                    .fixedSize()
                                if shared == nil {
                                    Text(evidence[index]).font(BridgeFont.caption).monospacedDigit().foregroundStyle(BridgeTheme.textSecondary)
                                        .lineLimit(1).truncationMode(.tail)
                                }
                                Spacer(minLength: 0)
                            }
                            // The recorded scope (for example, database authority),
                            // not only the service and SHA.
                            if let scope = OverviewAnswerPolicy.recordedScope(card.release.summary) {
                                Text(scope).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(scope)
                            }
                        }
                    }
                }
                HStack(alignment: .center, spacing: 12) {
                    Text((shared.map { "\($0) · " } ?? "") + (cards.count > 1 ? "Historical records, not live health checks" : "Historical record, not a live health check"))
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let databaseEvidence { databaseEvidence.fixedSize() }
                }.padding(.top, 6)
                if cards.count < overview.production.count {
                    note("See deployment evidence for \(overview.production.count - cards.count) more records.")
                }
            }
        }
    }

    private var milestone: some View {
        let upcoming = overview.watchlist.filter { $0.daysLeft >= 0 }
        let next = upcoming.first ?? overview.watchlist.first
        let color: Color? = next.map {
            if $0.isPlanningTarget { return BridgeTheme.textTertiary }
            return $0.daysLeft < 0 ? BridgeTheme.danger : $0.daysLeft <= 2 ? BridgeTheme.warning : BridgeTheme.textTertiary
        }
        return AnswerCell(question: "What’s due next", anchor: .milestones, jump: jump, status: color) {
            if let next {
                answer(next.milestone.title)
                support("\(dueDate(next.due)) · \(next.dueText)" + (next.milestone.owner.map { " · owner \($0)" } ?? ""))
                if let proof = next.milestone.missingProof, let first = proof.first {
                    line("Still to prove", first + (proof.count > 1 ? " · \(proof.count - 1) more" : "")).lineLimit(2)
                }
                if upcoming.count > 1, let last = upcoming.last { note("\(upcoming.count - 1) more due by \(dueDate(last.due))") }
                else if let not = next.milestone.notPromised { note(not) }
            } else {
                answer("No milestone recorded")
            }
        }
    }

    private var autonomy: some View {
        let stages = overview.stages.map(\.stage)
        let people = stages.filter { $0.state == .humanOwned }.map(\.name)
        let shown = stages.filter { $0.state == .demonstrated }.map(\.name)
        let partly = stages.filter { $0.state == .partial }.map(\.name)
        let notYet = stages.filter { $0.state == .notDemonstrated }.map(\.name)
        return AnswerCell(question: "Who decides", anchor: .autonomy, jump: jump, status: stages.isEmpty ? BridgeTheme.textTertiary : BridgeTheme.textSecondary) {
            if stages.isEmpty {
                answer("No stages recorded")
            } else {
                answer(people.isEmpty ? OverviewAnswerPolicy.noHumanStage : "\(list(people).prefix(1).uppercased())\(list(people).dropFirst()) \(people.count == 1 ? "stays" : "stay") with people")
                if !shown.isEmpty { line("Demonstrated", list(shown)) }
                if !partly.isEmpty { line("Partly demonstrated", list(partly)) }
                if !notYet.isEmpty { line("Not demonstrated", list(notYet)) }
            }
        }
    }

    private var risk: some View {
        let risks = overview.risks
        return AnswerCell(question: OverviewAnswerPolicy.riskTitle, anchor: .risks, jump: jump, status: risks.isEmpty ? BridgeTheme.textTertiary : BridgeTheme.warning) {
            if let top = risks.first {
                answer(top.risk.title)
                if decisionFirst, let detail = top.risk.detail {
                    Text(detail).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(detail)
                }
                support(([top.risk.owner.map { "Owner \($0)" }, top.evidence.age].compactMap { $0 }).joined(separator: " · "))
                if risks.count > 1 { note(risks.count == 2 ? "1 more open risk" : "\(risks.count - 1) more open risks") }
            } else {
                answer("No open risk recorded")
            }
        }
    }

    // MARK: Type scale for an answer

    private func answer(_ text: String) -> some View {
        Text(text).font(.system(size: 16, weight: .semibold)).foregroundStyle(BridgeTheme.textPrimary)
            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
    }
    private func support(_ text: String) -> some View {
        Text(text).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
    private func note(_ text: String) -> some View {
        Text(text).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
    private func line(_ lead: String, _ text: String) -> some View {
        (Text("\(lead): ").font(BridgeFont.secondaryMedium).foregroundColor(BridgeTheme.textSecondary)
         + Text(text).font(BridgeFont.secondary).foregroundColor(BridgeTheme.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
    }
    private func list(_ names: [String]) -> String {
        let lower = names.map { $0.lowercased() }
        guard let last = lower.last else { return "" }
        return lower.count == 1 ? last : lower.dropLast().joined(separator: ", ") + " and " + last
    }
    private func dueDate(_ date: Date) -> String {
        var style = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        style.timeZone = overview.zone
        style.calendar = Calendar(identifier: .gregorian)
        return date.formatted(style)
    }
}

/// One answer: the question as an eyebrow, a status dot, the answer, and a
/// quiet link down to its evidence.
private struct AnswerCell<Content: View>: View {
    var question: String
    var anchor: OverviewAnchor
    var jump: (OverviewAnchor) -> Void
    var status: Color?
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                if let status { Circle().fill(status).frame(width: 7, height: 7) }
                Text(question.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(BridgeTheme.textSecondary)
                Spacer(minLength: 4)
                Button { jump(anchor) } label: {
                    HStack(spacing: 3) { Text("Details"); Image(systemName: "arrow.down").font(.system(size: 9, weight: .semibold)) }
                        .font(BridgeFont.caption).foregroundStyle(hovering ? BridgeTheme.textPrimary : BridgeTheme.textSecondary)
                }
                .buttonStyle(.plain).onHover { hovering = $0 }
                .help("Jump to \(anchor.title)")
                .accessibilityLabel("Jump to \(anchor.title)")
            }
            .padding(.bottom, 2)
            VStack(alignment: .leading, spacing: 5) { content }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(question))
    }
}

/// Tier 3's opening: a label and a row of jumps, in the same order as the answers.
struct OverviewDetailsBar: View {
    var anchors: [OverviewAnchor]
    var jump: (OverviewAnchor) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("DETAILS AND EVIDENCE").font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(BridgeTheme.textTertiary).fixedSize()
                Rectangle().fill(BridgeTheme.separator).frame(height: 1)
            }
            FlowChips(anchors: anchors, jump: jump)
        }
    }
}

private struct FlowChips: View {
    var anchors: [OverviewAnchor]
    var jump: (OverviewAnchor) -> Void
    var body: some View {
        WrapLayout(spacing: 20) {
            ForEach(anchors) { anchor in
                JumpLink(title: anchor.title) { jump(anchor) }
            }
        }
    }
}

/// An in-page jump: quiet text with a down arrow, brighter on hover. It reads
/// as navigation, distinct from the grey tags that label data.
private struct JumpLink: View {
    var title: String
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary)
            }
            .font(BridgeFont.secondaryMedium)
            .foregroundStyle(hovering ? BridgeTheme.textPrimary : BridgeTheme.textSecondary)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .onHover { hovering = $0 }
        .help("Jump to \(title)")
        .accessibilityLabel("Jump to \(title)")
    }
}

/// Lays children out left to right, wrapping to a new line when the row is full.
private struct WrapLayout: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews) {
            for (index, x) in zip(row.indices, row.xs) {
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }
    private struct Row { var indices: [Int] = []; var xs: [CGFloat] = []; var width: CGFloat = 0; var y: CGFloat = 0; var height: CGFloat = 0 }
    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            var row = rows[rows.count - 1]
            let x = row.indices.isEmpty ? 0 : row.width + spacing
            row.indices.append(index); row.xs.append(x); row.width = x + size.width; row.height = max(row.height, size.height)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

/// Every open risk with its owner, detail and source.
struct OpenRisksSection: View {
    var risks: [ProjectOverview.RiskRow]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            OverviewHeader(title: "Open risks", icon: "exclamationmark.triangle", count: risks.count)
            if risks.isEmpty {
                Text("The profile records no open risk.").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(risks.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().overlay(BridgeTheme.separator) }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(BridgeTheme.warning)
                                Text(row.risk.title).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                                if let owner = row.risk.owner { Text("Owner: \(owner)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
                            }
                            if let detail = row.risk.detail {
                                Text(detail).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                            EvidenceLine(evidence: row.evidence, lead: nil)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
                    }
                }.padding(.horizontal, 12).bridgeCard(padding: 0)
            }
        }
    }
}
