import XCTest
@testable import BridgeCore

/// Every record below is invented. The parsers must keep timing, status and
/// names, and nothing the records say in prose.
final class LiveMomentTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func line(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func iso(_ offset: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: base.addingTimeInterval(offset))
    }

    private func ms(_ offset: TimeInterval) -> Int { Int((base.timeIntervalSince1970 + offset) * 1_000) }

    // MARK: Codex

    private func codexItem(_ item: [String: Any], start: TimeInterval, end: TimeInterval, turn: String = "t1") -> Data {
        line(["type": "event_msg", "timestamp": iso(end), "payload": [
            "type": "item_completed", "turn_id": turn, "thread_id": "th", "item": item,
            "started_at_ms": ms(start), "completed_at_ms": ms(end)]])
    }

    func testCodexCommandKeepsTimingStatusAndCategoryButNoText() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        let data = codexItem(["type": "CommandExecution", "id": "c1", "command": ["swift", "test"], "cwd": "/PRIVATE/dir",
                              "status": "completed", "exit_code": 0, "aggregated_output": "PRIVATE_OUTPUT"], start: 10, end: 14)
        let moment = try XCTUnwrap(parser.parse(line: data).moments.first)
        XCTAssertEqual(moment.kind, .tool)
        XCTAssertEqual(moment.category, "tests")
        XCTAssertEqual(moment.outcome, .succeeded)
        XCTAssertEqual(moment.startedAt, base.addingTimeInterval(10))
        XCTAssertEqual(moment.endedAt, base.addingTimeInterval(14))
        XCTAssertEqual(moment.sessionID, "codex:th")
        XCTAssertEqual(moment.id, "codex:t1:c1")
        XCTAssertEqual(moment.nativeItemID, "c1", "the provider's own item ID lets a mark open the exact operation")
        let dump = String(describing: moment)
        for secret in ["PRIVATE_OUTPUT", "PRIVATE", "swift"] { XCTAssertFalse(dump.contains(secret), secret) }
    }

    func testCodexFailureComesFromStatusOrExitCode() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        func outcome(_ status: String, exit: Int?) throws -> LiveMoment.Outcome {
            var item: [String: Any] = ["type": "CommandExecution", "id": UUID().uuidString, "command": ["ls"], "status": status]
            if let exit { item["exit_code"] = exit }
            return try XCTUnwrap(parser.parse(line: codexItem(item, start: 0, end: 1)).moments.first).outcome
        }
        XCTAssertEqual(try outcome("completed", exit: 2), .failed, "A completed command with a non-zero exit is a setback")
        XCTAssertEqual(try outcome("failed", exit: nil), .failed)
        XCTAssertEqual(try outcome("declined", exit: nil), .denied)
        XCTAssertEqual(try outcome("interrupted", exit: nil), .interrupted)
        XCTAssertEqual(try outcome("mystery", exit: nil), .unknown, "An unrecognised status must stay unknown")
    }

    func testCodexFileChangeKeepsOnlyAFileName() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        let data = codexItem(["type": "FileChange", "id": "f1", "status": "completed",
                              "changes": [["path": "/Users/someone/work/App/Sources/Thing.swift"]]], start: 1, end: 2)
        let moment = try XCTUnwrap(parser.parse(line: data).moments.first)
        XCTAssertEqual(moment.kind, .fileChange)
        XCTAssertEqual(moment.artifact, "Thing.swift")
        let secret = codexItem(["type": "FileChange", "id": "f2", "status": "completed",
                                "changes": [["path": "/Users/someone/.ssh/id_rsa"]]], start: 1, end: 2)
        XCTAssertNil(try XCTUnwrap(parser.parse(line: secret).moments.first).artifact, "Credential-like names are never shown")
    }

    func testCodexHandoffUsesOnlyExplicitThreadIDs() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        let handoff = try XCTUnwrap(parser.parse(line: codexItem(["type": "CollabAgentToolCall", "id": "h1", "tool": "spawn", "status": "completed",
            "sender_thread_id": "th", "receiver_thread_ids": ["kid-1", "kid-1", "kid-2"]], start: 0, end: 1)).moments.first)
        XCTAssertEqual(handoff.kind, .handoff)
        XCTAssertEqual(handoff.relatedSessionIDs, ["codex:kid-1", "codex:kid-2"])
        let none = try XCTUnwrap(parser.parse(line: codexItem(["type": "CollabAgentToolCall", "id": "h2", "status": "completed"], start: 0, end: 1)).moments.first)
        XCTAssertEqual(none.relatedSessionIDs, [], "No connector is drawn without a recorded thread ID")
        let joined = try XCTUnwrap(parser.parse(line: codexItem(["type": "SubAgentActivity", "id": "s1", "kind": "started", "agent_thread_id": "kid-3"], start: 0, end: 0)).moments.first)
        XCTAssertEqual(joined.kind, .helperJoined)
        XCTAssertEqual(joined.relatedSessionIDs, ["codex:kid-3"])
    }

    /// Codex writes a SubAgentActivity for every step of a helper's life. Only
    /// "started" is a start; counting "interacted" as one made the same helper
    /// "start" dozens of times and drew a hand-off curve for each.
    func testOnlyStartedSubAgentActivityIsAHelperStart() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        func activity(_ kind: String) throws -> LiveMoment {
            try XCTUnwrap(parser.parse(line: codexItem(["type": "SubAgentActivity", "id": "s-\(kind)", "kind": kind, "agent_thread_id": "kid"], start: 0, end: 0)).moments.first)
        }
        XCTAssertEqual(try activity("started").kind, .helperJoined)
        let interacted = try activity("interacted")
        XCTAssertEqual(interacted.kind, .helperUpdate)
        XCTAssertEqual(interacted.toolName, "interacted")
        XCTAssertEqual(interacted.outcome, .unknown)
        let completed = try activity("completed")
        XCTAssertEqual(completed.kind, .helperUpdate)
        XCTAssertEqual(completed.outcome, .succeeded)
        XCTAssertEqual(try activity("interrupted").outcome, .interrupted)
        let unknown = try activity("something-new")
        XCTAssertEqual(unknown.kind, .helperUpdate, "A kind this build doesn't know is never shown as a start")
        XCTAssertNil(unknown.toolName)
    }

    /// Every CollabAgentToolCall in real Codex sessions is `wait`: the lead
    /// waiting (median ten seconds) on a helper. Drawing each as a hand-off put
    /// hundreds of false "Handed work to" lines and curves on a busy job.
    func testWaitingOnAHelperIsNotAHandoff() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        func call(_ tool: String) throws -> LiveMoment {
            try XCTUnwrap(parser.parse(line: codexItem(["type": "CollabAgentToolCall", "id": "c-\(tool)", "tool": tool, "status": "completed",
                "sender_thread_id": "th", "receiver_thread_ids": ["kid"]], start: 0, end: 10)).moments.first)
        }
        let wait = try call("wait")
        XCTAssertEqual(wait.kind, .tool)
        XCTAssertEqual(wait.toolName, "wait")
        XCTAssertEqual(wait.category, "coordination")
        XCTAssertEqual(try call("close_agent").kind, .tool)
        XCTAssertEqual(try call("brand-new-tool").kind, .tool, "A tool this build doesn't know never claims a hand-off")
        for tool in ["spawn", "spawn_agent", "spawnAgent", "send_input", "sendInput", "resume_agent"] {
            XCTAssertEqual(try call(tool).kind, .handoff, tool)
        }
    }

    func testCodexReasoningAndMessagesNeverCarryContent() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        let reasoning = try XCTUnwrap(parser.parse(line: codexItem(["type": "Reasoning", "id": "r1", "summary_text": ["PRIVATE_THOUGHT"], "raw_content": ["PRIVATE_RAW"]], start: 0, end: 3)).moments.first)
        XCTAssertEqual(reasoning.kind, .modelStep)
        let reply = try XCTUnwrap(parser.parse(line: codexItem(["type": "AgentMessage", "id": "m1", "content": [["type": "text", "text": "PRIVATE_REPLY"]], "phase": "final"], start: 3, end: 4)).moments.first)
        XCTAssertEqual(reply.kind, .reply)
        XCTAssertFalse(String(describing: [reasoning, reply]).contains("PRIVATE"))
    }

    func testCodexTurnEdgesAndErrors() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        let start = try XCTUnwrap(parser.parse(line: line(["type": "event_msg", "timestamp": iso(0), "payload": ["type": "task_started", "turn_id": "t1"]])).moments.first)
        XCTAssertEqual(start.kind, .turnStarted)
        let done = try XCTUnwrap(parser.parse(line: line(["type": "event_msg", "timestamp": iso(9), "payload": ["type": "task_complete", "turn_id": "t1", "error": NSNull()]])).moments.first)
        XCTAssertEqual(done.outcome, .succeeded)
        let failed = try XCTUnwrap(parser.parse(line: line(["type": "event_msg", "timestamp": iso(9), "payload": ["type": "task_complete", "turn_id": "t2", "error": ["message": "x"]]])).moments.first)
        XCTAssertEqual(failed.outcome, .failed)
        let aborted = try XCTUnwrap(parser.parse(line: line(["type": "event_msg", "timestamp": iso(9), "payload": ["type": "turn_aborted", "turn_id": "t3"]])).moments.first)
        XCTAssertEqual(aborted.outcome, .interrupted)
    }

    func testCodexIgnoresUnknownLinesAndFlagsUnreadableRelevantOnes() {
        let parser = CodexMomentParser(sessionID: "codex:th")
        XCTAssertEqual(parser.parse(line: line(["type": "response_item", "payload": ["type": "message"]])), LiveMomentParse())
        XCTAssertEqual(parser.parse(line: line(["type": "event_msg", "payload": ["type": "token_count"]])), LiveMomentParse())
        XCTAssertEqual(parser.parse(line: Data("{\"type\":\"item_completed\" truncated".utf8)), LiveMomentParse(unreadable: true))
        let huge = Data("{\"type\":\"item_completed\",\"x\":\"".utf8) + Data(repeating: 65, count: LiveMomentSupport.maximumLineBytes) + Data("\"}".utf8)
        XCTAssertTrue(parser.parse(line: huge).unreadable)
        XCTAssertEqual(parser.parse(line: codexItem(["type": "FutureThing", "id": "z"], start: 0, end: 1)).moments, [], "Unknown item kinds are tolerated")
    }

    func testCodexEndNeverPrecedesStart() throws {
        let parser = CodexMomentParser(sessionID: "codex:th")
        let moment = try XCTUnwrap(parser.parse(line: codexItem(["type": "WebSearch", "id": "w", "status": "completed"], start: 10, end: 5)).moments.first)
        XCTAssertEqual(moment.endedAt, moment.startedAt)
    }

    // MARK: Claude

    private func assistant(_ offset: TimeInterval, uuid: String, tools: [[String: Any]] = [], stop: String? = nil) -> Data {
        var message: [String: Any] = ["role": "assistant", "content": tools]
        if let stop { message["stop_reason"] = stop }
        return line(["type": "assistant", "uuid": uuid, "requestId": "req-1", "timestamp": iso(offset), "message": message])
    }

    private func toolUse(_ id: String, _ name: String, input: [String: Any] = [:]) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }

    private func result(_ offset: TimeInterval, tool: String, isError: Bool? = nil, extra: [String: Any] = [:]) -> Data {
        var block: [String: Any] = ["type": "tool_result", "tool_use_id": tool, "content": "PRIVATE_OUTPUT"]
        if let isError { block["is_error"] = isError }
        var root: [String: Any] = ["type": "user", "uuid": "u-\(tool)", "timestamp": iso(offset), "message": ["role": "user", "content": [block]]]
        for (key, value) in extra { root[key] = value }
        return line(root)
    }

    func testClaudeToolCallIsOpenUntilItsResultArrives() throws {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        let opened = parser.parse(line: assistant(0, uuid: "a1", tools: [toolUse("tu1", "Bash", input: ["command": "PRIVATE_COMMAND"])]))
        let call = try XCTUnwrap(opened.moments.first { $0.kind == .tool })
        XCTAssertEqual(call.outcome, .open)
        XCTAssertNil(call.endedAt)
        XCTAssertEqual(call.category, "execution")
        XCTAssertEqual(call.toolName, "Bash")
        XCTAssertEqual(call.nativeItemID, "tu1")
        XCTAssertEqual(parser.openCalls.count, 1)

        let closed = try XCTUnwrap(parser.parse(line: result(7, tool: "tu1", isError: false)).moments.first)
        XCTAssertEqual(closed.id, call.id, "The result updates the same moment")
        XCTAssertEqual(closed.nativeItemID, "tu1", "and keeps the ID")
        XCTAssertEqual(closed.outcome, .succeeded)
        XCTAssertEqual(closed.endedAt, base.addingTimeInterval(7))
        XCTAssertTrue(parser.openCalls.isEmpty)
        XCTAssertFalse(String(describing: [call, closed]).contains("PRIVATE"))
    }

    func testClaudeLiveRequestIdentityUsesSavedCollectorPrecedence() throws {
        let cases: [([String: Any], [String: Any], String)] = [
            (["requestId": "camel", "request_id": "snake"], ["id": "message"], "camel"),
            (["request_id": "snake"], ["id": "message"], "snake"),
            (["requestId": " \n", "request_id": " snake "], ["id": "message"], "snake"),
            ([:], ["id": "message"], "message"),
            ([:], [:], "uuid")
        ]
        for (extraRoot, extraMessage, expected) in cases {
            var parser = ClaudeMomentParser(sessionID: "claude:s")
            var message: [String: Any] = ["role": "assistant", "content": [toolUse("tool", "Read")]]
            message.merge(extraMessage) { _, new in new }
            var root: [String: Any] = ["type": "assistant", "uuid": "uuid", "timestamp": iso(0), "message": message]
            root.merge(extraRoot) { _, new in new }
            let call = try XCTUnwrap(parser.parse(line: line(root)).moments.first { $0.kind == .tool })
            XCTAssertEqual(call.turnID, expected)
            XCTAssertEqual(call.matchingTurnID(in: ["claude-request:\(expected)"]), "claude-request:\(expected)")
        }
    }

    func testClaudeResultOutcomes() throws {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        func outcome(_ id: String, isError: Bool?, extra: [String: Any] = [:]) throws -> LiveMoment.Outcome {
            _ = parser.parse(line: assistant(0, uuid: "a-\(id)", tools: [toolUse(id, "Bash")]))
            return try XCTUnwrap(parser.parse(line: result(1, tool: id, isError: isError, extra: extra)).moments.first).outcome
        }
        XCTAssertEqual(try outcome("a", isError: true), .failed)
        XCTAssertEqual(try outcome("b", isError: nil), .succeeded)
        XCTAssertEqual(try outcome("c", isError: false, extra: ["toolUseResult": ["interrupted": true]]), .interrupted)
        XCTAssertEqual(try outcome("d", isError: true, extra: ["toolDenialKind": "user"]), .denied)
    }

    func testClaudeKindsForQuestionsHandoffsAndEdits() throws {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        let moments = parser.parse(line: assistant(0, uuid: "a1", tools: [
            toolUse("q", "AskUserQuestion", input: ["questions": [["question": "PRIVATE_Q"]]]),
            toolUse("t", "Task", input: ["prompt": "PRIVATE_PROMPT"]),
            toolUse("e", "Edit", input: ["file_path": "/Users/someone/proj/Sources/Core.swift", "new_string": "PRIVATE_CODE"]),
            toolUse("s", "Write", input: ["file_path": "/Users/someone/proj/.env"]),
        ])).moments
        XCTAssertEqual(moments.first { $0.id == "claude:tool:q" }?.kind, .question)
        XCTAssertEqual(moments.first { $0.id == "claude:tool:t" }?.kind, .handoff)
        XCTAssertTrue(moments.first { $0.id == "claude:tool:t" }?.relatedSessionIDs.isEmpty ?? false, "A sub-agent link is not asserted without a recorded ID")
        XCTAssertEqual(moments.first { $0.id == "claude:tool:e" }?.artifact, "Core.swift")
        XCTAssertNil(moments.first { $0.id == "claude:tool:s" }?.artifact)
        XCTAssertFalse(String(describing: moments).contains("PRIVATE"))
    }

    func testClaudeReplyPromptAndCompaction() throws {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        let reply = parser.parse(line: assistant(5, uuid: "a9", stop: "end_turn")).moments
        XCTAssertTrue(reply.contains { $0.kind == .reply })
        let prompt = parser.parse(line: line(["type": "user", "uuid": "u1", "timestamp": iso(6), "message": ["role": "user", "content": "PRIVATE_PROMPT"]])).moments
        XCTAssertEqual(prompt.first?.kind, .request)
        XCTAssertFalse(String(describing: prompt).contains("PRIVATE"))
        let meta = parser.parse(line: line(["type": "user", "uuid": "u2", "isMeta": true, "timestamp": iso(6), "message": ["role": "user", "content": "x"]])).moments
        XCTAssertTrue(meta.isEmpty)
        let boundary = parser.parse(line: line(["type": "system", "subtype": "compact_boundary", "uuid": "c1", "timestamp": iso(8)])).moments
        XCTAssertEqual(boundary.first?.kind, .compaction)
    }

    func testClaudeUnknownResultsAndBadLinesAreHarmless() {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        XCTAssertTrue(parser.parse(line: result(1, tool: "never-seen", isError: true)).moments.isEmpty, "A result with no recorded request is ignored")
        XCTAssertTrue(parser.parse(line: line(["type": "queue-operation", "timestamp": iso(1)])).moments.isEmpty)
        XCTAssertTrue(parser.parse(line: Data("{\"type\":\"assistant\" broken".utf8)).unreadable)
        XCTAssertTrue(parser.parse(line: line(["type": "assistant", "uuid": "x", "message": ["content": []]])).moments.isEmpty, "No timestamp, no moment")
    }

    func testClaudeOpenTableIsBounded() {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        for index in 0..<400 { _ = parser.parse(line: assistant(Double(index), uuid: "a\(index)", tools: [toolUse("t\(index)", "Read")])) }
        XCTAssertLessThanOrEqual(parser.openCalls.count, 256)
        XCTAssertNotNil(parser.openCalls["t399"])
        XCTAssertNil(parser.openCalls["t0"])
    }

    func testClaudeForgetsOldestOpenCallWithoutClaimingItRemainsOpenOrFinished() throws {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        for index in 0..<256 {
            _ = parser.parse(line: assistant(Double(index), uuid: "a\(index)", tools: [toolUse("t\(index)", "Read")]))
        }
        let updates = parser.parse(line: assistant(256, uuid: "a256", tools: [toolUse("t256", "Read")])).moments
        let forgotten = try XCTUnwrap(updates.first { $0.id == "claude:tool:t0" })
        XCTAssertEqual(forgotten.outcome, .unknown)
        XCTAssertNil(forgotten.endedAt)
        XCTAssertFalse(forgotten.isOpen)
        XCTAssertTrue(parser.parse(line: result(257, tool: "t0", isError: false)).moments.isEmpty)
    }

    // MARK: Ring

    private func moment(_ id: String, at offset: TimeInterval, outcome: LiveMoment.Outcome = .succeeded, kind: LiveMoment.Kind = .tool) -> LiveMoment {
        LiveMoment(id: id, provider: .claude, sessionID: "claude:s", kind: kind, category: "execution",
                   startedAt: base.addingTimeInterval(offset), endedAt: outcome == .open ? nil : base.addingTimeInterval(offset + 1), outcome: outcome)
    }

    func testRingReplacesByIDAndNeverReopens() {
        var ring = LiveMomentRing()
        let now = base.addingTimeInterval(100)
        XCTAssertTrue(ring.apply([moment("a", at: 0, outcome: .open)], now: now))
        XCTAssertTrue(ring.apply([moment("a", at: 0, outcome: .failed)], now: now))
        XCTAssertEqual(ring.moments.count, 1)
        XCTAssertEqual(ring.moments[0].outcome, .failed)
        XCTAssertFalse(ring.apply([moment("a", at: 0, outcome: .open)], now: now), "A stale open record cannot reopen a closed moment")
        XCTAssertEqual(ring.moments[0].outcome, .failed)
        XCTAssertFalse(ring.apply([moment("a", at: 0, outcome: .failed)], now: now), "Identical input reports no change")
    }

    func testRingExpiresByWindowButKeepsAnOpenCallNothingHasSupersededYet() {
        var ring = LiveMomentRing(capacity: 100, window: 60)
        ring.apply([moment("old", at: 0), moment("openOld", at: 0, outcome: .open), moment("parallel", at: 290)], now: base.addingTimeInterval(300))
        XCTAssertEqual(Set(ring.moments.map(\.id)), ["openOld", "parallel"], "Another call finishing is not proof it moved on, so it may still be waiting")
        XCTAssertEqual(ring.evicted, 1)
        XCTAssertTrue(ring.moments.first { $0.id == "openOld" }!.isOpen)
    }

    /// A tool call whose result was never written (interrupted, rejected, a
    /// lost line) used to stay "open" for ever: "Read call open for 99h 59m",
    /// and a hollow bar across the whole lane at every time scale.
    func testAnOpenCallOlderThanTheWindowIsSupersededOnceNewerRecordsSettle() {
        var ring = LiveMomentRing(capacity: 100, window: 60)
        ring.apply([moment("orphan", at: 0, outcome: .open), moment("step", at: 290, kind: .modelStep), moment("pending", at: 295, outcome: .open)], now: base.addingTimeInterval(300))
        XCTAssertEqual(Set(ring.moments.map(\.id)), ["step", "pending"], "A model step recorded long after it proves the orphan was left behind; a call inside the window is still open")
        XCTAssertTrue(ring.moments.first { $0.id == "pending" }!.isOpen)
        XCTAssertEqual(ring.evicted, 1)
    }

    func testAParallelCallInsideTheWindowIsNotSuperseded() {
        var ring = LiveMomentRing(capacity: 100, window: 600)
        ring.apply([moment("slow", at: 0, outcome: .open), moment("quick", at: 20), moment("step", at: 30, kind: .modelStep)], now: base.addingTimeInterval(300))
        XCTAssertTrue(ring.moments.first { $0.id == "slow" }!.isOpen, "Calls run in parallel; a later result doesn't close an earlier one inside the window")
    }

    func testRingCapacityEvictsOldestSettledFirst() {
        var ring = LiveMomentRing(capacity: 3, window: 10_000)
        ring.apply((0..<6).map { moment("m\($0)", at: Double($0)) } + [moment("open", at: -50, outcome: .open)], now: base.addingTimeInterval(10))
        XCTAssertEqual(ring.moments.count, 3)
        XCTAssertTrue(ring.moments.contains { $0.id == "open" })
        XCTAssertTrue(ring.moments.contains { $0.id == "m5" })
        XCTAssertEqual(ring.evicted, 4)
    }

    func testRingBoundsUnresolvedCallsAndKeepsNewest() {
        var ring = LiveMomentRing(capacity: 3, window: 10_000)
        ring.apply((0..<8).map { moment("open\($0)", at: Double($0), outcome: .open) }, now: base.addingTimeInterval(10))
        XCTAssertEqual(ring.moments.map(\.id), ["open5", "open6", "open7"])
        XCTAssertEqual(ring.evicted, 5)
        ring.apply([moment("open8", at: 8, outcome: .open)], now: base.addingTimeInterval(11))
        XCTAssertEqual(ring.moments.map(\.id), ["open6", "open7", "open8"])
        XCTAssertEqual(ring.evicted, 6)
    }

    // MARK: Readings

    private func call(_ id: Int, at offset: TimeInterval, _ category: String, _ outcome: LiveMoment.Outcome) -> LiveMoment {
        LiveMoment(id: "c\(id)", provider: .codex, sessionID: "codex:s", kind: .tool, category: category,
                   startedAt: base.addingTimeInterval(offset), endedAt: base.addingTimeInterval(offset + 1), outcome: outcome)
    }

    private func kinds(_ moments: [LiveMoment], now: TimeInterval, written: TimeInterval? = nil, checked: TimeInterval? = nil) -> [LiveReading.Observation.Kind] {
        LiveReading.observations(moments: moments, now: base.addingTimeInterval(now),
                                 lastWrittenAt: written.map { base.addingTimeInterval($0) }, lastCheckedAt: checked.map { base.addingTimeInterval($0) }).map(\.kind)
    }

    func testFailureRunNeedsTwoInARowOfOneCategory() {
        let run = [call(1, at: 0, "tests", .failed), call(2, at: 10, "tests", .failed), call(3, at: 20, "tests", .failed)]
        let text = LiveReading.observations(moments: run, now: base.addingTimeInterval(30), lastWrittenAt: base.addingTimeInterval(21), lastCheckedAt: base.addingTimeInterval(29)).first { $0.kind == .failures }
        XCTAssertEqual(text?.text, "The last 3 tests calls failed in a row")
        XCTAssertFalse(kinds([call(1, at: 0, "tests", .failed)], now: 5).contains(.failures))
        XCTAssertFalse(kinds([call(1, at: 0, "tests", .failed), call(2, at: 10, "execution", .failed)], now: 20).contains(.failures))
    }

    func testRecoveryIsReportedAsOrderOnly() throws {
        let moments = [call(1, at: 0, "tests", .failed), call(2, at: 10, "tests", .failed), call(3, at: 20, "tests", .succeeded)]
        let reading = try XCTUnwrap(LiveReading.observations(moments: moments, now: base.addingTimeInterval(30), lastWrittenAt: nil, lastCheckedAt: nil).first { $0.kind == .recovery })
        XCTAssertEqual(reading.text, "2 tests calls failed, then a later one succeeded (order only)")
        XCTAssertFalse(kinds([call(1, at: 0, "tests", .succeeded)], now: 5).contains(.recovery))
        XCTAssertFalse(kinds(moments + [call(4, at: 25, "tests", .failed), call(5, at: 26, "tests", .failed)], now: 30).contains(.recovery), "A newer failure run replaces the recovery line")
    }

    func testGapBreaksFailureAndRecoverySequences() {
        let gap = LiveMoment(id: "gap", provider: .codex, sessionID: "codex:s", kind: .gap,
                             startedAt: base.addingTimeInterval(5), outcome: .unknown)
        let failure = call(1, at: 0, "tests", .failed)
        XCTAssertFalse(kinds([failure, gap, call(2, at: 10, "tests", .failed)], now: 20).contains(.failures))
        XCTAssertFalse(kinds([failure, gap, call(3, at: 10, "tests", .succeeded)], now: 20).contains(.recovery))
    }

    func testOpenCallBreaksAConsecutiveFailureClaim() {
        let open = LiveMoment(id: "open", provider: .codex, sessionID: "codex:s", kind: .tool,
                              category: "tests", startedAt: base.addingTimeInterval(5), outcome: .open)
        XCTAssertFalse(kinds([call(1, at: 0, "tests", .failed), open,
                              call(2, at: 10, "tests", .failed)], now: 20).contains(.failures))
    }

    func testOpenClaudeCallIsNotClaimedToBeRunning() throws {
        let open = LiveMoment(id: "o", provider: .claude, sessionID: "claude:s", kind: .tool, category: "execution",
                              startedAt: base, outcome: .open, toolName: "Bash")
        let text = try XCTUnwrap(LiveReading.observations(moments: [open], now: base.addingTimeInterval(130), lastWrittenAt: nil, lastCheckedAt: nil).first { $0.kind == .openCall }).text
        XCTAssertEqual(text, "Bash call open for 2m 10s: running, or waiting for approval")
    }

    func testQuestionWaitingAndReplyReadings() throws {
        let asked = LiveMoment(id: "q", provider: .claude, sessionID: "claude:s", kind: .question, startedAt: base, outcome: .open)
        XCTAssertTrue(kinds([asked], now: 200).contains(.question))
        let reply = LiveMoment(id: "r", provider: .claude, sessionID: "claude:s", kind: .reply, startedAt: base, endedAt: base, outcome: .succeeded)
        XCTAssertTrue(kinds([call(1, at: -5, "execution", .succeeded), reply], now: 10).contains(.replied))
        XCTAssertFalse(kinds([reply, call(1, at: 5, "execution", .succeeded)], now: 10).contains(.replied), "A newer call supersedes the reply")
    }

    func testNewerModelStepOrGapCannotBeCalledNoNewerRecord() {
        let reply = LiveMoment(id: "r", provider: .codex, sessionID: "codex:s", kind: .reply, startedAt: base, endedAt: base, outcome: .succeeded)
        for kind in [LiveMoment.Kind.modelStep, .gap] {
            let later = LiveMoment(id: "later", provider: .codex, sessionID: "codex:s", kind: kind,
                                   startedAt: base.addingTimeInterval(5), outcome: .unknown)
            XCTAssertFalse(kinds([reply, later], now: 10).contains(.replied))
        }
    }

    func testSlightlyFutureCallsDoNotCountAsPastPace() {
        // The underlying trace may retain clock-skewed records, but readings
        // must not describe them as already observed.
        let future = call(1, at: 30, "tests", .succeeded)
        XCTAssertFalse(kinds([future], now: 0).contains(.pace))
        XCTAssertTrue(kinds([future], now: 30).contains(.pace))
        XCTAssertFalse(kinds([call(2, at: 30, "tests", .failed), call(3, at: 31, "tests", .failed)], now: 0).contains(.failures))
    }

    func testFocusAndPaceNeedEnoughEvidence() {
        let few = (0..<4).map { call($0, at: Double($0), "tests", .succeeded) }
        XCTAssertFalse(kinds(few, now: 10).contains(.focus))
        let many = (0..<8).map { call($0, at: Double($0), "tests", .succeeded) } + [call(9, at: 9, "research", .succeeded)]
        let focus = LiveReading.observations(moments: many, now: base.addingTimeInterval(20), lastWrittenAt: nil, lastCheckedAt: nil)
        XCTAssertEqual(focus.first { $0.kind == .focus }?.text, "Mostly tests lately (8 of the last 9 calls)")
        XCTAssertEqual(focus.first { $0.kind == .pace }?.text, "9 calls in the last 5 minutes")
        let mixed = (0..<8).map { call($0, at: Double($0), $0 % 2 == 0 ? "tests" : "research", .succeeded) }
        XCTAssertFalse(kinds(mixed, now: 20).contains(.focus))
    }

    func testSilenceSeparatesNothingWrittenFromNotWatching() throws {
        let watched = LiveReading.observations(moments: [], now: base.addingTimeInterval(200), lastWrittenAt: base, lastCheckedAt: base.addingTimeInterval(198))
        XCTAssertEqual(watched.first?.text, "No new record for 3m 20s · checked 2s ago")
        XCTAssertTrue(kinds([], now: 30, written: 0, checked: 29).isEmpty, "Under a minute of quiet is not worth saying")
        let blind = LiveReading.observations(moments: [], now: base, lastWrittenAt: nil, lastCheckedAt: nil)
        XCTAssertEqual(blind.first?.text, "Not watched live; this view updates about once a minute")
        XCTAssertEqual(LiveReading.observations(moments: [], now: base, lastWrittenAt: nil, lastCheckedAt: base).first?.text, "No record read yet")
    }

    func testFutureTimestampsAreIgnoredAndDurationsAreSafe() {
        let future = call(1, at: 3_600, "tests", .failed)
        XCTAssertTrue(kinds([future, call(2, at: 3_601, "tests", .failed)], now: 0, written: 0, checked: 0).isEmpty)
        XCTAssertEqual(LiveReading.duration(.nan), "0s")
        XCTAssertEqual(LiveReading.duration(-5), "0s")
        XCTAssertEqual(LiveReading.duration(59), "59s")
        XCTAssertEqual(LiveReading.duration(130), "2m 10s")
        XCTAssertEqual(LiveReading.duration(3_900), "1h 5m")
        XCTAssertEqual(LiveReading.duration(7_200), "2h")
    }

    func testMomentsFindTheirSavedTurn() {
        var codex = moment("a", at: 0); codex.provider = .codex; codex.turnID = "abc"
        XCTAssertEqual(codex.matchingTurnID(in: ["codex:turn:zzz", "codex:turn:abc"]), "codex:turn:abc")
        XCTAssertNil(codex.matchingTurnID(in: ["codex:turn:xabc"]), "A longer ID that merely ends the same way is a different turn")
        XCTAssertEqual(codex.matchingTurnID(in: ["abc"]), "abc")
        XCTAssertNil(codex.matchingTurnID(in: ["claude-request:abc", "other:abc"]))
        var claude = codex; claude.provider = .claude
        XCTAssertEqual(claude.matchingTurnID(in: ["codex:turn:abc", "claude-request:abc"]), "claude-request:abc")
        XCTAssertNil(claude.matchingTurnID(in: ["codex:turn:abc"]))
        codex.turnID = nil
        XCTAssertNil(codex.matchingTurnID(in: ["codex:turn:abc"]))
    }
}
