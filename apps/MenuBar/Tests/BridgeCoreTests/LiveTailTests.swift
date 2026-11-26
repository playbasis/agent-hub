import XCTest
@testable import BridgeCore

/// Invented records in temporary files. The tail must follow appends, never
/// re-read what it has consumed, and never show content.
final class LiveTailTests: XCTestCase {
    private var directory: URL!
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-tail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func iso(_ offset: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: base.addingTimeInterval(offset))
    }

    private func codexLine(_ id: String, at offset: TimeInterval, status: String = "completed", exit: Int = 0, padding: Int = 0) -> Data {
        var item: [String: Any] = ["type": "CommandExecution", "id": id, "command": ["swift", "test"], "status": status, "exit_code": exit]
        if padding > 0 { item["aggregated_output"] = String(repeating: "P", count: padding) }
        let object: [String: Any] = ["type": "event_msg", "timestamp": iso(offset), "payload": [
            "type": "item_completed", "turn_id": "t1", "item": item,
            "started_at_ms": Int((base.timeIntervalSince1970 + offset - 1) * 1_000), "completed_at_ms": Int((base.timeIntervalSince1970 + offset) * 1_000)]]
        return try! JSONSerialization.data(withJSONObject: object) + Data([10])
    }

    private func claudeLine(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) + Data([10]) }

    private func create(_ name: String, _ data: Data = Data()) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func first(_ tail: LiveTail, _ sources: [LiveTailSource], _ now: Date) async throws -> LiveTailLane {
        let snapshot = await tail.poll(sources: sources, now: now)
        return try XCTUnwrap(snapshot.lanes.first)
    }

    private func source(_ url: URL, id: String = "codex:s", provider: AgentName = .codex) -> LiveTailSource {
        LiveTailSource(sessionID: id, provider: provider, url: url)
    }

    func testCoverageNoticeDistinguishesSkippedInputFromExpiredEntries() {
        var lane = LiveTailLane(sessionID: "codex:s", provider: .codex, status: .watching,
                                moments: [], lastWrittenAt: nil, lastCheckedAt: nil, evicted: 0, skippedStretches: 0)
        XCTAssertNil(lane.coverageNotice)
        lane.evicted = 1
        XCTAssertEqual(lane.coverageNotice, "Earlier activity is no longer shown.")
        lane.skippedStretches = 1
        XCTAssertEqual(lane.coverageNotice, "Some activity was skipped or is no longer shown.")
    }

    func testFollowsAppendsWithoutDuplicates() async throws {
        let url = try create("a.jsonl", codexLine("c1", at: 0))
        let tail = LiveTail()
        var snapshot = await tail.poll(sources: [source(url)], now: base.addingTimeInterval(1))
        XCTAssertEqual(snapshot.lanes.first?.moments.map(\.id), ["codex:t1:c1"])
        XCTAssertEqual(snapshot.lanes.first?.status, .watching)

        try append(codexLine("c2", at: 2) + codexLine("c3", at: 3, status: "failed"), to: url)
        snapshot = await tail.poll(sources: [source(url)], now: base.addingTimeInterval(4))
        XCTAssertEqual(snapshot.lanes.first?.moments.map(\.id), ["codex:t1:c1", "codex:t1:c2", "codex:t1:c3"])
        XCTAssertEqual(snapshot.lanes.first?.moments.last?.outcome, .failed)

        let unchanged = await tail.poll(sources: [source(url)], now: base.addingTimeInterval(5))
        XCTAssertEqual(unchanged.lanes.first?.moments.count, 3)
        XCTAssertEqual(unchanged.lanes.first?.lastCheckedAt, base.addingTimeInterval(5), "Checking with nothing new still records that it looked")
    }

    func testDuplicateSourcesDoNotConsumeLaneCapacity() async throws {
        let firstFile = try create("first.jsonl", codexLine("a", at: 0))
        let secondFile = try create("second.jsonl", codexLine("b", at: 1))
        var limits = LiveTail.Limits(); limits.maximumSources = 2
        let tail = LiveTail(limits: limits)
        let first = source(firstFile, id: "codex:first")
        let second = source(secondFile, id: "codex:second")
        let snapshot = await tail.poll(sources: [first, first, second], now: base.addingTimeInterval(2))
        XCTAssertEqual(snapshot.lanes.map(\.sessionID), ["codex:first", "codex:second"])
        XCTAssertEqual(snapshot.lanes.map(\.status), [.watching, .watching])
    }

    func testConflictingSourceIdentityIsUnavailableInEitherOrder() async throws {
        let first = source(try create("a.jsonl", codexLine("a", at: 0)), id: "codex:shared")
        let other = source(try create("b.jsonl", codexLine("b", at: 1)), id: "codex:shared")
        let tail = LiveTail()
        _ = await tail.poll(sources: [first], now: base.addingTimeInterval(2))
        for inputs in [[first, other], [other, first]] {
            let snapshot = await tail.poll(sources: inputs, now: base.addingTimeInterval(3))
            XCTAssertEqual(snapshot.lanes.count, 1)
            XCTAssertEqual(snapshot.lanes[0].status, .unavailable)
            XCTAssertEqual(snapshot.lanes[0].provider, .none)
            XCTAssertTrue(snapshot.lanes[0].moments.isEmpty)
            let followed = await tail.followedSessionIDs
            XCTAssertTrue(followed.isEmpty)
        }
    }

    func testChangingProviderForSamePathRebuildsParserAndLane() async throws {
        let url = try create("shared.jsonl", codexLine("c1", at: 0))
        let tail = LiveTail()
        let id = "session"
        let initial = try await first(tail, [source(url, id: id, provider: .codex)], base.addingTimeInterval(1))
        XCTAssertEqual(initial.provider, .codex)
        let use: [String: Any] = ["type": "assistant", "uuid": "a1", "requestId": "r1", "timestamp": iso(2),
            "message": ["role": "assistant", "content": [["type": "tool_use", "id": "tu1", "name": "Bash", "input": [:]]]]]
        try append(claudeLine(use), to: url)
        let remapped = try await first(tail, [source(url, id: id, provider: .claude)], base.addingTimeInterval(3))
        XCTAssertEqual(remapped.provider, .claude)
        XCTAssertTrue(remapped.moments.contains { $0.id == "claude:tool:tu1" })
        XCTAssertFalse(remapped.moments.contains { $0.id == "codex:t1:c1" })
    }

    func testHalfWrittenLineWaitsForItsEnd() async throws {
        let whole = codexLine("c1", at: 0)
        let cut = whole.count / 2
        let url = try create("p.jsonl", whole.prefix(cut))
        let tail = LiveTail()
        var snapshot = await tail.poll(sources: [source(url)], now: base)
        XCTAssertTrue(snapshot.lanes[0].moments.isEmpty)
        try append(whole.suffix(from: cut), to: url)
        snapshot = await tail.poll(sources: [source(url)], now: base.addingTimeInterval(1))
        XCTAssertEqual(snapshot.lanes[0].moments.count, 1, "A line split across two polls is read once, whole")
        XCTAssertEqual(snapshot.lanes[0].skippedStretches, 0)
    }

    func testAttachingToALargeFileStartsAtItsEndWithoutHalfALine() async throws {
        var data = Data()
        for index in 0..<200 { data += codexLine("c\(index)", at: Double(index)) }
        let url = try create("big.jsonl", data)
        var limits = LiveTail.Limits(); limits.initialBytes = 2_000
        let tail = LiveTail(limits: limits)
        let lane = try await first(tail, [source(url)], base.addingTimeInterval(300))
        XCTAssertFalse(lane.moments.isEmpty)
        XCTAssertLessThan(lane.moments.count, 20)
        XCTAssertEqual(lane.moments.last?.id, "codex:t1:c199")
        XCTAssertFalse(lane.moments.contains { $0.kind == .gap }, "Not showing older history is not a gap in what was followed")
    }

    /// The backfill of a newly followed file is bigger than one poll's budget.
    /// It used to be read one chunk at a time: the second poll then saw a
    /// "burst", skipped ahead and recorded a gap, so every lane opened with
    /// "Some records were skipped here".
    func testABackfillLargerThanOnePollIsReadWholeWithoutAFalseGap() async throws {
        var data = Data()
        for index in 0..<300 { data += codexLine("c\(index)", at: Double(index)) }
        let url = try create("backfill.jsonl", data)
        var limits = LiveTail.Limits(); limits.bytesPerPoll = 4_000; limits.initialBytes = 1_000_000
        let tail = LiveTail(limits: limits)
        let first = try await self.first(tail, [source(url)], base.addingTimeInterval(300))
        XCTAssertEqual(first.moments.filter { $0.kind == .tool }.count, 300, "Every record in the backfill is read in the first look")
        XCTAssertEqual(first.skippedStretches, 0)
        XCTAssertFalse(first.moments.contains { $0.kind == .gap })
        let second = try await self.first(tail, [source(url)], base.addingTimeInterval(302))
        XCTAssertEqual(second.skippedStretches, 0, "Nothing is skipped on the next poll either")
        XCTAssertFalse(second.moments.contains { $0.kind == .gap })
        XCTAssertEqual(second.moments.filter { $0.kind == .tool }.count, 300, "And nothing is read twice")
    }

    func testTheTailKeepsAsMuchAsTheLongestWindowAndDrawsIt() async throws {
        var data = Data()
        for index in 0..<40 { data += codexLine("c\(index)", at: Double(index) * 150) } // one every 2.5 minutes for ~100 minutes
        let url = try create("long.jsonl", data)
        let tail = LiveTail()
        let lane = try await first(tail, [source(url)], base.addingTimeInterval(40 * 150))
        XCTAssertEqual(lane.moments.filter { $0.kind == .tool }.count, 40, "Ninety-plus minutes are held, so the 2 hours view has something to show")
        let marks = TraceLayout.marks(moments: lane.moments, now: base.addingTimeInterval(40 * 150), window: .twoHours, width: 1_000)
        XCTAssertGreaterThan(marks.map(\.x).min() ?? 1_000, -1)
        XCTAssertLessThan(marks.first?.x ?? 1_000, 200, "The oldest record (100 minutes back of 120) sits at about 17% across, not squeezed against the right edge")
    }

    func testAnAppendLargerThanTheBudgetIsSkippedAndShownAsAGap() async throws {
        let url = try create("fast.jsonl", codexLine("c0", at: 0))
        var limits = LiveTail.Limits(); limits.bytesPerPoll = 1_500
        let tail = LiveTail(limits: limits)
        _ = await tail.poll(sources: [source(url)], now: base)
        var burst = Data()
        for index in 1...60 { burst += codexLine("c\(index)", at: Double(index)) }
        try append(burst, to: url)
        let lane = try await first(tail, [source(url)], base.addingTimeInterval(61))
        XCTAssertEqual(lane.skippedStretches, 1)
        XCTAssertTrue(lane.moments.contains { $0.kind == .gap })
        XCTAssertEqual(lane.moments.last(where: { $0.kind == .tool })?.id, "codex:t1:c60", "The newest records are the ones kept")
    }

    func testReplacedOrTruncatedFileRestartsAndSaysSo() async throws {
        let url = try create("r.jsonl", codexLine("c1", at: 0) + codexLine("c2", at: 1))
        let tail = LiveTail()
        _ = await tail.poll(sources: [source(url)], now: base)
        try codexLine("n1", at: 5).write(to: url)   // shorter than before
        let lane = try await first(tail, [source(url)], base.addingTimeInterval(6))
        XCTAssertEqual(lane.moments.filter { $0.kind == .tool }.map(\.id), ["codex:t1:n1"])
        XCTAssertEqual(lane.skippedStretches, 1)
        XCTAssertTrue(lane.moments.contains { $0.kind == .gap })
    }

    func testUnsafeOrMissingFilesAreUnavailableAndKeepWhatWasRead() async throws {
        let url = try create("m.jsonl", codexLine("c1", at: 0))
        let tail = LiveTail()
        _ = await tail.poll(sources: [source(url)], now: base)
        try FileManager.default.removeItem(at: url)
        var lane = try await first(tail, [source(url)], base.addingTimeInterval(30))
        XCTAssertEqual(lane.status, .unavailable)
        XCTAssertEqual(lane.moments.count, 1)
        XCTAssertEqual(lane.lastCheckedAt, base, "A failed look is not recorded as a check")
        XCTAssertEqual(lane.observations(now: base.addingTimeInterval(200)).first?.text, "Live file unavailable; showing last recorded events")

        let real = try create("real.jsonl", codexLine("c9", at: 0))
        let link = directory.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        lane = try await first(LiveTail(), [source(link, id: "codex:l")], base)
        XCTAssertEqual(lane.status, .unavailable, "A link is never followed")
        XCTAssertTrue(lane.moments.isEmpty)
        XCTAssertEqual(lane.observations(now: base).first?.text, "Live file unavailable")
    }

    func testOversizeLineBecomesAGapAndIsSkippedToItsEnd() async throws {
        let url = try create("o.jsonl", codexLine("c1", at: 0))
        let tail = LiveTail()
        _ = await tail.poll(sources: [source(url)], now: base)
        try append(Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"item_completed\",\"x\":\"".utf8) + Data(repeating: 65, count: 200 * 1_024), to: url)
        var lane = try await first(tail, [source(url)], base.addingTimeInterval(1))
        XCTAssertFalse(lane.moments.contains { $0.kind == .gap }, "Still inside the size limit: wait for the end of the line")
        for round in 2...6 {
            try append(Data(repeating: 65, count: 200 * 1_024), to: url)
            lane = try await first(tail, [source(url)], base.addingTimeInterval(Double(round)))
        }
        XCTAssertTrue(lane.moments.contains { $0.kind == .gap }, "Past 1 MiB without an end, the line is given up on")
        try append(Data("\"}}\n".utf8) + codexLine("c2", at: 9), to: url)
        lane = try await first(tail, [source(url)], base.addingTimeInterval(10))
        XCTAssertTrue(lane.moments.contains { $0.id == "codex:t1:c2" }, "Reading resumes at the next line")
        XCTAssertEqual(lane.moments.filter { $0.kind == .tool }.count, 2)
    }

    func testClaudeOpenCallClosesAcrossPolls() async throws {
        let use: [String: Any] = ["type": "assistant", "uuid": "a1", "requestId": "r1", "timestamp": iso(0),
            "message": ["role": "assistant", "content": [["type": "tool_use", "id": "tu1", "name": "Bash", "input": ["command": "PRIVATE"]]]]]
        let url = try create("c.jsonl", claudeLine(use))
        let tail = LiveTail()
        var lane = try await first(tail, [source(url, id: "claude:s", provider: .claude)], base.addingTimeInterval(130))
        XCTAssertEqual(lane.moments.first { $0.id == "claude:tool:tu1" }?.outcome, .open)
        XCTAssertEqual(lane.observations(now: base.addingTimeInterval(130)).first?.text, "Bash call open for 2m 10s: running, or waiting for approval")

        let result: [String: Any] = ["type": "user", "uuid": "u1", "timestamp": iso(140),
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "tu1", "is_error": true, "content": "PRIVATE"]]]]
        try append(claudeLine(result), to: url)
        lane = try await first(tail, [source(url, id: "claude:s", provider: .claude)], base.addingTimeInterval(141))
        let call = try XCTUnwrap(lane.moments.first { $0.id == "claude:tool:tu1" })
        XCTAssertEqual(call.outcome, .failed)
        XCTAssertNotNil(call.endedAt)
        XCTAssertFalse(String(describing: lane).contains("PRIVATE"))
    }

    func testOnlyListedSourcesAreFollowedAndTheNumberIsBounded() async throws {
        var urls: [LiveTailSource] = []
        for index in 0..<12 { urls.append(source(try create("s\(index).jsonl", codexLine("c", at: 0)), id: "codex:s\(index)")) }
        let tail = LiveTail()
        var snapshot = await tail.poll(sources: urls, now: base)
        XCTAssertEqual(snapshot.lanes.count, 8)
        let followed = await tail.followedSessionIDs
        XCTAssertEqual(followed.count, 8)
        snapshot = await tail.poll(sources: [urls[0]], now: base.addingTimeInterval(1))
        let afterwards = await tail.followedSessionIDs
        XCTAssertEqual(afterwards, ["codex:s0"], "A session that is no longer shown is forgotten")
        XCTAssertEqual(snapshot.lanes.count, 1)
        await tail.reset()
        let empty = await tail.followedSessionIDs
        XCTAssertTrue(empty.isEmpty)
    }

    func testSilenceIsSeparatedFromNotLooking() async throws {
        let url = try create("q.jsonl", codexLine("c1", at: 0))
        try FileManager.default.setAttributes([.modificationDate: base], ofItemAtPath: url.path)
        let tail = LiveTail()
        let lane = try await first(tail, [source(url)], base.addingTimeInterval(200))
        XCTAssertEqual(lane.lastWrittenAt?.timeIntervalSince1970 ?? 0, base.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(lane.observations(now: base.addingTimeInterval(200)).last?.text, "No new record for 3m 20s · checked 0s ago")
    }

    func testMemoryStaysInsideTheRingBounds() async throws {
        var limits = LiveTail.Limits(); limits.ringCapacity = 50
        let url = try create("ring.jsonl")
        let tail = LiveTail(limits: limits)
        _ = await tail.poll(sources: [source(url)], now: base)
        for round in 0..<10 {
            var chunk = Data()
            for index in 0..<40 { chunk += codexLine("r\(round)-\(index)", at: Double(round * 40 + index)) }
            try append(chunk, to: url)
            _ = await tail.poll(sources: [source(url)], now: base.addingTimeInterval(Double(round * 40 + 40)))
        }
        let lane = try await first(tail, [source(url)], base.addingTimeInterval(400))
        XCTAssertLessThanOrEqual(lane.moments.count, 50)
        XCTAssertGreaterThan(lane.evicted, 300)
    }

    func testAPollThatFindsNothingNewHasTheSameContent() async throws {
        let url = try create("same.jsonl", codexLine("c1", at: 0))
        let tail = LiveTail()
        let first = await tail.poll(sources: [source(url)], now: base)
        let second = await tail.poll(sources: [source(url)], now: base.addingTimeInterval(2))
        XCTAssertNotEqual(first, second, "Only the time it was checked differs")
        XCTAssertTrue(first.sameContent(as: second))
        try append(codexLine("c2", at: 3), to: url)
        let third = await tail.poll(sources: [source(url)], now: base.addingTimeInterval(4))
        XCTAssertFalse(second.sameContent(as: third))
    }
}

extension LiveTailTests {
    func testTailBuildsThePlanAndGoalFromWhateverItFollows() async throws {
        let args = String(decoding: try JSONSerialization.data(withJSONObject: ["plan": [["step": "One", "status": "completed"], ["step": "Two", "status": "in_progress"]]]), as: UTF8.self)
        let plan: [String: Any] = ["type": "response_item", "timestamp": iso(10), "payload": ["type": "function_call", "name": "update_plan", "call_id": "p", "arguments": args]]
        let goal: [String: Any] = ["type": "event_msg", "timestamp": iso(12), "payload": ["type": "thread_goal_updated",
            "goal": ["status": "active", "tokensUsed": 5, "timeUsedSeconds": 60]]]
        let url = try create("plan.jsonl", claudeLine(plan) + claudeLine(goal) + codexLine("c1", at: 14))
        let tail = LiveTail()
        var lane = try await first(tail, [source(url)], base.addingTimeInterval(20))
        XCTAssertEqual(lane.plan?.total, 2)
        XCTAssertEqual(lane.plan?.done, 1)
        XCTAssertEqual(lane.goal?.status, "active")
        XCTAssertEqual(lane.moments.filter { $0.kind == .plan }.count, 1)

        let revised = ["plan": [["step": "One", "status": "completed"], ["step": "Two", "status": "completed"], ["step": "Three", "status": "pending"]]]
        let again: [String: Any] = ["type": "response_item", "timestamp": iso(30), "payload": ["type": "function_call", "name": "update_plan", "call_id": "q",
            "arguments": String(decoding: try JSONSerialization.data(withJSONObject: revised), as: UTF8.self)]]
        try append(claudeLine(again), to: url)
        lane = try await first(tail, [source(url)], base.addingTimeInterval(31))
        XCTAssertEqual(lane.plan?.total, 3)
        XCTAssertEqual(lane.plan?.revisions.map(\.kind), [.declared, .stepsAdded, .stepDone])
        let before = lane
        let quiet = try await first(tail, [source(url)], base.addingTimeInterval(33))
        XCTAssertTrue(before.sameContent(as: quiet))
    }
}
