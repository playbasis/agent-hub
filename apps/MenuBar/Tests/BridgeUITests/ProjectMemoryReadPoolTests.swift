import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryReadPoolTests: XCTestCase {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    @MainActor
    func testTimedOutWorkerRetainsCapacityUntilItActuallyReturns() async {
        let pool = ProjectMemoryReadPool(capacity: 1), gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "worker started"), returned = expectation(description: "worker returned")
        defer { gate.signal() }
        let first = Task {
            await pool.perform(timeout: 0.05) {
                started.fulfill(); _ = gate.wait(timeout: .now() + 10); returned.fulfill(); return 1
            }
        }
        await fulfillment(of: [started], timeout: 3)
        let timedOut = await first.value
        guard case .incomplete(.timedOut) = timedOut else { return XCTFail("expected timeout") }
        XCTAssertEqual(pool.activeCount, 1)
        for _ in 0..<20 {
            let refused = await pool.perform(timeout: 0.05) { 2 }
            guard case .incomplete(.capacity) = refused else { return XCTFail("no second worker should be admitted") }
            XCTAssertEqual(pool.activeCount, 1)
        }
        gate.signal()
        await fulfillment(of: [returned], timeout: 3)
        for _ in 0..<100 where pool.activeCount != 0 { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(pool.activeCount, 0)
        let recovered = await pool.perform(timeout: 1) { 3 }
        guard case .success(3) = recovered else { return XCTFail("capacity should recover") }
    }

    @MainActor
    func testCancellationDoesNotReleaseBlockedWorker() async {
        let pool = ProjectMemoryReadPool(capacity: 1), gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "worker started"), returned = expectation(description: "worker returned")
        defer { gate.signal() }
        let task = Task {
            await pool.perform(timeout: 10) { started.fulfill(); _ = gate.wait(timeout: .now() + 10); returned.fulfill(); return 1 }
        }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        let cancelled = await task.value
        guard case .incomplete(.cancelled) = cancelled else { return XCTFail("expected cancellation") }
        XCTAssertEqual(pool.activeCount, 1)
        let refused = await pool.perform(timeout: 0.05) { 2 }
        guard case .incomplete(.capacity) = refused else { return XCTFail("blocked worker must retain capacity") }
        gate.signal(); await fulfillment(of: [returned], timeout: 3)
    }

    @MainActor
    func testCancelledOrTimedOutQueuedWorkerDoesNotStartRead() async {
        for cancel in [true, false] {
            let queue = DispatchQueue(label: "synthetic-held-read-\(UUID().uuidString)")
            let gate = DispatchSemaphore(value: 0), held = expectation(description: "queue held"), drained = expectation(description: "queue drained")
            let didRead = Flag()
            queue.async { held.fulfill(); _ = gate.wait(timeout: .now() + 10) }
            defer { gate.signal() }
            await fulfillment(of: [held], timeout: 3)
            let pool = ProjectMemoryReadPool(capacity: 1, enqueue: { work in queue.async(execute: work) })
            let task = Task { await pool.perform(timeout: cancel ? 10 : 0.05) { didRead.set(); return 1 } }
            for _ in 0..<300 where pool.activeCount == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(pool.activeCount, 1)
            if cancel { task.cancel() }
            let result = await task.value
            if cancel { guard case .incomplete(.cancelled) = result else { return XCTFail("expected cancellation") } }
            else { guard case .incomplete(.timedOut) = result else { return XCTFail("expected timeout") } }
            XCTAssertEqual(pool.activeCount, 1, "queued worker retains slot until it drains")
            queue.async { drained.fulfill() }
            gate.signal(); await fulfillment(of: [drained], timeout: 3)
            XCTAssertFalse(didRead.get())
            XCTAssertEqual(pool.activeCount, 0)
        }
    }

    @MainActor
    func testFiveIndependentReadsAreBoundedAndSixthDoesNotQueue() async {
        XCTAssertEqual(ProjectMemoryReadPool.shared.capacityLimit, 5)
        let pool = ProjectMemoryReadPool(capacity: 5), gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "five workers started"); started.expectedFulfillmentCount = 5
        defer { for _ in 0..<5 { gate.signal() } }
        let tasks = (0..<5).map { i in Task { await pool.perform(timeout: 10) { started.fulfill(); _ = gate.wait(timeout: .now() + 10); return i } } }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(pool.activeCount, 5)
        let sixth = await pool.perform(timeout: 1) { 9 }
        guard case .incomplete(.capacity) = sixth else { return XCTFail("sixth read must not queue") }
        for _ in 0..<5 { gate.signal() }
        for task in tasks { if case .success = await task.value {} else { XCTFail("admitted read did not complete") } }
        for _ in 0..<100 where pool.activeCount != 0 { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(pool.activeCount, 0)
        let recovered = await pool.perform(timeout: 1) { 10 }
        guard case .success(10) = recovered else { return XCTFail("pool capacity must recover after all workers return") }
    }
}
