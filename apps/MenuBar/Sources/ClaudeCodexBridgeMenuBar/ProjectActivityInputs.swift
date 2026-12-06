import BridgeCore
import Foundation

/// Project accounting uses a frozen session cohort, not the global refresh
/// counter. Keep the original observation dates on retained rows: its digest
/// must describe the data that was actually used, never a later poll.
struct ProjectActivityInputs {
    private(set) var sessions: [ActivitySession] = []
    private(set) var sources: [ActivitySourceHealth] = []
    private(set) var asOf = Date.distantPast
    private(set) var revision: UInt64 = 0

    mutating func accept(_ next: ActivityOverview) {
        guard revision == 0 || next.generatedAt < asOf ||
                !Self.sameSessions(sessions, next.sessions) || !Self.sameHealth(sources, next.sources) else { return }
        sessions = next.sessions
        sources = next.sources
        asOf = next.generatedAt
        revision &+= 1
    }

    private static func sameSessions(_ old: [ActivitySession], _ new: [ActivitySession]) -> Bool {
        guard old.count == new.count else { return false }
        if old == new { return true }  // Array storage identity is sufficient for timestamp-only replays.
        // A newer observation can change which of two conflicting receipts wins.
        // Never suppress changes to duplicate identities or backdated observations.
        guard Set(old.map(\.id)).count == old.count else { return false }
        return zip(old, new).allSatisfy { previous, incoming in
            guard incoming.observedAt >= previous.observedAt else { return false }
            // Canonical allocation uses the observation date for open turns
            // and native usage remainders. Don't normalize it away for work
            // records: even an unchanged token volume can change coverage
            // at a half-open reporting cutoff.
            if previous.observedAt != incoming.observedAt,
               !previous.turns.isEmpty || previous.goal != nil ||
                previous.nativeTrajectorySteps != nil || previous.antigravityCounters != nil { return false }
            var normalized = incoming
            normalized.observedAt = previous.observedAt
            return normalized == previous
        }
    }

    private static func sameHealth(_ old: [ActivitySourceHealth], _ new: [ActivitySourceHealth]) -> Bool {
        guard old.count == new.count else { return false }
        return zip(old, new).allSatisfy { previous, incoming in
            guard incoming.checkedAt >= previous.checkedAt else { return false }
            var normalized = incoming
            normalized.checkedAt = previous.checkedAt
            // A successful re-poll of an already healthy source isn't new
            // evidence. Preserve recoveries, missing success and all errors.
            // Bounded collectors commonly return 'partial' on every successful
            // scan. Only treat that as a heartbeat when both success dates are
            // the respective check dates; a newly recovered historical read is
            // still a change. Keep status/message comparisons below.
            let boundedHeartbeat = previous.status == "partial" &&
                previous.lastSuccessAt == previous.checkedAt && incoming.lastSuccessAt == incoming.checkedAt
            if previous.status == "ready" || boundedHeartbeat, let prior = previous.lastSuccessAt,
               let next = incoming.lastSuccessAt, next >= prior {
                normalized.lastSuccessAt = prior
            }
            return normalized == previous
        }
    }
}
