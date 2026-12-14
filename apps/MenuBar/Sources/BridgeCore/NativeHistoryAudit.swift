import Foundation
import Darwin

/// A point-in-time comparison, not a write plan. Only aggregate evidence
/// crosses the UI/CLI boundary, never native IDs, paths or transcript text.
public struct NativeHistoryAudit: Codable, Equatable, Sendable {
    public enum Provider: String, CaseIterable, Codable, Sendable {
        case codex, claude
        public var label: String { self == .codex ? "Codex" : "Claude Code" }
    }
    public let provider: Provider
    public let asOf: Date
    public let schema: String
    public internal(set) var sessions = 0, rows = 0, submissions = 0
    public internal(set) var missingModel = 0, missingTotal = 0, missingTools = 0
    public internal(set) var missingStepModel = 0, partialUsage = 0
    public internal(set) var files = 0, skipped = 0, heldFiles = 0
    public internal(set) var repeatedInLedger = 0, repeatedInSources = 0
    public internal(set) var unseenSessions = 0, unseenRows = 0, heldRows = 0
    public internal(set) var conflicts = 0, extraCheckpoints = 0
    public internal(set) var existingSessionAdds = 0, newSessionAdds = 0
    public internal(set) var newSessions = 0, toolFills = 0, parentHolds = 0
    public internal(set) var usageFills = 0, checkpointFills = 0
    public internal(set) var tokens = 0, tools = 0
    public internal(set) var indexChecked = false
    public var unit: String { provider == .codex ? "turns" : "requests" }
    public var proposed: Int { existingSessionAdds + newSessionAdds }
    public var summary: String {
        """
        \(provider.label) · read-only · \(sessions) saved sessions · \(rows) \(unit) · \(submissions) submissions excluded
        Missing: \(missingModel) models · \(missingTotal) totals · \(missingTools) tool counts · \(missingStepModel) unnamed steps · \(partialUsage) partial totals
        Files: \(files) inspected · \(skipped) skipped · \(heldFiles) held
        Repeated IDs: \(repeatedInLedger) saved · \(repeatedInSources) in sources
        Not in ledger: \(unseenRows) distinct \(unit) · \(unseenSessions) unseen sessions
        Candidates: \(existingSessionAdds) in saved sessions · \(newSessionAdds) in \(newSessions) new sessions
        Existing records: \(toolFills) tool counts · \(usageFills) empty model and usage records (\(checkpointFills) checkpoints)
        Candidate evidence: \(tokens) tokens · \(tools) tool calls (not lifetime totals)
        Held: \(heldRows) unseen \(unit) (\(parentHolds) missing a parent) · \(conflicts) conflicting rows · \(extraCheckpoints) unmatched checkpoints
        """
    }
}

struct AuditKey: Hashable, Codable {
    var session: String
    var row: String
}

struct AuditObservation: Codable {
    var key: AuditKey
    var at: Date?
    var end: Date?
    var model: String?
    var usage = TokenUsage()
    var tools: Int?
    var valid = true
    var verifiedTools = false
    var checkpointCount = 0
    var steps: [ActivityModelStep]?
    var complete = false
}

struct NativeHistoryReview {
    var report: NativeHistoryAudit
    var proposals: [AuditObservation] = []
    var saved: [AuditKey: ActivityTurn] = [:]
    var sessions = Set<String>()
    var owners = [String: Int]()
    var sources = [String: Int]()
    var observations: [AuditObservation] = []
    var fileOwners = [String: Int]()
    var sourcesBySession = [String: NativeHistoryScanner.Source]()

    init(_ provider: NativeHistoryAudit.Provider, _ overview: ActivityOverview) {
        report = .init(provider: provider, asOf: overview.generatedAt, schema: "native-history-audit/1")
        for session in overview.sessions where session.provider.rawValue == provider.rawValue {
            report.sessions += 1
            sessions.insert(session.nativeID)
            let prefix = provider == .codex ? "codex:turn:" : session.id + ":claude-request:"
            for turn in session.turns {
                if provider == .claude && turn.id.hasSuffix(":pending-prompts") {
                    report.submissions += 1
                    continue
                }
                report.rows += 1
                if turn.model == nil { report.missingModel += 1 }
                if turn.usage.total == nil { report.missingTotal += 1 }
                if turn.toolCount == nil { report.missingTools += 1 }
                if turn.usageIsPartial == true { report.partialUsage += 1 }
                report.missingStepModel += turn.modelSteps?.filter { $0.model == nil }.count ?? 0
                let id = String(turn.id.dropFirst(prefix.count))
                guard !id.isEmpty, turn.id.hasPrefix(prefix) else { report.skipped += 1; continue }
                owners[id, default: 0] += 1
                saved[.init(session: session.nativeID, row: id)] = turn
            }
        }
    }

    mutating func include(session: String, rows: [AuditObservation], trusted: Bool) {
        report.files += 1
        if !trusted { report.heldFiles += 1 }
        fileOwners[session, default: 0] += 1
        for var row in rows {
            if !trusted { row.valid = false }
            sources[row.key.row, default: 0] += 1
            observations.append(row)
        }
    }

    mutating func reconcile() throws {
        report.repeatedInLedger = owners.values.filter { $0 > 1 }.count
        report.repeatedInSources = sources.values.filter { $0 > 1 }.count
        report.unseenSessions = Set(fileOwners.keys).subtracting(sessions).count
        report.unseenRows = sources.keys.filter { owners[$0] == nil }.count
        var addedSessions = Set<String>()
        let cutoff = report.asOf.addingTimeInterval(-900)
        // A child can only be admitted if its parent is already known or is
        // independently eligible in this same inventory. File order is arbitrary.
        let ordered = observations.filter { !$0.key.session.contains("/") } +
                      observations.filter { $0.key.session.contains("/") }
        for var row in ordered {
            let key = row.key
            let prior = saved[key]
            let owned = owners[key.row, default: 0]
            if let prior {
                report.extraCheckpoints += row.checkpointCount
                if (prior.model != nil && row.model != nil && prior.model != row.model) ||
                    (prior.toolCount != nil && row.tools != nil && prior.toolCount != row.tools) ||
                    (prior.usage.total != nil && row.usage.total != nil && prior.usage.total != row.usage.total) {
                    report.conflicts += 1
                    continue
                }
            }
            guard row.valid, fileOwners[key.session] == 1, sources[key.row] == 1,
                  let at = row.at, let end = row.end, end >= at, end <= cutoff,
                  report.skipped == 0 else { continue }
            if let prior {
                // Do not overwrite even a zero or convert a partial total to a full one.
                guard owned == 1, report.provider == .codex, prior.status == "completed",
                      let start = prior.startedAt, let stop = prior.completedAt,
                      floor(start.timeIntervalSince1970) == floor(at.timeIntervalSince1970),
                      floor(stop.timeIntervalSince1970) == floor(end.timeIntervalSince1970) else { continue }
                if prior.toolCount == nil, row.verifiedTools, (row.tools ?? 0) > 0 {
                    report.toolFills += 1
                } else { row.tools = nil }
                // Context labels remain context labels on the original steps.
                // A complete usage chain is independent of the tool item set.
                if prior.model == nil, prior.usage == TokenUsage(), prior.usageIsPartial != true,
                   prior.modelSteps == nil, row.complete, row.usage.total != nil, row.steps != nil {
                    report.usageFills += 1
                    report.checkpointFills += row.checkpointCount
                    report.extraCheckpoints -= row.checkpointCount
                } else {
                    guard row.tools != nil else { continue }
                    row.usage = TokenUsage()
                    row.model = nil
                    row.steps = nil
                }
            } else {
                guard owned == 0, row.complete, row.model != nil, row.usage.total != nil,
                      report.provider == .claude || row.verifiedTools else { continue }
                if let separator = key.session.firstIndex(of: "/") {
                    let parent = String(key.session[..<separator])
                    guard sessions.contains(parent) || addedSessions.contains(parent) else {
                        report.parentHolds += 1
                        continue
                    }
                }
                if sessions.contains(key.session) { report.existingSessionAdds += 1 }
                else { addedSessions.insert(key.session); report.newSessionAdds += 1 }
                if !row.verifiedTools { row.tools = nil }
            }
            let sum = report.tokens.addingReportingOverflow(row.usage.total ?? 0)
            guard !sum.overflow else { throw RecoveryFailure.invalid }
            report.tokens = sum.partialValue
            report.tools += row.tools ?? 0
            proposals.append(row)
        }
        report.newSessions = addedSessions.count
        report.heldRows = report.unseenRows - report.proposed
    }
}
