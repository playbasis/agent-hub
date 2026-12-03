import Foundation
import Darwin

/// Workstream grouping is an explicit profile mapping, never inferred from a
/// title, nearby time, or shared parent. All measurements come from one
/// accounting/1 report and its canonical cohort projections.
public enum ProjectWorkstreamAccounting {
    public enum AliasEvidence: Equatable, Sendable { case matched, changed, unavailable, unverified }
    /// A related thread is a navigation hint, never a workstream allocation.
    public struct RelatedLink: Equatable, Sendable {
        public let alias: ProjectProfile.SessionAlias
        public let evidence: AliasEvidence
        public let sessionAvailable: Bool
        public let providerMatches: Bool
    }
    /// Inspect only the exact local source path and hash its bounded bytes.
    /// This establishes unchanged evidence bytes, not provider attestation.
    public static func aliasEvidence(_ alias: ProjectProfile.SessionAlias) -> AliasEvidence {
        let fd = open(alias.source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return .unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size >= 0, info.st_size <= 1_048_576,
              let data = try? handle.read(upToCount: 1_048_577), data.count <= 1_048_576 else { return .unavailable }
        guard TraceCrypto.digest(data) == alias.sourceDigest else { return .changed }
        guard let sourceText = String(data: data, encoding: .utf8),
              let separator = alias.sessionID.firstIndex(of: ":") else { return .unverified }
        let native = String(alias.sessionID[alias.sessionID.index(after: separator)...])
        // A trailing sentence period is punctuation, not part of the ID.
        // A dot followed by another ID character is still an identifier
        // continuation, so "id.suffix" never verifies "id".
        let pattern = "(?<![A-Za-z0-9._-])" + NSRegularExpression.escapedPattern(for: native) + "(?![A-Za-z0-9_-]|\\.[A-Za-z0-9._-])"
        guard sourceText.range(of: pattern, options: .regularExpression) != nil else { return .unverified }
        return .matched
    }
    public struct Row: Sendable {
        public var name: String
        public var sessionIDs: Set<String>
        public var report: ActivityAccounting.Report
    }

    /// The exact native sessions counted by the frozen report; do not redo
    /// project matching when opening a workstream. Missing sessions remain
    /// absent rather than being substituted with another project's records.
    public static func participatingSessions(row: Row, in sessions: [ActivitySession]) -> [ActivitySession] {
        let counted = Set(row.report.participatingSessionIDs)
        var byID: [String: ActivitySession] = [:]
        for session in sessions where counted.contains(session.id) {
            if let old = byID[session.id], !ActivityAccounting.prefersObservation(session, over: old) { continue }
            byID[session.id] = session
        }
        return byID.values.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }

    public struct Result: Sendable {
        public var rows: [Row]
        /// Project sessions not assigned to a configured workstream.
        public var unassignedSessionIDs: Set<String>
        /// Conflicting duplicate observations or equally specific paths.
        public var ambiguousSessionIDs: Set<String>
        /// Configured bindings whose provenance file isn't readable or the
        /// native session no longer occurs in this local snapshot.
        public var unavailableAliasSessionIDs: Set<String>
        public var missingAliasSessionIDs: Set<String>
        public var relatedLinks: [RelatedLink]
        public var periodStart: Date?
        public var periodEnd: Date
        public var snapshotAt: Date
    }

    public static func build(profile: ProjectProfile, overview: ActivityOverview, from: Date?, to: Date,
                             canonical: (String?) -> String? = { ProjectIdentity.shared.canonical($0) },
                             aliasEvidence: (ProjectProfile.SessionAlias) -> AliasEvidence = ProjectWorkstreamAccounting.aliasEvidence) -> Result {
        func normalized(_ path: String) -> String {
            URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        }
        var paths = (profile.worktrees ?? []).compactMap { worktree -> (String, String)? in
            guard worktree.path.hasPrefix("/"), let workstream = worktree.workstream?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !workstream.isEmpty else { return nil }
            return (normalized(worktree.path), workstream)
        }
        // These explicitly curated history paths may no longer exist. Their
        // saved-session evidence does not make them current worktree cards.
        paths += (profile.historyAliases ?? []).compactMap { alias in
            let name = alias.workstream.trimmingCharacters(in: .whitespacesAndNewlines)
            guard alias.path.hasPrefix("/"), !name.isEmpty else { return nil }
            return (normalized(alias.path), name)
        }
        let canonicalProject = canonical(profile.project) ?? normalized(profile.project)
        var byID: [String: [ActivitySession]] = [:]
        for session in overview.sessions { byID[session.id, default: []].append(session) }
        var unavailable = Set<String>(), missing = Set<String>()
        var related: [RelatedLink] = []
        for alias in profile.sessionAliases ?? [] {
            guard !alias.workstream.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  alias.sessionID.range(of: #"^(codex|claude|grok|gemini):[A-Za-z0-9._-]{1,200}$"#, options: .regularExpression) != nil else { continue }
            let evidence = aliasEvidence(alias)
            let observations = byID[alias.sessionID] ?? []
            let matches = !observations.isEmpty && observations.allSatisfy { alias.sessionID.hasPrefix($0.provider.rawValue + ":") }
            if evidence != .matched { unavailable.insert(alias.sessionID) }
            if observations.isEmpty { missing.insert(alias.sessionID) }
            related.append(RelatedLink(alias: alias, evidence: evidence, sessionAvailable: !observations.isEmpty, providerMatches: matches))
        }
        var assigned: [String: Set<String>] = [:]
        var unassigned = Set<String>(), ambiguous = Set<String>()
        for (id, observations) in byID {
            // Multiple observations of one native session cannot be attributed
            // to two workstreams on the basis of array order.
            var candidates = Set<String>()
            var belongs = false
            var seenOutside = false
            var seenUnassigned = false
            for session in observations {
                guard let path = session.projectPath, path.hasPrefix("/") else { continue }
                let folder = normalized(path)
                let matches = paths.filter { folder == $0.0 || folder.hasPrefix($0.0 + "/") }
                if let maxLength = matches.map({ $0.0.count }).max() {
                    belongs = true
                    candidates.formUnion(matches.filter { $0.0.count == maxLength }.map(\.1))
                } else if canonical(path) == canonicalProject { belongs = true; seenUnassigned = true }
                else { seenOutside = true }
            }
            guard belongs else { continue }
            if seenOutside || (seenUnassigned && !candidates.isEmpty) {
                ambiguous.insert(id)
            } else if candidates.count == 1, let name = candidates.first {
                assigned[name, default: []].insert(id)
            } else if candidates.count > 1 {
                ambiguous.insert(id)
            } else { unassigned.insert(id) }
        }
        let selected = assigned.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        // Normalize ownership against the entire original overview exactly once;
        // do not reassemble or re-sum provider counters in the view.
        let whole = ActivityAccounting.build(overview: overview, sessionIDs: selected, from: from, to: to)
        let names = Set(paths.map(\.1)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let rows = names.map { name in
            let ids = assigned[name] ?? []
            return Row(name: name, sessionIDs: ids, report: whole.projected(sessionIDs: ids))
        }
        return Result(rows: rows, unassignedSessionIDs: unassigned, ambiguousSessionIDs: ambiguous,
                      unavailableAliasSessionIDs: unavailable, missingAliasSessionIDs: missing, relatedLinks: related,
                      periodStart: from, periodEnd: to, snapshotAt: overview.generatedAt)
    }
}
