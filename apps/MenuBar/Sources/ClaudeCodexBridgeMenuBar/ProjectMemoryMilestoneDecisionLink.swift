import Foundation
import BridgeCore

/// Deterministic navigation to the same operator-reviewed plan row. This
/// link establishes neither delivery nor a relationship to an agent turn.
enum ProjectMemoryMilestoneDecisionLink {
    enum Anchor: Hashable, Sendable {
        case pinned(path: String, line: Int, due: String)
        case unlinked(Int)
    }

    struct Target: Equatable, Sendable {
        let projectID: String
        let decisionKey: String
        let milestone: ProjectProfile.Milestone
        let anchor: Anchor
        fileprivate let digest: String
    }

    /// Pure. A button may be offered for a declared relationship, but its
    /// source and exact line must be checked before it opens the evidence.
    static func candidate(for milestone: ProjectProfile.Milestone, in profile: ProjectProfile) -> Target? {
        guard let project = profile.memoryProjectID, ProjectMemoryAssumptionReadback.validID(project),
              let line = milestone.source.line, (1...100_000).contains(line),
              ProjectMemoryContextPreview.safeRelativeSource(milestone.source.path, project: profile.project) != nil,
              milestone.due.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#, options: .regularExpression) != nil,
              ProjectProfile.date(milestone.due, in: profile.zone) != nil else { return nil }
        let matchingMilestones = (profile.milestones ?? []).filter {
            $0.source.path == milestone.source.path && $0.source.line == line && $0.due == milestone.due
        }
        guard matchingMilestones == [milestone] else { return nil }
        let decisions = profile.memoryDecisions ?? []
        let matches = decisions.enumerated().filter { _, row in
            row.source?.path == milestone.source.path && row.source?.line == line && row.deadline == milestone.due
        }
        guard matches.count == 1, let match = matches.first,
              ProjectMemoryFreshnessSelection.plan(profile).primaryIndices.contains(match.offset),
              let key = match.element.decisionKey, ProjectMemoryAssumptionReadback.validID(key),
              let digest = match.element.sourceDigest,
              digest.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil,
              ProjectMemoryWidgetModel.from(profile: profile).orderedRows.contains(where: { $0.disclosureKey == key })
        else { return nil }
        return .init(projectID: project, decisionKey: key, milestone: milestone,
                     anchor: .pinned(path: milestone.source.path, line: line, due: milestone.due), digest: digest)
    }

    static func isVerified(_ target: Target, in profile: ProjectProfile) -> Bool {
        guard candidate(for: target.milestone, in: profile) == target, !Task.isCancelled,
              let line = target.milestone.source.line else { return false }
        return ProjectMemorySourceAccess.hasPinnedLine(target.milestone.source.path, line: line, profile: profile)
    }
}
