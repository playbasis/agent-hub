@testable import BridgeCore
import Foundation
import XCTest

final class ClaudeActivityCollectorTests: XCTestCase {
    private var root: URL!
    private var now: Date!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-activity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        now = Date()
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func stamp(_ offset: Double = 0) -> String {
        ISO8601.withFractional.string(from: now.addingTimeInterval(offset))
    }

    @discardableResult
    private func write(_ rows: [[String: Any]], name: String = "session.jsonl", trailing: String = "") throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data()
        for row in rows {
            data.append(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]))
            data.append(10)
        }
        data.append(contentsOf: trailing.utf8)
        try data.write(to: url)
        return url
    }

    private func assistant(_ request: String, output: Int = 8, model: String = "claude-sonnet-5", time: Double = 0,
                           content: [[String: Any]] = []) -> [String: Any] {
        ["type": "assistant", "sessionId": "native-session", "cwd": "/projects/app", "timestamp": stamp(time),
         "requestId": request, "effort": "high", "message": ["id": "message-\(request)", "role": "assistant",
            "model": model, "stop_reason": "end_turn", "content": content,
            "usage": ["input_tokens": 10, "output_tokens": output, "cache_read_input_tokens": 100,
                "cache_creation_input_tokens": 20, "reasoning_tokens": 4,
                "cache_creation": ["ephemeral_5m_input_tokens": 20, "ephemeral_1h_input_tokens": 0]]]]
    }

    private func user(_ id: String, source: String? = nil, content: Any = "private prompt content") -> [String: Any] {
        var row: [String: Any] = ["type": "user", "sessionId": "native-session", "cwd": "/projects/app",
            "timestamp": stamp(-2), "uuid": id, "message": ["role": "user", "content": content]]
        if let source { row["source"] = source }
        return row
    }

    func testRepeatedSnapshotsCorrectUsageWithoutDoubleCountingAndKeepModelChanges() async throws {
        let tool: [String: Any] = ["type": "tool_use", "id": "edit-1", "name": "Edit", "input": ["file_path": "/projects/app/main.swift", "new_string": "secret code"]]
        try write([user("p1"), assistant("r1", output: 1, time: -10, content: [tool]),
                   assistant("r1", output: 8, time: -8, content: [tool]),
                   assistant("r2", output: 12, model: "claude-opus-5", time: -2)])
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        let session = try XCTUnwrap(collection.sessions.first)
        XCTAssertEqual(session.turns.count, 2)
        XCTAssertEqual(session.models, ["claude-opus-5", "claude-sonnet-5"])
        XCTAssertEqual(session.efforts, ["high"])
        let first = try XCTUnwrap(session.turns.first { $0.id.hasSuffix("r1") })
        XCTAssertEqual(first.usage.total, 138) // Reasoning and TTL cache components are subsets.
        XCTAssertEqual(first.usage.provenance, .derived)
        XCTAssertEqual(first.toolCount, 1)
        XCTAssertEqual(first.categories["implementation"], 1)
        XCTAssertEqual(first.artifacts.first?.path, "main.swift")
        XCTAssertEqual(first.promptCount, 1)
        XCTAssertNil(first.humanPromptCount)
        XCTAssertNil(first.durationSeconds)
        XCTAssertNil(first.completedAt)
        // r1 is dated before the prompt record in this fixture, so no span is invented for it;
        // r2 follows the prompt, so the transcript does show when its work began and ended.
        XCTAssertNil(ActivityMetrics.elapsedSeconds(session.turns), "r2 ends the instant its prompt record was written, so there is no span to report")
        XCTAssertEqual(session.runtimeState, "unknown")
        let encoded = String(decoding: try JSONEncoder().encode(session), as: UTF8.self)
        XCTAssertFalse(encoded.contains("private prompt content"))
        XCTAssertFalse(encoded.contains("secret code"))
    }

    func testToolResultsAndMetaMessagesAreNotPromptsAndHumanOriginMustBeExplicit() async throws {
        let human = user("human", source: "human")
        var meta = user("meta"); meta["isMeta"] = true
        let toolResult = user("tool", content: [["type": "tool_result", "tool_use_id": "tool1", "content": "result"]])
        let wrappedTool = user("wrapped-tool", content: [["type": "text", "text": "tool wrapper"],
            ["type": "tool_result", "tool_use_id": "tool2", "content": "result"]])
        try write([human, human, meta, toolResult, wrappedTool, assistant("r1")])
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        let turn = try XCTUnwrap(collection.sessions.first?.turns.first)
        XCTAssertEqual(turn.promptCount, 1)
        XCTAssertEqual(turn.humanPromptCount, 1)
    }

    func testSubagentsRetainDistinctIdentityAndParentRelationship() async throws {
        try write([assistant("same-request")], name: "project/native-session.jsonl")
        try write([assistant("same-request")], name: "project/native-session/subagents/agent-worker.jsonl")
        try write([assistant("same-request")], name: "project/native-session/subagents/workflows/wf-1/agent-nested.jsonl")
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        XCTAssertEqual(collection.sessions.count, 3)
        let children = collection.sessions.filter(\.isChild)
        XCTAssertEqual(children.count, 2)
        XCTAssertTrue(children.allSatisfy { $0.parentSessionID == "claude:native-session" })
        XCTAssertEqual(Set(collection.sessions.flatMap(\.turns).map(\.id)).count, 3)
    }

    func testMissingUsageStaysUnknownAndPartialTrailingLineIsRetried() async throws {
        var row = assistant("r1")
        var message = try XCTUnwrap(row["message"] as? [String: Any]); message.removeValue(forKey: "usage")
        message.removeValue(forKey: "content"); row["message"] = message
        try write([row], trailing: "{\"type\":\"assistant\"")
        let collector = ClaudeActivityCollector(root: root)
        let initial = await collector.collect(now: now)
        let session = try XCTUnwrap(initial.sessions.first)
        XCTAssertFalse(session.historyComplete)
        XCTAssertNil(session.turns.first?.usage.input)
        XCTAssertNil(session.turns.first?.usage.total)
        XCTAssertNil(session.turns.first?.toolCount)
        try write([assistant("r1", output: 30)])
        let updated = await collector.collect(now: now.addingTimeInterval(61))
        XCTAssertEqual(updated.sessions.first?.turns.count, 1)
        XCTAssertEqual(updated.sessions.first?.turns.first?.usage.total, 160)
        XCTAssertEqual(updated.sessions.first?.historyComplete, true)
    }

    func testIncompleteTokenComponentsDoNotInventZeroOrTotalAndDirectDurationIsUsed() async throws {
        var row = assistant("r1")
        var message = try XCTUnwrap(row["message"] as? [String: Any])
        message["usage"] = ["input_tokens": 5, "output_tokens": 4]
        row["message"] = message; row["duration_ms"] = 12_500
        try write([row])
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        let turn = try XCTUnwrap(collection.sessions.first?.turns.first)
        XCTAssertNil(turn.usage.cachedInput)
        XCTAssertNil(turn.usage.cacheWriteInput)
        XCTAssertNil(turn.usage.total)
        XCTAssertEqual(turn.durationSeconds, 12.5)
        XCTAssertEqual(try XCTUnwrap(ActivityMetrics.elapsedSeconds([turn])), 12.5, accuracy: 0.01)
    }

    func testCacheCreationVariantsRemainNullableAndReasoningIsNotAddedTwice() async throws {
        var complete = assistant("complete")
        var message = try XCTUnwrap(complete["message"] as? [String: Any])
        message["usage"] = ["input_tokens": 5, "output_tokens": 10, "cache_read_input_tokens": 100,
            "reasoning_tokens": 8, "cache_creation": ["ephemeral_5m_input_tokens": 20, "ephemeral_1h_input_tokens": 30]]
        complete["message"] = message
        var partial = assistant("partial")
        message["usage"] = ["input_tokens": 5, "output_tokens": 10, "cache_read_input_tokens": 100,
            "cache_creation": ["ephemeral_5m_input_tokens": 20]]
        partial["message"] = message
        try write([complete, partial])
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        let turns = try XCTUnwrap(collection.sessions.first).turns
        XCTAssertEqual(turns.first { $0.id.hasSuffix(":complete") }?.usage.total, 165)
        XCTAssertNil(turns.first { $0.id.hasSuffix(":partial") }?.usage.cacheWriteInput)
        XCTAssertNil(turns.first { $0.id.hasSuffix(":partial") }?.usage.total)
    }

    func testMalformedNumbersCannotCreateImpossibleDurationsOrTokenCounts() async throws {
        var row = assistant("invalid")
        var message = try XCTUnwrap(row["message"] as? [String: Any])
        message["usage"] = ["input_tokens": true, "output_tokens": -1, "cache_read_input_tokens": 1.5,
            "cache_creation_input_tokens": "not-a-number", "total_tokens": 1e100]
        row["message"] = message
        row["duration_ms"] = 1e100
        try write([row])
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        let turn = try XCTUnwrap(collection.sessions.first?.turns.first)
        XCTAssertNil(turn.durationSeconds)
        XCTAssertNil(turn.completedAt)
        XCTAssertNil(turn.usage.input)
        XCTAssertNil(turn.usage.output)
        XCTAssertNil(turn.usage.cachedInput)
        XCTAssertNil(turn.usage.cacheWriteInput)
        XCTAssertNil(turn.usage.total)
        XCTAssertEqual(turn.usage.provenance, .unavailable)
    }

    func testSensitiveAndOutOfProjectArtifactPathsAreExcluded() async throws {
        let paths = ["/projects/app/.env", "/projects/app/.env.production", "/projects/app/.ssh/key", "/outside/secret", "/projects/app/src/main.swift"]
        let tools = paths.enumerated().map { i, path in
            ["type": "tool_use", "id": "tool-\(i)", "name": "Write", "input": ["file_path": path, "content": "secret"]] as [String: Any]
        }
        try write([assistant("r1", content: tools)])
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        let turn = try XCTUnwrap(collection.sessions.first?.turns.first)
        XCTAssertEqual(turn.toolCount, 5)
        XCTAssertEqual(turn.artifacts.map(\.path), ["src/main.swift"])
        XCTAssertEqual(turn.artifacts.first?.status, "edit_requested")
    }

    func testRecentFileLimitAndLargeTranscriptAreExplicitLowerBounds() async throws {
        for i in 0..<43 {
            var row = assistant("request-\(i)"); row["sessionId"] = "session-\(i)"
            let url = try write([row], name: "session-\(i).jsonl")
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(Double(-i))], ofItemAtPath: url.path)
        }
        let old = try write([assistant("old")], name: "old.jsonl")
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-15 * 86_400)], ofItemAtPath: old.path)
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        XCTAssertEqual(collection.sessions.count, 40)
        XCTAssertTrue(collection.health.message.contains("newest 40"))
        XCTAssertFalse(collection.sessions.contains { $0.nativeID == "native-session" })

        let largeRoot = root.appendingPathComponent("large")
        let largeRow: [String: Any] = ["type": "progress", "timestamp": stamp(-20), "data": String(repeating: "x", count: 2_100_000)]
        try write([user("p1"), largeRow, assistant("recent", time: -1)], name: "large/session.jsonl")
        let largeCollection = await ClaudeActivityCollector(root: largeRoot).collect(now: now)
        let session = try XCTUnwrap(largeCollection.sessions.first)
        XCTAssertFalse(session.historyComplete)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertTrue(session.warnings.contains { $0.contains("latest 2 MiB") })
        XCTAssertTrue(largeCollection.health.message.contains("lower bounds"))
    }
}

extension ClaudeActivityCollectorTests {
    func testCollectionNamesEachSessionFileInMemoryOnly() async throws {
        try write([assistant("r1")], name: "proj/one.jsonl")
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        let session = try XCTUnwrap(collection.sessions.first)
        XCTAssertEqual(collection.sourceFiles[session.id].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       root.appendingPathComponent("proj/one.jsonl").resolvingSymlinksInPath().path)
        let encoded = String(decoding: try JSONEncoder().encode(session), as: UTF8.self)
        XCTAssertFalse(encoded.contains("one.jsonl"), "The file path must not enter the stored session")
    }
}

/// Real Claude Code transcripts: no `userType: "human"`, machine prompts marked by
/// promptSource, a marker record for interruptions, and no duration fields.
final class ClaudeTranscriptSpanTests: XCTestCase {
    private var root: URL!
    private let now = Date()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-span-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func stamp(_ offset: Double) -> String { ISO8601.withFractional.string(from: now.addingTimeInterval(offset)) }
    private func user(_ id: String, at offset: Double, content: Any = "a request", extra: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = ["type": "user", "sessionId": "s", "cwd": "/projects/app", "timestamp": stamp(offset), "uuid": id, "userType": "external",
                                  "message": ["role": "user", "content": content]]
        row.merge(extra) { $1 }
        return row
    }
    private func assistant(_ request: String, at offset: Double, stop: String? = nil, tool: String? = nil) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": "ok"]]
        if let tool { content.append(["type": "tool_use", "id": tool, "name": "Bash", "input": ["command": "swift test"]]) }
        var message: [String: Any] = ["id": "m-\(request)", "role": "assistant", "model": "claude-sonnet-5-5", "content": content,
                                      "usage": ["input_tokens": 10, "output_tokens": 5]]
        if let stop { message["stop_reason"] = stop }
        return ["type": "assistant", "sessionId": "s", "cwd": "/projects/app", "timestamp": stamp(offset), "requestId": request, "message": message]
    }
    private func toolResult(_ id: String, at offset: Double) -> [String: Any] {
        user("r-\(id)", at: offset, content: [["type": "tool_result", "tool_use_id": id, "content": "done"]], extra: ["toolUseResult": ["ok": true]])
    }
    private func collect(_ rows: [[String: Any]]) async throws -> ActivitySession {
        var data = Data()
        for row in rows { data.append(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])); data.append(10) }
        try data.write(to: root.appendingPathComponent("session.jsonl"))
        let collection = await ClaudeActivityCollector(root: root).collect(now: now)
        return try XCTUnwrap(collection.sessions.first)
    }

    func testARequestsSpanRunsFromWhatTriggeredItIncludingToolTime() async throws {
        let session = try await collect([
            user("p", at: 100),
            assistant("r1", at: 108, tool: "t1"),          // model answers 8 s after the prompt, asks for a tool
            toolResult("t1", at: 160),                       // the tool ran for ~50 s
            assistant("r2", at: 166, stop: "end_turn"),
        ])
        let turns = session.turns.sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns[0].durationSeconds, 8, "Prompt to its first response")
        XCTAssertEqual(turns[1].durationSeconds, 58, "From the end of the first request (108) to the end of the second (166): tool time is not lost")
        XCTAssertEqual(turns.reduce(0) { $0 + ($1.durationSeconds ?? 0) }, 66, "The run adds up to prompt-to-answer, as a Codex turn would")
    }

    func testIdleTimeBeforeAHumanPromptIsNotAttributedToTheAgent() async throws {
        let session = try await collect([
            user("p1", at: 0), assistant("r1", at: 5, stop: "end_turn"),
            user("p2", at: 3_600), assistant("r2", at: 3_610, stop: "end_turn"),
        ])
        let durations = session.turns.sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }.map(\.durationSeconds)
        XCTAssertEqual(durations, [5, 10], "An hour between prompts is the person's time")
    }

    func testAResponseWithNoTriggerHasNoInventedDuration() async throws {
        let session = try await collect([assistant("r1", at: 50, stop: "end_turn")])
        XCTAssertNil(session.turns.first?.durationSeconds, "Nothing recorded says when it began")
    }

    func testOnlyExplicitHumanMarkersCountAndMachinePromptsDoNot() async throws {
        let session = try await collect([
            user("a", at: 0, extra: ["turnOrigin": "human"]),
            user("b", at: 1, extra: ["promptSource": "sdk"]),
            user("c", at: 2, extra: ["turnOrigin": "sdk"]),
            user("d", at: 3),
            assistant("r1", at: 10, stop: "end_turn"),
        ])
        let turn = try XCTUnwrap(session.turns.first)
        XCTAssertEqual(turn.promptCount, 4, "Four prompt records")
        XCTAssertEqual(turn.humanPromptCount, 1, "One says a person wrote it; unmarked prompts stay unclassified")
    }

    func testAnInterruptMarkerMarksTheRequestInterruptedAndIsNotAPrompt() async throws {
        let session = try await collect([
            user("p", at: 0), assistant("r1", at: 6, tool: "t1"),
            user("stop", at: 20, content: [["type": "text", "text": "[Request interrupted by user for tool use]"]]),
        ])
        let turn = try XCTUnwrap(session.turns.first { $0.id.contains("claude-request:") })
        XCTAssertEqual(turn.status, "interrupted")
        XCTAssertEqual(session.turns.filter { $0.id.contains("pending-prompts") }.count, 0, "The marker is not counted as a prompt")
        let done = try await collect([user("p", at: 0), assistant("r1", at: 6, stop: "end_turn"), user("stop", at: 9, content: "[Request interrupted by user]")])
        XCTAssertEqual(done.turns.first { $0.id.contains("claude-request:") }?.status, "completed", "A finished request isn't relabelled")
    }
}
