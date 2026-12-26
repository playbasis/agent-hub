import Foundation

/// What a single provider record line yielded.
public struct LiveMomentParse: Equatable, Sendable {
    public var moments: [LiveMoment] = []
    /// Changes to the agent's declared plan carried by this record.
    public var planUpdates: [PlanUpdate] = []
    /// The provider's own goal record, where it writes one.
    public var goal: DeclaredGoal?
    /// The line looked relevant but could not be read (too large, or not JSON).
    /// The tail turns this into a visible gap instead of silently dropping it.
    public var unreadable = false
}

/// What a provider's goal record says: the status it reports, and the usage it
/// reports. Never summed or re-derived here.
public struct DeclaredGoal: Equatable, Sendable {
    public var status: String
    public var tokensUsed: Int?
    public var timeUsedSeconds: Int?
    public var at: Date
}

/// Shared, content-free helpers for turning a provider record into a moment.
enum LiveMomentSupport {
    static let maximumLineBytes = 1_024 * 1_024

    private static let sensitiveNames = [".env", ".ssh", ".aws", ".gnupg", "credentials", "credentials.json", "auth.json", "id_rsa", "id_ed25519"]

    /// The last path component only, and nil for anything credential-like.
    static func fileName(_ raw: Any?) -> String? {
        guard let text = raw as? String, text.count <= 2_048, !text.contains("://"),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let name = (text as NSString).lastPathComponent
        guard !name.isEmpty, name != "/" else { return nil }
        let lower = name.lowercased()
        if sensitiveNames.contains(lower) || lower.hasPrefix(".env.") { return nil }
        if text.split(separator: "/").contains(where: { sensitiveNames.contains($0.lowercased()) }) { return nil }
        return String(TraceRedactor.redact(name, maximumCharacters: 120))
    }

    static func identifier(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 512 else { return nil }
        return text
    }

    static func claudeRequestIdentifier(_ value: Any?) -> String? {
        guard let text = identifier(value)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static func contains(_ line: Data, anyOf markers: [Data]) -> Bool {
        markers.contains { line.range(of: $0) != nil }
    }

    static func decode(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }
}

/// Reads one Codex rollout line at a time. Stateless: every item record is
/// self-contained, with its own start and end time. Codex persists an item only
/// when it completes, so a command that is still running leaves no moment.
public struct CodexMomentParser: Sendable {
    public let sessionID: String

    public init(sessionID: String) { self.sessionID = sessionID }

    private static let markers = ["\"item_completed\"", "\"task_started\"", "\"task_complete\"", "\"task_failed\"", "\"turn_aborted\"",
                                  "\"update_plan\"", "\"thread_goal_updated\""].map { Data($0.utf8) }

    public func parse(line: Data) -> LiveMomentParse {
        guard LiveMomentSupport.contains(line, anyOf: Self.markers) else { return LiveMomentParse() }
        guard line.count <= LiveMomentSupport.maximumLineBytes, let root = LiveMomentSupport.decode(line) else {
            return LiveMomentParse(unreadable: true)
        }
        let stamp = CodexActivityParser.date(root["timestamp"])
        if root["type"] as? String == "response_item", let payload = root["payload"] as? [String: Any],
           payload["type"] as? String == "function_call", payload["name"] as? String == "update_plan" {
            return planCall(payload, stamp: stamp)
        }
        guard root["type"] as? String == "event_msg", let payload = root["payload"] as? [String: Any],
              let event = payload["type"] as? String else { return LiveMomentParse() }
        switch event {
        case "thread_goal_updated":
            guard let goal = payload["goal"] as? [String: Any], let status = CodexActivityParser.string(goal["status"]), let at = stamp else { return LiveMomentParse() }
            return LiveMomentParse(goal: DeclaredGoal(status: status.lowercased(), tokensUsed: CodexActivityParser.integer(goal["tokensUsed"]),
                                                      timeUsedSeconds: CodexActivityParser.integer(goal["timeUsedSeconds"]), at: at))
        case "item_completed": return LiveMomentParse(moments: item(payload, stamp: stamp).map { [$0] } ?? [])
        case "task_started":
            guard let turn = LiveMomentSupport.identifier(payload["turn_id"]),
                  let at = CodexActivityParser.date(payload["started_at"]) ?? stamp else { return LiveMomentParse() }
            return LiveMomentParse(moments: [LiveMoment(id: "codex:\(turn):start", provider: .codex, sessionID: sessionID, turnID: turn,
                kind: .turnStarted, startedAt: at, outcome: .succeeded)])
        case "task_complete", "task_failed", "turn_aborted":
            guard let turn = LiveMomentSupport.identifier(payload["turn_id"]),
                  let at = CodexActivityParser.date(payload["completed_at"]) ?? stamp else { return LiveMomentParse() }
            let outcome: LiveMoment.Outcome
            switch event {
            case "task_failed": outcome = .failed
            case "turn_aborted": outcome = .interrupted
            default: outcome = Self.hasError(payload["error"]) ? .failed : .succeeded
            }
            return LiveMomentParse(moments: [LiveMoment(id: "codex:\(turn):finish", provider: .codex, sessionID: sessionID, turnID: turn,
                kind: .turnFinished, startedAt: at, endedAt: at, outcome: outcome)])
        default: return LiveMomentParse()
        }
    }

    /// `update_plan` carries the whole list each time: `{plan: [{step, status}]}`.
    private func planCall(_ payload: [String: Any], stamp: Date?) -> LiveMomentParse {
        guard let stamp, let raw = payload["arguments"] as? String, let data = raw.data(using: .utf8),
              let arguments = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let listed = arguments["plan"] as? [[String: Any]] else { return LiveMomentParse() }
        let steps = listed.compactMap { entry -> PlanUpdate.Step? in
            guard let title = entry["step"] as? String, let status = DeclaredPlan.status(entry["status"] as? String) else { return nil }
            return PlanUpdate.Step(title: title, status: status)
        }
        guard !steps.isEmpty else { return LiveMomentParse() }
        let callID = LiveMomentSupport.identifier(payload["call_id"]) ?? LiveMomentSupport.identifier(payload["id"]) ?? "\(Int(stamp.timeIntervalSince1970 * 1_000))"
        let moment = LiveMoment(id: "codex:plan:\(callID)", provider: .codex, sessionID: sessionID, kind: .plan,
                                startedAt: stamp, endedAt: stamp, outcome: .succeeded, toolName: "update_plan")
        return LiveMomentParse(moments: [moment], planUpdates: [.replace(at: stamp, steps: steps)])
    }

    private static func hasError(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull: return false
        case let text as String: return !text.isEmpty
        case let object as [String: Any]: return !object.isEmpty
        default: return true
        }
    }

    private func item(_ payload: [String: Any], stamp: Date?) -> LiveMoment? {
        guard let raw = payload["item"] as? [String: Any], let itemID = LiveMomentSupport.identifier(raw["id"]),
              let rawType = CodexActivityParser.string(raw["type"]) else { return nil }
        let type = rawType.prefix(1).lowercased() + rawType.dropFirst()
        let turn = LiveMomentSupport.identifier(payload["turn_id"])
        let end = CodexActivityParser.number(payload["completed_at_ms"]).map { Date(timeIntervalSince1970: $0 / 1_000) } ?? stamp
        let started = CodexActivityParser.number(payload["started_at_ms"]).map { Date(timeIntervalSince1970: $0 / 1_000) } ?? end
        guard let started, let end else { return nil }
        let endedAt = max(started, end)
        var moment = LiveMoment(id: "codex:\(turn ?? "-"):\(itemID)", provider: .codex, sessionID: sessionID, turnID: turn,
                                kind: .tool, startedAt: started, endedAt: endedAt, outcome: Self.outcome(raw), nativeItemID: itemID)
        switch type {
        case "commandExecution":
            // Examined only to infer a category, then dropped.
            // An argument list is passed as it came, so `zsh -lc "swift test"` is read as the test run.
            moment.category = CodexActivityParser.category(["type": type, "command": raw["command"] ?? ""])
            moment.toolName = "command"
        case "fileChange":
            moment.kind = .fileChange
            moment.category = "implementation"
            moment.artifact = (raw["changes"] as? [[String: Any]] ?? []).lazy.compactMap { LiveMomentSupport.fileName($0["path"]) }.first
        case "mcpToolCall", "dynamicToolCall":
            moment.category = "other tools"
            moment.toolName = type == "mcpToolCall" ? "mcp" : "tool"
        case "webSearch":
            moment.category = "research"
        case "imageView", "imageGeneration":
            moment.category = "other tools"
        case "enteredReviewMode":
            moment.category = "review"
        case "collabAgentToolCall":
            // Only spawning, messaging or resuming an agent hands it work. Every
            // one of these records seen in real sessions is a `wait` (the lead
            // waiting on a helper), and waiting is not a hand-off. Anything
            // else, including a tool this build doesn't know, is a plain call.
            let tool = (CodexActivityParser.string(raw["tool"]) ?? "").lowercased().replacingOccurrences(of: "_", with: "")
            moment.kind = ["spawn", "send", "resume"].contains(where: tool.contains) ? .handoff : .tool
            moment.category = "coordination"
            moment.toolName = tool.isEmpty ? nil : String(tool.prefix(40))
            moment.relatedSessionIDs = Self.threadIDs(raw).map { "codex:\($0)" }
        case "subAgentActivity":
            // Codex writes one of these for every step of a helper's life:
            // started, interacted, completed, interrupted. Only "started" is a
            // start; calling the rest one would repeat it dozens of times.
            moment.category = "coordination"
            moment.relatedSessionIDs = LiveMomentSupport.identifier(raw["agent_thread_id"]).map { ["codex:\($0)"] } ?? []
            switch CodexActivityParser.string(raw["kind"])?.lowercased() {
            case "started", "spawned":
                moment.kind = .helperJoined
            case "completed":
                moment.kind = .helperUpdate; moment.toolName = "completed"; moment.outcome = .succeeded
            case "interrupted":
                moment.kind = .helperUpdate; moment.toolName = "interrupted"; moment.outcome = .interrupted
            case "interacted":
                moment.kind = .helperUpdate; moment.toolName = "interacted"; moment.outcome = .unknown
            default:
                moment.kind = .helperUpdate; moment.toolName = nil; moment.outcome = .unknown
            }
        case "reasoning":
            // The existence and timing of a reasoning step, never its content.
            moment.kind = .modelStep
            moment.outcome = .succeeded
        case "agentMessage":
            moment.kind = .reply
            moment.outcome = .succeeded
        case "userMessage":
            moment.kind = .request
            moment.outcome = .succeeded
        case "plan":
            moment.kind = .plan
            moment.outcome = .succeeded
        case "contextCompaction":
            moment.kind = .compaction
            moment.outcome = .succeeded
        default:
            return nil
        }
        return moment
    }

    private static func threadIDs(_ raw: [String: Any]) -> [String] {
        var ids = (raw["receiver_thread_ids"] as? [Any] ?? []).compactMap { LiveMomentSupport.identifier($0) }
        if let one = LiveMomentSupport.identifier(raw["receiver_thread_id"]) { ids.append(one) }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.prefix(8).map { $0 }
    }

    private static func outcome(_ raw: [String: Any]) -> LiveMoment.Outcome {
        let status = CodexActivityParser.string(raw["status"])?.lowercased()
        let exit = (raw["exit_code"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.intValue }
        switch status {
        case "failed", "error", "errored": return .failed
        case "declined", "denied", "rejected": return .denied
        case "interrupted", "cancelled", "canceled", "aborted": return .interrupted
        case "inprogress", "in_progress", "running": return .open
        case "completed", "success", "succeeded":
            if let exit, exit != 0 { return .failed }
            return .succeeded
        default:
            if let exit { return exit == 0 ? .succeeded : .failed }
            return .unknown
        }
    }
}

/// Reads one Claude transcript line at a time. Claude writes a tool request
/// before the tool runs and its result in a later record, so this parser keeps
/// a small bounded table of open requests and closes them in place.
public struct ClaudeMomentParser: Sendable {
    public let sessionID: String
    public private(set) var openCalls: [String: LiveMoment] = [:]
    private var openOrder: [String] = []
    /// Task creations waiting for the result that names their ID.
    private var pendingCreates: [String: String] = [:]
    private var pendingCreateOrder: [String] = []
    private var queuedUpdates: [PlanUpdate] = []
    private static let maximumOpen = 256
    private static let markers = ["\"assistant\"", "\"tool_result\"", "\"compact_boundary\"", "\"user\""].map { Data($0.utf8) }

    public init(sessionID: String) { self.sessionID = sessionID }

    public mutating func parse(line: Data) -> LiveMomentParse {
        guard LiveMomentSupport.contains(line, anyOf: Self.markers) else { return LiveMomentParse() }
        guard line.count <= LiveMomentSupport.maximumLineBytes, let root = LiveMomentSupport.decode(line) else {
            return LiveMomentParse(unreadable: true)
        }
        guard let stamp = CodexActivityParser.date(root["timestamp"]) else { return LiveMomentParse() }
        let message = root["message"] as? [String: Any] ?? [:]
        switch root["type"] as? String {
        case "assistant":
            let moments = assistant(root, message: message, stamp: stamp)
            defer { queuedUpdates = [] }
            return LiveMomentParse(moments: moments, planUpdates: queuedUpdates)
        case "user":
            let moments = user(root, message: message, stamp: stamp)
            defer { queuedUpdates = [] }
            return LiveMomentParse(moments: moments, planUpdates: queuedUpdates)
        case "system":
            guard root["subtype"] as? String == "compact_boundary", let uuid = LiveMomentSupport.identifier(root["uuid"]) else { return LiveMomentParse() }
            return LiveMomentParse(moments: [LiveMoment(id: "claude:compaction:\(uuid)", provider: .claude, sessionID: sessionID,
                kind: .compaction, startedAt: stamp, endedAt: stamp, outcome: .succeeded)])
        default: return LiveMomentParse()
        }
    }

    private mutating func assistant(_ root: [String: Any], message: [String: Any], stamp: Date) -> [LiveMoment] {
        var output: [LiveMoment] = []
        let uuid = LiveMomentSupport.identifier(root["uuid"])
        // Match the saved collector's identity precedence so live moments
        // resolve to the same request even across provider schema variants.
        let request = LiveMomentSupport.claudeRequestIdentifier(root["requestId"])
            ?? LiveMomentSupport.claudeRequestIdentifier(root["request_id"])
            ?? LiveMomentSupport.claudeRequestIdentifier(message["id"])
            ?? LiveMomentSupport.claudeRequestIdentifier(root["uuid"])
        if let uuid {
            output.append(LiveMoment(id: "claude:step:\(uuid)", provider: .claude, sessionID: sessionID, turnID: request,
                kind: .modelStep, startedAt: stamp, endedAt: stamp, outcome: .succeeded))
        }
        for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
            guard let toolID = LiveMomentSupport.identifier(block["id"]), let name = CodexActivityParser.string(block["name"]) else { continue }
            let lower = name.lowercased()
            let input = block["input"] as? [String: Any]
            if let planned = planTool(lower, name: name, toolID: toolID, input: input, stamp: stamp, request: request) {
                output.append(planned)
                continue
            }
            var moment = LiveMoment(id: "claude:tool:\(toolID)", provider: .claude, sessionID: sessionID, turnID: request,
                                    kind: .tool, category: ClaudeActivityParser.category(name, input: input), startedAt: stamp, outcome: .open,
                                    toolName: String(name.prefix(80)), nativeItemID: toolID)
            if lower == "askuserquestion" {
                moment.kind = .question; moment.category = nil
            } else if ["task", "agent"].contains(lower) {
                moment.kind = .handoff
            } else if ["write", "edit", "multiedit", "notebookedit"].contains(lower) {
                moment.kind = .fileChange
                moment.artifact = LiveMomentSupport.fileName(input?["file_path"]) ?? LiveMomentSupport.fileName(input?["notebook_path"])
            }
            if let forgotten = remember(toolID, moment) { output.append(forgotten) }
            output.append(moment)
        }
        if let reason = message["stop_reason"] as? String, reason == "end_turn", let uuid {
            output.append(LiveMoment(id: "claude:reply:\(uuid)", provider: .claude, sessionID: sessionID, turnID: request,
                kind: .reply, startedAt: stamp, endedAt: stamp, outcome: .succeeded))
        }
        return output
    }

    /// Claude's task and plan tools. They declare a route rather than do work, so
    /// they become a tick and a plan update, never an open call.
    private mutating func planTool(_ lower: String, name: String, toolID: String, input: [String: Any]?, stamp: Date, request: String?) -> LiveMoment? {
        switch lower {
        case "taskcreate":
            if let tasks = input?["tasks"] as? [[String: Any]] {
                for (index, task) in tasks.enumerated() {
                    if let title = (task["subject"] as? String) ?? (task["name"] as? String) {
                        queuedUpdates.append(.create(at: stamp, key: "new:\(toolID):\(index)", title: title))
                    }
                }
            } else if let title = input?["subject"] as? String {
                let key = "new:\(toolID)"
                queuedUpdates.append(.create(at: stamp, key: key, title: title))
                pendingCreates[toolID] = key
                pendingCreateOrder.append(toolID)
                if pendingCreateOrder.count > 64, let oldest = pendingCreateOrder.first {
                    pendingCreateOrder.removeFirst(); pendingCreates.removeValue(forKey: oldest)
                }
            }
        case "taskupdate":
            guard let id = Self.taskID(input?["taskId"]) else { break }
            let word = (input?["status"] as? String)?.lowercased()
            queuedUpdates.append(.status(at: stamp, taskID: id, status: DeclaredPlan.status(word), removed: word == "deleted"))
        case "mcp__ccd_turn__update_plan":
            let items = (input?["items"] as? [[String: Any]] ?? []).compactMap { item -> PlanUpdate.Step? in
                guard let title = item["content"] as? String, let status = DeclaredPlan.status(item["status"] as? String) else { return nil }
                return PlanUpdate.Step(title: title, status: status)
            }
            if !items.isEmpty { queuedUpdates.append(.replace(at: stamp, steps: items)) }
        case "exitplanmode": break
        default: return nil
        }
        return LiveMoment(id: "claude:plan:\(toolID)", provider: .claude, sessionID: sessionID, turnID: request, kind: .plan,
                          startedAt: stamp, endedAt: stamp, outcome: .succeeded, toolName: String(name.prefix(80)))
    }

    static func taskID(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty, text.utf8.count <= 128 { return text }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.stringValue }
        return nil
    }

    private mutating func user(_ root: [String: Any], message: [String: Any], stamp: Date) -> [LiveMoment] {
        var output: [LiveMoment] = []
        for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_result" {
            if let toolID = LiveMomentSupport.identifier(block["tool_use_id"]), let key = pendingCreates.removeValue(forKey: toolID) {
                pendingCreateOrder.removeAll { $0 == toolID }
                let created = (root["toolUseResult"] as? [String: Any])?["task"] as? [String: Any]
                if let id = Self.taskID(created?["id"]) { queuedUpdates.append(.bind(key: key, taskID: id)) }
                continue
            }
            guard let toolID = LiveMomentSupport.identifier(block["tool_use_id"]),
                  var moment = openCalls.removeValue(forKey: toolID) else { continue }
            openOrder.removeAll { $0 == toolID }
            moment.endedAt = max(stamp, moment.startedAt)
            moment.outcome = Self.outcome(root, block: block)
            output.append(moment)
        }
        if output.isEmpty, ClaudeActivityParser.isPrompt(root: root, message: message),
           let uuid = LiveMomentSupport.identifier(root["uuid"]) {
            output.append(LiveMoment(id: "claude:request:\(uuid)", provider: .claude, sessionID: sessionID,
                kind: .request, startedAt: stamp, endedAt: stamp, outcome: .succeeded))
        }
        return output
    }

    private mutating func remember(_ toolID: String, _ moment: LiveMoment) -> LiveMoment? {
        if openCalls[toolID] == nil { openOrder.append(toolID) }
        openCalls[toolID] = moment
        if openOrder.count > Self.maximumOpen, let oldest = openOrder.first {
            openOrder.removeFirst()
            if var forgotten = openCalls.removeValue(forKey: oldest) {
                // The matching result can no longer be correlated. Replace
                // the open entry with an explicitly unknown outcome rather
                // than leaving it open indefinitely or inventing an end time.
                forgotten.outcome = .unknown
                return forgotten
            }
        }
        return nil
    }

    private static func outcome(_ root: [String: Any], block: [String: Any]) -> LiveMoment.Outcome {
        let result = root["toolUseResult"] as? [String: Any]
        if let kind = root["toolDenialKind"], !(kind is NSNull) { return .denied }
        if let decision = (root["permissionDecision"] as? String)?.lowercased(), decision.contains("deny") || decision.contains("reject") { return .denied }
        if result?["interrupted"] as? Bool == true { return .interrupted }
        if block["is_error"] as? Bool == true { return .failed }
        return .succeeded
    }
}
