import Foundation
import SwiftUI
import BridgeCore

/// Presentation-only inputs. The caller is responsible for selecting and
/// validating evidence; this view does not infer readiness or open files.
struct ProjectMemoryWidgetModel {
    enum Deliverable: Int, CaseIterable { case searchDemo, practiceIndependent }
    enum Status: String { case ready = "Ready", unconfirmed = "Unconfirmed", failed = "Failed", unresolved = "Unresolved" }
    struct Evidence {
        enum SourceStatus: Equatable { case checking, available, unavailable }
        let summary: String
        let scope: String
        let date: String
        let localPath: String?
        var sourceAvailable: Bool = true
        var sourceChecking: Bool = false
        var line: Int? = nil
        var sourceStatus: SourceStatus { sourceChecking ? .checking : (sourceAvailable ? .available : .unavailable) }
        var sourceMessage: String? {
            switch sourceStatus {
            case .checking: return "Checking source…"
            case .available: return nil
            case .unavailable: return "Source unavailable, changed, or not approved; review its configured digest."
            }
        }
    }
    struct Row {
        let deliverable: Deliverable
        let outcome: String
        let status: Status
        let owner: String
        /// Caller-supplied Gregorian calendar date with its project zone stated.
        let deadline: String?
        let acceptedEvidence: Evidence?
        let nextProof: String
        var customTitle: String? = nil
        var configuredEvidence: Evidence? = nil
        var contextIndex: Int? = nil
        var disclosureKey: String? = nil
        var sourceChecks: [ProjectMemorySourceFreshness.Review] = []
        var scopeNote: String? = nil
        var acceptance: ProjectMemoryAcceptance.Report? = nil
        var acceptancePending = false
    }
    struct Recheck {
        let id: String
        let decision: String
        let action: String
        /// Lower rank is more consequential; ties use earliest deadline.
        let decisionRank: Int
        let due: Date?
        let evidence: Evidence?
        var contextIndex: Int? = nil
        var sourceChecks: [ProjectMemorySourceFreshness.Review] = []
        var isUnranked: Bool = false
        var disclosureKey: String? = nil
        var acceptance: ProjectMemoryAcceptance.Report? = nil
        var acceptancePending = false
    }
    let rows: [Row]
    let rechecks: [Recheck]
    let timeZoneID: String

    /// Private-profile statements are plans, not proof of successful outcomes.
    static func from(profile: ProjectProfile, availablePaths: Set<String> = [], checking: Bool = false,
                     sourceChecks: [Int: [ProjectMemorySourceFreshness.Review]] = [:], boundPrimaryIndices: Set<Int>? = nil,
                     freshnessIsCurrent: Bool = true,
                     acceptance: [String: ProjectMemoryAcceptance.Report] = [:]) -> Self {
        let decisions = profile.memoryDecisions ?? []
        func disclosureKey(_ item: ProjectProfile.MemoryDecision) -> String? {
            guard let key = item.decisionKey,
                  key.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:-]{0,119}$"#, options: .regularExpression) != nil,
                  decisions.filter({ $0.decisionKey == key }).count == 1 else { return nil }
            return key
        }
        func configuredSource(_ item: ProjectProfile.MemoryDecision, index: Int) -> Evidence? {
            let fresh = (sourceChecks[index] ?? []).first { $0.label == "Decision reference" && item.decisionKey != nil && $0.decisionKey == item.decisionKey && $0.expectedDigest == item.sourceDigest }
            return item.source.map { source in Evidence(summary: source.label ?? "Configured source",
                scope: item.environment, date: "recorded \(item.observedAt) · \(profile.timeZone ?? "time zone not set")",
                localPath: source.path, sourceAvailable: (boundPrimaryIndices?.contains(index) ?? true) && availablePaths.contains(source.path) &&
                    (boundPrimaryIndices == nil ? (fresh.map { $0.state == .matchingBytes } ?? true) : (freshnessIsCurrent && fresh?.state == .matchingBytes)),
                sourceChecking: checking && (boundPrimaryIndices?.contains(index) ?? true),
                line: source.line) }
        }
        func acceptanceFor(_ item: ProjectProfile.MemoryDecision) -> (ProjectMemoryAcceptance.Report?, Bool) {
            guard let key = disclosureKey(item),
                  profile.decisionAcceptance?.filter({ $0.decisionKey == key }).count == 1 else { return (nil, false) }
            guard let report = acceptance[key], report.decisionKey == key, report.state != .notConfigured else { return (nil, true) }
            return (report, false)
        }
        let rows: [Row] = decisions.enumerated().compactMap { index, item in
            let kind: Deliverable
            switch item.kind {
            case "searchDemo": kind = .searchDemo
            case "practiceIndependent": kind = .practiceIndependent
            default: return nil
            }
            let (proof, pending) = acceptanceFor(item)
            return Row(deliverable: kind, outcome: item.outcome, status: status(proof),
                       owner: item.owner, deadline: item.deadline.map { "\($0) · \(profile.timeZone ?? "time zone not set")" },
                       acceptedEvidence: nil, nextProof: item.nextProof, customTitle: item.title,
                       configuredEvidence: configuredSource(item, index: index), contextIndex: index,
                       disclosureKey: disclosureKey(item), sourceChecks: (sourceChecks[index] ?? []).filter { item.decisionKey != nil && $0.decisionKey == item.decisionKey },
                       scopeNote: ProjectMemoryDecisionBoundary.note(forProfileKind: item.kind), acceptance: proof, acceptancePending: pending)
        }
        let checks: [Recheck] = decisions.enumerated().compactMap { index, item in
            let reviews = (sourceChecks[index] ?? []).filter { item.decisionKey != nil && $0.decisionKey == item.decisionKey }
            let due = profile.timeZone.flatMap(TimeZone.init(identifier:)).flatMap { zone in
                item.deadline.flatMap { ProjectProfile.date($0, in: zone) }
            }
            let (proof, pending) = acceptanceFor(item)
            return Recheck(id: "\(index):\(item.kind)",
                decision: "\(item.title) · \(item.environment) · recorded \(item.observedAt)",
                action: item.nextProof, decisionRank: item.recheckRank ?? Int.max, due: due, evidence: configuredSource(item, index: index), contextIndex: index,
                sourceChecks: reviews, isUnranked: item.recheckRank == nil, disclosureKey: disclosureKey(item),
                acceptance: proof, acceptancePending: pending)
        }
        return Self(rows: rows, rechecks: checks, timeZoneID: profile.timeZone ?? "")
    }

    static func status(_ report: ProjectMemoryAcceptance.Report?) -> Status {
        guard let report, report.state == .evaluated else { return .unconfirmed }
        switch report.status {
        case .ready: return .ready
        case .failed: return .failed
        case .unresolved: return .unresolved
        case .unconfirmed: return .unconfirmed
        }
    }

    var orderedRows: [Row] {
        // A duplicate must not silently choose a potentially conflicting row.
        Deliverable.allCases.compactMap { kind in
            let matching = rows.filter { $0.deliverable == kind }
            return matching.count == 1 ? matching[0] : nil
        }
    }
    /// Keep every ambiguous entry visible without selecting one as truth.
    var conflictingRows: [Row] {
        rows.filter { row in rows.filter { $0.deliverable == row.deliverable }.count > 1 }
    }
    var conflictingContextIndices: Set<Int> { Set(conflictingRows.compactMap(\.contextIndex)) }
    var allowsSearchFallback: Bool { !rows.contains { $0.deliverable == .searchDemo } }
    var allowsPracticeFallback: Bool { !rows.contains { $0.deliverable == .practiceIndependent } }
    private var sortedRechecks: [Recheck] {
        rechecks.sorted {
            if $0.decisionRank != $1.decisionRank { return $0.decisionRank < $1.decisionRank }
            if $0.due != $1.due { return ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
            return $0.id < $1.id
        }
    }
    var rankedRechecks: [Recheck] {
        Array(sortedRechecks.filter { !$0.isUnranked }.prefix(3))
    }
    /// Give only the highest-ranked recheck an evidence shortcut, and only
    /// if it points to the same uniquely identified deliverable.
    var keyboardEvidenceRecheckID: String? {
        guard let top = rankedRechecks.first, let key = top.disclosureKey, let index = top.contextIndex,
              orderedRows.contains(where: { $0.disclosureKey == key && $0.contextIndex == index }) else { return nil }
        return top.id
    }
    var keyboardEvidenceDecisionKey: String? {
        guard keyboardEvidenceRecheckID != nil else { return nil }
        return rankedRechecks.first?.disclosureKey
    }
    var additionalRechecks: [Recheck] {
        let shown = Set(rankedRechecks.map(\.id))
        return sortedRechecks.filter { !shown.contains($0.id) }
    }
    var additionalSourceAlerts: [Recheck] {
        additionalRechecks.filter { $0.sourceChecks.contains { $0.state != .matchingBytes } }
    }

    /// Only absolute, normalized local paths may be handed to the host's
    /// source-opening callback. No shell, URL scheme, or traversal is allowed.
    static func safeLocalPath(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), !path.contains("\0"), !path.contains("://"),
              path == path.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
                .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return path
    }

    static func dueLabel(_ date: Date, timeZoneID: String) -> String? {
        guard let zone = TimeZone(identifier: timeZoneID) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(formatter.string(from: date)) · \(timeZoneID)"
    }
}

struct ProjectMemoryReadbackCheck {
    enum Kind { case source, searchScan, partnerScan }
    let checking: Bool
    let checkedAt: Date?
    var kind: Kind = .source
    var failure: ProjectMemoryReadPool.Failure? = nil
    static func reason(_ failure: ProjectMemoryReadPool.Failure) -> String {
        switch failure { case .capacity: return "read capacity is busy"; case .timedOut: return "read timed out"; case .cancelled: return "read was cancelled" }
    }
    var label: String? {
        if let failure {
            let previous = checkedAt.map { " · previous scan completed \(ISO8601DateFormatter().string(from: $0))" } ?? ""
            return "Refresh incomplete (\(Self.reason(failure)))\(previous)"
        }
        guard let checkedAt else { return nil }
        let date = ISO8601DateFormatter().string(from: checkedAt)
        let subject: String
        switch kind { case .source: subject = "Source check completed"; case .searchScan: subject = "Search scan completed"; case .partnerScan: subject = "Partner evidence scan completed" }
        return checking ? "Checking again… Previous \(subject.lowercased()) \(date)" : "\(subject) \(date)"
    }
}

struct ProjectMemoryDecisionWidget: View {
    let model: ProjectMemoryWidgetModel
    var practiceReadback: PracticeReadbackDisplay? = nil
    var practiceTimeZone: String? = nil
    var searchReadback: SearchReadbackDisplay? = nil
    var partnerReadback: PartnerImportDisplay? = nil
    var partnerDecisionIndex: Int? = nil
    var practiceCheck: ProjectMemoryReadbackCheck? = nil
    var searchCheck: ProjectMemoryReadbackCheck? = nil
    var partnerCheck: ProjectMemoryReadbackCheck? = nil
    var bindingWarnings: [String] = []
    var jumpToChecks: (@MainActor () -> Void)? = nil
    var jumpToDeliverableEvidence: (@MainActor (String) -> Void)? = nil
    var evidenceExpanded: (String) -> Bool = { _ in false }
    var setEvidenceExpanded: (String, Bool) -> Void = { _, _ in }
    var previewSource: (String, Int) -> Void = { _, _ in }
    var prepareContext: (Int) -> Void = { _ in }
    var revealAcceptance: (String, ProjectMemoryAcceptance.Citation) -> Void = { _, _ in }
    var savedAssumptions: ((String) -> ProjectMemoryAssumptionsSection)? = nil
    var promotionBaseline: ((String) -> ProjectMemoryPromotionBaselineSection)? = nil
    var partnerFeedEvidence: ((String) -> ProjectMemoryPartnerFeedEvidenceButton)? = nil
    var milestoneReturnKey: String? = nil
    var returnToMilestone: (@MainActor (String) -> Void)? = nil
    /// The host must enforce its own approved-source policy before opening.
    let openSource: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                OverviewHeader(title: "Deliverables", icon: "checklist", count: model.orderedRows.isEmpty ? nil : model.orderedRows.count)
                if let jumpToChecks {
                    Spacer(minLength: 4)
                    Button { Task { @MainActor in jumpToChecks() } } label: {
                        HStack(spacing: 6) {
                            Label("Next checks", systemImage: "arrow.down")
                            Text(OverviewKeyboardShortcut.nextChecks.glyphs).font(BridgeFont.caption)
                        }
                    }
                        .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                        .keyboardShortcut(OverviewKeyboardShortcut.nextChecks.shortcut)
                        .accessibilityLabel("Next checks")
                        .accessibilityHint("Jump to the ranked checks for this project. Shortcut: Option Command K.")
                        .accessibilityIdentifier("bridge.project.overview.next-checks")
                        .fixedSize()
                }
            }
            if !model.orderedRows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.orderedRows.enumerated()), id: \.element.deliverable.rawValue) { index, row in
                        if index > 0 { Divider().overlay(BridgeTheme.separator) }
                        deliverable(row)
                    }
                }.bridgeCard(padding: 0)
            }
            if !model.conflictingRows.isEmpty {
                DisclosureGroup("Conflicting deliverables · \(model.conflictingRows.count) unconfirmed entries") {
                    ForEach(Array(model.conflictingRows.enumerated()), id: \.offset) { _, row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.customTitle ?? title(row.deliverable)).font(BridgeFont.bodyMedium)
                            Text("Unconfirmed · \(row.outcome)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                            Text("Owner: \(row.owner) · Due: \(row.deadline ?? "Not set")").font(BridgeFont.caption)
                            Text("Next: \(row.nextProof)").font(BridgeFont.caption)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                    }
                    Text("No entry was selected and ambiguous sources are not opened.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                }.font(BridgeFont.secondary).foregroundStyle(BridgeTheme.warning)
                 .disclosureGroupStyle(BridgeSectionDisclosureStyle())
            }
            if model.allowsPracticeFallback, let practiceReadback {
                practiceSummary(practiceReadback)
            }
            if model.allowsSearchFallback, let searchReadback {
                searchSummary(searchReadback)
            }
            OverviewHeader(title: "What needs rechecking", icon: "arrow.triangle.2.circlepath", count: model.rankedRechecks.isEmpty ? nil : model.rankedRechecks.count)
                .padding(.top, 16)
                .id(OverviewAnchor.decisionChecks)
            if model.rankedRechecks.isEmpty {
                Text("No ranked rechecks recorded in this evidence set.")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.rankedRechecks.enumerated()), id: \.offset) { index, check in
                        if index > 0 { Divider().overlay(BridgeTheme.separator) }
                        recheckRow(check)
                    }
                }.padding(.horizontal, 14).bridgeCard(padding: 0)
            }
            if !model.additionalRechecks.isEmpty {
                DisclosureGroup("Additional decisions and rechecks (\(model.additionalRechecks.count))\(model.additionalSourceAlerts.isEmpty ? "" : " · \(model.additionalSourceAlerts.count) source \(model.additionalSourceAlerts.count == 1 ? "alert" : "alerts")")") {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.additionalRechecks.enumerated()), id: \.element.id) { index, check in
                            if index > 0 { Divider().overlay(BridgeTheme.separator) }
                            recheckRow(check)
                        }
                    }
                }.font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                 .disclosureGroupStyle(BridgeSectionDisclosureStyle())
            }
            if let partnerDecisionIndex, let partnerReadback,
               !model.rankedRechecks.contains(where: { $0.contextIndex == partnerDecisionIndex }),
               !model.additionalRechecks.contains(where: {
                   $0.contextIndex == partnerDecisionIndex && ProjectMemoryWidgetModel.status($0.acceptance) == .ready
               }) {
                DisclosureGroup(Self.partnerClosedLabel(partnerReadback.state, check: partnerCheck)) { partnerSummary(partnerReadback) }
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textPrimary)
                    .disclosureGroupStyle(BridgeSectionDisclosureStyle())
            }
            if !bindingWarnings.isEmpty {
                DisclosureGroup("Source bindings need review (\(bindingWarnings.count))") {
                    ForEach(Array(bindingWarnings.enumerated()), id: \.offset) { _, warning in
                        Text(warning).font(BridgeFont.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Unbound sources were not read or attributed.").font(BridgeFont.caption)
                }.font(BridgeFont.secondary).foregroundStyle(BridgeTheme.warning)
                 .disclosureGroupStyle(BridgeSectionDisclosureStyle())
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceCheckText(_ source: ProjectMemorySourceFreshness.Review) -> String {
        let state: String
        switch source.state {
        case .matchingBytes: state = "bytes match; claims not independently verified"
        case .changed: state = "changed; recheck this source"
        case .missing: state = "missing; proof remains unconfirmed"
        case .unreadable: state = "unreadable; proof remains unconfirmed"
        }
        let recorded = source.recordedAt.map { " · \(source.dateBasis == .source ? "source" : "profile") recorded \($0)" } ?? " · source date unknown"
        return "\(source.label): \(state)\(recorded) · check started \(ISO8601DateFormatter().string(from: source.checkedAt))"
    }

    @ViewBuilder private func partnerSummary(_ value: PartnerImportDisplay) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Partner import evidence · unconfirmed").font(BridgeFont.captionMedium)
            if let label = partnerCheck?.label { Text(label) }
            if let date = value.asOf { Text(Self.partnerAsOfText(date)) }
            switch value.state {
            case .checking: Text("Checking approved local partner sources…")
            case .incomplete: Text("Partner evidence scan incomplete; import remains unconfirmed.")
            case .result(let state):
                Text(Self.partnerStateText(state, accepted: value.reportedAccepted, rejected: value.reportedRejected))
                if let date = value.feedObservedAt { Text("Feed receipt observed \(Self.partnerRecordedDate(date)) · source-reported aggregate, not independently verified pages") }
                if let date = value.ackRecordedAt.max() { Text("Latest candidate ACK recorded \(Self.partnerRecordedDate(date))") }
            }
            Text("Local historical evidence only; no live import state or authenticated ACK is established.")
        }.font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("bridge.project.partner-readback")
    }
    static func partnerAsOfText(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return "Evidence evaluated approximately as of \(formatter.string(from: date)) · millisecond display; comparisons use full precision · scan completion shown separately"
    }
    static func partnerClosedLabel(_ state: PartnerImportDisplay.State, check: ProjectMemoryReadbackCheck? = nil) -> String {
        let status: String
        switch state {
        case .checking: status = "checking"
        case .incomplete: status = "scan incomplete"
        case .result(let result):
            switch result {
            case .invalidConfiguration: status = "invalid configuration"
            case .feedMissing: status = "feed missing"
            case .feedUnreadable: status = "feed unreadable"
            case .feedChanged: status = "feed changed"
            case .feedFuture: status = "future-dated feed"
            case .noExpectedACKSource: status = "no approved importer acknowledgement"
            case .ackMissing: status = "ACK candidate missing"
            case .ackUnreadable: status = "ACK candidate unreadable"
            case .ackChanged: status = "ACK candidate changed"
            case .ackFuture: status = "future-dated ACK"
            case .partialReported: status = "partial candidate reports"
            case .allTargetsReported: status = "all targets reported, unauthenticated"
            case .conflicting: status = "conflicting candidate reports"
            }
        }
        if let failure = check?.failure {
            guard check?.checkedAt != nil else { return "Additional partner evidence · scan incomplete (\(ProjectMemoryReadbackCheck.reason(failure))) · import unconfirmed" }
            return "Additional partner evidence · refresh incomplete (\(ProjectMemoryReadbackCheck.reason(failure))) · previous: \(status) · import unconfirmed"
        }
        if check?.checking == true, check?.checkedAt != nil { return "Additional partner evidence · refreshing · previous: \(status) · import unconfirmed" }
        return "Additional partner evidence · \(status) · import unconfirmed"
    }

    nonisolated static func partnerTargetLine(_ value: PartnerImportDisplay, check: ProjectMemoryReadbackCheck?) -> String? {
        guard case .result = value.state, check?.checking != true, check?.failure == nil,
              value.feedObservedAt != nil, let count = value.sourceReportedTargetCount, count > 0 else { return nil }
        let revision = count == 1 ? "revision" : "revisions"
        return "Feed receipt reports \(count) target \(revision) · Actual imports unknown"
    }
    static func partnerStateText(_ state: PartnerImportEvidence.State, accepted: Int?, rejected: Int?) -> String {
        switch state {
        case .invalidConfiguration: return "Partner evidence configuration is invalid; import unconfirmed."
        case .feedMissing: return "Approved feed receipt is missing; import unconfirmed."
        case .feedUnreadable: return "Approved feed receipt is unreadable; import unconfirmed."
        case .feedChanged: return "Feed receipt changed; recheck it. Import unconfirmed."
        case .feedFuture: return "Feed receipt is future-dated and not current; import unconfirmed."
        case .noExpectedACKSource: return "No approved ACK candidate source is configured; import unconfirmed."
        case .ackMissing: return "An approved ACK candidate file is missing; import unconfirmed."
        case .ackUnreadable: return "An ACK candidate is unreadable or mismatched; import unconfirmed."
        case .ackChanged: return "An ACK candidate changed; recheck it. Import unconfirmed."
        case .ackFuture: return "An ACK candidate is future-dated and not current; import unconfirmed."
        case .partialReported:
            let acceptedText = accepted.map(String.init) ?? "unknown"
            let rejectedText = rejected.map(String.init) ?? "unknown"
            return "Candidate files contain \(acceptedText) matching acceptance reports and \(rejectedText) rejection reports; these do not count imports. Origin not authenticated. Import unconfirmed."
        case .allTargetsReported: return "Candidate reports cover all targets; importer origin is not authenticated. Import unconfirmed."
        case .conflicting: return "Candidate ACK reports conflict; counts are unknown and import is unconfirmed."
        }
    }
    static func partnerRecordedDate(_ date: Date) -> String {
        if date.timeIntervalSince1970.rounded(.towardZero) == date.timeIntervalSince1970 { return ISO8601DateFormatter().string(from: date) }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date) + " UTC (date only)"
    }

    private func title(_ kind: ProjectMemoryWidgetModel.Deliverable) -> String {
        switch kind {
        case .searchDemo: return "Search · local demo"
        case .practiceIndependent: return "Practice · independent verification"
        }
    }
    private func evidenceBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { evidenceExpanded(key) }, set: { setEvidenceExpanded(key, $0) })
    }

    nonisolated static func headlineOutcome(_ row: ProjectMemoryWidgetModel.Row, search: SearchReadbackDisplay?) -> String {
        if row.status == .ready { return "All approved checks matched for this scope. This does not authorize an action." }
        guard row.deliverable == .searchDemo else { return row.outcome }
        if let browser = search?.browser, browser.state == .observed, browser.observation?.browserJourney == .reportedPass {
            return "A historical local browser run was reported as passing. The receipt did not record the tested build or whether it ran at desktop or phone width."
        }
        return "The local demo does not have complete approved evidence. A browser handoff or API response alone does not establish acceptance."
    }

    private func deliverable(_ row: ProjectMemoryWidgetModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.customTitle ?? title(row.deliverable)).font(BridgeFont.title).foregroundStyle(BridgeTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                statusPill(row.status)
                Spacer(minLength: 8)
                if let index = row.contextIndex { contextButton(index, name: row.customTitle ?? title(row.deliverable)) }
            }
            Text(Self.headlineOutcome(row, search: searchReadback))
                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Self.nextLine(row.status == .ready ? "If the target changes, recheck" : "Next", row.nextProof)
                .padding(.top, 2)
            metaLine("Owner: \(row.owner) · Due: \(row.deadline ?? "Not set")", sources: row.sourceChecks)
            if let note = row.scopeNote {
                Label { Text(note) } icon: { Image(systemName: "info.circle") }
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("bridge.project.memory.local-demo-boundary")
            }
            readbackAlert(row)
            acceptanceSummary(row.acceptance, pending: row.acceptancePending)
            if let key = row.disclosureKey {
                DisclosureGroup(isExpanded: evidenceBinding(key)) {
                    VStack(alignment: .leading, spacing: 6) {
                        if key == milestoneReturnKey, let returnToMilestone {
                            Button {
                                Task { @MainActor in returnToMilestone(key) }
                            } label: {
                                Label("Back to milestone", systemImage: "arrow.uturn.backward")
                            }
                            .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                            .accessibilityIdentifier("bridge.project.memory.return-to-milestone")
                        }
                        if let proof = row.acceptance, !proof.evidence.isEmpty {
                            acceptanceDetails(proof)
                        } else if let evidence = row.acceptedEvidence {
                            Text("Last accepted evidence").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                            evidenceView(evidence)
                        } else { Text("No accepted decision evidence recorded in Project Memory").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
                        if let evidence = row.configuredEvidence {
                            Text("Configured reference · not independently verified").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                            evidenceView(evidence, keyboardPreview: key == model.keyboardEvidenceDecisionKey && evidenceExpanded(key))
                        } else { Text("No configured reference").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
                        if evidenceExpanded(key), let savedAssumptions { savedAssumptions(key).id(key) }
                        ForEach(Array(row.sourceChecks.enumerated()), id: \.offset) { _, source in
                            Text(sourceCheckText(source)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if row.deliverable == .practiceIndependent, let practiceReadback { practiceSummary(practiceReadback) }
                        if row.deliverable == .searchDemo, let searchReadback { searchSummary(searchReadback) }
                    }.padding(.top, 6)
                } label: {
                    Text(row.deliverable == .searchDemo ? "Local demo evidence" : "Practice evidence")
                        .accessibilityLabel("Evidence for \(row.customTitle ?? title(row.deliverable))")
                        .accessibilityHint("Shows saved source details without opening the source.")
                        .accessibilityIdentifier("bridge.project.memory.evidence.\(key)")
                }.font(BridgeFont.caption)
                 .id(OverviewDecisionEvidenceAnchor(decisionKey: key))
            } else {
                Text("Evidence unavailable: a unique decision key is needed.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
    }

    @ViewBuilder private func sourceAlert(_ checks: [ProjectMemorySourceFreshness.Review]) -> some View {
        let count = checks.filter { $0.state != .matchingBytes }.count
        if count > 0 {
            Text("\(count.formatted()) \(count == 1 ? "source needs" : "sources need") review")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
        }
    }

    /// The one action a reader should take next, set apart from the description.
    static func nextLine(_ lead: String, _ action: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(lead.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.5)
                .foregroundStyle(BridgeTheme.textTertiary).fixedSize()
            Text(action).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// Ownership, due date and source warnings on one quiet line.
    private func metaLine(_ text: String, sources: [ProjectMemorySourceFreshness.Review]) -> some View {
        let count = sources.filter { $0.state != .matchingBytes }.count
        return (Text(text).foregroundColor(BridgeTheme.textTertiary)
            + Text(count > 0 ? "  ·  " : "").foregroundColor(BridgeTheme.textTertiary)
            + Text(count > 0 ? "\(count.formatted()) \(count == 1 ? "source needs" : "sources need") review" : "").foregroundColor(BridgeTheme.warning))
            .font(BridgeFont.caption).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func readbackAlert(_ row: ProjectMemoryWidgetModel.Row) -> some View {
        if row.deliverable == .practiceIndependent, let value = practiceReadback {
            if let failure = practiceCheck?.failure {
                Text("Practice evidence refresh incomplete (\(ProjectMemoryReadbackCheck.reason(failure))).")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            } else if practiceCheck?.checking == true, practiceCheck?.checkedAt != nil {
                Text("Checking Practice evidence again; previous results are shown in Evidence.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            } else if value.state != .observed {
                Text("Practice evidence is \(value.state == .checking ? "being checked" : "unavailable or needs review").")
                    .font(BridgeFont.caption).foregroundStyle(value.state == .checking ? BridgeTheme.textSecondary : BridgeTheme.warning)
            } else if let sweeps = value.sweeps, let unique = value.uniqueListings {
                Text("Practice receipt: \(sweeps) recorded sweeps · \(unique) distinct listings" + (value.holds == nil ? " · holds not recorded" : ""))
                    .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if row.deliverable == .searchDemo, let value = searchReadback {
            if let failure = searchCheck?.failure {
                Text("Search evidence refresh incomplete (\(ProjectMemoryReadbackCheck.reason(failure))).")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            } else if searchCheck?.checking == true, searchCheck?.checkedAt != nil {
                Text("Checking Search evidence again; previous results are shown in Evidence.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            } else if value.checking {
                Text("Checking Search evidence…").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            } else if value.browser.map({ $0.state != .observed }) == true || value.api.map({ $0.state != .observed }) == true {
                Text("A Search evidence source is unavailable or needs review.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            } else if let browser = value.browser?.observation, browser.desktop == .unknown || browser.phone == .unknown {
                Text("This handoff does not record the desktop or phone viewport.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            }
        }
    }

    private func statusPill(_ status: ProjectMemoryWidgetModel.Status) -> some View {
        let color = statusColor(status)
        return Label(status.rawValue, systemImage: Self.statusSymbol(status)).font(BridgeFont.micro).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color.opacity(0.14)))
            .fixedSize()
    }

    private func contextButton(_ index: Int, name: String) -> some View {
        Button("Copy context…") { prepareContext(index) }
            .buttonStyle(BridgeSecondaryButtonStyle(compact: true)).fixedSize()
            .accessibilityLabel("Copy context for \(name)")
            .accessibilityHint("Previews the decision context before copying. No provider is contacted.")
    }

    private func recheckRow(_ check: ProjectMemoryWidgetModel.Recheck) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(check.decision + (check.isUnranked ? " · unranked" : "")).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if (check.acceptance != nil || check.acceptancePending), !model.conflictingContextIndices.contains(check.contextIndex ?? -1) {
                    statusPill(ProjectMemoryWidgetModel.status(check.acceptance))
                }
                Spacer(minLength: 8)
                if let index = check.contextIndex, !model.conflictingContextIndices.contains(index) { contextButton(index, name: check.decision) }
            }
            Self.nextLine(check.acceptance?.status == .ready ? "If the target changes, recheck" : "Next", check.action)
            if let due = check.due {
                metaLine("Due \(ProjectMemoryWidgetModel.dueLabel(due, timeZoneID: model.timeZoneID) ?? "unavailable · invalid project time zone")", sources: check.sourceChecks)
            } else {
                sourceAlert(check.sourceChecks)
            }
            if !model.conflictingContextIndices.contains(check.contextIndex ?? -1) {
                acceptanceSummary(check.acceptance, pending: check.acceptancePending)
                if ProjectMemoryWidgetModel.status(check.acceptance) != .ready,
                   let key = check.disclosureKey, let promotionBaseline {
                    promotionBaseline(key).id(key)
                }
            }
            if let partnerDecisionIndex, check.contextIndex == partnerDecisionIndex, let partnerReadback {
                if check.acceptance?.status != .ready {
                    if let summary = Self.partnerTargetLine(partnerReadback, check: partnerCheck) {
                        Text(summary).font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("bridge.project.memory.partner-target-count")
                    }
                    Text(Self.partnerClosedLabel(partnerReadback.state, check: partnerCheck).replacingOccurrences(of: "Additional partner evidence", with: "Partner evidence"))
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
                if let key = check.disclosureKey, let partnerFeedEvidence {
                    partnerFeedEvidence(key).id(key)
                }
            }
            if let index = check.contextIndex, model.conflictingContextIndices.contains(index) {
                Text("Conflicting entry; resolve its identity before opening sources or copying context.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            } else if let key = check.disclosureKey {
                if model.orderedRows.contains(where: { $0.disclosureKey == key }) {
                    if let jumpToDeliverableEvidence {
                        let hasShortcut = check.id == model.keyboardEvidenceRecheckID
                        Button {
                            Task { @MainActor in
                                setEvidenceExpanded(key, true)
                                jumpToDeliverableEvidence(key)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text("Show deliverable evidence")
                                if hasShortcut { Text(OverviewKeyboardShortcut.deliverableEvidence.glyphs).font(BridgeFont.caption) }
                            }
                        }
                        .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                        .keyboardShortcut(hasShortcut ? OverviewKeyboardShortcut.deliverableEvidence.shortcut : nil)
                        .accessibilityLabel("Show deliverable evidence")
                        .accessibilityHint(hasShortcut ? "Opens this decision’s saved evidence. Shortcut: Option Command E." : "Opens this decision’s saved evidence.")
                        .accessibilityIdentifier("bridge.project.memory.recheck-evidence." + key)
                    } else {
                        Text("Evidence is listed under Deliverables.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                } else {
                    DisclosureGroup(isExpanded: evidenceBinding(key)) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let proof = check.acceptance { acceptanceDetails(proof) }
                            if evidenceExpanded(key), let savedAssumptions { savedAssumptions(key).id(key) }
                            if check.acceptance?.status != .ready, let partnerDecisionIndex, check.contextIndex == partnerDecisionIndex, let partnerReadback { partnerSummary(partnerReadback) }
                            ForEach(Array(check.sourceChecks.enumerated()), id: \.offset) { _, source in
                                Text(sourceCheckText(source)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if let evidence = check.evidence {
                                Text("Configured reference · not independently verified").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                                evidenceView(evidence)
                            } else { Text("No configured source").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
                        }.padding(.top, 6)
                    } label: {
                        Text("Evidence")
                            .accessibilityLabel("Evidence for \(check.decision)")
                            .accessibilityHint("Shows saved source details without opening the source.")
                            .accessibilityIdentifier("bridge.project.memory.evidence.\(key)")
                    }.font(BridgeFont.caption)
                }
            } else {
                Text("Evidence unavailable: a unique decision key is needed.").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 13)
    }

    @ViewBuilder private func acceptanceSummary(_ report: ProjectMemoryAcceptance.Report?, pending: Bool) -> some View {
        if pending {
            Text("Approved checks have not been verified for this snapshot.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
        } else if let report {
            let detail: String = {
                switch report.state {
                case .notConfigured: return "No approved check record"
                case .notKnownYet: return "Approval was not yet known at this cutoff"
                case .invalid: return "A check record does not match the decision scope"
                case .outsideEffectiveDay: return "The approved checks are for another day"
                case .unverifiedInput: return "An approved file is unavailable or has changed"
                case .targetUnavailable: return "The exact target or its prerequisite evidence could not be verified"
                case .evaluated:
                    if report.status == .ready { return "All approved checks matched · not permission to proceed" }
                    var notes: [String] = []
                    if report.missingCount > 0 { notes.append("\(report.missingCount) missing") }
                    if report.failedCount > 0 { notes.append("\(report.failedCount) failed") }
                    if report.conflictingCount > 0 { notes.append("\(report.conflictingCount) conflicting") }
                    if report.prerequisiteMismatch { notes.append("branch and production migrations differ") }
                    return notes.isEmpty ? "No conclusive check result" : notes.joined(separator: " · ")
                }
            }()
            Text("Acceptance: \(detail)").font(BridgeFont.caption)
                .foregroundStyle(report.status == .ready ? BridgeTheme.textSecondary : BridgeTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func acceptanceDetails(_ proof: ProjectMemoryAcceptance.Report) -> some View {
        if let artifact = proof.artifact, let environment = proof.environment, let day = proof.effectiveDay {
            Text("\(environment) · \(day) · \(model.timeZoneID)")
            Text("Artifact SHA-256: \(artifact)").textSelection(.enabled)
        }
        ForEach(proof.evidence) { citation in
            Button {
                revealAcceptance(proof.decisionKey, citation)
            } label: {
                Label("\(citation.criterion) · \(citation.outcome.rawValue) · \(ISO8601DateFormatter().string(from: citation.observedAt))",
                      systemImage: "doc")
            }.buttonStyle(.link)
                .accessibilityHint(ProjectOverviewFileAction.wording(live: "Rechecks the approved receipt and reveals it in Finder.", replay: "Opens the checked historical receipt."))
        }
    }

    @ViewBuilder private func practiceSummary(_ value: PracticeReadbackDisplay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Retained Practice readback").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textPrimary)
            if let label = practiceCheck?.label { Text(label) }
            switch value.state {
            case .checking:
                Text("Checking the saved source…")
            case .missing:
                Text("Saved source is missing; readback unavailable.")
            case .changed:
                Text("Source changed since its saved fingerprint; review before use.")
            case .unreadable:
                Text("Saved source is unreadable or outside the approved shape.")
            case .incomplete:
                Text("Readback incomplete; no new source result was accepted.")
            case .observed:
                if let date = value.observedAt {
                    Text("Last recorded \(Self.practiceDate(date, timeZone: practiceTimeZone))")
                } else { Text("Recording date unavailable") }
                Text("\(Self.practiceCount(value.sweeps, singular: "sweep", plural: "sweeps")) · \(Self.practiceCount(value.uniqueListings, singular: "unique listing", plural: "unique listings"))")
                Text("\(Self.practiceCount(value.candidates, singular: "candidate", plural: "candidates")) · \(Self.practiceCount(value.tasks, singular: "task", plural: "tasks")) · \(Self.practiceCount(value.holds, singular: "hold", plural: "holds"))")
                Text("Historical source only; not independent verification or acceptance.")
            }
        }
        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("bridge.project.practice-readback")
    }

    static func practiceCount(_ count: Int?, singular: String, plural: String) -> String {
        guard let count else { return "Unknown \(plural)" }
        return "\(count.formatted()) \(count == 1 ? singular : plural)"
    }

    static func practiceDate(_ date: Date, timeZone: String?) -> String {
        let zone = timeZone.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(formatter.string(from: date)) · \(zone.identifier)"
    }

    @ViewBuilder private func searchSummary(_ readback: SearchReadbackDisplay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Historical Search references").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textPrimary)
            if let label = searchCheck?.label { Text(label) }
            if readback.checking { Text("Checking saved sources…") }
            if let result = readback.browser {
                switch result.state {
                case .changed: Text("Browser handoff changed since its saved fingerprint.")
                case .missing: Text("Browser handoff is missing.")
                case .unreadable: Text("Browser handoff is unreadable or outside the supported shape.")
                case .observed:
                    if let value = result.observation {
                        Text("Browser handoff · \(Self.recordedDay(value.recordedDay)) · \(value.timeZone)")
                        Text(value.browserJourney == .reportedPass ? "Source reports a historical local browser journey; not independently verified." : "The source does not establish a recognized browser journey.")
                        Text("Desktop and phone viewport: not recorded · Tested artifact: not recorded")
                        Text("Selected scope: \(value.scope.environment) · operator supplied")
                    }
                }
            }
            if let result = readback.api {
                switch result.state {
                case .changed: Text("API smoke changed since its saved fingerprint.")
                case .missing: Text("API smoke source is missing.")
                case .unreadable: Text("API smoke source is unreadable or outside the supported shape.")
                case .observed:
                    if let value = result.observation {
                        if case let .timestamp(date) = value.observedAt { Text("GET smoke recorded \(Self.practiceDate(date, timeZone: "UTC"))") }
                        Text("HTTP: OpenAPI \(value.openAPIStatus) · feed \(value.feedStatus) · catalog \(value.catalogStatus) · first-page shape \(value.firstPageRecordCount)")
                        Text("Source environment and tested artifact: not recorded · API responses are not UI acceptance")
                        Text("Selected scope: \(value.scope.environment) · operator supplied")
                    }
                }
            }
        }.font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("bridge.project.search-readback")
    }

    private static func recordedDay(_ value: ProjectSourceObservation.ObservedDate) -> String {
        switch value {
        case let .day(year, month, day): return String(format: "%04d-%02d-%02d", year, month, day)
        case .timestamp: return "date unavailable"
        }
    }
    private func evidenceView(_ evidence: ProjectMemoryWidgetModel.Evidence, keyboardPreview: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(evidence.summary) · \(evidence.scope) · \(evidence.date)")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let path = ProjectMemoryWidgetModel.safeLocalPath(evidence.localPath) {
                if let line = evidence.line, line > 0 {
                    let hasShortcut = keyboardPreview && evidence.sourceStatus == .available
                    Button { previewSource(path, line) } label: {
                        HStack(spacing: 6) {
                            Text("Preview reference")
                            if hasShortcut { Text(OverviewKeyboardShortcut.previewReference.glyphs).font(BridgeFont.caption) }
                        }
                    }
                        .buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand))
                        .disabled(evidence.sourceStatus != .available)
                        .keyboardShortcut(hasShortcut ? OverviewKeyboardShortcut.previewReference.shortcut : nil)
                        .accessibilityLabel("Preview reference: \(evidence.summary), line \(line)")
                        .accessibilityHint(hasShortcut ? "Shows a short local excerpt. Shortcut: Option Command P." :
                            "Shows a short local excerpt. Matching the source does not verify its claims.")
                }
                Button(ProjectOverviewFileAction.wording(live: "Show source in Finder", replay: "Open checked historical source")) { openSource(path) }
                    .buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand))
                    .disabled(evidence.sourceStatus != .available)
                    .accessibilityLabel(ProjectOverviewFileAction.wording(live: "Show source in Finder: \(evidence.summary), \(evidence.scope), \(evidence.date)", replay: "Open checked historical source: \(evidence.summary), \(evidence.scope), \(evidence.date)"))
                    .accessibilityHint(ProjectOverviewFileAction.wording(live: "Selects the file in Finder; does not open it or verify its claims.", replay: "Opens the checked historical source; its claims are not independently verified."))
                if let message = evidence.sourceMessage {
                    Text(message).font(BridgeFont.caption)
                        .foregroundStyle(evidence.sourceStatus == .checking ? BridgeTheme.textSecondary : BridgeTheme.warning)
                }
            }
        }
    }
    private func statusColor(_ status: ProjectMemoryWidgetModel.Status) -> Color {
        switch status {
        case .ready: return BridgeTheme.success
        case .unconfirmed: return BridgeTheme.warning
        case .failed, .unresolved: return BridgeTheme.danger
        }
    }
    static func statusSymbol(_ status: ProjectMemoryWidgetModel.Status) -> String {
        switch status {
        case .ready: return BridgeTheme.statusReadySymbol
        case .unconfirmed: return BridgeTheme.statusUnconfirmedSymbol
        case .failed: return BridgeTheme.statusFailedSymbol
        case .unresolved: return BridgeTheme.statusUnresolvedSymbol
        }
    }
}
