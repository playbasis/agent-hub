import Foundation
import XCTest
@testable import BridgeCore

/// Grok Build as a full member of the Hub: its runs, tokens, plan, sign-in and
/// place in the team. The records are shaped like Grok Build 2.0's own output.
final class GrokSupportTests: XCTestCase {
    private let session = "0a1b2c3d-1111-4222-8333-444455556666"
    private let turn = "11111111-2222-4333-8444-555555555555"
    private let now = Date(timeIntervalSince1970: 1_798_200_000)

    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-grok-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func parse(_ lines: [String]) -> GrokJSONParser.Parsed {
        GrokJSONParser.parse(lines.joined(separator: "\n"), requestedModel: "grok-4.7", requestedEffort: "high", sandbox: nil, permissionMode: nil)
    }

    private let end = #"{"type":"end","stopReason":"end_turn","sessionId":"s","requestId":"r","usage":{"input_tokens":100,"cache_read_input_tokens":900,"output_tokens":50,"reasoning_tokens":20,"total_tokens":1050},"num_turns":1,"modelUsage":{"grok-4.7":{}}}"#

    // MARK: Runs

    func testStreamJoinsTextAndKeepsThoughtsAndZeroUsageOut() {
        let parsed = parse([
            #"{"type":"thought","data":"private thinking"}"#,
            #"{"type":"text","data":"Reading "}"#, #"{"type":"text","data":"the file."}"#,
            #"{"type":"tool_call","toolCallId":"t1","toolName":"Read","status":"pending"}"#,
            #"{"type":"tool_call_update","toolCallId":"t1","status":null}"#,
            #"{"type":"tool_call_update","toolCallId":"t1","status":"completed"}"#,
            #"{"type":"usage","usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0}}"#,
            #"{"type":"text","data":"It says hello."}"#, end,
        ])
        XCTAssertEqual(parsed.output, "Reading the file.\n\nIt says hello.")
        XCTAssertNil(parsed.failure)
        XCTAssertEqual(parsed.sessionID, "s")
        XCTAssertEqual(parsed.telemetry.tools.map(\.status), ["completed"])
        XCTAssertEqual(parsed.telemetry.usage.total, 1_050)
        XCTAssertEqual(parsed.telemetry.usage.cachedInput, 900)
        XCTAssertEqual(parsed.telemetry.identity.resolvedModel, "grok-4.7")
        XCTAssertEqual(parsed.telemetry.completeness, .complete)
    }

    func testAnythingButAFinishedTurnIsAFailure() {
        XCTAssertEqual(parse([#"{"type":"error","message":"No allowance left"}"#]).failure, "No allowance left")
        XCTAssertNotNil(parse([end.replacingOccurrences(of: "end_turn", with: "cancelled")]).failure)
        XCTAssertNotNil(parse([end.replacingOccurrences(of: "end_turn", with: "something_new")]).failure)
        let partial = parse([end.replacingOccurrences(of: #""num_turns":1"#, with: #""usage_is_incomplete":true"#)])
        XCTAssertEqual(partial.telemetry.completeness, .partial)
    }

    func testSeveralModelsAreNotReportedAsOne() {
        let two = parse([end.replacingOccurrences(of: #"{"grok-4.7":{}}"#, with: #"{"grok-a":{},"grok-b":{}}"#)])
        XCTAssertNil(two.telemetry.identity.resolvedModel)
    }

    func testARefusedToolCallFailsTheRunButTalkingAboutPermissionsDoesNot() async throws {
        let root = try temp(), shim = root.appendingPathComponent("grok")
        var configuration = try BridgeConfiguration.makeDefault().agents
        configuration.grokCommand = shim.path
        XCTAssertEqual(configuration.grokModel, "grok-4.7")
        func run(stderr: String) async throws -> AgentResult {
            let text = #"{"type":"text","data":"That endpoint returns permission denied."}"#
            try "#!/bin/sh\nprintf '%s\\n' '\(text)' '\(end)'\nprintf '%s\\n' '\(stderr)' >&2\n"
                .write(to: shim, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shim.path)
            return try await GrokRunner(configuration: configuration).run(project: root, prompt: "Hi", nativeSessionID: nil, bridgeSessionID: UUID().uuidString)
        }
        let answered = try await run(stderr: "Grok 4.7 has no effort levels; ignoring --effort")
        XCTAssertTrue(answered.success, answered.error ?? "")
        XCTAssertTrue(answered.telemetry.warnings.contains { $0.contains("no effort setting") })
        let refused = try await run(stderr: "permission required: Edit a.txt was not run, as a headless run cannot ask for approval")
        XCTAssertFalse(refused.success)
        XCTAssertTrue(refused.error?.contains("Edit a.txt") == true)
    }

    // MARK: Tokens

    private func usageFile(turns: Int = 1, total: Int = 1_050) -> String {
        let counts = #""inputTokens":1000,"outputTokens":50,"cachedReadTokens":900,"cacheCreationTokens":0,"reasoningTokens":20,"totalTokens":\#(total),"modelCalls":3"#
        return #"{"sessionId":"\#(session)","updatedAt":"2026-12-25T05:00:09.123456+00:00","session":{\#(counts),"turnCount":\#(turns)},"turns":[{"turnNumber":1,"turnId":"\#(turn)","endedAt":"2026-12-25T05:00:09.123456+00:00",\#(counts),"primaryModelId":"grok-4.7","modelUsage":{"grok-4.7":{\#(counts)}}}]}"#
    }

    private func grokHome(_ usage: String) throws -> URL {
        let home = try temp(), folder = home.appendingPathComponent("agent-host/sessions/\(session)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("logs"), withIntermediateDirectories: true)
        try usage.write(to: folder.appendingPathComponent("usage.json"), atomically: true, encoding: .utf8)
        try #"{"schemaVersion":1,"createdAtMs":1798174800000,"workspacePaths":["/work/shop"]}"#
            .write(to: folder.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
        try #"{"ts":"2026-12-25T05:00:01.000Z","msg":"agent-host live turn started","ctx":{"turn_id":"\#(turn)"}}"#
            .write(to: home.appendingPathComponent("logs/unified.jsonl"), atomically: true, encoding: .utf8)
        return home
    }

    func testCollectorCountsEachTurnOnceWithItsModelAndTimes() async throws {
        let collected = await GrokActivityCollector(home: try grokHome(usageFile())).collect(now: now)
        let result = try XCTUnwrap(collected), found = try XCTUnwrap(result.sessions.first), first = try XCTUnwrap(found.turns.first)
        XCTAssertEqual(result.health.status, "ok")
        XCTAssertEqual(found.id, "grok:\(session)")
        XCTAssertEqual(found.projectPath, "/work/shop")
        XCTAssertTrue(found.title.hasPrefix("shop"))
        XCTAssertTrue(found.historyComplete)
        XCTAssertEqual(first.id, "grok:turn:\(turn)")
        XCTAssertEqual(first.durationSeconds ?? 0, 8.123, accuracy: 0.01)
        XCTAssertEqual(first.usage.input, 100, "cache reads are kept out of new input")
        XCTAssertEqual(first.usage.cachedInput, 900)
        XCTAssertEqual(first.usage.total, 1_050)
        XCTAssertEqual(first.modelSteps?.map(\.model), ["grok-4.7"])
        XCTAssertNotEqual(first.modelStepsComplete, true, "one record stands for three requests")
        XCTAssertNotNil(ActivityAnalytics.composition(usages: [first.usage]))
    }

    func testCollectorKeepsATotalItCannotSplitAndMarksMissingTurns() async throws {
        let collected = await GrokActivityCollector(home: try grokHome(usageFile(turns: 4, total: 5_000))).collect(now: now)
        let found = try XCTUnwrap(collected?.sessions.first)
        XCTAssertFalse(found.historyComplete)
        XCTAssertEqual(found.turns.first?.usage.total, 5_000)
        XCTAssertNil(found.turns.first?.usage.input)
    }

    func testAMacWithoutGrokHasNoGrokSourceAndADamagedFileIsNamed() async throws {
        let absent = await GrokActivityCollector(home: try temp().appendingPathComponent("none")).collect(now: now)
        XCTAssertNil(absent)
        let damaged = await GrokActivityCollector(home: try grokHome("{not json")).collect(now: now)
        XCTAssertEqual(damaged?.health.status, "partial")
        XCTAssertEqual(damaged?.sessions.count, 0)
    }

    func testCollectorNeverFollowsALinkedUsageFile() async throws {
        let home = try grokHome(usageFile()), file = home.appendingPathComponent("agent-host/sessions/\(session)/usage.json")
        let elsewhere = home.appendingPathComponent("elsewhere.json")
        try FileManager.default.moveItem(at: file, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)
        let collected = await GrokActivityCollector(home: home).collect(now: now)
        XCTAssertEqual(collected?.sessions.count, 0)
    }

    // MARK: Plan and sign-in

    func testPlanUsageIsReadAndAUsedUpPlanStops() {
        let json = #"{"status":"ok","plan":"Free","period":null,"usedPercent":2.5,"resetsAt":"2027-01-23T07:40:56Z","payAsYouGo":{"mode":"disabled"}}"#
        let fresh = GrokUsageParser.estimate(stdout: json, stderr: "", now: now)
        XCTAssertEqual(fresh.source, .live)
        XCTAssertEqual(fresh.planName, "Grok Free")
        XCTAssertEqual(fresh.windows.first?.usedRatio ?? 0, 0.025, accuracy: 0.0001)
        XCTAssertNotNil(fresh.windows.first?.resetAt)
        XCTAssertTrue(fresh.available)
        XCTAssertFalse(GrokUsageParser.estimate(stdout: json.replacingOccurrences(of: "2.5", with: "100"), stderr: "", now: now).available)
        let signedOut = GrokUsageParser.estimate(stdout: "", stderr: "Not logged in", now: now)
        XCTAssertFalse(signedOut.available)
        XCTAssertEqual(signedOut.source, .unavailable)
    }

    func testSignInStateComesFromGroksOwnAnswer() {
        let linked = GrokAccountParser.status(#"{"status":"authenticated","isAuthenticated":true,"userInfo":{"email":"person@example.com"}}"#, cliVersion: "2.0.25")
        XCTAssertTrue(linked.linked)
        XCTAssertTrue(linked.isSubscription)
        XCTAssertEqual(linked.email, "person@example.com")
        XCTAssertFalse(GrokAccountParser.status("Not logged in: no credentials", cliVersion: nil).linked)
        XCTAssertTrue(LinkedProvider.grok.isOptional)
        XCTAssertFalse(LinkedProvider.claude.isOptional)
    }

    // MARK: Team

    func testGrokIsAMemberOnlyWhenIncludedAndOldRoomsStayAsTheyWere() throws {
        let configuration = try BridgeConfiguration.makeDefault()
        let without = RoomSettings(configuration: configuration, geminiAvailable: true)
        XCTAssertEqual(without.members, ["Claude", "Codex", "Gemini"])
        var with = RoomSettings(configuration: configuration, geminiAvailable: true, grokAvailable: true)
        XCTAssertEqual(with.workers, ["Claude", "Codex", "Grok"])
        XCTAssertEqual(with.grokModel, "grok-4.7")
        with.leadProvider = "Grok"
        XCTAssertNoThrow(try with.validate())
        XCTAssertEqual(with.selectedLeadModel, "grok-4.7")
        with.grokModel = nil
        XCTAssertThrowsError(try with.validate(), "Grok cannot lead a room it is not in")

        var saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: BridgeJSON.encoder.encode(without)) as? [String: Any])
        saved["grokModel"] = nil; saved["grok_model"] = nil
        let old = try BridgeJSON.decoder.decode(RoomSettings.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertFalse(old.includesGrok)

        let task = RoomWork(id: "a", owner: "Grok", kind: .implement, title: "a", prompt: "Build it", dependsOn: [])
        let plan = RoomPlan(mode: .implement, message: "Build", contract: "", tasks: [task])
        XCTAssertThrowsError(try plan.validate(project: "/p", discussionOnly: false))
        XCTAssertNoThrow(try plan.validate(project: "/p", discussionOnly: false, workers: ["Claude", "Codex", "Grok"]))
    }

    func testGrokWorkerKeepsThePromptOffTheCommandLineAndItsPermissionsNative() async throws {
        let root = try temp(), shim = root.appendingPathComponent("grok")
        try """
        #!/bin/sh
        printf '%s\\n' "$@" > args.txt
        cat > prompt.txt
        printf '%s\\n' '{"type":"available_commands"}' '{"type":"tool_call","toolCallId":"t1","toolName":"Read","status":"pending"}' '{"type":"text","data":"Done."}' '\(end)'
        echo 'permission required: Edit a.txt was not run, as a headless run cannot ask for approval' >&2
        """.write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shim.path)
        var configuration = try BridgeConfiguration.makeDefault()
        configuration.agents.grokCommand = shim.path
        let settings = RoomSettings(configuration: configuration, geminiAvailable: false, grokAvailable: true)
        let events = EventLog()
        let task = RoomWork(id: "a", owner: "Grok", kind: .implement, title: "a", prompt: "Build the shelf page", dependsOn: [])
        let reply = try await LiveRoomProvider(configuration: configuration, settings: settings)
            .execute(task: task, contract: "", history: [], project: root) { await events.add($0) }
        XCTAssertEqual(reply.model, "grok-4.7")
        XCTAssertTrue(reply.text.hasPrefix("Grok's own permissions refused a tool call"), "First, so truncation cannot drop it")
        XCTAssertTrue(reply.text.hasSuffix("Done."))
        XCTAssertTrue(reply.incomplete)
        let arguments = try String(contentsOf: root.appendingPathComponent("args.txt"), encoding: .utf8)
        XCTAssertTrue(arguments.contains("--model\ngrok-4.7\n"))
        XCTAssertFalse(arguments.contains("shelf page"))
        for forbidden in ["--always-approve", "--permission-mode", "--sandbox", "--no-memory"] { XCTAssertFalse(arguments.contains(forbidden), forbidden) }
        let prompt = try String(contentsOf: root.appendingPathComponent("prompt.txt"), encoding: .utf8)
        XCTAssertTrue(prompt.contains("Build the shelf page"))
        XCTAssertTrue(prompt.contains("a builder with no fixed area"))
        let kinds = await events.kinds
        XCTAssertEqual(kinds, ["session", "tool"])
    }

    /// Opt-in: reads the signed-in plan, which costs no Grok turn.
    func testLiveGrokPlan() async throws {
        guard ProcessInfo.processInfo.environment["BRIDGE_GROK_LIVE_PROOF"] == "1" else { throw XCTSkip("Opt-in: asks the installed Grok Build") }
        let plan = await LivePlanUsageReader(configuration: try BridgeConfiguration.makeDefault().agents).readGrok()
        XCTAssertEqual(plan.source, .live, plan.statusMessage ?? "")
        print("GROK PLAN \(plan.planName ?? "?") used=\(plan.windows.first?.usedRatio ?? -1)")
    }

    /// Opt-in: one short real Grok turn through the same path a room uses.
    func testLiveGrokReply() async throws {
        guard ProcessInfo.processInfo.environment["BRIDGE_GROK_LIVE_PROOF"] == "1" else { throw XCTSkip("Opt-in: uses the signed-in Grok plan") }
        let configuration = try BridgeConfiguration.makeDefault()
        let settings = RoomSettings(configuration: configuration, geminiAvailable: false, grokAvailable: true)
        let task = RoomWork(id: "a", owner: "Grok", kind: .inspect, title: "Check word", prompt: "Reply with the single word apricot. Use no tools.", dependsOn: [])
        let reply = try await LiveRoomProvider(configuration: configuration, settings: settings)
            .execute(task: task, contract: "", history: [], project: try temp()) { _ in }
        XCTAssertEqual(reply.model, "grok-4.7")
        XCTAssertTrue(reply.text.lowercased().contains("apricot"))
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok")
        let collected = await GrokActivityCollector(home: home).collect()
        let result = try XCTUnwrap(collected), newest = try XCTUnwrap(result.sessions.max { $0.updatedAt < $1.updatedAt })
        XCTAssertEqual(newest.turns.last?.modelSteps?.first?.model, "grok-4.7")
        XCTAssertNotNil(newest.turns.last?.startedAt)
        print("GROK SESSIONS \(result.health.status): \(result.health.message)")
        for item in result.sessions { print("GROK SESSION \(item.title) turns=\(item.turns.count) tokens=\(item.turns.compactMap(\.usage.total)) seconds=\(item.turns.map { Int($0.durationSeconds ?? -1) }) complete=\(item.historyComplete)") }
        print("GROK PROOF \(reply.model ?? "?"): \(reply.text.prefix(200))")
    }
}

private actor EventLog {
    private(set) var kinds: [String] = []
    func add(_ event: RoomActivity) { kinds.append(event.kind) }
}
