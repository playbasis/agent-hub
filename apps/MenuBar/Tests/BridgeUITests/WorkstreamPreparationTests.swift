import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class WorkstreamPreparationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func request(_ revision: UInt64, project: String = "/synthetic/a", window: String = "week",
                         start: Date? = nil, end: Date? = nil) -> WorkstreamPreparation.Request {
        let profile = ProjectProfile(schema: "project-profile/1", project: project, name: "Synthetic", production: [])
        let date = end ?? now
        let key = WorkstreamPreparation.Key(profile: profile, windowSelection: window, snapshotAt: date,
                                            snapshotRevision: revision, sessionCount: 0, from: start, to: date)
        return .init(key: key, overview: ActivityOverview(generatedAt: date))
    }

    @MainActor func testOnlyOneWorkerAndLatestPendingSnapshotRuns() async {
        let gate = WorkstreamBuildGate(blockingRevision: 0)
        let worker = WorkstreamPreparation { request in await gate.build(request) }
        let owner = UUID()
        worker.request(request(0), owner: owner)
        await gate.waitUntilBlocked()
        worker.request(request(1), owner: owner)
        worker.request(request(2), owner: owner)
        await gate.releaseFirst()
        await worker.waitUntilIdle()
        let starts = await gate.started
        let maximum = await gate.maximum
        XCTAssertEqual(starts, [0, 2])
        XCTAssertEqual(maximum, 1)
        XCTAssertEqual(worker.prepared?.key.snapshotRevision, 2)
        XCTAssertFalse(worker.isPreparing)
    }

    @MainActor func testRefreshRetainsOnlyTheSameSelectionAndItsOwnFrozenTimes() async throws {
        let gate = WorkstreamBuildGate(blockingRevision: 1)
        let worker = WorkstreamPreparation { request in await gate.build(request) }
        let owner = UUID(), first = request(0), next = request(1, end: now.addingTimeInterval(60))
        worker.request(first, owner: owner)
        await worker.waitUntilIdle()
        worker.request(next, owner: owner)
        await gate.waitUntilBlocked()
        let previous = try XCTUnwrap(worker.displayed(for: next.key))
        XCTAssertEqual(previous.key, first.key)
        XCTAssertEqual(previous.result.periodEnd, first.key.to)
        XCTAssertEqual(previous.frozen.periodEnd, first.key.to)
        XCTAssertTrue(worker.isPreparing)
        XCTAssertNil(worker.displayed(for: request(1, project: "/synthetic/b").key))
        XCTAssertNil(worker.displayed(for: request(1, window: "today").key))
        XCTAssertNil(worker.displayed(for: request(1, start: now.addingTimeInterval(-60)).key))
        var changed = next.key.profile
        changed.historyAliases = [.init(path: "/synthetic/other", workstream: "New", note: "Synthetic")]
        let otherMapping = WorkstreamPreparation.Key(profile: changed, windowSelection: next.key.windowSelection,
            snapshotAt: next.key.snapshotAt, snapshotRevision: next.key.snapshotRevision,
            sessionCount: next.key.sessionCount, from: next.key.from, to: next.key.to)
        XCTAssertNil(worker.displayed(for: otherMapping))
        await gate.releaseFirst()
        await worker.waitUntilIdle()
        XCTAssertEqual(worker.displayed(for: next.key)?.key, next.key)
        XCTAssertFalse(worker.isPreparing)
    }

    @MainActor func testOldViewCannotSuspendNewOwnerOrPublishWrongProject() async {
        let gate = WorkstreamBuildGate(blockingRevision: 0)
        let worker = WorkstreamPreparation { request in await gate.build(request) }
        let old = UUID(), replacement = UUID()
        worker.request(request(0), owner: old)
        await gate.waitUntilBlocked()
        worker.suspend(owner: old)
        let new = request(1, project: "/synthetic/b")
        worker.request(new, owner: replacement)
        worker.suspend(owner: old)
        XCTAssertNil(worker.displayed(for: new.key))
        await gate.releaseFirst()
        await worker.waitUntilIdle()
        XCTAssertEqual(worker.prepared?.key, new.key)
        let maximum = await gate.maximum
        XCTAssertEqual(maximum, 1)
    }

    @MainActor func testSuspendedViewDoesNotPublishLateCompletion() async {
        let gate = WorkstreamBuildGate(blockingRevision: 0)
        let worker = WorkstreamPreparation { request in await gate.build(request) }
        let owner = UUID()
        worker.request(request(0), owner: owner)
        await gate.waitUntilBlocked()
        worker.suspend(owner: owner)
        await gate.releaseFirst()
        await worker.waitUntilIdle()
        XCTAssertNil(worker.prepared)
        XCTAssertFalse(worker.isPreparing)
    }

    @MainActor func testReturningToEarlierSnapshotRejectsLaterFinishingWorker() async throws {
        let gate = WorkstreamBuildGate(blockingRevision: 2)
        let worker = WorkstreamPreparation { request in await gate.build(request) }
        let owner = UUID()
        let earlier = request(1), later = request(2, end: now.addingTimeInterval(60))
        worker.request(earlier, owner: owner)
        await worker.waitUntilIdle()
        worker.request(later, owner: owner)
        await gate.waitUntilBlocked()
        worker.request(earlier, owner: owner)
        await gate.releaseFirst()
        await worker.waitUntilIdle()
        XCTAssertEqual(worker.prepared?.key, earlier.key)
        XCTAssertEqual(worker.displayed(for: earlier.key)?.result.periodEnd, earlier.key.to)
        XCTAssertFalse(worker.isPreparing)

        worker.request(later, owner: owner)
        await worker.waitUntilIdle()
        XCTAssertEqual(worker.prepared?.key, later.key)
        XCTAssertNil(worker.displayed(for: earlier.key), "A later end or source snapshot is never rendered for an earlier request")
    }
}

private actor WorkstreamBuildGate {
    private(set) var started: [UInt64] = []
    private(set) var maximum = 0
    private var active = 0
    private let blockingRevision: UInt64
    private var didBlock = false
    private var release: CheckedContinuation<Void, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?

    init(blockingRevision: UInt64) { self.blockingRevision = blockingRevision }

    func waitUntilBlocked() async {
        if didBlock { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func releaseFirst() { release?.resume(); release = nil }

    func build(_ request: WorkstreamPreparation.Request) async -> WorkstreamPreparation.Output {
        active += 1
        maximum = max(maximum, active)
        started.append(request.key.snapshotRevision)
        if request.key.snapshotRevision == blockingRevision && !didBlock {
            didBlock = true
            await withCheckedContinuation { continuation in
                release = continuation
                startWaiter?.resume(); startWaiter = nil
            }
        }
        let key = request.key
        let result = ProjectWorkstreamAccounting.build(profile: key.profile, overview: request.overview,
                                                        from: key.from, to: key.to)
        let frozen = ProjectWorkstreamSnapshot.capture(profile: key.profile, result: result, sourceRevision: key.snapshotRevision)
        active -= 1
        return .init(key: key, result: result, frozen: frozen)
    }
}
