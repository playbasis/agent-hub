import BridgeCore
import Combine
import Foundation

/// One non-cancellable accounting projection at a time, owned by the Hub
/// rather than the conditionally mounted project page. Only the newest queued
/// request is retained; leaving and reopening cannot start a second worker.
@MainActor
final class WorkstreamPreparation: ObservableObject {
    struct Key: Equatable, Sendable {
        let profile: ProjectProfile
        let windowSelection: String
        let snapshotAt: Date
        let snapshotRevision: UInt64
        let sessionCount: Int
        let from: Date?
        let to: Date

        /// The old complete reading may be displayed only with the same
        /// project, mapping, chosen window and precise start boundary.
        func sameSelection(as other: Self) -> Bool {
            profile == other.profile && windowSelection == other.windowSelection && from == other.from
        }

        /// A cached or finishing build must never show data from after the
        /// requested snapshot or end of the user's chosen time window.
        func noLater(than other: Self) -> Bool {
            snapshotRevision <= other.snapshotRevision && snapshotAt <= other.snapshotAt && to <= other.to
        }
    }

    struct Request: Sendable {
        let key: Key
        let overview: ActivityOverview
    }

    struct Output: Sendable {
        let key: Key
        let result: ProjectWorkstreamAccounting.Result
        let frozen: ProjectWorkstreamSnapshot
    }

    typealias Builder = @Sendable (Request) async -> Output
    @Published private(set) var prepared: Output?
    @Published private(set) var isPreparing = false
    private var desired: Key?
    private var owner: UUID?
    private var active: Key?
    private var pending: Request?
    private var worker: Task<Void, Never>?
    private let build: Builder

    init(build: @escaping Builder = { request in
        await Task.detached(priority: .utility) {
            let key = request.key
            let result = ProjectWorkstreamAccounting.build(profile: key.profile, overview: request.overview,
                                                             from: key.from, to: key.to)
            return Output(key: key, result: result,
                          frozen: ProjectWorkstreamSnapshot.capture(profile: key.profile, result: result,
                                                                    sourceRevision: key.snapshotRevision))
        }.value
    }) { self.build = build }

    func request(_ request: Request, owner: UUID) {
        self.owner = owner
        desired = request.key
        if prepared?.key == request.key {
            pending = nil
            isPreparing = false
            return
        }
        isPreparing = true
        pending = active == request.key ? nil : request
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    /// Use the displayed result's own timestamps and disable its actions
    /// until the complete requested snapshot has arrived.
    func displayed(for key: Key) -> Output? {
        guard let prepared, prepared.key.sameSelection(as: key), prepared.key.noLater(than: key) else { return nil }
        return prepared
    }

    /// A disappearing old view must not suspend a newly mounted view.
    func suspend(owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        desired = nil
        pending = nil
        isPreparing = false
    }

    func waitUntilIdle() async { await worker?.value }

    private func drain() async {
        while let request = pending {
            pending = nil
            active = request.key
            ProjectRefreshPreview.trace("build-start revision=\(request.key.snapshotRevision)")
            let output = await build(request)
            ProjectRefreshPreview.trace("build-end revision=\(request.key.snapshotRevision)")
            active = nil
            if let desired, desired.sameSelection(as: output.key), output.key.noLater(than: desired) {
                let current = prepared.flatMap { $0.key.sameSelection(as: output.key) ? $0.key : nil }
                let newer = current.map {
                    (output.key.snapshotRevision, output.key.snapshotAt, output.key.to) >=
                    ($0.snapshotRevision, $0.snapshotAt, $0.to)
                } ?? true
                if output.key == desired || newer { prepared = output }
            }
            isPreparing = desired.map { prepared?.key != $0 } ?? false
        }
        worker = nil
    }
}
