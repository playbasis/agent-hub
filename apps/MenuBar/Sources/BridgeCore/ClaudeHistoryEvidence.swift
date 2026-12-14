import Foundation

enum ClaudeHistoryEvidence {
    struct Snapshot {
        var row: AuditObservation
        var message: String?
        var calls: [String: String] = [:]
        var content = false
    }

    static func read(_ file: CodexRollout, session: String) throws -> ([AuditObservation], Bool) {
        var valid = true
        let parent = String(session.split(separator: "/")[0])
        var requests = [String: Snapshot]()
        var count = 0
        try NativeHistoryScanner.lines(file) { line in
            guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw RecoveryFailure.invalid }
            let sid = (obj["sessionId"] ?? obj["session_id"]) as? String
            if let sid, sid != parent { valid = false }
            if let pid = (obj["parentSessionId"] ?? obj["parent_session_id"]) as? String, pid != parent { valid = false }
            guard let message = obj["message"] as? [String: Any],
                  obj["type"] as? String == "assistant" || message["role"] as? String == "assistant" else { return }
            let model = (message["model"] ?? obj["model"]) as? String
            guard model != "<synthetic>", model != "synthetic" else { return }
            guard let id = (obj["requestId"] ?? obj["request_id"]) as? String,
                  (1...256).contains(id.utf8.count) else { valid = false; return }
            var snap = requests.removeValue(forKey: id) ?? Snapshot(row: .init(key: .init(session: session, row: id)))
            let messageID = message["id"] as? String
            if sid != parent || messageID?.isEmpty != false || (snap.message != nil && snap.message != messageID) ||
                model?.isEmpty != false || (snap.row.model != nil && snap.row.model != model) {
                snap.row.valid = false
            }
            if let agent = obj["agentId"] as? String, session != parent + "/agent-" + agent { snap.row.valid = false }
            snap.message = messageID
            snap.row.model = model
            if let date = CodexActivityParser.date(obj["timestamp"]) {
                snap.row.at = min(snap.row.at ?? date, date)
                if let last = snap.row.end, date < last { snap.row.valid = false }
                snap.row.end = date
            } else { snap.row.valid = false }
            if let usage = (message["usage"] ?? obj["usage"]) as? [String: Any] {
                let current = ClaudeActivityParser.mergeUsage(usage, previous: TokenUsage())
                let prior = snap.row.usage
                if prior.total != nil && (prior.input != current.input || prior.cachedInput != current.cachedInput ||
                    prior.cacheWriteInput != current.cacheWriteInput || (prior.output ?? 0) > (current.output ?? 0) ||
                    (prior.total ?? 0) > (current.total ?? 0)) { snap.row.valid = false }
                snap.row.usage = current
            }

            if let blocks = message["content"] as? [[String: Any]] {
                snap.content = true
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard let key = block["id"] as? String, !key.isEmpty,
                          let name = block["name"] as? String, !name.isEmpty,
                          snap.calls[key] == nil || snap.calls[key] == name else { snap.row.valid = false; continue }
                    snap.calls[key] = name
                    count += 1
                }
            }
            requests[id] = snap
            guard requests.count <= 100_000, count <= 500_000 else { throw RecoveryFailure.invalid }
        }
        return (requests.values.map { snap in
            var row = snap.row
            row.complete = (1...1_000_000_000).contains(row.usage.total ?? 0)
            row.verifiedTools = snap.content
            row.tools = snap.content ? snap.calls.count : nil
            return row
        }, valid)
    }
}
