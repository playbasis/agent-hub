import SwiftUI
import BridgeCore

/// Google Antigravity's own counters, per model. Input and cache reads can
/// overlap, so each counter stands alone and nothing here is added up into
/// tokens.
struct AntigravityTokenRows: View {
    var rows: [AntigravityReportedUsage]

    private var tint: Color { BridgeTheme.color(forParticipant: "antigravity") }
    private var responses: Int { rows.reduce(0) { $0 + $1.steps } }
    private var withModel: Int { rows.filter { $0.model != nil }.reduce(0) { $0 + $1.steps } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if responses > 0 { coverage }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows, id: \.model) { row in
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 16) {
                            identity(row).fixedSize()
                            Spacer(minLength: 8)
                            counters(row).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            identity(row)
                            counters(row)
                        }
                    }
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                    if row.model != rows.last?.model { Divider().overlay(BridgeTheme.surfaceBorder) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("bridge.tokens.antigravity-models")
    }

    /// How many responses name their model, as a bar and a two-part legend.
    private var coverage: some View {
        let named = Double(withModel) / Double(max(1, responses))
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { bar in
                HStack(spacing: withModel > 0 && withModel < responses ? 2 : 0) {
                    Rectangle().fill(tint).frame(width: bar.size.width * named)
                    Rectangle().fill(BridgeTheme.unnamedTone(1))
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { coverageLegend }
                VStack(alignment: .leading, spacing: 4) { coverageLegend }
            }
            .labelStyle(CompactLabelStyle())
            .font(BridgeFont.caption)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(withModel.formatted()) of \(responses.formatted()) responses name their model")
    }

    @ViewBuilder private var coverageLegend: some View {
        Label("\(withModel.formatted()) responses with a model", systemImage: "checkmark.circle.fill")
            .foregroundStyle(BridgeTheme.textSecondary)
        Label("\((responses - withModel).formatted()) without one", systemImage: "eye.slash")
            .foregroundStyle(BridgeTheme.textTertiary)
            .help("Older Antigravity versions wrote neither a model nor token counts on each response.")
    }

    private func identity(_ row: AntigravityReportedUsage) -> some View {
        HStack(alignment: .center, spacing: 10) {
            IconBadge(symbol: row.model == nil ? "eye.slash" : "sparkles", tint: row.model == nil ? BridgeTheme.textTertiary : tint, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.model.map { ModelNaming.display($0) } ?? "Model not recorded")
                    .font(BridgeFont.secondaryMedium).foregroundStyle(row.model == nil ? BridgeTheme.textSecondary : BridgeTheme.textPrimary)
                HStack(spacing: 6) {
                    ForEach(row.efforts.sorted(), id: \.self) { Tag(text: $0.capitalized) }
                    Label("\(row.steps.formatted()) responses", systemImage: "text.bubble")
                        .labelStyle(CompactLabelStyle())
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                }
            }
        }
    }

    @ViewBuilder private func counters(_ row: AntigravityReportedUsage) -> some View {
        let fields = [("Input", "arrow.down.circle", row.input), ("Cache read", "arrow.triangle.2.circlepath", row.cacheRead), ("Output", "arrow.up.circle", row.output)]
        let largest = fields.compactMap { $0.2.total }.max() ?? 0
        if largest == 0 && fields.allSatisfy({ $0.2.total == nil }) {
            Label("No counters written", systemImage: "minus.circle")
                .labelStyle(CompactLabelStyle())
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                .help("These responses carry no input, cache or output counts.")
        } else {
            HStack(alignment: .top, spacing: 18) {
                ForEach(fields, id: \.0) { field in meter(field.0, symbol: field.1, field.2, steps: row.steps, largest: largest) }
            }
        }
    }

    /// One counter: its glyph, its value and its size against the row's largest counter.
    private func meter(_ label: String, symbol: String, _ field: AntigravityReportedUsage.Field, steps: Int, largest: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: symbol).labelStyle(CompactLabelStyle())
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            Text(field.total.map { TokenHistory.compact($0) } ?? "—")
                .font(BridgeFont.secondaryMedium.monospacedDigit()).foregroundStyle(BridgeTheme.textPrimary)
            ShareTrack(fraction: field.total.map { largest > 0 ? Double($0) / Double(largest) : 0 } ?? 0, tint: tint, height: 3)
                .frame(width: 72)
            if field.samples > 0 && field.samples < steps {
                Text("\(field.samples) of \(steps)").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
        .help("\(label) · \(field.total?.formatted() ?? "not written") · \(field.samples) of \(steps) responses")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(field.total?.formatted() ?? "not written")")
    }
}
