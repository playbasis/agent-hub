import Foundation

/// A saved overview is an observation, not a reconstruction of earlier history.
public struct OverviewSnapshot: Codable, Equatable, Sendable {
    public enum Period: String, Codable, Sendable { case daily, weekly }
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var category: String
        public var title: String
        public var description: String
        public var source: String
        public var observedAt: Date
        public var sourceState: String
    }
    public var version: Int = 1
    public var cutoff: Date
    public var timeZone: String
    public var items: [Item]
    public var period: Period? = nil
    public var workstreams: ProjectWorkstreamSnapshot? = nil

    public static func capture(_ overview: ProjectOverview, period: Period? = nil,
                               workstreams: ProjectWorkstreamSnapshot? = nil) -> Self {
        func item(_ kind: String, _ title: String, _ description: String, _ evidence: ProjectOverview.Evidence) -> Item {
            let id = TraceCrypto.digest(Data("\(kind)\u{1f}\(title)\u{1f}\(evidence.source.path)".utf8))
            let sourceState: String
            switch evidence.state {
            case .missing: sourceState = "missing"
            case .present: sourceState = evidence.changedSinceObserved ? "changed since observation" : "present"
            }
            return Item(id: id, category: kind, title: title, description: description,
                        source: evidence.source.path, observedAt: evidence.observed, sourceState: sourceState)
        }
        var rows = overview.production.map { item("Production", $0.release.service, "\($0.release.revision) · \($0.release.environment) · \($0.release.summary)", $0.evidence) }
        rows += overview.facts.map { item("Fact", $0.fact.title, "\($0.fact.status.rawValue) · \($0.fact.detail ?? "")", $0.evidence) }
        rows += overview.risks.map { item("Risk", $0.risk.title, $0.risk.detail ?? "", $0.evidence) }
        rows += overview.editorial.map { row in
            let measures = row.cohort.measures.map { measure in
                let count = measure.count.map(String.init) ?? "unknown"
                let denominator = measure.denominator.map { " of \($0)" } ?? ""
                return "\(measure.label): \(count)\(denominator)"
            }.joined(separator: " · ")
            return item("Editorial", row.cohort.title, "\(row.cohort.environment) · \(measures)", row.evidence)
        }
        rows += overview.stages.compactMap { row in
            guard let evidence = row.evidence else { return nil }
            return item("Stage", row.stage.name, "\(row.stage.state.label) · \(row.stage.demonstrated ?? "not recorded")", evidence)
        }
        rows += overview.costs.map { row in
            let cost = row.cost
            return item("Cost context", cost.title,
                        "\(cost.basis.label) · \(cost.currency) \(cost.amount) · \(cost.period) · \(cost.scope) · \(cost.caveat)",
                        row.evidence)
        }
        // A claim recorded after the cutoff cannot appear as previously known.
        rows = rows.filter { $0.observedAt <= overview.builtAt }
        return Self(cutoff: overview.builtAt, timeZone: overview.zone.identifier,
                    items: rows.sorted { ($0.category, $0.title, $0.id) < ($1.category, $1.title, $1.id) },
                    period: period, workstreams: workstreams)
    }

    public struct Change: Equatable, Sendable {
        public enum Kind: String, Sendable { case added, changed, absent }
        public var kind: Kind
        public var item: Item
        public var previous: Item?
    }

    /// Absent is not resolved: the later snapshot may have incomplete inputs.
    public func changes(from earlier: Self) -> [Change] {
        guard version == 1, earlier.version == 1, cutoff >= earlier.cutoff else { return [] }
        let old = Dictionary(earlier.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let added = items.compactMap { row -> Change? in
            guard let previous = old[row.id] else { return Change(kind: .added, item: row, previous: nil) }
            return row == previous ? nil : Change(kind: .changed, item: row, previous: previous)
        }
        let absent = earlier.items.filter { new[$0.id] == nil }.map { Change(kind: .absent, item: $0, previous: $0) }
        return added + absent
    }

    public var markdown: String {
        let stamp = ISO8601DateFormatter().string(from: cutoff)
        var lines = ["# Project overview snapshot", "", "Captured \(stamp) · \(timeZone) · \(period?.rawValue ?? "snapshot")", ""]
        for item in items {
            lines.append("- \(item.category): \(item.title) — \(item.description)")
            lines.append("  Observed \(ISO8601DateFormatter().string(from: item.observedAt)) · source \(item.source) · \(item.sourceState)")
        }
        if let workstreams { lines.append(contentsOf: workstreams.markdownLines) }
        if items.isEmpty { lines.append("No source-backed facts were available at this cutoff.") }
        return lines.joined(separator: "\n")
    }
}
