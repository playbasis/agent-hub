import Darwin
import Foundation
import WorkspaceContracts

/// A local pilot driver, not a Team Room or UI command. The caller owns the
/// worktree lease, authorization, actual content fingerprint, and check evidence.
struct NativeReviewDriver: Sendable {
    typealias Loop = NativeReviewLoop
    struct Request: Sendable {
        let goal: String
        let criterion: String
        let initialTarget: Loop.Target
        let deadline: Date
        let maximumTurnSeconds: Int
    }
    struct Turn: Sendable {
        let ticket: Loop.Ticket
        let goal: String
        let criterion: String
        /// Prior output approved for forwarding, not a source of authority.
        let priorHandoff: String?
        let timeoutSeconds: Int
    }
    struct Observation: Sendable {
        var sessionID: String?
        var turnID: String?
        var model: String?
        var effort: String?
        var tokens: Int?
        var failure: Loop.Stop?
        /// Never written to the journal; the caller may approve a bounded excerpt.
        var handoff: String?
    }
    struct Dependencies: Sendable {
        var now: @Sendable () -> Date
        var snapshot: @Sendable () async throws -> Loop.Target
        var authenticate: @Sendable (Loop.Provider) async throws -> Loop.Authentication
        var execute: @Sendable (Turn) async throws -> Observation
        /// Must enforce operator approval or supply an operator-authored handoff.
        /// Nil stops the exchange before another turn is admitted.
        var approveHandoff: @Sendable (Loop.Receipt, String?) async -> String?
        var checks: @Sendable (Loop.Ticket, Loop.Target) async throws -> [Loop.Check] = { _, _ in [] }
    }
    struct Result: Sendable {
        let directory: URL
        let receipts: [Loop.Receipt]
        let stopped: Loop.Stop?
        let exchangeFinished: Bool
        let needsHandoffApproval: Bool
    }

    let dependencies: Dependencies

    /// Production boundary for a local pilot: retain the lease until the last
    /// durable write, and replace the injectable snapshotter with the leased
    /// checkout. The caller must compute the initial target using this lease.
    func run(_ request: Request, in workspace: NativeReviewWorkspace, journalParent: URL) async throws -> Result {
        defer { withExtendedLifetime(workspace) {} }
        var bound = dependencies
        bound.snapshot = { try await workspace.snapshot() }
        return try await NativeReviewDriver(dependencies: bound).run(request, journalParent: journalParent)
    }

    func run(_ request: Request, journalParent: URL) async throws -> Result {
        guard !request.goal.isEmpty, request.goal.utf8.count <= 2_000,
              !request.criterion.isEmpty, request.criterion.utf8.count <= 2_000,
              (1...600).contains(request.maximumTurnSeconds),
              (0...1_800).contains(request.deadline.timeIntervalSince(dependencies.now())) else {
            throw BridgeError.invalidRequest("A native review pilot needs a bounded goal, criterion and deadline.")
        }
        var loop = Loop(target: request.initialTarget, deadline: request.deadline)
        let journal = try NativeReviewJournal(parent: journalParent, runID: loop.id)
        try journal.writeManifest(initial: request.initialTarget, deadline: request.deadline)
        var handoff: String?
        var needsApproval = false
        while let phase = loop.nextPhase {
            try Task.checkCancellation()
            // Preflight is deliberately repeated. Snapshot after preflight,
            // since native auth status may take time to return.
            let auth = (try? await dependencies.authenticate(phase.provider)) ?? .unknown
            try Task.checkCancellation()
            let before = try await dependencies.snapshot()
            let now = dependencies.now()
            guard let ticket = loop.admit(now: now, observed: before, authentication: auth) else { break }
            let seconds = min(request.maximumTurnSeconds, Int(request.deadline.timeIntervalSince(now).rounded(.down)))
            if seconds < 1 {
                let receipt = try loop.record(ticket: ticket, now: now, observed: before,
                    nativeSessionID: nil, authentication: auth, failure: .deadline)
                try journal.writeAdmission(ticket, ordinal: loop.receipts.count)
                try journal.writeReceipt(receipt, ordinal: loop.receipts.count)
                break
            }
            let ordinal = loop.receipts.count + 1
            try journal.writeAdmission(ticket, ordinal: ordinal)
            try Task.checkCancellation()
            let observation: Observation
            do {
                observation = try await dependencies.execute(Turn(ticket: ticket, goal: request.goal, criterion: request.criterion,
                    priorHandoff: handoff, timeoutSeconds: seconds))
            } catch {
                // The process may have started and modified the worktree. Do
                // not assume a failed transport means a safe retry.
                observation = Observation(failure: .interrupted)
            }
            // Failure to read the post-run tree leaves a durable unmatched
            // admission. Never manufacture a snapshot or repeat that ticket.
            let after = try await dependencies.snapshot()
            let interrupted = Task.isCancelled || observation.failure != nil
            let checks = interrupted ? [] : try await dependencies.checks(ticket, after)
            let finalTarget = interrupted || checks.isEmpty ? after : try await dependencies.snapshot()
            let failure: Loop.Stop? = finalTarget != after ? .workspaceChanged :
                (Task.isCancelled ? .interrupted : observation.failure)
            let receipt = try loop.record(ticket: ticket, now: dependencies.now(), observed: finalTarget,
                nativeSessionID: observation.sessionID, nativeTurnID: observation.turnID, authentication: auth,
                reportedModel: observation.model, reportedEffort: observation.effort, reportedTokens: observation.tokens,
                checks: finalTarget == after ? checks : [], failure: failure)
            try journal.writeReceipt(receipt, ordinal: ordinal)
            if loop.nextPhase != nil {
                guard let approved = await dependencies.approveHandoff(receipt, observation.handoff.map({
                    TraceRedactor.redact($0, maximumCharacters: 1_500)
                })), !approved.isEmpty, approved.utf8.count <= 8_000 else {
                    needsApproval = true
                    break
                }
                handoff = approved
            }
        }
        if let stopped = loop.stopped {
            try journal.writeTerminal(stopped)
        }
        return Result(directory: journal.directory, receipts: loop.receipts, stopped: loop.stopped,
            exchangeFinished: loop.exchangeFinished, needsHandoffApproval: needsApproval)
    }
}

/// Exclusive private files. An admission with no corresponding receipt is
/// deliberately inspectable after a crash; this format does not replay it.
private struct NativeReviewJournal {
    let directory: URL
    private struct Manifest: Codable {
        var schema = "native-review-journal/1"
        let initial: NativeReviewLoop.Target
        let deadline: Date
    }
    init(parent: URL, runID: UUID) throws {
        guard parent.isFileURL else { throw BridgeError.invalidRequest("Use a local journal directory.") }
        directory = parent.appendingPathComponent(runID.uuidString.lowercased(), isDirectory: true)
        guard mkdir(directory.path, mode_t(0o700)) == 0 else {
            throw BridgeError.invalidRequest("Could not create a new private review journal.")
        }
        try Self.syncDirectory(parent)
    }
    func writeManifest(initial: NativeReviewLoop.Target, deadline: Date) throws {
        try write(Manifest(initial: initial, deadline: deadline), name: "run.json")
    }
    func writeAdmission(_ ticket: NativeReviewLoop.Ticket, ordinal: Int) throws {
        try write(ticket, name: "\(ordinal)-admitted.json")
    }
    func writeReceipt(_ receipt: NativeReviewLoop.Receipt, ordinal: Int) throws {
        try write(receipt, name: "\(ordinal)-receipt.json")
    }
    func writeTerminal(_ stop: NativeReviewLoop.Stop) throws {
        try write(stop, name: "stopped.json")
    }
    private func write<T: Encodable>(_ record: T, name: String) throws {
        try CreditHistoryExport.write(BridgeJSON.compactEncoder.encode(record), to: directory.appendingPathComponent(name))
        try Self.syncDirectory(directory)
    }
    private static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BridgeError.invalidRequest("Could not open the review journal directory.") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw BridgeError.invalidRequest("Could not flush the review journal directory.") }
    }
}
