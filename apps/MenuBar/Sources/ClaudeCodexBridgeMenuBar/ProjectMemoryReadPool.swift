import Foundation

/// Process-lifetime bounded admission for synchronous local reads. A timeout
/// stops waiting; it does not pretend an uninterruptible worker has stopped.
/// Its slot remains occupied until that worker actually returns.
/// This pool is read-only infrastructure, not a live grant or revocation gate:
/// cancellation can race after the worker-start check. Any future effectful
/// operation needs an independent backend-enforced authorization at the effect.
final class ProjectMemoryReadPool: @unchecked Sendable {
    enum Failure: Equatable, Sendable { case capacity, timedOut, cancelled }
    enum Result<Value: Sendable>: Sendable { case success(Value), incomplete(Failure) }
    // Five independently bounded readback jobs can be active in one refresh.
    static let shared = ProjectMemoryReadPool(capacity: 5)
    private let lock = NSLock()
    private let capacity: Int
    var capacityLimit: Int { capacity }
    private let enqueue: @Sendable (@escaping @Sendable () -> Void) -> Void
    private var active = 0
    init(capacity: Int, enqueue: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in DispatchQueue.global(qos: .utility).async(execute: work) }) {
        self.capacity = max(1, capacity); self.enqueue = enqueue
    }
    private func acquire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active < capacity else { return false }
        active += 1; return true
    }
    private func release() { lock.lock(); active -= 1; lock.unlock() }
    var activeCount: Int { lock.lock(); defer { lock.unlock() }; return active }

    func perform<Value: Sendable>(timeout: TimeInterval = 8, operation: @escaping @Sendable () -> Value) async -> Result<Value> {
        guard timeout.isFinite, timeout > 0 else { return .incomplete(.timedOut) }
        let completion = Completion<Value>()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                guard completion.install(continuation) else { return }
                guard acquire() else { completion.finish(.incomplete(.capacity)); return }
                if completion.isFinished { release(); return }
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + timeout)
                timer.setEventHandler { completion.finish(.incomplete(.timedOut)) }
                timer.resume()
                completion.installTimer(timer)
                enqueue {
                    // A request can be cancelled or timed out while waiting
                    // for an actual GCD worker, after admission and dispatch.
                    guard !completion.isFinished else { self.release(); return }
                    let value = operation()
                    completion.finish(.success(value))
                    self.release()
                }
            }
        }, onCancel: { completion.finish(.incomplete(.cancelled)) })
    }

    private final class Completion<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Result<Value>, Never>?
        private var terminal: Result<Value>?
        private var timer: DispatchSourceTimer?
        var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return terminal != nil }
        func install(_ value: CheckedContinuation<Result<Value>, Never>) -> Bool {
            lock.lock()
            if let terminal { lock.unlock(); value.resume(returning: terminal); return false }
            continuation = value; lock.unlock(); return true
        }
        func installTimer(_ value: DispatchSourceTimer) {
            lock.lock()
            if terminal != nil { lock.unlock(); value.cancel(); return }
            timer = value; lock.unlock()
        }
        func finish(_ result: Result<Value>) {
            lock.lock()
            guard terminal == nil else { lock.unlock(); return }
            terminal = result
            let pending = continuation, scheduled = timer
            continuation = nil; timer = nil
            lock.unlock()
            scheduled?.cancel()
            pending?.resume(returning: result)
        }
    }
}
