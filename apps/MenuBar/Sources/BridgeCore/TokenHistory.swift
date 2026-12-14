import Foundation

/// Everything the Token History page shows, read from the activity the app
/// already collected on this Mac: no extra file, service or account. Days come
/// from the canonical accounting series, so a day here is the same number the
/// rest of the app reports for it.
///
/// Every figure is a dated, recorded token count. Usage that a record can't
/// place on a day is left out of the line and said so (`undatedTokens`), and
/// days without a record are not reported as zero use: they are just absent
/// from `activeDays`. Counts are fresh input + cache reads and writes + output,
/// the same rule as the rest of the app, so they are volumes, not prices.
///
/// A person may also add earlier or outside history (`TokenHistoryImport`).
/// Imported series are kept apart and labelled; for a provider this app records
/// itself, an imported day only adds what exceeds the recorded count.
public struct TokenHistory: Equatable, Sendable {
    /// Series ids for imported history carry this prefix, so they can never
    /// collide with a provider the app records itself.
    public static let importedPrefix = "import:"
    // Split only the history/import projection. Session and agent attribution
    // still use Codex as the harness; custom backend names are never exposed.
    static let azureID = "azure-openai"
    static let otherCodexID = "codex:other"

    public struct Day: Identifiable, Equatable, Sendable {
        /// Start of the calendar day in `timeZone`.
        public var start: Date
        /// Series id to tokens.
        public var byProvider: [String: Int]
        public var total: Int
        public var id: Date { start }
    }

    public struct ProviderTotal: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        /// The provider when the app records it itself; nil for an outside
        /// provider that only exists in an import.
        public var agent: AgentName?
        /// The whole series came from an import (an outside provider).
        public var isImported: Bool
        public var tokens: Int
        /// Of `tokens`, what an import added above the recorded count. For an
        /// outside provider this is all of it.
        public var importedTokens: Int
        public var recordedTokens: Int { tokens - importedTokens }
        /// Of all dated tokens, 0...1.
        public var share: Double
        public var activeDays: Int
        /// The first day this series has a count.
        public var firstDay: Date
        /// Leading recorded model, and its share of this provider's whole
        /// dated history (including unclassified and imported amounts).
        public var topModel: String?
        public var topModelShare: Double?
    }

    public struct ModelTotal: Identifiable, Equatable, Sendable {
        public var providerID: String
        public var modelID: String?
        public var rawModelIDs: [String]
        public var tokens: Int
        public var id: String { providerID + ":" + (modelID.map { "model:" + $0 } ?? "unclassified") }
    }

    /// Running totals at the end of one day.
    public struct CumulativePoint: Identifiable, Equatable, Sendable {
        public var start: Date
        public var byProvider: [String: Int]
        public var total: Int
        public var id: Date { start }
    }

    public struct Week: Identifiable, Equatable, Sendable {
        public var start: Date
        public var byProvider: [String: Int]
        public var total: Int
        public var id: Date { start }
    }

    public struct Month: Identifiable, Equatable, Sendable {
        public var start: Date
        public var byProvider: [String: Int]
        public var total: Int
        public var id: Date { start }
    }

    public var timeZoneIdentifier: String
    /// First to last calendar day with a count, every day between them present
    /// (days with no record carry a total of zero).
    public var days: [Day]
    public var providers: [ProviderTotal]
    public var modelTotals: [ModelTotal]
    public var unclassifiedTokens: Int
    public var hasAntigravityWithoutTotals: Bool
    public var antigravityReportedUsage: AntigravityReportedUsage? = nil
    /// Parallel source fields, not extra tokens for the chart or its denominator.
    public var antigravityModels: [AntigravityReportedUsage] = []
    public var total: Int
    /// Of `total`, what came from an imported file rather than recorded here.
    public var importedTokens: Int
    public var importSource: String?
    /// Tokens a record reports but can't place on a day. Not in `total`.
    public var undatedTokens: Int
    public var activeDays: Int
    public var busiest: Day?
    public var lastSevenDays: Int
    public var averagePerActiveDay: Int?
    /// Some records carry no token count, or a source was only partly read.
    public var isPartial: Bool
    public var generatedAt: Date

    public var firstDay: Date? { days.first?.start }
    public var spanDays: Int { days.count }
    public var hasImport: Bool { importedTokens > 0 }

    // MARK: Building

    /// Evidence-only histories have no days: do not draw a zero-usage chart.
    public static func build(overview: ActivityOverview, now: Date, timeZone: TimeZone = .current,
                             imported: TokenHistoryImport? = nil) -> TokenHistory? {
        guard let clock = ActivityAccountingPrecision.date(now) else { return nil }
        let report = ActivityAccounting.build(overview: overview, from: nil, to: clock.addingTimeInterval(0.001))
        guard report.isValid else { return nil }
        let dated = ActivityAccounting.tokenHistorySeries(report, timeZone: timeZone)
        let hasAntigravity = overview.sessions.contains { $0.provider == .antigravity }
        let antigravityWithoutTotals = hasAntigravity && (
            !dated.series.points.contains { $0.byProvider[AgentName.antigravity.rawValue]?.tokensKnown != nil }
            || report.receipts.contains { receipt in
                guard receipt.provider == .antigravity else { return false }
                if receipt.kind == .unmeasured { return true }
                guard receipt.includedInTotals,
                      receipt.kind == .modelStep || receipt.kind == .nativeUsageRemainder else { return false }
                return !receipt.usage.hasAuthoritativeProvenance || receipt.usage.total == nil || (receipt.usage.total ?? 0) < 0
            }
        )
        var history = build(series: dated.series, datedModels: dated.models, sourcesPartial: report.sourceCoverageIsPartial,
                     now: clock, timeZone: timeZone, imported: imported,
                     antigravityWithoutTotals: antigravityWithoutTotals)
        if hasAntigravity {
            let rows = AntigravityReportedUsage.summarize(report: report, sessions: overview.sessions, groupByModel: true)
            if history == nil, !rows.isEmpty {
                history = TokenHistory(timeZoneIdentifier: timeZone.identifier, days: [], providers: [], modelTotals: [],
                    unclassifiedTokens: 0, hasAntigravityWithoutTotals: true, total: 0, importedTokens: 0,
                    undatedTokens: max(0, dated.series.unallocated.tokensKnown ?? 0), activeDays: 0, lastSevenDays: 0,
                    isPartial: true, generatedAt: clock)
            }
            history?.antigravityModels = rows
            history?.antigravityReportedUsage = AntigravityReportedUsage.summarize(report: report, sessions: overview.sessions).first
        }
        return history
    }

    private struct DayProvider: Hashable {
        let day: Date
        let providerID: String
    }
    private struct ModelKey: Hashable {
        let providerID: String
        let modelID: String?
    }

    static func build(series: ActivityAccounting.Series, datedModels: [ActivityAccounting.DatedModelTokens] = [],
                      sourcesPartial: Bool, now: Date, timeZone: TimeZone, imported: TokenHistoryImport? = nil,
                      antigravityWithoutTotals: Bool = false) -> TokenHistory? {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        var partial = sourcesPartial || series.total.tokensArePartial || series.total.tokenOverflow || antigravityWithoutTotals
        let today = calendar.startOfDay(for: now)

        // Recorded here, by day.
        var table: [Date: [String: Int]] = [:]
        var observedDays = Set<Date>()
        // All contributing counts are nonnegative. Bound their combined sum
        // before forming any daily, cumulative or provider subtotal.
        var admitted = 0
        func admit(_ count: Int) -> Bool {
            let next = admitted.addingReportingOverflow(count)
            guard count >= 0, !next.overflow else { return false }
            admitted = next.partialValue
            return true
        }
        for point in series.points {
            let day = calendar.startOfDay(for: point.start)
            guard observedDays.insert(day).inserted else { return nil }
            var byProvider: [String: Int] = [:]
            for (name, usage) in point.byProvider {
                guard AgentName(rawValue: name) != nil || name == azureID || name == otherCodexID else { continue }
                if let tokens = usage.tokensKnown, tokens > 0 { byProvider[name] = tokens }
                if usage.tokensArePartial || usage.tokenOverflow { partial = true }
            }
            guard byProvider.values.allSatisfy(admit) else { return nil }
            let known = byProvider.values.reduce(0, +)
            // The day's canonical total, unless a provider's share of it is
            // unknown, in which case only what is attributed is shown.
            if let canonical = point.usage.tokensKnown, canonical != known { partial = true }
            if known > 0 { table[day] = byProvider }
        }

        // Added by the person. An outside provider becomes its
        // own labelled series. For a provider recorded here, an imported day
        // tops up that provider by the amount above the recorded count, so the
        // larger of the two is kept and the provider stays one series.
        var names: [String: String] = [:]
        var importedByProvider: [String: Int] = [:]
        var importWinners = Set<DayProvider>()
        let recordedTable = table
        let hasNativeAzure = recordedTable.values.contains { $0[azureID] != nil }
        if let imported {
            var taken = Set(AgentName.allCases.map { displayName(forID: $0.rawValue) })
            if hasNativeAzure { taken.insert(displayName(forID: azureID)) }
            taken.insert(displayName(forID: otherCodexID))
            for entry in imported.series {
                // No label guessing: only the reserved exact ID shares these
                // dates. A purely imported history keeps its original identity.
                let local = TokenHistoryImport.localProviders.contains(entry.id) || (hasNativeAzure && entry.id == azureID)
                let id = local ? entry.id : importedPrefix + entry.id
                if !local {
                    var label = entry.label
                    if taken.contains(label) || names.values.contains(label) { label += " (imported)" }
                    names[id] = label
                }
                for (text, tokens) in entry.days {
                    guard let start = TokenHistoryImport.dayStart(text, timeZone: timeZone), start <= today else { continue }
                    let recorded = local ? (recordedTable[start]?[entry.id] ?? 0) : 0
                    guard tokens > recorded else { continue }
                    let extra = tokens - recorded
                    guard admit(extra) else { return nil }
                    table[start, default: [:]][id, default: 0] += extra
                    importedByProvider[id, default: 0] += extra
                    importWinners.insert(DayProvider(day: start, providerID: id))
                }
            }
        }
        let importedTokens = importedByProvider.values.reduce(0, +)

        let nonzero = table.filter { $0.value.values.reduce(0, +) > 0 }.keys.sorted()
        guard let first = nonzero.first, let last = nonzero.last else { return nil }
        var days: [Day] = []
        var cursor = first
        while cursor <= last {
            let by = table[cursor] ?? [:]
            days.append(Day(start: cursor, byProvider: by, total: by.values.reduce(0, +)))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        let total = days.reduce(0) { $0 + $1.total }
        guard total > 0 else { return nil }

        let sums = days.reduce(into: [String: Int]()) { sums, day in
            for (id, tokens) in day.byProvider { sums[id, default: 0] += tokens }
        }
        let grouped = Dictionary(grouping: datedModels) { entry in
            DayProvider(day: entry.day, providerID: entry.providerID)
        }
        var modelAmounts: [ModelKey: (tokens: Int, raw: Set<String>)] = [:]
        for day in days {
            for (providerID, tokens) in day.byProvider {
                let key = DayProvider(day: day.start, providerID: providerID)
                var named = 0
                // A larger flat import wins this day; its contents aren't
                // identified merely because some native receipts survived.
                if !importWinners.contains(key), let rows = grouped[key],
                   let amount = ActivityMetrics.knownTotal(rows.map { Optional($0.tokens) }),
                   amount <= (recordedTable[day.start]?[providerID] ?? 0),
                   rows.allSatisfy({ $0.tokens > 0 && !$0.modelID.isEmpty }),
                   Set(rows.map(\.modelID)).count == rows.count {
                    for row in rows {
                        let model = ModelKey(providerID: providerID, modelID: row.modelID)
                        modelAmounts[model, default: (0, [])].tokens += row.tokens
                        modelAmounts[model, default: (0, [])].raw.formUnion(row.rawModelIDs)
                    }
                    named = amount
                }
                if tokens > named {
                    let unknown = ModelKey(providerID: providerID, modelID: nil)
                    modelAmounts[unknown, default: (0, [])].tokens += tokens - named
                }
            }
        }
        var modelTotals: [ModelTotal] = []
        var unclassifiedTokens = 0
        for (key, value) in modelAmounts {
            let rawIDs = Array(value.raw.sorted().prefix(12))
            let row = ModelTotal(providerID: key.providerID, modelID: key.modelID,
                                 rawModelIDs: rawIDs, tokens: value.tokens)
            modelTotals.append(row)
            if key.modelID == nil { unclassifiedTokens += value.tokens }
        }
        modelTotals.sort { left, right in
            if left.tokens == right.tokens { return left.id < right.id }
            return left.tokens > right.tokens
        }
        let modelRowsByProvider = Dictionary(grouping: modelTotals, by: \.providerID)
        let providers = sums.keys.map { id -> ProviderTotal in
            let isImported = id.hasPrefix(importedPrefix)
            let agent = isImported ? nil : (id == azureID || id == otherCodexID ? AgentName.codex : AgentName(rawValue: id))
            let best = modelRowsByProvider[id]?.first { $0.modelID != nil }
            return ProviderTotal(id: id, name: isImported ? (names[id] ?? id) : displayName(forID: id), agent: agent, isImported: isImported,
                                 tokens: sums[id] ?? 0, importedTokens: importedByProvider[id] ?? 0, share: Double(sums[id] ?? 0) / Double(total),
                                 activeDays: days.filter { ($0.byProvider[id] ?? 0) > 0 }.count,
                                 firstDay: days.first { ($0.byProvider[id] ?? 0) > 0 }?.start ?? days[0].start,
                                 topModel: best?.modelID,
                                 topModelShare: best.map { Double($0.tokens) / Double(sums[id] ?? 1) })
        }.sorted { ($0.tokens, $1.id) > ($1.tokens, $0.id) }

        let active = days.filter { $0.total > 0 }
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        // The seven calendar days ending today (today is partial; it says so
        // by being today's count so far).
        let lastSeven = days.filter { $0.start > weekAgo && $0.start <= today }.reduce(0) { $0 + $1.total }
        return TokenHistory(timeZoneIdentifier: timeZone.identifier, days: days, providers: providers,
                            modelTotals: modelTotals, unclassifiedTokens: unclassifiedTokens,
                            hasAntigravityWithoutTotals: antigravityWithoutTotals, total: total,
                            importedTokens: importedTokens, importSource: importedTokens > 0 ? imported?.source : nil,
                            undatedTokens: max(0, series.unallocated.tokensKnown ?? 0), activeDays: active.count,
                            busiest: active.max { ($0.total, $1.start) < ($1.total, $0.start) },
                            lastSevenDays: lastSeven, averagePerActiveDay: active.isEmpty ? nil : total / active.count,
                            isPartial: partial, generatedAt: now)
    }

    // MARK: Series for the charts

    /// Running totals per day, thinned to at most `maximumPoints` (always
    /// keeping the first and last day) so a multi-year history stays light to
    /// draw. The last point is always the real total.
    public func cumulative(maximumPoints: Int = 400) -> [CumulativePoint] {
        var running: [String: Int] = [:]
        var all: [CumulativePoint] = []
        all.reserveCapacity(days.count)
        var sum = 0
        for day in days {
            for (id, tokens) in day.byProvider { running[id, default: 0] += tokens }
            sum += day.total
            all.append(CumulativePoint(start: day.start, byProvider: running, total: sum))
        }
        guard maximumPoints >= 2, all.count > maximumPoints else { return all }
        let step = Double(all.count - 1) / Double(maximumPoints - 1)
        var picked = (0 ..< maximumPoints).map { all[min(all.count - 1, Int((Double($0) * step).rounded()))] }
        picked[picked.count - 1] = all[all.count - 1]
        return picked
    }

    /// Weeks starting Monday in the history's time zone, newest `limit`.
    public func weeks(limit: Int = 52) -> [Week] {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        var buckets: [Date: Week] = [:]
        for day in days {
            let start = calendar.dateInterval(of: .weekOfYear, for: day.start)?.start ?? day.start
            var week = buckets[start] ?? Week(start: start, byProvider: [:], total: 0)
            for (id, tokens) in day.byProvider { week.byProvider[id, default: 0] += tokens }
            week.total += day.total
            buckets[start] = week
        }
        return Array(buckets.values.sorted { $0.start < $1.start }.suffix(limit))
    }

    public func months() -> [Month] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        var buckets: [Date: Month] = [:]
        for day in days {
            let start = calendar.dateInterval(of: .month, for: day.start)?.start ?? day.start
            var month = buckets[start] ?? Month(start: start, byProvider: [:], total: 0)
            for (id, tokens) in day.byProvider { month.byProvider[id, default: 0] += tokens }
            month.total += day.total
            buckets[start] = month
        }
        return buckets.values.sorted { $0.start > $1.start }
    }

    // MARK: Words

    /// "205.8 B", "56.1 M", "12.3 K", "842". One decimal, binary-free: a
    /// billion is 1,000,000,000, as in the providers' own dashboards.
    public static func compact(_ tokens: Int) -> String {
        let value = Double(tokens)
        let units: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (size, suffix) in units where value >= size {
            let scaled = value / size
            var text = scaled >= 100 ? String(format: "%.0f", scaled) : String(format: "%.1f", scaled)
            if text.hasSuffix(".0") { text.removeLast(2) }
            return "\(text) \(suffix)"
        }
        return "\(tokens)"
    }

    public static func displayName(_ agent: AgentName) -> String {
        switch agent {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .grok: return "Grok"
        case .antigravity: return "Google Antigravity"
        case .none: return "Other"
        }
    }

    static func displayName(forID id: String) -> String {
        if id == azureID { return "Azure OpenAI" }
        if id == otherCodexID { return "Codex · other providers" }
        return AgentName(rawValue: id).map(displayName) ?? id
    }

    public static let method = "Recorded token volume, not cost. Days use this Mac’s time zone. History uses the larger native or imported count per matching provider and day, not both. Codex sessions marked Azure share the azure-openai import series, separate from Codex subscription estimates. Other import IDs stay separate; overlapping exports cannot be deduplicated by name. Missing records are not zero."
}
