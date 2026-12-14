import Foundation

/// A short view of the latest recorded checkpoint, not an assertion of
/// present health. The source's scope stays attached even in collapsed rows.
public struct CaptainBrief: Sendable, Equatable {
    public struct Line: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case observation, local, unconfirmed, contradicted, held, plan, recheck, highlight, next
        }

        public let id: String
        public let kind: Kind
        public let title: String
        public let details: String?
        public let scope: String
        public let evidence: ProjectOverview.Evidence?
    }

    public let lines: [Line]
    public let next: Line?
    public let zone: TimeZone

    public init(overview: ProjectOverview?, profile: ProjectProfile?, now: Date,
                fileState: (String) -> ProjectOverview.SourceState = ProjectOverview.fileState) {
        let zone = profile?.zone ?? .current
        self.zone = zone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var rows: [Line] = []
        // Don't present yesterday's success as a counterweight to today's
        // unresolved evidence. Keep independent statements from the same file.
        let facts = (overview?.facts ?? []).enumerated().filter { $0.element.evidence.observed <= now }
            .sorted { lhs, rhs in
                let a = lhs.element.evidence.observed, b = rhs.element.evidence.observed
                return a == b ? lhs.offset < rhs.offset : a > b
            }
        if let latest = facts.first?.element.evidence.observed {
            for (index, row) in facts where calendar.isDate(row.evidence.observed, inSameDayAs: latest) {
                let fact = row.fact
                let kind: Line.Kind
                switch fact.status {
                case .contradicted: kind = .contradicted
                case .held: kind = .held
                case .unconfirmed: kind = .unconfirmed
                case .verified:
                    if row.evidence.state == .missing || row.evidence.changedSinceObserved { kind = .recheck }
                    else {
                        switch fact.basis {
                        case .plan: kind = .plan
                        case .git, .practiceRun, .localCheck: kind = .local
                        default: kind = .observation
                        }
                    }
                }
                let scope = [fact.basis.label, fact.environment].compactMap { $0 }.joined(separator: " · ")
                rows.append(Line(id: "fact-\(index)", kind: kind, title: fact.title, details: fact.detail,
                                 scope: scope, evidence: row.evidence))
            }
        }
        if rows.isEmpty, let card = overview?.production.filter({ $0.evidence.observed <= now })
            .max(by: { $0.evidence.observed < $1.evidence.observed }) {
            let release = card.release
            let recheck = card.evidence.state == .missing || card.evidence.changedSinceObserved
            rows.append(Line(id: "release", kind: recheck ? .recheck : .observation, title: release.summary, details: release.revision,
                             scope: "\(release.service) · \(release.environment) · last recorded", evidence: card.evidence))
        }
        if rows.isEmpty, let showcase = profile?.showcase {
            // A fixed showcase number may describe a different revision. Do not
            // infer when it was measured from the file's modification date.
            for (index, item) in (showcase.highlights ?? []).enumerated() {
                let evidence = item.source.map {
                    ProjectOverview.Evidence(source: $0, state: fileState($0.path), observed: .distantPast,
                                             age: "Undated", changedSinceObserved: false)
                }
                rows.append(Line(id: "highlight-\(index)", kind: .highlight, title: "\(item.value) \(item.label)",
                                 details: nil, scope: "Showcase · undated", evidence: evidence))
            }
        }
        self.lines = rows
        if let risk = (overview?.risks ?? []).filter({ $0.evidence.observed <= now })
            .max(by: { $0.evidence.observed < $1.evidence.observed }) {
            self.next = Line(id: "next", kind: .next, title: risk.risk.title, details: risk.risk.detail,
                             scope: risk.risk.owner ?? "Project watchlist", evidence: risk.evidence)
        } else {
            self.next = nil
        }
    }
}
