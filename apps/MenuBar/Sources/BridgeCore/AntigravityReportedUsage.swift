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
    public private(set) var steps = 0
    public private(set) var input = Field()
    public private(set) var output = Field()
    public private(set) var cacheRead = Field()

    private struct Owner: Hashable { var session: String; var receipt: String }

    public static func summarize(report: ActivityAccounting.Report, sessions: [ActivitySession],
                                 groupByModel: Bool = false) -> [Self] {
        let receipts = report.receipts.filter { $0.provider == .antigravity && $0.countsAsModelStep }
        guard !receipts.isEmpty else { return [] }
        var source: [Owner: AntigravityCounters] = [:]
        let ids = Set(receipts.map { Owner(session: $0.sessionID, receipt: $0.id) })
        for session in sessions.filter({ $0.provider == .antigravity }).sorted(by: { ($0.observedAt, $0.updatedAt) < ($1.observedAt, $1.updatedAt) }) {
            for turn in session.turns {
                for step in turn.modelSteps ?? [] {
                    guard let counters = step.antigravityCounters else { continue }
                    let key = Owner(session: session.id, receipt: "antigravity:model-step:\(step.id)")
                    if ids.contains(key) { source[key] = counters }
                }
            }
        }
        var rows: [String?: Self] = [:]
        for receipt in receipts {
            let model = groupByModel ? RecordedModelIdentity.accountingModel(receipt.model, provider: .antigravity) : nil
            var row = rows[model] ?? Self(model: model)
            let counters = source[.init(session: receipt.sessionID, receipt: receipt.id)]
            row.steps += 1
            row.input.add(counters?.reportedInput)
            row.output.add(receipt.usage.hasAuthoritativeProvenance ? receipt.usage.output : nil)
            row.cacheRead.add(counters?.reportedCacheRead)
            rows[model] = row
        }
        return rows.values.sorted { ($0.model == nil ? 1 : 0, $0.model ?? "") < ($1.model == nil ? 1 : 0, $1.model ?? "") }
    }
}
