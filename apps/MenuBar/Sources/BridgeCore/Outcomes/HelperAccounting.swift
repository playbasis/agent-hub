import Foundation

/// What each helper (sub-agent) left behind, from the records: a file change that
/// later appears in a commit, a file change with no commit, a check run, only
/// reading, or nothing recorded. It counts recorded changes and checks only, so
/// a read-only helper may still have informed its lead; the result says so.
public enum HelperAccounting {
    public enum Outcome: String, Codable, CaseIterable, Sendable {
        case changedFilesInCommit, changedFilesNoCommit, changesWithoutPaths, ranChecks, readOnly, nothingRecorded

        public var title: String {
            switch self {
            case .changedFilesInCommit: return "Changed files that reached a commit"
            case .changedFilesNoCommit: return "Changed files, no matching commit"
            case .changesWithoutPaths: return "Made changes, files not recorded"
            case .ranChecks: return "Ran checks only"
            case .readOnly: return "Read or searched only"
            case .nothingRecorded: return "No tool work recorded"
            }
        }
    }

    public struct Row: Codable, Equatable, Identifiable, Sendable {
        public var outcome: Outcome
        public var helpers: Int
        /// Known tokens only; a helper with no token count adds none.
        public var tokens: Int
        public var share: Double
        public var id: String { outcome.rawValue }
        public init(outcome: Outcome, helpers: Int, tokens: Int, share: Double) { self.outcome = outcome; self.helpers = helpers; self.tokens = tokens; self.share = share }
    }

    public struct Result: Codable, Equatable, Sendable {
        public var rows: [Row]
        public var totalHelpers: Int
        public var totalTokens: Int
        public var helpersWithoutTokenCount: Int
        public var commitsAvailable: Bool
        public init(rows: [Row], totalHelpers: Int, totalTokens: Int, helpersWithoutTokenCount: Int, commitsAvailable: Bool) {
            self.rows = rows; self.totalHelpers = totalHelpers; self.totalTokens = totalTokens; self.helpersWithoutTokenCount = helpersWithoutTokenCount; self.commitsAvailable = commitsAvailable
        }
    }

    /// `tokensBySession` comes from the activity accounting, so these figures match
    /// every other page; a helper missing from it has no token count.
    public static func build(project: String, sessions: [ActivitySession], repository: ActivityRepository?, tokensBySession: [String: Int?]) -> Result? {
        let helpers = sessions.filter { $0.parentSessionID != nil && ProjectIdentity.shared.canonical($0.projectPath) == project }
        guard !helpers.isEmpty else { return nil }
        // Repository-relative path → when it was last committed.
        var lastCommitted: [String: Date] = [:]
        for commit in repository?.commits ?? [] {
            for path in commit.paths { let key = path.lowercased(); lastCommitted[key] = max(lastCommitted[key] ?? commit.timestamp, commit.timestamp) }
        }
        var tokens: [Outcome: Int] = [:], counts: [Outcome: Int] = [:]
        var unknown = 0
        for helper in helpers {
            let outcome = classify(helper, roots: [helper.projectPath, repository?.root, project].compactMap { $0 }, lastCommitted: lastCommitted)
            counts[outcome, default: 0] += 1
            if let known = tokensBySession[helper.id] ?? nil { tokens[outcome, default: 0] += known } else { unknown += 1 }
        }
        let total = tokens.values.reduce(0, +)
        return Result(rows: Outcome.allCases.compactMap { outcome in
            guard let n = counts[outcome] else { return nil }
            return Row(outcome: outcome, helpers: n, tokens: tokens[outcome] ?? 0, share: total > 0 ? Double(tokens[outcome] ?? 0) / Double(total) : 0)
        }, totalHelpers: helpers.count, totalTokens: total, helpersWithoutTokenCount: unknown, commitsAvailable: repository?.commitHistoryAvailable == true)
    }

    /// A change counts as reaching a commit only when a commit made after it touches
    /// the same repository-relative path; a common file name elsewhere doesn't.
    static func classify(_ helper: ActivitySession, roots: [String], lastCommitted: [String: Date]) -> Outcome {
        let categories = helper.turns.reduce(into: [String: Int]()) { sums, turn in for (key, value) in turn.categories { sums[key, default: 0] += value } }
        let changed = helper.turns.flatMap { turn in turn.artifacts.map { (path: $0.path, at: turn.startedAt ?? turn.completedAt) } }
        if !changed.isEmpty {
            let landed = changed.contains { change in
                guard let relative = relativePath(change.path, roots: roots), let committed = lastCommitted[relative.lowercased()] else { return false }
                // With no time on the change, a commit can't be shown to come after it.
                return change.at.map { committed >= $0 } ?? false
            }
            return landed ? .changedFilesInCommit : .changedFilesNoCommit
        }
        if (categories["implementation"] ?? 0) > 0 { return .changesWithoutPaths }
        if (categories["tests"] ?? 0) > 0 { return .ranChecks }
        if categories.values.reduce(0, +) > 0 { return .readOnly }
        return .nothingRecorded
    }

    static func relativePath(_ path: String, roots: [String]) -> String? {
        guard path.hasPrefix("/") else { return path.isEmpty ? nil : (path.hasPrefix("./") ? String(path.dropFirst(2)) : path) }
        for root in roots.sorted(by: { $0.count > $1.count }) {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        }
        return nil
    }
}
