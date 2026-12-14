import Foundation

enum CodexHistoryEvidence {
    static func read(_ file: CodexRollout, session: String, index: CodexAuditIndex?,
                     saved: [AuditKey: ActivityTurn]) throws -> ([AuditObservation], Bool) {
        var ids = Set<String>()
        var cursor = CodexModelStepReader.AuditCursor()
        var tools = [String: [String: String]]()
        var ambiguous = Set<String>()
        var starts = Set<String>()
        var toolCount = 0
        try NativeHistoryScanner.lines(file) { line in
            // These record kinds have no lifecycle, usage or completed tools.
            // Do not decode the text of conversation and function responses.
            let prefix = line.prefix(120)
            if prefix.range(of: Data(#""type":"response_item","payload":"#.utf8)) != nil ||
                prefix.range(of: Data(#""type":"compacted","payload":"#.utf8)) != nil { return }
            guard let event = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let kind = event["type"] as? String else { throw RecoveryFailure.invalid }
            guard let payload = event["payload"] as? [String: Any] else { return }
            if kind == "session_meta", let id = payload["id"] as? String { ids.insert(id) }
            if kind == "event_msg", let type = payload["type"] as? String {
                let turn = payload["turn_id"] as? String
                if type == "task_started", let turn, !starts.insert(turn).inserted { ambiguous.insert(turn) }
                if type == "item_completed", let turn = turn ?? cursor.currentTurn,
                   let item = payload["item"] as? [String: Any], let raw = item["type"] as? String {
                    let name = raw.prefix(1).lowercased() + raw.dropFirst()
                    if CodexAuditIndex.toolTypes.contains(name) {
                        guard let id = item["id"] as? String, (1...512).contains(id.utf8.count),
                              turn == cursor.currentTurn else { ambiguous.insert(turn); return }
                        if let old = tools[turn]?[id], old != name { ambiguous.insert(turn) }
                        tools[turn, default: [:]][id] = name
                        toolCount += 1
                        guard toolCount <= 500_000 else { throw RecoveryFailure.invalid }
                    }
                }
            }
            if kind == "turn_context" { cursor.consume(event) }
            if kind == "event_msg" {
                switch payload["type"] as? String {
                case "task_started", "task_complete", "turn_aborted", "task_failed", "token_count": cursor.consume(event)
                default: break
                }
            }
        }
        let result = cursor.finish()
        var rows = [AuditObservation]()
        for (id, native) in result.turns {
            let key = AuditKey(session: session, row: id)
            let witness = index?.turns[key]
            let recorded = tools[id] ?? [:]
            var row = AuditObservation(key: key, at: native.startedAt, end: native.completedAt, model: native.model)
            row.tools = recorded.isEmpty ? nil : recorded.count
            row.verifiedTools = witness?.tools == recorded
            row.valid = !ambiguous.contains(id) && native.status == "completed" && starts.contains(id) &&
                index?.owners[id] == 1 && witness != nil &&
                witness?.start == native.startedAt.map { Int64($0.timeIntervalSince1970) } &&
                witness?.end == native.completedAt.map { Int64($0.timeIntervalSince1970) }

            if let previous = saved[key] {
                let known = Set((previous.modelSteps ?? []).map(\.id))
                row.checkpointCount = native.modelSteps.filter { !known.contains($0.id) }.count
            }
            if native.modelStepsComplete && !native.modelSteps.isEmpty &&
                native.modelSteps.allSatisfy({ $0.model == native.model && $0.usageIsPartial != true &&
                    (1...1_000_000_000).contains($0.usage.total ?? 0) }) {
                row.usage = CodexActivityParser.modelStepUsage(native.modelSteps)
                row.complete = true
                if saved[key]?.usage.total == nil { row.steps = native.modelSteps }
            }
            rows.append(row)
        }
        return (rows, ids == [session] && result.finished && !result.hitLimit)
    }
}
