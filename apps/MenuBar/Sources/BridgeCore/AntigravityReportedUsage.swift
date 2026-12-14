import Foundation

/// Supplemental source-field totals; never part of accounting/1 combined
/// tokens. Only canonical observed steps in the selected report can contribute.
public struct AntigravityReportedUsage: Equatable, Sendable {
    public struct Field: Equatable, Sendable {
        public private(set) var samples = 0
        public private(set) var total: Int?
        private var overflow = false
        fileprivate mutating func add(_ value: Int?) {
            guard let value, value >= 0 else { return }
            samples += 1
            guard !overflow else { return }
            let next = (total ?? 0).addingReportingOverflow(value)
            overflow = next.overflow
            total = overflow ? nil : next.partialValue
        }
    }
    public let model: String?
    public private(set) var efforts: Set<String> = []
    public private(set) var steps = 0
    public private(set) var input = Field()
    public private(set) var output = Field()
    public private(set) var cacheRead = Field()
    public private(set) var toolRequests = Field()
    public private(set) var requestedCategories: [String: Int] = [:]
    public private(set) var responseSpan: TimeInterval?
    public private(set) var cappedGapEstimate: TimeInterval?
    public static let gapCap: TimeInterval = 60

    private struct Owner: Hashable { var session: String; var receipt: String }

    public static func summarize(report: ActivityAccounting.Report, sessions: [ActivitySession],
                                 groupByModel: Bool = false) -> [Self] {
        let receipts = report.receipts.filter { $0.provider == .antigravity && $0.countsAsModelStep }
        guard !receipts.isEmpty else { return [] }
        var source: [Owner: ActivityModelStep] = [:]
        let ids = Set(receipts.map { Owner(session: $0.sessionID, receipt: $0.id) })
        for session in sessions.filter({ $0.provider == .antigravity }).sorted(by: { ($0.observedAt, $0.updatedAt) < ($1.observedAt, $1.updatedAt) }) {
            for turn in session.turns {
                for step in turn.modelSteps ?? [] {
                    let key = Owner(session: session.id, receipt: "antigravity:model-step:\(step.id)")
                    if ids.contains(key) { source[key] = step }
                }
            }
        }
        var rows: [String?: Self] = [:]
        let singleSession = !groupByModel && Set(receipts.map(\.sessionID)).count == 1
        var dates: [Date] = []
        for receipt in receipts {
            let model = groupByModel ? RecordedModelIdentity.accountingModel(receipt.model, provider: .antigravity) : nil
            var row = rows[model] ?? Self(model: model)
            let step = source[.init(session: receipt.sessionID, receipt: receipt.id)]
            let counters = step?.antigravityCounters
            if let effort = RecordedModelIdentity.antigravityEffort(step?.model ?? receipt.model) ?? step?.effort,
               ["low", "medium", "high", "xhigh", "max"].contains(effort) {
                row.efforts.insert(effort)
            }
            if let at = receipt.timestamp, at < report.scope.to,
               report.scope.from.map({ at >= $0 }) ?? true {
                if singleSession { dates.append(at) }
                if let mix = step?.antigravityToolRequests, mix.count <= 100,
                   mix.values.allSatisfy({ (1...100).contains($0) }),
                   mix.values.reduce(0, +) <= 100 {
                    row.toolRequests.add(mix.values.reduce(0, +))
                    row.requestedCategories.merge(mix, uniquingKeysWith: +)
                }
            }
            row.steps += 1
            row.input.add(counters?.reportedInput)
            row.output.add(receipt.usage.hasAuthoritativeProvenance ? receipt.usage.output : nil)
            row.cacheRead.add(counters?.reportedCacheRead)
            rows[model] = row
        }
        // Elapsed span includes pauses. Neither it nor the capped estimate
        // is measured agent time or a contribution to accounting totals.
        if dates.count >= 2 {
            dates.sort()
            rows[nil]?.responseSpan = dates[dates.count - 1].timeIntervalSince(dates[0])
            rows[nil]?.cappedGapEstimate = zip(dates, dates.dropFirst()).reduce(0.0) {
                $0 + min(Self.gapCap, $1.1.timeIntervalSince($1.0))
            }
        }
        return rows.values.sorted { ($0.model == nil ? 1 : 0, $0.model ?? "") < ($1.model == nil ? 1 : 0, $1.model ?? "") }
    }
}
