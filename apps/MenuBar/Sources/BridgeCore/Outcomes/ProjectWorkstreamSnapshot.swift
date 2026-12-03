import Foundation

/// A local frozen copy of the exact accounting/1 projection that was shown.
/// Stored with the project brief, not used as a new accounting source.
public struct ProjectWorkstreamSnapshot: Codable, Equatable, Sendable {
    public struct Mapping: Codable, Equatable, Sendable {
        public let kind: String
        public let path: String
        public let workstream: String
        public var source: String? = nil
        public var sourceDigest: String? = nil
    }
    public struct Row: Codable, Equatable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let sessionIDs: [String]
        public let accountingDigest: String
        public let sessions: Int
        public let nativeRecords: Int
        public let tokens: Int?
        public let tokensPartial: Bool
        public let agentSeconds: Double?
        public let sourcePartial: Bool
        public let countersPartial: Bool
        public let valid: Bool
    }
    public let schema: String
    public let project: String
    public let periodStart: Date?
    public let periodEnd: Date
    public let sourceSnapshotAt: Date
    public let sourceRevision: UInt64
    public let mappings: [Mapping]
    public let rows: [Row]
    /// These counts cover saved history, not necessarily only the window.
    public let unassignedAcrossHistory: Int
    public let ambiguousAcrossHistory: Int
    public var unavailableAliasesAcrossHistory: Int? = nil
    public var missingAliasesAcrossHistory: Int? = nil

    public static func mappings(for profile: ProjectProfile) -> [Mapping] {
        let worktrees = (profile.worktrees ?? []).compactMap { tree -> Mapping? in
            guard let name = tree.workstream?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            return Mapping(kind: "worktree", path: tree.path, workstream: name)
        }
        let aliases = (profile.historyAliases ?? []).compactMap { alias -> Mapping? in
            let name = alias.workstream.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return Mapping(kind: "history-alias", path: alias.path, workstream: name)
        }
        // Related-only links are not accounting memberships and must never
        // appear in a saved snapshot as verified or currently valid evidence.
        return (worktrees + aliases).sorted {
            ($0.path, $0.kind, $0.workstream) < ($1.path, $1.kind, $1.workstream)
        }
    }

    public static func capture(profile: ProjectProfile, result: ProjectWorkstreamAccounting.Result, sourceRevision: UInt64) -> Self {
        let rows = result.rows.map { value in
            let report = value.report
            return Row(name: value.name, sessionIDs: report.scope.sessionIDs.sorted(),
                       accountingDigest: report.evidenceDigest, sessions: report.totals.sessions,
                       nativeRecords: report.totals.nativeRecords, tokens: report.totals.tokensKnown,
                       tokensPartial: report.totals.tokensArePartial, agentSeconds: report.totals.agentSeconds,
                       sourcePartial: report.sourceCoverageIsPartial,
                       countersPartial: report.totals.nativeCountersArePartial || report.totals.modelStepsArePartial,
                       valid: report.isValid)
        }.sorted { $0.name < $1.name }
        return Self(schema: "project-workstreams/1", project: profile.project, periodStart: result.periodStart,
                    periodEnd: result.periodEnd, sourceSnapshotAt: result.snapshotAt, sourceRevision: sourceRevision, mappings: mappings(for: profile),
                    rows: rows, unassignedAcrossHistory: result.unassignedSessionIDs.count,
                    ambiguousAcrossHistory: result.ambiguousSessionIDs.count)
    }

    public func matches(profile: ProjectProfile, from: Date?, to: Date, sourceSnapshotAt: Date, sourceRevision: UInt64) -> Bool {
        schema == "project-workstreams/1" && project == profile.project && periodStart == from && periodEnd == to &&
            self.sourceSnapshotAt == sourceSnapshotAt && self.sourceRevision == sourceRevision && mappings == Self.mappings(for: profile)
    }

    /// Older drafts could freeze whole related threads as allocations. Keep
    /// those records readable but never treat their totals as comparable.
    public var includesLegacySessionAllocation: Bool {
        mappings.contains { $0.kind == "session-alias" }
    }

    /// Compare totals as like-for-like only when the exact window, mappings,
    /// and assigned native-session identities match. Source snapshot time is
    /// shown separately so corrected or newly collected records are visible.
    public func hasSameScope(as other: Self) -> Bool {
        !includesLegacySessionAllocation && !other.includesLegacySessionAllocation &&
            schema == other.schema && project == other.project && periodStart == other.periodStart &&
            periodEnd == other.periodEnd && mappings == other.mappings &&
            rows.map { ($0.name, $0.sessionIDs) }.elementsEqual(other.rows.map { ($0.name, $0.sessionIDs) },
                                                               by: { $0.0 == $1.0 && $0.1 == $1.1 })
    }

    public var markdownLines: [String] {
        let iso = ISO8601DateFormatter()
        var lines = ["", "## Workstream accounting · local native records",
                     "Window: \(periodStart.map { iso.string(from: $0) } ?? "all earlier history") to \(iso.string(from: periodEnd)); source snapshot: \(iso.string(from: sourceSnapshotAt)).",
                     "Assignments use \(mappings.filter { $0.kind == "worktree" }.count) worktree paths and \(mappings.filter { $0.kind == "history-alias" }.count) history paths; \(unassignedAcrossHistory) unassigned and \(ambiguousAcrossHistory) ambiguous sessions across saved history.",
                     "Related-session links are not included as accounting evidence; inspect them separately.",
                     "Per-workstream subscription cost is unavailable."]
        for row in rows {
            let tokens = row.tokens.map(String.init) ?? "unavailable"
            let time = row.agentSeconds.map { "\($0) seconds" } ?? "unavailable"
            let partial = row.tokensPartial || row.sourcePartial || row.countersPartial ? "partial" : "recorded"
            lines.append("- \(row.name): \(row.sessions) sessions · \(tokens) tokens · \(time) agent time · \(row.nativeRecords) native records · \(row.valid ? partial : "invalid window").")
        }
        return lines
    }
}
