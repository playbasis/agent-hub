import SwiftUI
import BridgeCore

struct AntigravityTokenRows: View {
    var rows: [AntigravityReportedUsage]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Google Antigravity · Reported by model", systemImage: "chart.bar")
                .font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows, id: \.model) { row in
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) {
                        identity(row).fixedSize()
                        Spacer(minLength: 8)
                        counters(row).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        identity(row)
                        counters(row)
                    }
                }
                .accessibilityElement(children: .combine)
                Divider()
            }
            Text("Input and cache reads may overlap. Only verified combined totals count toward the chart. Missing counters are shown as —.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("bridge.tokens.antigravity-models")
    }

    private func identity(_ row: AntigravityReportedUsage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.model.map { ModelNaming.display($0) } ?? "Model not recorded")
                .font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
            let efforts = row.efforts.sorted().map(\.capitalized).joined(separator: ", ")
            Text([efforts, "\(row.steps.formatted()) responses"].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
        }
    }

    private func counters(_ row: AntigravityReportedUsage) -> some View {
        HStack(alignment: .top, spacing: 16) {
            field("Input", row.input, row.steps)
            field("Cache read", row.cacheRead, row.steps)
            field("Output", row.output, row.steps)
        }
    }

    private func field(_ label: String, _ field: AntigravityReportedUsage.Field, _ steps: Int) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(label).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            Text(field.total?.formatted() ?? "—")
                .font(BridgeFont.secondaryMedium.monospacedDigit()).foregroundStyle(BridgeTheme.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.75)
            if field.samples > 0 && field.samples < steps {
                Text("\(field.samples) of \(steps)").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textSecondary)
            }
        }
        .help("\(label) · \(field.samples) of \(steps) responses")
    }
}
