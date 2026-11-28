import Foundation

/// What Today shows besides live work: which projects' claims, standards or
/// decisions changed since the last visit, and what needs a decision now.
/// Built from the outcome ledger only; it never reads accounting.
public struct TodayDigest: Equatable, Sendable {
    public struct ProjectChange: Identifiable, Equatable, Sendable {
        public var project: String
        public var name: String
        public var headline: String
        public var changes: [ProofDiff.Entry]
        public var id: String { project }
    }

    public struct Attention: Identifiable, Equatable, Sendable {
        public enum Kind: String, Sendable {
            /// The latest evidence on a step failed.
            case failedEvidence
            /// The standard changed and nothing has been checked against the new one.
            case uncheckedStandard
            /// A decision carries a condition for reopening it: one to watch, not a call to make.
            case reopenCondition
        }
        public var kind: Kind
        public var project: String
        public var name: String
        public var text: String
        public var id: String { "\(kind.rawValue)|\(project)|\(text)" }
    }

    public var since: Date?
    /// Failed evidence and unchecked standards: the items that ask for a call now.
    public var needsDecision: [Attention] { attention.filter { $0.kind != .reopenCondition } }
    /// Standing decisions with a reopen condition, to keep an eye on.
    public var watching: [Attention] { attention.filter { $0.kind == .reopenCondition } }
    public var changed: [ProjectChange]
    public var attention: [Attention]
    /// Projects with anything in the ledger.
    public var projectsRecorded: Int

    /// - Parameters:
    ///   - names: display names by project path; a missing one falls back to the folder name.
    ///   - since: the last visit; nil (a first visit) compares against the last 24 hours.
    /// The start of the comparison: the last visit, or 24 hours ago on a first visit.
    public static func start(since: Date?, now: Date) -> Date { since ?? now.addingTimeInterval(-86_400) }

    /// - Parameter claimsThen: every claim as it stood at `start(since:now:)`, read in one pass.
    public static func build(claims: [ClaimStatus], claimsThen: [ClaimStatus], decisions: [ProjectDecision],
                             names: [String: String], since: Date?, now: Date) -> TodayDigest {
        let start = start(since: since, now: now)
        let thenByProject = Dictionary(grouping: claimsThen, by: { $0.claim.project })
        func name(_ path: String) -> String { names[path] ?? (path as NSString).lastPathComponent }
        let byProject = Dictionary(grouping: claims, by: { $0.claim.project })
        let decisionsByProject = Dictionary(grouping: decisions, by: \.project)
        let projects = Set(byProject.keys).union(decisionsByProject.keys).sorted()
        var changed: [ProjectChange] = []
        var attention: [Attention] = []
        for project in projects {
            let now_ = byProject[project] ?? []
            let diff = ProofDiff.build(claimsThen: thenByProject[project] ?? [], claimsNow: now_, decisions: decisionsByProject[project] ?? [],
                                       findings: nil, since: start, now: now)
            if !diff.changes.isEmpty { changed.append(ProjectChange(project: project, name: name(project), headline: diff.headline, changes: diff.changes)) }
            for status in now_ {
                if let boundary = status.boundary, case .failed? = status.rungs[boundary] {
                    attention.append(Attention(kind: .failedEvidence, project: project, name: name(project),
                                               text: "\(status.claim.title): the latest evidence for \(boundary.title.lowercased()) failed"))
                } else if status.claim.criterionVersion > 1, !status.evidence.contains(where: { $0.criterionVersion == status.claim.criterionVersion }) {
                    attention.append(Attention(kind: .uncheckedStandard, project: project, name: name(project),
                                               text: "\(status.claim.title): the standard changed to v\(status.claim.criterionVersion) and nothing has been checked against it"))
                }
            }
            for decision in (decisionsByProject[project] ?? []) where decision.isActive {
                if let reopen = decision.reopenIf, !reopen.isEmpty {
                    attention.append(Attention(kind: .reopenCondition, project: project, name: name(project), text: "\(decision.title): reopen if \(reopen)"))
                }
            }
        }
        changed.sort { ($0.changes.compactMap(\.at).max() ?? .distantPast) > ($1.changes.compactMap(\.at).max() ?? .distantPast) }
        return TodayDigest(since: since, changed: changed, attention: attention, projectsRecorded: projects.count)
    }

    /// Reads the ledger once for everything Today needs.
    public static func build(ledger: OutcomeLedger, since: Date?, now: Date, names: ([String]) -> [String: String]) -> TodayDigest {
        let claims = ledger.statuses(), decisions = ledger.decisions()
        let projects = Array(Set(claims.map(\.claim.project)).union(decisions.map(\.project)))
        return build(claims: claims, claimsThen: ledger.statuses(asOf: start(since: since, now: now)), decisions: decisions,
                     names: names(projects), since: since, now: now)
    }
}
