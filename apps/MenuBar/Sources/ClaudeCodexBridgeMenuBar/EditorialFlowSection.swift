import BridgeCore
import SwiftUI

/// Displays each explicitly sourced cohort separately; no cross-cohort totals.
struct EditorialFlowSection: View {
    var rows: [ProjectOverview.EditorialRow]
    let profile: ProjectProfile
    let revision: Date
    @State private var reviews: (key: Key, values: [ProjectEditorialReadback.Review])?
    @State private var reviewUnavailable = false
    private static let reads = ProjectMemoryReadPool(capacity: 1)

    private struct Key: Equatable, Sendable {
        let profile: ProjectProfile
        let cohorts: [ProjectProfile.EditorialCohort]
        let revision: Date
    }
    private var key: Key { .init(profile: profile, cohorts: rows.map(\.cohort), revision: revision) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OverviewHeader(title: "Editorial flow", icon: "checklist", count: rows.count)
            Text("Separate observations, not a combined funnel. Local field checks are not approval to publish.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let check = reviews?.key == key ? reviews?.values[index] : nil
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.cohort.title).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                        Spacer(minLength: 8)
                        Text(row.cohort.environment).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    if let check {
                        Text("\(Self.readbackLabel(check)) · cohort \(check.recordedDay)")
                            .font(BridgeFont.captionMedium).foregroundStyle(check.state == .differs ? BridgeTheme.warning : BridgeTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("bridge.project.editorial.readback")
                        if let note = Self.scopeNote(check.scope) {
                            Text(note).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text(reviewUnavailable ? "Saved profile values · readback unavailable" : "Saved profile values · checking the local readback")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    ForEach(Array(row.cohort.measures.enumerated()), id: \.offset) { _, measure in
                        let observed = check?.measures.first(where: { $0.label == measure.label })
                        let value = Self.headlineNumber(measure, observed: observed, environment: row.cohort.environment)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(measure.label).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                                Spacer(minLength: 8)
                                Text(value).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                            }
                            if let note = measure.note {
                                Text(note).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let observed, !observed.agrees(with: measure) {
                                Text("Saved profile differs: \(Self.number(measure))")
                                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true)
                            } else if observed == nil, row.cohort.environment == "Production feeds", measure.count != nil {
                                Text("Saved profile: \(Self.number(measure)) · not verified in this readback")
                                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let boundary = row.cohort.humanBoundary {
                        Label(boundary, systemImage: "person").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let next = row.cohort.nextProof {
                        Label("Next proof: \(next)", systemImage: "arrow.turn.down.right").font(BridgeFont.caption)
                            .foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    EvidenceLine(evidence: row.evidence, lead: "Cohort source")
                }.bridgeCard(padding: 16)
            }
        }
        .task(id: key) { @MainActor in
            let requested = key
            reviewUnavailable = false
            let result = await Self.reads.perform { () -> [ProjectEditorialReadback.Review]? in
                let slug = ProjectProfileStore.canonical(requested.profile.project)
                guard ProjectProfileStore.load().profiles[slug] == requested.profile else { return nil }
                let now = Date()
                let checks = requested.cohorts.map { ProjectEditorialReadback.inspect(profile: requested.profile, cohort: $0, asOf: now) }
                return ProjectProfileStore.load().profiles[slug] == requested.profile ? checks : nil
            }
            guard !Task.isCancelled else { return }
            if case .success(let values?) = result { reviews = (requested, values) }
            else { reviewUnavailable = true }
        }
        .accessibilityIdentifier("bridge.project.editorial-flow")
    }

    static func number(_ measure: ProjectProfile.EditorialCohort.Measure) -> String {
        number(count: measure.count, denominator: measure.denominator)
    }
    static func headlineNumber(_ saved: ProjectProfile.EditorialCohort.Measure, observed: ProjectEditorialReadback.Measure?,
                               environment: String) -> String {
        if let observed { return number(count: observed.count, denominator: observed.denominator) }
        // An unavailable feed readback cannot promote a saved number to a
        // current feed or import proof. Keep the saved value under the row.
        if environment == "Production feeds", saved.count != nil { return "Not verified" }
        return number(saved)
    }

    static func number(count: Int?, denominator: Int?) -> String {
        guard let count else { return denominator.map { "Not measured · cohort \($0.formatted())" } ?? "Not measured" }
        if let denominator { return "\(count.formatted()) of \(denominator.formatted())" }
        return count.formatted()
    }

    static func readbackLabel(_ check: ProjectEditorialReadback.Review) -> String {
        switch check.state {
        case .matched:
            return check.pinned ? "Scoped counts match the pinned receipt" : "Scoped counts match the retained report · file not pinned"
        case .differs: return "The retained source differs from the saved profile. Review before relying on these counts."
        case .unavailable: return "Saved profile values · the local readback could not be verified"
        case .unsupported: return "Saved profile values · no typed readback for this cohort"
        }
    }

    static func scopeNote(_ scope: ProjectEditorialReadback.Scope?) -> String? {
        switch scope {
        case .laterIntake: return "Later-intake dispositions use input rows. The weekly total spans a different window and is not checked by this receipt."
        case .localAudit: return "A Practice field pass isn’t hosted verification. Zero documented hosted passes is not proof that none exists."
        case .partnerFeed: return "Feed visibility is not import. An exact importer acknowledgement is still needed for any import claim."
        case nil: return nil
        }
    }
}
