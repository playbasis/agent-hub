import BridgeCore
import SwiftUI

struct AntigravityCountersDisclosure: View {
    let report: ActivityAccounting.Report
    let sessions: [ActivitySession]
    @State private var showsCounters = false

    var body: some View {
        DisclosureGroup(isExpanded: $showsCounters) {
            if showsCounters {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Reported input and cache reads may overlap. These fields are not added to combined tokens.")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    ForEach(AntigravityReportedUsage.summarize(report: report, sessions: sessions, groupByModel: true), id: \.model) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.model.map { ModelNaming.display($0) } ?? "Model not recorded")
                                .font(BridgeFont.secondaryMedium)
                            Text("\(row.steps.formatted()) steps · \(label(row.input, name: "input", steps: row.steps)) · \(label(row.output, name: "output", steps: row.steps)) · \(label(row.cacheRead, name: "cache read", steps: row.steps))")
                                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.padding(.top, 6)
            }
        } label: {
            Label("Antigravity reported counters", systemImage: "number")
                .font(BridgeFont.secondaryMedium)
        }.disclosureGroupStyle(BridgeDisclosureStyle())
    }

    private func label(_ field: AntigravityReportedUsage.Field, name: String, steps: Int) -> String {
        guard let value = field.total else { return "\(name) —" }
        let amount = ActivityFormat.compact(value)
        return field.samples == steps ? "\(name) \(amount)" : "\(name) ≥\(amount) (\(field.samples)/\(steps) steps)"
    }
}
