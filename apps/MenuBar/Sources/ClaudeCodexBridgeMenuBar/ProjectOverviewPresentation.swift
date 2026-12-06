import BridgeCore
import Foundation

/// Stable across overview rebuilds and ordering changes, scoped by project.
struct ProjectOverviewMilestoneDetailKey: Hashable {
    let title: String
    let due: String
    let sourcePath: String
    let sourceLine: Int?

    init(_ milestone: ProjectProfile.Milestone) {
        title = milestone.title
        due = milestone.due
        sourcePath = milestone.source.path
        sourceLine = milestone.source.line
    }
}

/// Ephemeral, per-project controls live above the overview so leaving the page
/// does not discard them. This is presentation state, never accounting data.
struct ProjectOverviewPresentation {
    struct Entry: Equatable {
        var window: ProjectOverview.Window?
        var relatedExpanded = false
        var handoverChecksExpanded = false
        var factsExpanded = false
        var historyExpanded = false
        var snapshotsExpanded = false
        var expandedMilestones: Set<ProjectOverviewMilestoneDetailKey> = []
        var expandedDecisionKeys: Set<String> = []
        var milestoneReturn: ProjectMemoryMilestoneDecisionLink.Target?
    }

    private static let capacity = 128
    private final class HandoverMemory { var expanded: [String] = [] }
    private let handovers = HandoverMemory()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    init() {}

    func entry(for project: String) -> Entry {
        var value = entries[project] ?? Entry()
        value.handoverChecksExpanded = handovers.expanded.contains(project)
        return value
    }

    func setHandoverChecksExpanded(_ expanded: Bool, for project: String) {
        guard !project.isEmpty else { return }
        handovers.expanded.removeAll { $0 == project }
        if expanded {
            handovers.expanded.append(project)
            if handovers.expanded.count > Self.capacity { handovers.expanded.removeFirst() }
        }
    }

    mutating func setWindow(_ window: ProjectOverview.Window, for project: String) {
        update(project) { $0.window = window }
    }

    /// A late brief lookup may choose an initial default, but must never
    /// overwrite a user's explicit choice made while that lookup was running.
    mutating func resolveDefault(hasSavedBrief: Bool, for project: String) {
        guard entry(for: project).window == nil else { return }
        setWindow(hasSavedBrief ? .sinceLastBrief : .thisWeek, for: project)
    }

    mutating func setRelatedExpanded(_ expanded: Bool, for project: String) {
        update(project) { $0.relatedExpanded = expanded }
    }

    mutating func setFactsExpanded(_ expanded: Bool, for project: String) {
        update(project) { $0.factsExpanded = expanded }
    }

    mutating func setHistoryExpanded(_ expanded: Bool, for project: String) {
        update(project) { $0.historyExpanded = expanded }
    }

    mutating func setSnapshotsExpanded(_ expanded: Bool, for project: String) {
        update(project) { $0.snapshotsExpanded = expanded }
    }

    mutating func setMilestoneExpanded(_ expanded: Bool, for project: String, key: ProjectOverviewMilestoneDetailKey) {
        update(project) {
            if expanded, $0.expandedMilestones.count < 256 { $0.expandedMilestones.insert(key) }
            else if !expanded { $0.expandedMilestones.remove(key) }
        }
    }

    func evidenceExpanded(project: String, decisionKey: String) -> Bool {
        entry(for: project).expandedDecisionKeys.contains(decisionKey)
    }

    mutating func followMilestone(_ link: ProjectMemoryMilestoneDecisionLink.Target, project: String) {
        update(project) {
            if !$0.expandedDecisionKeys.contains(link.decisionKey), $0.expandedDecisionKeys.count >= 256 {
                return
            }
            $0.expandedDecisionKeys.insert(link.decisionKey)
            $0.milestoneReturn = link
        }
    }

    mutating func clearMilestoneReturn(project: String) {
        update(project) { $0.milestoneReturn = nil }
    }

    mutating func setEvidenceExpanded(_ expanded: Bool, project: String, decisionKey: String) {
        guard decisionKey.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:-]{0,119}$"#, options: .regularExpression) != nil else { return }
        update(project) {
            if expanded, $0.expandedDecisionKeys.count < 256 { $0.expandedDecisionKeys.insert(decisionKey) }
            else if !expanded { $0.expandedDecisionKeys.remove(decisionKey) }
        }
    }

    private mutating func update(_ project: String, _ change: (inout Entry) -> Void) {
        guard !project.isEmpty && project != "all" else { return }
        var value = entry(for: project)
        change(&value)
        entries[project] = value
        order.removeAll { $0 == project }
        order.append(project)
        if order.count > Self.capacity {
            entries.removeValue(forKey: order.removeFirst())
        }
    }
}
