import BridgeCore
import SwiftUI

/// "Which models": how much of the total has a model, where each model name
/// came from, and why the rest has none. Labels only; it never changes a total.
struct TokenModelSection: View {
    var history: TokenHistory
    var providerName: (String) -> String
    var marker: (String) -> AnyView
    /// Called after History Recovery changed saved activity, so the page recounts.
    var recoveryChanged: () -> Void

    @State private var showAll = false
    /// The provider the model list is narrowed to; nil shows every provider.
    @State private var provider: String?
    private static let shown = 8

    private var named: [TokenHistory.ModelTotal] { history.modelTotals.filter { $0.modelID != nil } }
    private var listed: [TokenHistory.ModelTotal] { provider.map { id in named.filter { $0.providerID == id } } ?? named }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            CardHeader(title: "Which models", icon: "cpu", subtitle: "Where each token’s model name came from", info: Self.method)
            summary
            if !named.isEmpty { models }
            if history.unclassifiedTokens > 0 { causes }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BridgeTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bridge.tokens.model-breakdown")
    }

    // MARK: Coverage

    private var segments: [(basis: TokenHistory.ModelBasis?, tokens: Int)] {
        TokenHistory.ModelBasis.allCases.compactMap { basis in
            history.namedByBasis[basis].flatMap { $0 > 0 ? (basis, $0) : nil }
        } + (history.unclassifiedTokens > 0 ? [(nil, history.unclassifiedTokens)] : [])
    }

    /// The ring and one tile per basis, side by side while they fit.
    private var summary: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) { ring; tiles(columns: max(1, segments.count)) }
            HStack(alignment: .center, spacing: 18) { ring; tiles(columns: 2) }
            VStack(alignment: .leading, spacing: 14) { ring; tiles(columns: 1) }
        }
    }

    private var ring: some View {
        SegmentRing(parts: segments.map { .init(id: Self.basisName($0.basis), fraction: share($0.tokens), color: BridgeTheme.modelBasis($0.basis)) },
                    size: 108, lineWidth: 12) {
            VStack(spacing: 0) {
                Text(Self.percent(share(history.namedTokens)))
                    .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(BridgeTheme.textPrimary)
                Text("named").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
        .padding(4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Self.percent(share(history.namedTokens))) of tokens have a model")
        .accessibilityValue(segments.map { "\(Self.basisName($0.basis)) \(Self.percent(share($0.tokens)))" }.joined(separator: ", "))
        .accessibilityIdentifier("bridge.tokens.model-coverage")
    }

    private func tiles(columns: Int) -> some View {
        let rows = stride(from: 0, to: segments.count, by: columns).map { Array(segments[$0 ..< min(segments.count, $0 + columns)]) }
        return Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 10) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow { ForEach(rows[index], id: \.basis) { basisTile($0) } }
            }
        }
    }

    private func basisTile(_ segment: (basis: TokenHistory.ModelBasis?, tokens: Int)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                IconBadge(symbol: BridgeTheme.modelBasisSymbol(segment.basis), tint: BridgeTheme.modelBasisGlyph(segment.basis))
                Spacer(minLength: 6)
                Text(Self.percent(share(segment.tokens)))
                    .font(BridgeFont.captionMedium.monospacedDigit()).foregroundStyle(BridgeTheme.textSecondary)
            }
            Text(TokenHistory.compact(segment.tokens))
                .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(BridgeTheme.textPrimary)
            Text(Self.basisName(segment.basis))
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            ShareTrack(fraction: share(segment.tokens), tint: BridgeTheme.modelBasis(segment.basis), height: 3)
        }
        .padding(12)
        .frame(minWidth: 150, maxWidth: .infinity, alignment: .topLeading)
        .background(BridgeTheme.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(BridgeTheme.wellBorder, lineWidth: 1))
        .help(Self.basisHelp(segment.basis))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Self.basisName(segment.basis)), \(TokenHistory.compact(segment.tokens)) tokens, \(Self.percent(share(segment.tokens))) of the total")
    }

    // MARK: Models

    /// Providers that have named models, in the page's provider order.
    private var providerCounts: [(id: String, count: Int)] {
        let counts = Dictionary(grouping: named, by: \.providerID).mapValues(\.count)
        return history.providers.compactMap { entry in counts[entry.id].map { (entry.id, $0) } }
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) { modelsTitle; Spacer(minLength: 8); providerFilter }
                VStack(alignment: .leading, spacing: 8) { modelsTitle; ScrollView(.horizontal, showsIndicators: false) { providerFilter } }
            }
            VStack(spacing: 0) {
                ForEach(showAll ? listed : Array(listed.prefix(Self.shown))) { modelRow($0) }
            }
            if listed.count > Self.shown {
                Button { showAll.toggle() } label: {
                    Label(showAll ? "Show fewer" : "Show all \(listed.count) models", systemImage: showAll ? "chevron.up" : "chevron.down")
                        .labelStyle(CompactLabelStyle())
                }
                .buttonStyle(.link).font(BridgeFont.secondary)
                .accessibilityIdentifier("bridge.tokens.models-toggle")
            }
        }
    }

    private var modelsTitle: some View {
        Text("Top models").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary).accessibilityAddTraits(.isHeader)
    }

    private var providerFilter: some View {
        HStack(spacing: 6) {
            filterChip(nil, label: "All", count: named.count)
            if providerCounts.count > 1 {
                ForEach(providerCounts, id: \.id) { filterChip($0.id, label: providerName($0.id), count: $0.count) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show models from")
    }

    private func filterChip(_ id: String?, label: String, count: Int) -> some View {
        let selected = provider == id
        return Button { provider = id; showAll = false } label: {
            HStack(spacing: 5) {
                if let id { marker(id) }
                Text(label).font(BridgeFont.caption).lineLimit(1)
                Text(count.formatted()).font(BridgeFont.micro.monospacedDigit()).foregroundStyle(BridgeTheme.textTertiary)
            }
            .foregroundStyle(selected ? BridgeTheme.textPrimary : BridgeTheme.textSecondary)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(selected ? BridgeTheme.control : BridgeTheme.well.opacity(0), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? BridgeTheme.textTertiary : BridgeTheme.surfaceBorder, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label), \(count) models")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func modelRow(_ row: TokenHistory.ModelTotal) -> some View {
        let model = ModelNaming.display(row.modelID)
        let provider = providerName(row.providerID)
        let bases = row.byBasis.keys.sorted()
        return HStack(alignment: .center, spacing: 10) {
            marker(row.providerID).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(model).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1)
                HStack(spacing: 5) {
                    Text(provider).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1)
                    ForEach(bases, id: \.self) { basis in
                        GlyphChip(text: Self.basisShort(basis), symbol: BridgeTheme.modelBasisSymbol(basis), tint: BridgeTheme.modelBasisGlyph(basis))
                    }
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            shareBar(row).frame(width: 120).accessibilityHidden(true)
            Text(Self.percent(share(row.tokens)))
                .font(BridgeFont.caption.monospacedDigit()).foregroundStyle(BridgeTheme.textTertiary)
                .frame(minWidth: 34, alignment: .trailing)
            Text(TokenHistory.compact(row.tokens))
                .font(BridgeFont.numeral).foregroundStyle(BridgeTheme.textPrimary)
                .frame(minWidth: 56, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider().overlay(BridgeTheme.surfaceBorder) }
        .help(source(row))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model), \(provider), \(row.tokens.formatted()) tokens, \(Self.percent(share(row.tokens))) of the total, \(bases.map { Self.basisName($0) }.joined(separator: " and "))")
    }

    /// The row's size against the largest model, split by where its name came from.
    private func shareBar(_ row: TokenHistory.ModelTotal) -> some View {
        let largest = Double(named.first?.tokens ?? 1)
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(BridgeTheme.wellBorder)
                HStack(spacing: 0) {
                    ForEach(row.byBasis.sorted { $0.key < $1.key }, id: \.key) { basis, tokens in
                        Rectangle().fill(BridgeTheme.modelBasis(basis))
                            .frame(width: geometry.size.width * Double(tokens) / max(1, largest))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 5)
    }

    private func source(_ row: TokenHistory.ModelTotal) -> String {
        var parts = row.byBasis.sorted { $0.key < $1.key }.map { "\(Self.basisName($0.key)): \($0.value.formatted()) tokens" }
        if !row.rawModelIDs.isEmpty { parts.append("Recorded IDs: \(row.rawModelIDs.joined(separator: ", "))") }
        return parts.joined(separator: "\n")
    }

    // MARK: Without a model

    private var causeParts: [(cause: TokenHistory.UnnamedCause, tokens: Int)] {
        history.unclassifiedByCause.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { ($0.key, $0.value) }
    }

    /// Records this Mac may still hold are what History Recovery can check.
    private var recoverable: Bool {
        history.unclassifiedByCause.keys.contains { $0 == .olderRecords || $0 == .archiveWithoutModels }
    }

    private var causes: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) {
                    causesTitle
                    Spacer(minLength: 8)
                    if recoverable { HistoryRecoveryButton(changed: recoveryChanged) }
                }
                VStack(alignment: .leading, spacing: 10) {
                    causesTitle
                    if recoverable { HistoryRecoveryButton(changed: recoveryChanged) }
                }
            }
            causeBar
            // One row while every reason fits, else two even columns: never a lone tile under three.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) { causeTiles }
                causeGrid(columns: 2)
            }
        }
        .padding(14)
        .background(BridgeTheme.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(BridgeTheme.wellBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bridge.tokens.unclassified")
    }

    @ViewBuilder private var causeTiles: some View {
        ForEach(Array(causeParts.enumerated()), id: \.element.cause) { index, part in
            causeTile(part, tone: index).frame(minWidth: 185, idealWidth: 185, maxWidth: .infinity)
        }
    }

    private func causeGrid(columns: Int) -> some View {
        let parts = Array(causeParts.enumerated())
        let rows = stride(from: 0, to: parts.count, by: columns).map { Array(parts[$0 ..< min(parts.count, $0 + columns)]) }
        return Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 10) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    ForEach(rows[index], id: \.element.cause) { causeTile($0.element, tone: $0.offset).frame(maxWidth: .infinity) }
                }
            }
        }
    }

    private var causesTitle: some View {
        HStack(alignment: .center, spacing: 10) {
            IconBadge(symbol: BridgeTheme.modelBasisSymbol(nil), tint: BridgeTheme.modelBasisGlyph(nil))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("Without a model").font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    InfoButton(title: "Without a model", text: Self.causesInfo)
                }
                Text("\(TokenHistory.compact(history.unclassifiedTokens)) · \(Self.percent(share(history.unclassifiedTokens))) of all tokens · still in every total")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
    }

    /// The unknown part, split by reason, in quiet greys.
    private var causeBar: some View {
        GeometryReader { geometry in
            let gaps = CGFloat(max(0, causeParts.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(Array(causeParts.enumerated()), id: \.element.cause) { index, part in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(BridgeTheme.unnamedTone(index))
                        .frame(width: max(3, (geometry.size.width - gaps) * unknownShare(part.tokens)))
                        .help("\(Self.causeName(part.cause)) · \(part.tokens.formatted()) tokens")
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    private func causeTile(_ part: (cause: TokenHistory.UnnamedCause, tokens: Int), tone: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            IconBadge(symbol: BridgeTheme.unnamedCauseSymbol(part.cause), tint: BridgeTheme.textSecondary, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.causeName(part.cause)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(BridgeTheme.unnamedTone(tone)).frame(width: 8, height: 8)
                    Text(TokenHistory.compact(part.tokens)).font(BridgeFont.secondaryMedium.monospacedDigit()).foregroundStyle(BridgeTheme.textPrimary)
                    Text(Self.percent(unknownShare(part.tokens))).font(BridgeFont.micro.monospacedDigit()).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(BridgeTheme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help(Self.causeDetail(part.cause))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Self.causeName(part.cause)), \(TokenHistory.compact(part.tokens)) tokens")
        .accessibilityHint(Self.causeDetail(part.cause))
    }

    // MARK: Words

    private func share(_ tokens: Int) -> Double { history.total > 0 ? Double(tokens) / Double(history.total) : 0 }
    private func unknownShare(_ tokens: Int) -> Double {
        history.unclassifiedTokens > 0 ? Double(tokens) / Double(history.unclassifiedTokens) : 0
    }

    static func percent(_ share: Double) -> String {
        let value = share * 100
        return value > 0 && value < 1 ? "<1%" : String(format: "%.0f%%", value)
    }

    static func basisName(_ basis: TokenHistory.ModelBasis?) -> String {
        switch basis {
        case .usageRecord: return "Named on each request"
        case .turnSetting: return "Model set for the turn"
        case .archive: return "From your imported archive"
        case nil: return "No model"
        }
    }

    static func basisShort(_ basis: TokenHistory.ModelBasis) -> String {
        switch basis {
        case .usageRecord: return "per request"
        case .turnSetting: return "turn setting"
        case .archive: return "archive"
        }
    }

    static func basisHelp(_ basis: TokenHistory.ModelBasis?) -> String {
        switch basis {
        case .usageRecord: return "The provider wrote the model on every usage record."
        case .turnSetting: return "Codex writes one model for each turn and reports usage for that turn. A reroute to another model, when Codex records one, takes precedence."
        case .archive: return "Your imported file split these days by model itself, for example Azure billing lines or Claude's per-model daily totals."
        case nil: return "No record names a model for these tokens. They stay in every total."
        }
    }

    static func causeName(_ cause: TokenHistory.UnnamedCause) -> String {
        switch cause {
        case .archiveWithoutModels: return "Imported days with no model split"
        case .olderRecords: return "Older Codex records"
        case .wholeTurnUsage: return "Usage reported per turn"
        case .noModel: return "Records without a model"
        case .unrecognisedModel: return "Unrecognised model names"
        case .unreconciled: return "Model detail that didn’t add up"
        }
    }

    static func causeDetail(_ cause: TokenHistory.UnnamedCause) -> String {
        switch cause {
        case .archiveWithoutModels: return "The archive gives these days a total only, or adds more than was recorded here."
        case .olderRecords: return "Saved before the Hub kept where each model name came from."
        case .wholeTurnUsage: return "The provider reported a turn’s total, not each response."
        case .noModel: return "The usage record names no model."
        case .unrecognisedModel: return "The name isn’t one the Hub recognises as a model."
        case .unreconciled: return "That day’s per-model detail didn’t match its total, so none of it is used."
        }
    }

    static var causesInfo: String {
        TokenHistory.UnnamedCause.allCases.map { "\(causeName($0)): \(causeDetail($0))" }.joined(separator: "\n\n")
            + "\n\nThese tokens stay in every total. Review recovery checks this Mac’s Codex and Claude Code files for records the Hub hasn’t saved yet; it can’t add models to an imported archive."
    }

    static let method = """
    Every token is counted once, and naming a model never changes a total. A model comes only from a record that names it: \
    the provider’s usage record, the model Codex set for the turn, or the split your imported archive gives for the days it supplied. \
    When an archive day is larger than what was recorded here, the recorded part keeps its model and only the difference is unknown. \
    Google Antigravity’s counters are shown separately and aren’t in these totals.
    """
}
