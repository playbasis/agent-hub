import XCTest
@testable import BridgeCore

/// Writes invented provider session files for the working demo sessions, so
/// the live lanes can be rendered in the sandboxed screenshot harness without
/// real history. Opt-in:
///   BRIDGE_TRACE_FIXTURE_OUT=/absolute/dir BRIDGE_DEMO_NOW=<epoch> \
///   BRIDGE_TRACE_SCENARIO=active|quiet|finished swift test --filter LiveTraceFixtureTests
final class LiveTraceFixtureTests: XCTestCase {
    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) + Data([10]) }

    // Codex: a finished item with its own start and end.
    private func command(_ id: String, _ argv: [String], at end: Date, took: Double, exit: Int = 0, now: Date) -> Data {
        item(["type": "CommandExecution", "id": id, "command": argv, "status": exit == 0 ? "completed" : "failed", "exit_code": exit], at: end, took: took)
    }
    private func item(_ body: [String: Any], at end: Date, took: Double) -> Data {
        json(["type": "event_msg", "timestamp": iso(end), "payload": ["type": "item_completed", "turn_id": "turn-live", "item": body,
            "started_at_ms": Int((end.timeIntervalSince1970 - took) * 1_000), "completed_at_ms": Int(end.timeIntervalSince1970 * 1_000)]])
    }

    // Claude: a tool request, and later its result.
    private func use(_ id: String, _ name: String, at: Date, input: [String: Any] = [:]) -> Data {
        json(["type": "assistant", "uuid": "a-\(id)", "requestId": "req-live", "timestamp": iso(at),
              "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
    }
    private func result(_ id: String, at: Date, error: Bool = false) -> Data {
        json(["type": "user", "uuid": "u-\(id)", "timestamp": iso(at),
              "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": error, "content": "invented"]]]])
    }

    func testWriteTraceFixture() throws {
        guard let path = ProcessInfo.processInfo.environment["BRIDGE_TRACE_FIXTURE_OUT"], path.hasPrefix("/") else {
            throw XCTSkip("Opt-in: set BRIDGE_TRACE_FIXTURE_OUT to an absolute directory for the invented session files")
        }
        let environment = ProcessInfo.processInfo.environment
        let now = environment["BRIDGE_DEMO_NOW"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? Date()
        // "finished": like quiet, but the lead ended its turn with a reply.
        let finished = environment["BRIDGE_TRACE_SCENARIO"] == "finished"
        let quiet = environment["BRIDGE_TRACE_SCENARIO"] == "quiet" || finished
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var overview = DemoActivity.overview(now: now)
        let active = overview.sessions.filter { $0.runtimeState == "active" }
        let codexLead = try XCTUnwrap(active.first { $0.provider == .codex })
        let claudeLead = try XCTUnwrap(active.first { $0.provider == .claude })
        // Everything is placed relative to "now"; the quiet scenario shifts the
        // whole story back so the files have been silent for a while.
        let shift: Double = quiet ? 6 * 60 : 0
        func at(_ secondsAgo: Double) -> Date { now.addingTimeInterval(-(secondsAgo + shift)) }

        // The plain demo data can have its "running" sessions already finished.
        // For these renders each active session has an open turn whose newest
        // model steps match the story told by the files below.
        let activeIDs = Set(active.map(\.id))
        var helperCount = 0
        for index in overview.sessions.indices {
            let candidate = overview.sessions[index]
            let isLead = candidate.runtimeState == "active"
            let isHelper = !isLead && candidate.provider == .codex && candidate.parentSessionID.map(activeIDs.contains) == true && helperCount < 2
            guard isLead || isHelper else { continue }
            if isHelper { helperCount += 1 }
            var session = overview.sessions[index]
            guard var turn = session.turns.last, let template = turn.modelSteps?.last else { continue }
            turn.completedAt = nil; turn.durationSeconds = nil; turn.status = "inProgress"
            turn.modelSteps = (0..<6).map { offset in
                var step = template
                step.id = "\(turn.id)-live-\(offset)"
                step.timestamp = at(Double(130 - offset * 24))
                return step
            }
            session.turns[session.turns.count - 1] = turn
            if var goal = session.goal {
                // A budget the active goal is spending through at a steady rate.
                goal.tokenBudget = Int(Double(goal.tokensUsed ?? 3_000_000) * 1.5)
                session.goal = goal
            }
            session.updatedAt = at(8)
            overview.sessions[index] = session
        }
        try BridgeJSON.compactEncoder.encode(overview).write(to: directory.appendingPathComponent("overview.json"), options: .atomic)

        // Events are collected as (seconds ago, record) and written oldest first,
        // because a plan is built by applying its records in file order.
        var codexEvents: [(Double, Data)] = []
        func codexAdd(_ secondsAgo: Double, _ data: Data) { codexEvents.append((secondsAgo, data)) }
        func plan(_ steps: [(String, String)], ago: Double, id: String) -> Data {
            let args = (try? JSONSerialization.data(withJSONObject: ["plan": steps.map { ["step": $0.0, "status": $0.1] }])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return json(["type": "response_item", "timestamp": iso(at(ago)), "payload": ["type": "function_call", "name": "update_plan", "call_id": id, "arguments": args]])
        }
        let steps = ["Read the refund code", "Add the audit table", "Wire it into the refund flow", "Write the tests", "Run the full suite"]
        func state(_ done: Int, total: Int = 5, extra: [String] = []) -> [(String, String)] {
            let names = steps + extra
            return names.enumerated().map { index, name in (name, index < done ? "completed" : index == done ? "in_progress" : "pending") }
        }
        codexAdd(590, plan(state(0), ago: 590, id: "pl0"))
        codexAdd(450, plan(state(1), ago: 450, id: "pl1"))
        codexAdd(300, plan(state(2), ago: 300, id: "pl2"))
        codexAdd(240, plan(state(2, extra: ["Update the API docs", "Verify with the report"]), ago: 240, id: "pl3"))
        codexAdd(120, plan(state(3, extra: ["Update the API docs", "Verify with the report"]), ago: 120, id: "pl4"))

        let used = Double(codexLead.goal?.tokensUsed ?? 3_000_000)
        for second in stride(from: 600.0, through: 0.0, by: -60) {
            let tokens = Int(used - (used * 0.5 / 1_500) * second)
            codexAdd(second, json(["type": "event_msg", "timestamp": iso(at(second)), "payload": ["type": "thread_goal_updated", "threadId": "t",
                "goal": ["status": "active", "tokensUsed": tokens, "timeUsedSeconds": 5_000 + Int(600 - second), "createdAt": 1, "updatedAt": 2]]]))
        }
        let commands: [(Double, [String])] = [(585, ["ls"]), (560, ["cat", "README.md"]), (548, ["rg", "refund", "src"]), (520, ["sed", "-n", "1,80p", "refund.ts"])]
        for (index, step) in commands.enumerated() { codexAdd(step.0, command("c\(index)", step.1, at: at(step.0), took: 2, now: now)) }
        for second in stride(from: 590.0, through: 40.0, by: -25) { codexAdd(second, item(["type": "Reasoning", "id": "r\(Int(second))"], at: at(second), took: 6)) }
        codexAdd(440, item(["type": "FileChange", "id": "f1", "status": "completed", "changes": [["path": "/work/shop-api/src/refund-audit.ts"]]], at: at(440), took: 1))
        codexAdd(410, item(["type": "FileChange", "id": "f2", "status": "completed", "changes": [["path": "/work/shop-api/src/refund-audit.test.ts"]]], at: at(410), took: 1))
        codexAdd(380, command("t1", ["swift", "test"], at: at(380), took: 42, exit: 1, now: now))
        codexAdd(310, command("t2", ["swift", "test"], at: at(310), took: 38, exit: 1, now: now))
        codexAdd(250, item(["type": "FileChange", "id": "f3", "status": "completed", "changes": [["path": "/work/shop-api/src/refund-audit.ts"]]], at: at(250), took: 1))
        let childIDs = overview.sessions.filter { $0.parentSessionID == codexLead.id && $0.runtimeState != "active" }.prefix(2).map(\.nativeID)
        for (index, native) in childIDs.enumerated() {
            let begin = 225.0 - Double(index) * 70
            codexAdd(begin + 3, item(["type": "CollabAgentToolCall", "id": "col\(index)", "tool": "spawn", "status": "completed", "sender_thread_id": "lead",
                                      "receiver_thread_ids": [native]], at: at(begin + 3), took: 2))
        }
        codexAdd(150, command("t3", ["swift", "test"], at: at(150), took: 44, now: now))
        codexAdd(60, command("g1", ["git", "diff", "--stat"], at: at(60), took: 1, now: now))
        codexAdd(8, command("t4", ["swift", "test"], at: at(8), took: 41, now: now))
        if finished {
            // An edit after the last test run, then the closing reply.
            codexAdd(5, item(["type": "FileChange", "id": "f4", "status": "completed", "changes": [["path": "/work/shop-api/docs/refunds.md"]]], at: at(5), took: 1))
            codexAdd(2, item(["type": "AgentMessage", "id": "final", "phase": "final"], at: at(2), took: 1))
        }
        let codex = codexEvents.sorted { $0.0 > $1.0 }.reduce(into: Data()) { $0 += $1.1 }
        let codexURL = directory.appendingPathComponent(codexLead.id.replacingOccurrences(of: ":", with: "_") + ".jsonl")
        try codex.write(to: codexURL)
        try FileManager.default.setAttributes([.modificationDate: at(8)], ofItemAtPath: codexURL.path)

        // Two helpers of the Codex lead, each with its own file. The lead's
        // hand-off records name them, so the job trace can draw the arcs.
        let helpers = overview.sessions.filter { $0.parentSessionID == codexLead.id && $0.runtimeState != "active" }.prefix(2)
        for (index, helper) in helpers.enumerated() {
            var events: [(Double, Data)] = []
            let begin = 225.0 - Double(index) * 70
            events.append((begin, item(["type": "SubAgentActivity", "id": "sa\(index)", "kind": "spawned", "agent_thread_id": helper.nativeID], at: at(begin), took: 0)))
            events.append((begin - 4, command("hc\(index)a", ["rg", "audit", "src"], at: at(begin - 4), took: 2, now: now)))
            events.append((begin - 20, command("hc\(index)b", ["swift", "test"], at: at(begin - 20), took: 15, exit: index == 0 ? 1 : 0, now: now)))
            events.append((begin - 50, command("hc\(index)c", ["swift", "test"], at: at(begin - 50), took: 14, now: now)))
            events.append((begin - 70, item(["type": "AgentMessage", "id": "hm\(index)", "phase": "final"], at: at(begin - 70), took: 1)))
            let data = events.sorted { $0.0 > $1.0 }.reduce(into: Data()) { $0 += $1.1 }
            let url = directory.appendingPathComponent(helper.id.replacingOccurrences(of: ":", with: "_") + ".jsonl")
            try data.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: at(begin - 70)], ofItemAtPath: url.path)
        }

        // Claude: tasks created and completed through its task tools, reads, an
        // edit, tests that failed then passed, then a call with no result yet.
        // In the quiet scenario there is no readable file.
        guard !quiet else { return }
        var claudeEvents: [(Double, Data)] = []
        func claudeAdd(_ secondsAgo: Double, _ data: Data) { claudeEvents.append((secondsAgo, data)) }
        func task(_ id: String, _ subject: String, ago: Double, number: String) {
            claudeAdd(ago, use("tc\(id)", "TaskCreate", at: at(ago), input: ["subject": subject, "description": "invented", "activeForm": "Working"]))
            claudeAdd(ago - 0.5, json(["type": "user", "uuid": "tr\(id)", "timestamp": iso(at(ago - 0.5)), "toolUseResult": ["task": ["id": number, "subject": subject]],
                "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "tc\(id)", "content": "created"]]]]))
        }
        func mark(_ number: String, _ status: String, ago: Double) {
            claudeAdd(ago, use("tu\(number)\(status)", "TaskUpdate", at: at(ago), input: ["taskId": number, "status": status]))
        }
        task("a", "Reproduce the checkout failure", ago: 575, number: "1")
        task("b", "Fix the cart total rounding", ago: 574, number: "2")
        task("c", "Add a regression test", ago: 573, number: "3")
        task("d", "Run the build", ago: 572, number: "4")
        mark("1", "in_progress", ago: 568); mark("1", "completed", ago: 470)
        mark("2", "in_progress", ago: 466); mark("2", "completed", ago: 250)
        mark("3", "in_progress", ago: 246)
        task("e", "Update the changelog", ago: 200, number: "5")
        mark("3", "completed", ago: 180); mark("4", "in_progress", ago: 150)
        claudeAdd(560, use("k1", "Read", at: at(560))); claudeAdd(559, result("k1", at: at(559)))
        claudeAdd(520, use("k2", "Grep", at: at(520))); claudeAdd(519, result("k2", at: at(519)))
        claudeAdd(480, use("k3", "Read", at: at(480))); claudeAdd(479, result("k3", at: at(479)))
        claudeAdd(400, use("k4", "Edit", at: at(400), input: ["file_path": "/work/web-app/src/Checkout.tsx"])); claudeAdd(399, result("k4", at: at(399)))
        claudeAdd(330, use("k5", "Bash", at: at(330), input: ["command": "npm test"])); claudeAdd(300, result("k5", at: at(300), error: true))
        claudeAdd(260, use("k6", "Edit", at: at(260), input: ["file_path": "/work/web-app/src/Checkout.tsx"])); claudeAdd(259, result("k6", at: at(259)))
        claudeAdd(220, use("k7", "Bash", at: at(220), input: ["command": "npm test"])); claudeAdd(185, result("k7", at: at(185)))
        claudeAdd(140, use("k8", "Bash", at: at(140), input: ["command": "npm run build"]))
        let claude = claudeEvents.sorted { $0.0 > $1.0 }.reduce(into: Data()) { $0 += $1.1 }
        let claudeURL = directory.appendingPathComponent(claudeLead.id.replacingOccurrences(of: ":", with: "_") + ".jsonl")
        try claude.write(to: claudeURL)
        try FileManager.default.setAttributes([.modificationDate: at(140)], ofItemAtPath: claudeURL.path)
    }
}
