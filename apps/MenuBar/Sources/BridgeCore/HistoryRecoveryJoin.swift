import Foundation

extension AntigravityRecovery {
    static func fingerprint(_ session: ActivitySession) throws -> String {
        var copy = session
        // Index polling advances these without changing a single observation.
        copy.observedAt = .distantPast
        copy.warnings = []
        copy.runtimeState = ""
        copy.turns.sort { $0.id < $1.id }
        return TraceCrypto.digest(try BridgeJSON.compactEncoder.encode(copy))
    }

    static func blank(_ session: ActivitySession) -> ActivitySession {
        var value = session
        value.turns = []
        value.antigravityCounters = nil
        value.antigravityDiagnostics = nil
        value.antigravityFirstTranscriptStep = nil
        value.antigravityLastTranscriptStep = nil
        return value
    }

    static func coordinate(_ id: String) -> Int? {
        let pieces = id.split(separator: ":")
        return pieces.count == 5 ? Int(pieces[3]) : nil
    }

    // A complete turn can be repeated in two files. Refuse any conflicting
    // use of the same native coordinate, including a re-dated response.
    static func join(_ saved: ActivitySession, _ incoming: ActivitySession,
                     continuation: Bool = false) throws -> ActivitySession {
        guard saved.id == incoming.id, saved.nativeID == incoming.nativeID,
              saved.provider == .antigravity, incoming.provider == .antigravity,
              saved.id == "antigravity:" + saved.nativeID, !saved.isChild, !incoming.isChild
        else { throw RecoveryFailure.conflict }
        guard !saved.turns.isEmpty else { return incoming }
        var result = saved
        var turnIDs = Set<String>(), steps = Set<Int>()
        var turns: [String: ActivityTurn] = [:]
        for turn in saved.turns {
            guard turnIDs.insert(turn.id).inserted else { throw RecoveryFailure.conflict }
            turns[turn.id] = turn
            for step in turn.modelSteps ?? [] {
                guard let key = coordinate(step.id), steps.insert(key).inserted else { throw RecoveryFailure.conflict }
            }
        }
        var added = false
        for turn in incoming.turns {
            var append = turn.modelSteps ?? []
            if let old = turns[turn.id] {
                if old == turn { continue }
                // Only normal collection may extend the final open turn.
                let prior = old.modelSteps ?? []
                guard continuation, append.count > prior.count,
                      Array(append.prefix(prior.count)) == prior, old.startedAt == turn.startedAt,
                      old.promptCount == turn.promptCount else { throw RecoveryFailure.conflict }
                append.removeFirst(prior.count)
            } else {
                guard let index = coordinate(turn.id),
                      !turns.values.contains(where: { coordinate($0.id) == index }) else { throw RecoveryFailure.conflict }
            }
            for step in append {
                guard let key = coordinate(step.id), steps.insert(key).inserted else { throw RecoveryFailure.conflict }
            }
            added = true
            turns[turn.id] = turn
        }
        guard added else { return saved }
        guard let start = incoming.antigravityFirstTranscriptStep, let end = incoming.antigravityLastTranscriptStep,
              let oldStart = saved.antigravityFirstTranscriptStep, let oldEnd = saved.antigravityLastTranscriptStep
        else { throw RecoveryFailure.conflict }
        let prefix = end < oldStart
        let suffix = start > oldEnd
        let priorDates = saved.turns.compactMap(\.startedAt) + saved.turns.flatMap { ($0.modelSteps ?? []).compactMap(\.timestamp) }
        let dates = incoming.turns.compactMap(\.startedAt) + incoming.turns.flatMap { ($0.modelSteps ?? []).compactMap(\.timestamp) }
        if prefix {
            guard (dates.max() ?? .distantFuture) <= (priorDates.min() ?? .distantPast) else { throw RecoveryFailure.conflict }
        } else if suffix {
            guard (dates.min() ?? .distantPast) >= (priorDates.max() ?? .distantFuture) else { throw RecoveryFailure.conflict }
        } else {
            // A growing native tail may repeat the same earlier observations.
            guard end > oldEnd, incoming.turns.filter({ !turnIDs.contains($0.id) }).allSatisfy({
                (coordinate($0.id) ?? -1) > oldEnd
            }) else { throw RecoveryFailure.conflict }
        }
        result.turns = turns.values.sorted { ($0.startedAt ?? .distantPast, $0.id) < ($1.startedAt ?? .distantPast, $1.id) }
        result.createdAt = min(saved.createdAt, incoming.createdAt)
        result.updatedAt = max(saved.updatedAt, incoming.updatedAt)
        result.antigravityFirstTranscriptStep = min(start, oldStart)
        result.antigravityLastTranscriptStep = max(end, oldEnd)
        let allSteps = result.turns.flatMap { $0.modelSteps ?? [] }
        result.models = Set(allSteps.compactMap(\.model)).sorted()
        result.efforts = Set(allSteps.compactMap(\.effort)).sorted()
        func total(_ key: KeyPath<AntigravityCounters, Int?>) -> Int? {
            var sum = 0
            for step in allSteps {
                guard let v = step.antigravityCounters?[keyPath:key], v >= 0, v <= Int.max - sum else { return nil }
                sum += v
            }
            return allSteps.isEmpty ? nil : sum
        }
        result.antigravityCounters = allSteps.isEmpty ? nil : .init(reportedInput: total(\.reportedInput),
            reportedOutput: total(\.reportedOutput), reportedCacheRead: total(\.reportedCacheRead))
        if prefix || suffix {
            let ordered = prefix ? [incoming, saved] : [saved, incoming]
            result.antigravityDiagnostics = combine(ordered.compactMap(\.antigravityDiagnostics))
        } else if let newer = incoming.antigravityDiagnostics {
            if let prior = saved.antigravityDiagnostics {
                guard prior.errorRows == prior.recent.count, newer.errorRows == newer.recent.count else { throw RecoveryFailure.conflict }
                let extra = newer.recent.filter { !prior.recent.contains($0) }
                var delta = AntigravityTranscriptDiagnostics()
                delta.recent = extra; delta.errorRows = extra.count; delta.capacityErrorRows = extra.filter { $0.kind == .capacity }.count
                result.antigravityDiagnostics = combine([prior, delta])
            } else { result.antigravityDiagnostics = newer }
        }
        return result
    }
}
