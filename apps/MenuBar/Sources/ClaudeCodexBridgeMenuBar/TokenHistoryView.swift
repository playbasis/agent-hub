import BridgeCore
import Charts
import SwiftUI

/// Cumulative recorded and imported tokens, with their providers and model
/// evidence. Built from the same local accounting as the other reports.
struct TokenHistoryView: View {
    var overview: ActivityOverview
    /// The first collection hasn't finished, so "nothing recorded" would be a guess.
    var isCollecting = false

    @State private var history: TokenHistory?
    @State private var loaded = false
    @State private var readFailed = false
    @State private var recountRequested = false
    @State private var isReading = false
    @State private var hoveredDay: Date?
    @State private var showTable = false
    @State private var showModels = false
    /// Bumped when the person adds or removes imported history in Settings.
    @State private var importRevision = 0

    /// Recheck even when the newest session is unchanged: an older day may
    /// have gained model receipts or had its usage corrected.
    private struct ReloadKey: Equatable {
        var sessions: Int
        var newest: Date
        var snapshotTime: Date
        var importRevision: Int
        init(overview: ActivityOverview, importRevision: Int) {
            sessions = overview.sessions.count
            newest = overview.sessions.map(\.updatedAt).max() ?? overview.generatedAt
            snapshotTime = overview.generatedAt
            self.importRevision = importRevision
        }
    }

    /// Colour by series id: a provider the app records keeps its own colour
    /// (so an import that tops it up reads as the same provider); outside
    /// providers take quiet imported tones in order.
    private var colors: [String: Color] {
        guard let history else { return [:] }
        var outside = 0
        var result: [String: Color] = [:]
        for entry in history.providers {
            if let agent = entry.agent, entry.id == agent.rawValue { result[entry.id] = BridgeTheme.color(forParticipant: agent.rawValue) }
            else { result[entry.id] = BridgeTheme.importedTone(outside); outside += 1 }
        }
        return result
    }
    private func color(_ id: String) -> Color { colors[id] ?? BridgeTheme.textTertiary }
    private func isImported(_ id: String) -> Bool { id.hasPrefix(TokenHistory.importedPrefix) }
    private func name(_ id: String) -> String { history?.providers.first { $0.id == id }?.name ?? id }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if readFailed {
                    Label(history == nil ? "Saved history couldn’t be read. Refresh to try again." :
                            "Showing the last successful count. Use Recount to try again.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(BridgeTheme.warning).font(BridgeFont.secondary)
                }
                if let history, history.days.isEmpty {
                    Text("Tokens by model").font(BridgeFont.heading).accessibilityAddTraits(.isHeader)
                    AntigravityTokenRows(rows: history.antigravityModels)
                } else if let history {
                    hero(history)
                    providerCards(history)
                    modelBreakdown(history)
                    if history.hasAntigravityWithoutTotals && history.antigravityModels.isEmpty { antigravityNote(history.antigravityReportedUsage) }
                    keyFacts(history)
                    weekly(history)
                    footer(history)
                } else if readFailed {
                    EmptyView()
                } else if loaded && !isCollecting {
                    empty
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading your local history…").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                    }.padding(.top, 40)
                }
            }
            .padding(24)
            .frame(maxWidth: 1_120, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // The dashboard is a recent-session window, not a lifetime ledger.
        .task(id: ReloadKey(overview: overview, importRevision: importRevision)) {
            isReading = true
            defer { if !Task.isCancelled { isReading = false; recountRequested = false } }
            let snapshot = overview
            let imported = TokenHistoryImportStore.shared.current()
            let env = ProcessInfo.processInfo.environment
            let fixture = TestIsolation.isRunning || env["BRIDGE_UI_PREVIEW"] == "1" || env["BRIDGE_REFRESH_FIXTURE"] != nil
            do {
                let built: TokenHistory?
                if fixture {
                    built = await Task.detached(priority: .utility) {
                        TokenHistory.build(overview: snapshot, now: snapshot.generatedAt, imported: imported)
                    }.value
                } else {
                    built = try await SavedTokenHistory.shared.load(asOf: snapshot.generatedAt, imported: imported,
                                                                    force: recountRequested)
                }
                guard !Task.isCancelled else { return }
                history = built
                readFailed = false
                loaded = true
            } catch {
                if !Task.isCancelled { readFailed = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: TokenHistoryImportStore.didChange)) { _ in importRevision += 1 }
        .accessibilityIdentifier("bridge.token-history")
    }

    // MARK: Hero

    private func hero(_ history: TokenHistory) -> some View {
        let parts = TokenHistory.compact(history.total).split(separator: " ").map(String.init)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("TOKENS RECORDED").font(.system(size: 11, weight: .semibold)).tracking(1.4).foregroundStyle(BridgeTheme.textTertiary)
                        if history.isPartial {
                            Text("Partial history").font(BridgeFont.micro).foregroundStyle(BridgeTheme.warning)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(BridgeTheme.warning.opacity(0.14), in: Capsule())
                                .help("Some records carry no token count, so the real total is higher than shown. A missing count is never counted as zero.")
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(parts[0]).font(.system(size: 64, weight: .semibold, design: .rounded))
                            .foregroundStyle(BridgeTheme.textPrimary).accessibilityIdentifier("bridge.tokens.total")
                        if parts.count > 1 {
                            Text(parts[1]).font(.system(size: 28, weight: .medium, design: .rounded)).foregroundStyle(BridgeTheme.textSecondary)
                        }
                        Text("tokens").font(.system(size: 17)).foregroundStyle(BridgeTheme.textTertiary).padding(.leading, 2)
                    }
                    .help("\(history.total.formatted()) tokens")
                    Text(subtitle(history)).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                    HStack(spacing: 8) {
                        Text("All saved sessions · as of \(history.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                        Button {
                            recountRequested = true; importRevision += 1
                        } label: {
                            Label(isReading ? "Counting…" : "Recount", systemImage: "arrow.clockwise")
                        }
                        .disabled(isReading).controlSize(.small)
                        .help("Recalculate from saved receipts now. Automatic recounts are spaced at least five minutes apart.")
                    }
                }
                Spacer(minLength: 12)
                legend(history)
            }
            cumulativeChart(history)
        }
        .padding(22)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BridgeTheme.surface)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(RadialGradient(colors: [BridgeTheme.brand.opacity(0.10), .clear], center: .topTrailing, startRadius: 0, endRadius: 520))
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
    }

    private func subtitle(_ history: TokenHistory) -> String {
        let since = history.firstDay.map(dayLabel) ?? ""
        let imported = history.hasImport ? " · \(TokenHistory.compact(history.importedTokens)) imported" : ""
        return "Since \(since) · \(history.activeDays.formatted()) active \(history.activeDays == 1 ? "day" : "days") of \(history.spanDays.formatted())\(imported)"
    }

    private func legend(_ history: TokenHistory) -> some View {
        HStack(spacing: 14) {
            ForEach(history.providers) { entry in
                HStack(spacing: 6) {
                    marker(entry.id, size: 8)
                    Text(entry.name).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textSecondary)
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Cumulative chart

    private func cumulativeChart(_ history: TokenHistory) -> some View {
        let points = history.cumulative()
        let ranked = history.providers.map(\.id)
        let hovered = hoveredDay.flatMap { nearest(points, to: $0) }
        return Chart {
            // Largest provider at the bottom so the stack reads as a landscape.
            ForEach(ranked, id: \.self) { provider in
                ForEach(points) { point in
                    AreaMark(x: .value("Day", point.start), y: .value("Tokens", point.byProvider[provider] ?? 0),
                             series: .value("Provider", name(provider)))
                        .foregroundStyle(LinearGradient(colors: [color(provider).opacity(isImported(provider) ? 0.34 : 0.62),
                                                                 color(provider).opacity(isImported(provider) ? 0.05 : 0.10)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
            }
            ForEach(points) { point in
                LineMark(x: .value("Day", point.start), y: .value("Total", point.total), series: .value("Line", "Total"))
                    .foregroundStyle(BridgeTheme.textPrimary.opacity(0.92))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let last = points.last {
                PointMark(x: .value("Day", last.start), y: .value("Total", last.total))
                    .symbolSize(70).foregroundStyle(BridgeTheme.textPrimary)
                    .annotation(position: .top, alignment: .trailing, spacing: 6) {
                        Text(TokenHistory.compact(last.total)).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(BridgeTheme.textPrimary)
                    }
            }
            // A provider that joins part-way is the story of the line: mark where.
            ForEach(history.providers.filter { !$0.isImported && $0.firstDay.timeIntervalSince(history.firstDay ?? $0.firstDay) > 14 * 86_400 }) { entry in
                RuleMark(x: .value("Day", entry.firstDay))
                    .foregroundStyle(color(entry.id).opacity(0.55)).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("\(entry.name) starts").font(BridgeFont.micro).foregroundStyle(color(entry.id))
                    }
            }
            if let hovered {
                RuleMark(x: .value("Day", hovered.start)).foregroundStyle(BridgeTheme.textTertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                PointMark(x: .value("Day", hovered.start), y: .value("Total", hovered.total)).symbolSize(55).foregroundStyle(BridgeTheme.textPrimary)
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: 0 ... (Double(history.total) * 1.12))
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.white.opacity(0.06))
                AxisValueLabel {
                    if let raw = value.as(Double.self), let tokens = Int(exactly: raw.rounded(.towardZero)), tokens > 0 { Text(TokenHistory.compact(tokens)).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .month)) { value in
                AxisValueLabel(format: .dateTime.month(.abbreviated), anchor: .top).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
        .chartOverlay { proxy in hoverLayer(proxy, hovered: hovered, ranked: ranked) }
        .frame(height: 250)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(history))
    }

    private func hoverLayer(_ proxy: ChartProxy, hovered: TokenHistory.CumulativePoint?, ranked: [String]) -> some View {
        GeometryReader { geometry in
            let plot = geometry[proxy.plotAreaFrame]
            ZStack(alignment: .topLeading) {
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            hoveredDay = proxy.value(atX: location.x - plot.origin.x, as: Date.self)
                        case .ended:
                            hoveredDay = nil
                        }
                    }
                if let hovered, let x = proxy.position(forX: hovered.start) {
                    // Kept inside the plot so it never clips at either edge.
                    tooltip(hovered, ranked: ranked).fixedSize()
                        .position(x: min(max(plot.origin.x + x, plot.origin.x + 84), plot.origin.x + plot.width - 84), y: plot.origin.y + 46)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func nearest(_ points: [TokenHistory.CumulativePoint], to date: Date) -> TokenHistory.CumulativePoint? {
        points.min { abs($0.start.timeIntervalSince(date)) < abs($1.start.timeIntervalSince(date)) }
    }

    private func tooltip(_ point: TokenHistory.CumulativePoint, ranked: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(dayLabel(point.start)).font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
            Text(TokenHistory.compact(point.total) + " total").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(BridgeTheme.textPrimary)
            ForEach(ranked, id: \.self) { provider in
                HStack(spacing: 6) {
                    marker(provider, size: 6)
                    Text("\(name(provider)) \(TokenHistory.compact(point.byProvider[provider] ?? 0))")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(BridgeTheme.ink.opacity(0.96), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
    }

    private func accessibilitySummary(_ history: TokenHistory) -> String {
        let providers = history.providers.map { "\($0.name)\($0.isImported ? " (imported)" : "") \(TokenHistory.compact($0.tokens))" }.joined(separator: ", ")
        return "Cumulative tokens recorded, \(TokenHistory.compact(history.total)) since \(history.firstDay?.formatted(date: .abbreviated, time: .omitted) ?? ""). \(providers)."
    }

    // MARK: Providers

    /// Equal-width columns when the window is wide enough, a wrapping grid when not.
    private func providerCards(_ history: TokenHistory) -> some View {
        let cards = ForEach(history.providers) { providerCard($0) }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { cards }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) { cards }
        }
    }

    private func providerCard(_ entry: TokenHistory.ProviderTotal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                marker(entry.id, size: 8)
                Text(entry.name).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1)
                if entry.isImported {
                    Text("Imported").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .overlay(Capsule().strokeBorder(BridgeTheme.textTertiary, lineWidth: 1))
                        .help("Added from a file you imported in Settings. This app didn't record it.")
                }
                Spacer()
                Text(percent(entry.share)).font(BridgeFont.numeral).foregroundStyle(BridgeTheme.textSecondary)
            }
            Text(TokenHistory.compact(entry.tokens)).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(BridgeTheme.textPrimary).help("\(entry.tokens.formatted()) tokens")
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.07))
                    Capsule().fill(LinearGradient(colors: [color(entry.id).opacity(0.65), color(entry.id)], startPoint: .leading, endPoint: .trailing))
                        .opacity(entry.isImported ? 0.6 : 1)
                        .frame(width: max(4, bar.size.width * entry.share))
                }
            }.frame(height: 5)
            Text(detail(entry)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(2)
                .help(entry.importedTokens > 0 ? "Imported from: \(history?.importSource ?? "a file you chose in Settings")" : "")
            if !entry.isImported, entry.importedTokens > 0, let model = topModelDescription(entry) {
                Text(model).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(2)
                    .help("Share of this provider’s total, including imported tokens. Unclassified tokens remain in the denominator.")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BridgeTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func detail(_ entry: TokenHistory.ProviderTotal) -> String {
        if entry.isImported { return "Imported · \(entry.activeDays.formatted()) active days" }
        if entry.importedTokens > 0 {
            return "\(TokenHistory.compact(entry.recordedTokens)) recorded here · \(TokenHistory.compact(entry.importedTokens)) imported"
        }
        return topModelDescription(entry) ?? "\(entry.activeDays.formatted()) active days"
    }

    private func topModelDescription(_ entry: TokenHistory.ProviderTotal) -> String? {
        guard let model = entry.topModel, let share = entry.topModelShare else { return nil }
        return "\(ModelNaming.display(model)) · \(percent(share)) of provider total"
    }

    private func percent(_ share: Double) -> String {
        let value = share * 100
        return value > 0 && value < 1 ? "<1%" : String(format: "%.0f%%", value)
    }

    // MARK: Model evidence

    private func modelBreakdown(_ history: TokenHistory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $showModels) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(history.modelTotals) { row in
                        modelTotalRow(row)
                    }
                }
                .padding(.top, 8)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tokens by model")
                        .font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    let unknown = history.unclassifiedTokens
                    let share = history.total > 0 ? Double(unknown) / Double(history.total) : 0
                    Text("\(unknown.formatted()) tokens unclassified · \(percent(share)) of the total")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("bridge.tokens.unclassified")
                }
            }
            Text("Model counts use dated usage-event evidence. Codex turn settings, older records with unknown model provenance, and archives without matching model evidence stay unclassified.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if !history.antigravityModels.isEmpty {
                Divider().padding(.vertical, 4)
                AntigravityTokenRows(rows: history.antigravityModels)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BridgeTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
        .accessibilityIdentifier("bridge.tokens.model-breakdown")
    }

    private func modelTotalRow(_ row: TokenHistory.ModelTotal) -> some View {
        let model = row.modelID.map { ModelNaming.display($0) } ?? "Unclassified"
        let provider = name(row.providerID)
        let source = row.rawModelIDs.isEmpty
            ? (row.modelID.map { "Model ID: \($0)" } ?? "No matching model evidence")
            : "Recorded model IDs: \(row.rawModelIDs.joined(separator: ", "))"
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker(row.providerID, size: 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                Text(provider).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(row.tokens.formatted())
                .font(BridgeFont.numeral).monospacedDigit().foregroundStyle(BridgeTheme.textPrimary)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Divider().overlay(BridgeTheme.surfaceBorder) }
        .help(source)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model), \(provider), \(row.tokens.formatted()) tokens")
    }

    private func antigravityNote(_ usage: AntigravityReportedUsage? = nil) -> some View {
        let observed = usage.map { row in
            " \(row.steps.formatted()) observed steps" + (row.output.total.map { " · \($0.formatted()) reported output tokens on \(row.output.samples.formatted()) steps" } ?? "") + "."
        } ?? ""
        return Label("Some Google Antigravity activity has no reconciled token total. It’s excluded from this chart, not counted as zero." + observed, systemImage: "info.circle")
            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("bridge.tokens.antigravity-unmeasured")
    }

    // MARK: Key facts

    private func keyFacts(_ history: TokenHistory) -> some View {
        let facts = Group {
            fact("Last 7 days", TokenHistory.compact(history.lastSevenDays), "including today so far")
            if let busiest = history.busiest {
                fact("Busiest day", TokenHistory.compact(busiest.total), dayLabel(busiest.start))
            }
            if let average = history.averagePerActiveDay {
                fact("Typical active day", TokenHistory.compact(average), "average of days with any usage")
            }
            fact("Active days", history.activeDays.formatted(), "of \(history.spanDays.formatted()) since the first record")
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { facts }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) { facts }
        }
    }

    private func fact(_ title: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(BridgeTheme.textPrimary)
            Text(note).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(BridgeTheme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    // MARK: Weekly volume

    private func weekly(_ history: TokenHistory) -> some View {
        let weeks = history.weeks()
        let ranked = history.providers.map(\.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Weekly volume").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                Text("tokens per week").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                Spacer()
            }
            Chart {
                ForEach(weeks) { week in
                    ForEach(ranked, id: \.self) { provider in
                        BarMark(x: .value("Week", week.start, unit: .weekOfYear), y: .value("Tokens", week.byProvider[provider] ?? 0), width: .ratio(0.72))
                            .foregroundStyle(by: .value("Provider", name(provider)))
                            .cornerRadius(2)
                    }
                }
            }
            .chartForegroundStyleScale(domain: ranked.map(name), range: ranked.map { color($0).opacity(isImported($0) ? 0.5 : 1) })
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.white.opacity(0.06))
                    AxisValueLabel {
                    if let raw = value.as(Double.self), let tokens = Int(exactly: raw.rounded(.towardZero)), tokens > 0 { Text(TokenHistory.compact(tokens)).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated), anchor: .top).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
            .frame(height: 130)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Weekly token volume by provider, \(weeks.count) weeks")
        }
        .padding(18)
        .background(BridgeTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
    }

    // MARK: Footer

    private func footer(_ history: TokenHistory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup(isExpanded: $showTable) {
                monthTable(history).padding(.top, 8)
            } label: {
                Text("Month by month").font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textSecondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(footerLine(history))
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                InfoButton(title: "How this is measured", text: TokenHistory.method)
            }
            if history.undatedTokens > 0 {
                Text("\(TokenHistory.compact(history.undatedTokens)) more tokens are recorded without a date, so they are not on the line.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
        .padding(.top, 4)
    }

    private func footerLine(_ history: TokenHistory) -> String {
        var line = "Dated local usage · input, cache and output tokens · updated \(history.generatedAt.formatted(date: .omitted, time: .shortened))"
        if history.hasImport { line += " · includes \(TokenHistory.compact(history.importedTokens)) imported from \(history.importSource ?? "a file"), removable in Settings" }
        return line
    }

    private func monthTable(_ history: TokenHistory) -> some View {
        let months = history.months()
        return ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 6) {
                GridRow {
                    Text("Month").gridColumnAlignment(.leading)
                    ForEach(history.providers) { Text($0.name) }
                    Text("Total")
                }.font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                ForEach(months) { month in
                    GridRow {
                        Text(monthLabel(month.start)).gridColumnAlignment(.leading)
                        ForEach(history.providers) { Text(TokenHistory.compact(month.byProvider[$0.id] ?? 0)) }
                        Text(TokenHistory.compact(month.total)).foregroundStyle(BridgeTheme.textPrimary)
                    }.font(BridgeFont.secondary.monospacedDigit()).foregroundStyle(BridgeTheme.textSecondary)
                }
            }
        }
    }

    // MARK: Empty

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 28)).foregroundStyle(BridgeTheme.textTertiary)
            Text("No token counts recorded yet").font(BridgeFont.title).foregroundStyle(BridgeTheme.textPrimary)
            Text("This page fills in as Claude Code or Codex sessions are recorded on this Mac. Nothing is sent anywhere and no account is needed. To add earlier history, such as a billing export, import a file in Settings.")
                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).frame(maxWidth: 460, alignment: .leading)
            if overview.sessions.contains(where: { $0.provider == .antigravity }) { antigravityNote() }
        }.padding(.top, 40)
    }

    /// Years only when the history reaches past this year: some locales count
    /// years differently (a Buddhist-calendar Mac prints 2569), and within the
    /// current year the year adds nothing.
    private var spansYears: Bool {
        guard let first = history?.firstDay else { return false }
        return Calendar.current.component(.year, from: first) != Calendar.current.component(.year, from: Date())
    }
    private func dayLabel(_ date: Date) -> String {
        spansYears ? date.formatted(.dateTime.month(.abbreviated).day().year()) : date.formatted(.dateTime.month(.abbreviated).day())
    }
    private func monthLabel(_ date: Date) -> String {
        spansYears ? date.formatted(.dateTime.month(.abbreviated).year()) : date.formatted(.dateTime.month(.wide))
    }

    /// A filled dot for what this app recorded; a ring for what was imported.
    @ViewBuilder private func marker(_ id: String, size: CGFloat) -> some View {
        if isImported(id) {
            Circle().strokeBorder(color(id), lineWidth: 1.5).frame(width: size, height: size)
        } else {
            Circle().fill(color(id)).frame(width: size, height: size)
        }
    }
}
