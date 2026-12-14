import Foundation

extension ShipLog {
    /// The machine-readable reading: what `bridge shiplog show --json` prints
    /// and what `tests/fixtures/ship-log/v1/expected.json` records for a tree.
    public struct Report: Encodable, Equatable, Sendable {
        public struct Entry: Encodable, Equatable, Sendable {
            public var id: String
            public var type: String
            public var agent: String
            public var worktrees: [String]
        }

        public struct Finding: Encodable, Equatable, Sendable {
            public var code: String
            public var worktree: String?
            public var file: String?
            public var id: String?
            public var detail: String?

            private enum CodingKeys: String, CodingKey { case code, worktree, file, id, detail }

            /// Missing values are written as null, so every reader sees the same shape.
            public func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(code, forKey: .code)
                try container.encode(worktree, forKey: .worktree)
                try container.encode(file, forKey: .file)
                try container.encode(id, forKey: .id)
                try container.encode(detail, forKey: .detail)
            }
        }

        public var worktrees: [String]
        public var entries: [Entry]
        public var findings: [Finding]
        public var latestWatchByAgent: [String: String]
        public var openProposals: [String]
        public var resolvedBy: [String: String]
        public var supersededBy: [String: String]
        public var irreversibleWithoutRuling: [String]
    }

    public var report: Report {
        Report(
            worktrees: worktrees.map(\.label),
            entries: entries.map { Report.Entry(id: $0.entry.id, type: $0.entry.kind.rawValue, agent: $0.entry.author.agent, worktrees: $0.worktrees) },
            findings: findings.map { Report.Finding(code: $0.code, worktree: $0.worktree, file: $0.file, id: $0.id, detail: $0.detail) },
            latestWatchByAgent: latestWatchByAgent, openProposals: openProposals, resolvedBy: resolvedBy,
            supersededBy: supersededBy, irreversibleWithoutRuling: irreversibleWithoutRuling)
    }

    /// Plain words for a person or an agent: where each agent left off, what
    /// waits for the captain, what needs a look, and what couldn't be read.
    public var text: String {
        func plural(_ count: Int, _ one: String, _ many: String) -> String { "\(count) \(count == 1 ? one : many)" }
        func when(_ entry: ShipLogEntry) -> String { "\(entry.at.prefix(10)) \(entry.at.dropFirst(11).prefix(5)) UTC" }
        func items(_ label: String, _ notes: [String]) -> [String] {
            guard !notes.isEmpty else { return [] }
            return ["    \(label):"] + notes.prefix(3).map { "      - \($0)" } + (notes.count > 3 ? ["      (+\(notes.count - 3) more)"] : [])
        }
        var lines = ["Ship's log: \(plural(entries.count, "entry", "entries")) from \(plural(worktrees.count, "worktree", "worktrees"))"]
        if entries.isEmpty { lines.append("Nothing has been logged yet. `bridge shiplog init` prints how to start.") }

        let watches = latestWatchByAgent.sorted { $0.key < $1.key }.compactMap { agent, id in placed(id).map { (agent, $0) } }
        if !watches.isEmpty { lines.append(""); lines.append("Where each agent left off") }
        for (agent, item) in watches {
            lines.append("  \(agent) · \(when(item.entry)) · \(item.worktrees.joined(separator: ", "))")
            lines.append("    \(item.entry.summary)")
            if let watch = item.entry.watch {
                lines += items("Half done", watch.halfDone) + items("Next", watch.next) + items("Unsure", watch.unsure)
            }
        }

        let waiting = openProposals.compactMap { placed($0) }
        if !waiting.isEmpty { lines.append(""); lines.append("Waiting on you (\(waiting.count))") }
        for item in waiting {
            guard let decision = item.entry.decision else { continue }
            lines.append("  \(when(item.entry)) · \(item.entry.author.agent) · \(item.entry.summary)")
            lines.append("    Recommends: \(decision.choice). \(decision.reversible ? "Can be undone" : "Can't be undone"). \(decision.reasoning)")
            lines.append("    Options: \(decision.options.map(\.name).joined(separator: "; ")) · answer with a decision entry that resolves \(item.entry.id)")
        }

        let unreviewed = irreversibleWithoutRuling.compactMap { placed($0) }
        if !unreviewed.isEmpty { lines.append(""); lines.append("Needs a look: an agent decided alone and it can't be undone") }
        for item in unreviewed { lines.append("  \(when(item.entry)) · \(item.entry.author.agent) · \(item.entry.summary) (chose \(item.entry.decision?.choice ?? ""))") }

        let made = entries.filter { $0.entry.decision?.status == .made }.reversed().prefix(5)
        if !made.isEmpty { lines.append(""); lines.append("Recent decisions") }
        for item in made {
            guard let decision = item.entry.decision else { continue }
            let by = decision.decidedBy == .captain ? "captain" : item.entry.author.agent
            let replaced = supersededBy[item.entry.id].map { " (replaced by \($0))" } ?? ""
            lines.append("  \(when(item.entry)) · \(by) · \(item.entry.summary) Chose: \(decision.choice)\(replaced)")
        }

        if !findings.isEmpty { lines.append(""); lines.append("Reading notes") }
        for finding in findings {
            let place = finding.file.map { "\($0)\(finding.worktree.map { " in \($0)" } ?? ""): " } ?? ""
            lines.append("  - \(place)\(finding.message ?? finding.code) [\(finding.code)]")
        }
        return lines.joined(separator: "\n")
    }
}
