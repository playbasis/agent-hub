import BridgeCore
import SwiftUI

/// The cited studies are separate populations. Do not add these figures or
/// present an API counterfactual as a subscription charge.
struct ProjectCostContextSection: View {
    let rows: [ProjectOverview.CostRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            OverviewHeader(title: "Cost context", icon: "chart.bar.doc.horizontal", count: rows.count)
            Text("Figures from separate local studies, not a project bill. They may overlap and must not be added.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let cost = row.cost
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(cost.title).font(BridgeFont.secondaryMedium)
                            Spacer(minLength: 8)
                            Text("\(cost.currency) \(cost.amount)").font(BridgeFont.secondaryMedium)
                        }
                        Text("\(cost.basis.label) · \(cost.period)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                        Text(cost.scope).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(cost.caveat).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        EvidenceLine(evidence: row.evidence, lead: "Study")
                    }.bridgeCard(padding: 14)
            }
        }
        .accessibilityIdentifier("bridge.project.cost-context")
    }
}
