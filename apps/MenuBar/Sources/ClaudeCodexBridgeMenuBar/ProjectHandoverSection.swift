import BridgeCore
import AppKit
import SwiftUI

/// A compact, opt-in view of the recorded plan. No progress or release status
/// is inferred from dates, the number of gates, or the existence of a file.
struct ProjectHandoverSection: View {
    var project: String
    var handover: ProjectOverview.Handover
    var zone: TimeZone
    var wide: Bool
    private let checksExpanded: Bool
    private let rememberExpansion: (Bool) -> Void
    var jumpToMilestones: () -> Void

    init(project: String, handover: ProjectOverview.Handover, zone: TimeZone, wide: Bool,
         checksExpanded: Binding<Bool>, jumpToMilestones: @escaping () -> Void) {
        self.project = project; self.handover = handover; self.zone = zone; self.wide = wide
        self.checksExpanded = checksExpanded.wrappedValue
        rememberExpansion = { checksExpanded.wrappedValue = $0 }
        self.jumpToMilestones = jumpToMilestones
    }

    @StateObject private var reader = HandoverReaderPresenter()

    private var missing: Bool { handover.documentState == .missing }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let headerLayout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            headerLayout {
                heading.frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
                documentButton
            }
            Text(verbatim: handover.plan.summary)
                .font(BridgeFont.body)
                .foregroundStyle(BridgeTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let label = OverviewAnswerPolicy.recordedDate(handover.plan.recordedAt, zone: zone) {
                Text(label + " · planning only, not release approval")
                    .font(BridgeFont.caption)
                    .foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if missing {
                Label("The pinned handover document is unavailable.", systemImage: "exclamationmark.circle")
                    .font(BridgeFont.secondary)
                    .foregroundStyle(BridgeTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bridge.project-handover.document-problem")
            }

            if let resumption = handover.plan.resumption {
                ResumptionAid(project: project, record: resumption)
            }

            Divider().background(BridgeTheme.separator)
            if !handover.plan.openGates.isEmpty {
                HandoverChecksSwitcher(project: project, gates: handover.plan.openGates,
                                       expanded: checksExpanded, remember: rememberExpansion,
                                       summary: nativeSummary, wide: wide, jumpToMilestones: jumpToMilestones)
            } else {
                summary
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .bridgeCard(padding: 16)
        .accessibilityIdentifier("bridge.project-handover")
        .onDisappear { reader.invalidate() }
    }

    private var summary: some View {
        Group {
            if wide {
                HStack(alignment: .top, spacing: 24) {
                    proofGroups.frame(maxWidth: .infinity, alignment: .leading)
                    planningDates.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    proofGroups
                    Divider().background(BridgeTheme.separator)
                    planningDates
                }
            }
        }
    }

    private var nativeSummary: HandoverSummary {
        var evidence: [HandoverSummary.Line] = []
        if handover.proofs.isEmpty { evidence.append(.init("No evidence linked", .secondary)) }
        for scope in ProjectHandover.Reference.Scope.allCases {
            let proofs = handover.proofs.filter { $0.reference.scope == scope }
            guard !proofs.isEmpty else { continue }
            evidence.append(.init(scope == .hosted ? "Dated hosted evidence" : "Local proof", .heading))
            for proof in proofs {
                evidence.append(.init(proof.reference.factTitle, .primary))
                let stamp = proof.fact.map { dateLabel($0.evidence.observed, includeYear: true) }
                evidence.append(.init(([proof.state.rawValue] + [stamp].compactMap { $0 }).joined(separator: " · "),
                                      proof.state == .recorded ? .secondary : .warning))
            }
        }
        var targets: [HandoverSummary.Line] = [.init("Decision targets", .heading)]
        if handover.targets.isEmpty { targets.append(.init("No milestone targets linked to this handover.", .secondary)) }
        for target in handover.targets {
            targets.append(.init(dateLabel(target.due) + " · " + target.milestone.title, .primary))
            if target.daysLeft < 0 { targets.append(.init("Target passed · not confirmed", .warning)) }
        }
        return HandoverSummary(evidence: evidence, targets: targets, hasMilestones: !handover.targets.isEmpty)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Operating handover", systemImage: "flag.checkered")
                .font(BridgeFont.title)
                .foregroundStyle(BridgeTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Conditional target: " + dateLabel(handover.target, includeYear: true))
                .font(BridgeFont.heading)
                .foregroundStyle(BridgeTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if handover.targetDatePassed {
                Text("Target date passed · handover not confirmed")
                    .font(BridgeFont.secondary)
                    .foregroundStyle(BridgeTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var documentButton: some View {
        HandoverReadButton(presenter: reader, project: project, plan: handover.plan, missing: missing)
            .fixedSize()
    }

    private var proofGroups: some View {
        VStack(alignment: .leading, spacing: 12) {
            if handover.proofs.isEmpty {
                Text("No evidence linked").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            }
            ForEach(ProjectHandover.Reference.Scope.allCases, id: \.self) { scope in
                let proofs = handover.proofs.filter { $0.reference.scope == scope }
                if !proofs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(scope == .hosted ? "Dated hosted evidence" : "Local proof")
                            .font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(proofs, id: \.reference) { proof in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: proof.reference.factTitle)
                                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                                let stamp = proof.fact.map { dateLabel($0.evidence.observed, includeYear: true) }
                                Text(([proof.state.rawValue] + [stamp].compactMap { $0 }).joined(separator: " · "))
                                    .font(BridgeFont.caption)
                                    .foregroundStyle(proof.state == .recorded ? BridgeTheme.textSecondary : BridgeTheme.warning)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }

    private var planningDates: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Decision targets")
                .font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if handover.targets.isEmpty {
                Text("No milestone targets linked to this handover.")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(handover.targets.enumerated()), id: \.offset) { _, target in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(dateLabel(target.due))
                            .font(BridgeFont.captionMedium)
                            .foregroundStyle(BridgeTheme.textSecondary)
                            .fixedSize()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: target.milestone.title)
                                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                            if target.daysLeft < 0 {
                                Text("Target passed · not confirmed").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Planning target, not a scheduled release.")
                }
                Button(action: jumpToMilestones) { Label("See milestones", systemImage: "arrow.down") }
                    .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                    .accessibilityIdentifier("bridge.project-handover.milestones")
            }
        }
    }

    private func dateLabel(_ date: Date, includeYear: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = includeYear ? "d MMM yyyy" : "d MMM"
        return formatter.string(from: date)
    }
}

/// Source checks do not open or render the documents, which may contain
/// operational details. A person consults them separately and verifies access.
private struct ResumptionAid: View {
    private struct CheckKey: Equatable {
        let project: String
        let record: ProjectHandover.Resumption
        let revision: Int
    }
    let project: String
    let record: ProjectHandover.Resumption
    @State private var authority: ProjectHandover.Resumption.SourceStatus?
    @State private var runbook: ProjectHandover.Resumption.SourceStatus?
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Resuming work · recorded decision").font(BridgeFont.heading)
            Text(verbatim: "Issuer: \(record.issuer) · Scope: \(record.scope)")
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text("\(record.status(at: context.date).rawValue) · \(record.effectiveAt) to \(record.expiresAt)")
            }
            Text("Recorded only · verify current permission and access independently. Matching bytes do not verify authority or section meaning. No action is automatic.")
            Text("Authority source · \(record.authoritySource.section), last check: \(authority?.rawValue ?? "Checking")")
            Text("Runbook · \(record.runbook.section), last check: \(runbook?.rawValue ?? "Checking")")
            Text("Consult the pinned sources manually. Contents are not displayed; copying includes project-relative references.")
            Button("Recheck pinned sources") { revision += 1 }
                .buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.textSecondary))
            Button("Copy resumption summary") {
                guard let summary = record.continuitySummary(at: Date(), project: project, authority: authority, runbook: runbook) else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(summary, forType: .string)
            }
            .buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.textSecondary))
            .accessibilityHint("Copies recorded context and project-relative references, without document contents. Paste it manually into the next session.")
        }
        .font(BridgeFont.secondary)
        .foregroundStyle(BridgeTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("bridge.project-handover.resumption")
        .task(id: CheckKey(project: project, record: record, revision: revision)) {
            authority = nil; runbook = nil
            let result = await Task.detached(priority: .utility) {
                (record.sourceStatus(record.authoritySource, project: project), record.sourceStatus(record.runbook, project: project))
            }.value
            guard !Task.isCancelled else { return }
            authority = result.0; runbook = result.1
        }
    }
}
