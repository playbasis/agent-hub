import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

private actor Calls {
    private(set) var batches: [[String]] = []
    private var gate: CheckedContinuation<Void, Never>?
    var holding = false
    func record(_ ids: [String]) { batches.append(ids) }
    func hold() async { holding = true; await withCheckedContinuation { gate = $0 } }
    func release() { holding = false; gate?.resume(); gate = nil }
    var count: Int { batches.count }
}

private actor SourceAvailability {
    private var available = false
    func enable() { available = true }
    func isAvailable() -> Bool { available }
}

@MainActor
final class LiveTraceControllerTests: XCTestCase {
    private var directory: URL!
    private var url: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-trace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("rollout.jsonl")
        let object: [String: Any] = ["type": "event_msg", "timestamp": ISO8601DateFormatter().string(from: Date()), "payload": [
            "type": "item_completed", "turn_id": "t1", "item": ["type": "CommandExecution", "id": "c1", "command": ["ls"], "status": "completed", "exit_code": 0],
            "started_at_ms": Int(Date().timeIntervalSince1970 * 1_000) - 500, "completed_at_ms": Int(Date().timeIntervalSince1970 * 1_000)]]
        try (JSONSerialization.data(withJSONObject: object) + Data([10])).write(to: url)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func controller(calls: Calls, tail: LiveTail = LiveTail(), enabled: Bool = true,
                            interval: Duration = .milliseconds(10), slow: Duration = .seconds(3_600),
                            available: Bool = true) -> LiveTraceController {
        let file = url!
        return LiveTraceController(tail: tail, enabled: enabled, interval: interval, slowInterval: slow) { ids in
            await calls.record(ids)
            guard available else { return nil }
            return ids.map { LiveTailSource(sessionID: $0, provider: .codex, url: file) }
        }
    }

    private func wait(_ condition: @escaping () async -> Bool, timeout: Double = 3) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if await condition() { return }; try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testFollowsWhileVisibleAndReleasesEverythingWhenHidden() async {
        let calls = Calls(); let tail = LiveTail()
        let model = controller(calls: calls, tail: tail)
        XCTAssertEqual(model.mode, .idle)
        model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        await wait { model.snapshot.lanes.first?.moments.isEmpty == false }
        XCTAssertEqual(model.mode, .live)
        XCTAssertEqual(model.snapshot.lanes.first?.sessionID, "codex:a")
        let followedWhileVisible = await tail.followedSessionIDs
        XCTAssertEqual(followedWhileVisible, ["codex:a"])

        model.update(sessionIDs: ["codex:a"], visible: false, reduceMotion: false)
        XCTAssertEqual(model.mode, .idle)
        XCTAssertTrue(model.snapshot.lanes.isEmpty, "Hidden means nothing is held")
        await wait { await tail.followedSessionIDs.isEmpty }
        let afterHide = await tail.followedSessionIDs
        XCTAssertTrue(afterHide.isEmpty)
        let seen = await calls.count
        try? await Task.sleep(for: .milliseconds(100))
        let later = await calls.count
        XCTAssertEqual(later, seen, "No polling once hidden")
    }

    func testNothingToFollowStaysIdle() async {
        let calls = Calls()
        let model = controller(calls: calls)
        model.update(sessionIDs: [], visible: true, reduceMotion: false)
        try? await Task.sleep(for: .milliseconds(60))
        let count = await calls.count
        XCTAssertEqual(count, 0)
        XCTAssertEqual(model.mode, .idle)
    }

    func testPartialSourceFallbackIsExplicitOnlyWhenNeeded() {
        let unavailable = LiveTailLane(sessionID: "codex:a", provider: .codex, status: .unavailable,
                                       moments: [], lastWrittenAt: nil, lastCheckedAt: nil, evicted: 0, skippedStretches: 0)
        var watching = unavailable; watching.status = .watching
        XCTAssertTrue(LiveTraceFallback.shouldExplain(mode: .live, lane: nil))
        XCTAssertTrue(LiveTraceFallback.shouldExplain(mode: .live, lane: unavailable))
        XCTAssertFalse(LiveTraceFallback.shouldExplain(mode: .live, lane: watching))
        XCTAssertFalse(LiveTraceFallback.shouldExplain(mode: .live, lane: nil, isEligible: false))
        XCTAssertFalse(LiveTraceFallback.shouldExplain(mode: .snapshotOnly, lane: nil))
        XCTAssertFalse(LiveTraceFallback.shouldExplain(mode: .idle, lane: nil))
    }

    func testRapidHideAndReopenKeepsNewTrace() async {
        let calls = Calls(), tail = LiveTail()
        let model = controller(calls: calls, tail: tail, interval: .milliseconds(20))
        model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        await wait { model.mode == .live }
        for _ in 0..<20 {
            model.update(sessionIDs: ["codex:a"], visible: false, reduceMotion: false)
            model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        }
        await wait { model.mode == .live && model.snapshot.lanes.first?.moments.isEmpty == false }
        XCTAssertEqual(model.mode, .live)
        XCTAssertEqual(model.snapshot.lanes.first?.sessionID, "codex:a")
        let followed = await tail.followedSessionIDs
        XCTAssertEqual(followed, ["codex:a"])
        model.stop()
    }

    func testUnreachableFilesFallBackAndRetryUntilVisibleWorkEnds() async {
        let calls = Calls()
        let model = controller(calls: calls, available: false)
        model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        await wait { model.mode == .snapshotOnly }
        XCTAssertEqual(model.mode, .snapshotOnly)
        try? await Task.sleep(for: .milliseconds(80))
        let count = await calls.count
        XCTAssertGreaterThan(count, 1, "A temporary failure must not permanently disable live following")
        model.stop()
    }

    func testUnavailableRuntimeRecoversWithoutSessionChange() async {
        let availability = SourceAvailability()
        let file = url!
        let model = LiveTraceController(tail: LiveTail(), enabled: true, interval: .milliseconds(20), slowInterval: .milliseconds(20)) { ids in
            guard await availability.isAvailable() else { return nil }
            return ids.map { LiveTailSource(sessionID: $0, provider: .codex, url: file) }
        }
        model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        await wait { model.mode == .snapshotOnly }
        XCTAssertEqual(model.mode, .snapshotOnly)
        await availability.enable()
        await wait { model.mode == .live && model.snapshot.lanes.first?.moments.isEmpty == false }
        XCTAssertEqual(model.mode, .live)
        XCTAssertEqual(model.snapshot.lanes.first?.sessionID, "codex:a")
        model.stop()
    }

    func testEmptySourceMapShowsFallbackAndRecovers() async {
        let availability = SourceAvailability()
        let file = url!
        let model = LiveTraceController(tail: LiveTail(), enabled: true, interval: .milliseconds(20), slowInterval: .milliseconds(20)) { ids in
            guard await availability.isAvailable() else { return [] }
            return ids.map { LiveTailSource(sessionID: $0, provider: .codex, url: file) }
        }
        model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        await wait { model.mode == .snapshotOnly }
        XCTAssertEqual(model.mode, .snapshotOnly, "An empty source map must not be presented as live")
        await availability.enable()
        await wait { model.mode == .live && model.snapshot.lanes.first?.moments.isEmpty == false }
        XCTAssertEqual(model.mode, .live)
        model.stop()
    }

    func testDisabledFollowingNeverTouchesFiles() async {
        let calls = Calls()
        let model = controller(calls: calls, enabled: false)
        model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        try? await Task.sleep(for: .milliseconds(60))
        let count = await calls.count
        XCTAssertEqual(count, 0)
        XCTAssertEqual(model.mode, .snapshotOnly)
        XCTAssertTrue(model.snapshot.lanes.isEmpty)
    }

    func testRepeatedIdenticalUpdatesDoNotRestartTheLoop() async {
        let calls = Calls()
        let model = controller(calls: calls, interval: .seconds(3_600))
        for _ in 0..<5 { model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false) }
        await wait { await calls.count >= 1 }
        try? await Task.sleep(for: .milliseconds(60))
        let count = await calls.count
        XCTAssertEqual(count, 1)
        model.update(sessionIDs: ["codex:a", "codex:b"], visible: true, reduceMotion: false)
        await wait { await calls.count >= 2 }
        let batches = await calls.batches
        XCTAssertEqual(batches.last, ["codex:a", "codex:b"], "A changed set starts following the new one")
        model.stop()
    }

    func testReduceMotionSlowsTheLoop() async {
        let fast = Calls(); let slow = Calls()
        let quick = controller(calls: fast)
        let calm = controller(calls: slow)
        quick.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        calm.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: true)
        try? await Task.sleep(for: .milliseconds(250))
        let quickCount = await fast.count, calmCount = await slow.count
        XCTAssertGreaterThan(quickCount, 3)
        XCTAssertEqual(calmCount, 1)
        quick.stop(); calm.stop()
    }

    func testAPollThatFinishesAfterHidingIsDiscarded() async {
        let calls = Calls()
        let file = url!
        let tail = LiveTail()
        let model = LiveTraceController(tail: tail, enabled: true, interval: .seconds(3_600), slowInterval: .seconds(3_600)) { ids in
            await calls.hold()
            return ids.map { LiveTailSource(sessionID: $0, provider: .codex, url: file) }
        }
        model.update(sessionIDs: ["codex:a"], visible: true, reduceMotion: false)
        await wait { await calls.holding }
        model.update(sessionIDs: ["codex:a"], visible: false, reduceMotion: false)
        await calls.release()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(model.snapshot.lanes.isEmpty, "A late result must not repopulate a hidden view")
        XCTAssertEqual(model.mode, .idle)
        let followed = await tail.followedSessionIDs
        XCTAssertTrue(followed.isEmpty, "A late source resolution must not restart hidden file following")
    }

    func testPreviewAndAcceptanceRunsDoNotFollowRealFiles() {
        XCTAssertEqual(LiveTraceController.liveFollowingAllowed, !AcceptanceProbe.isActive && ProcessInfo.processInfo.environment["BRIDGE_UI_PREVIEW"] != "1")
    }
}
