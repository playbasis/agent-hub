import Foundation
import Darwin

/// Explicit local recovery only. No provider launch, RPC or model call.
public actor HistoryRecoveryService {
    public static let shared = HistoryRecoveryService()
    private let database: URL
    private let root: URL
    private let plans: URL
    private let auditHome: URL
    private let manager = FileManager.default

    init(database: URL = BridgePaths.applicationSupport.appendingPathComponent("activity.sqlite"),
         root: URL? = nil, auditHome: URL? = nil) {
        self.auditHome = auditHome ?? (TestIsolation.isRunning ? TestIsolation.scratchRoot :
            FileManager.default.homeDirectoryForCurrentUser)
        let directory = database.deletingLastPathComponent()
        if let path = realpath(directory.path, nil) {
            self.database = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(database.lastPathComponent)
            free(path)
        } else { self.database = database }
        self.root = root ?? (TestIsolation.isRunning ? TestIsolation.scratchRoot :
            FileManager.default.homeDirectoryForCurrentUser).appendingPathComponent(".gemini/antigravity")
        plans = self.database.deletingLastPathComponent().appendingPathComponent("HistoryRecovery")
    }

    public func audit(_ provider: NativeHistoryAudit.Provider,
                      progress: @Sendable (Int, Int) -> Void = { _,_ in }) throws -> NativeHistoryAudit {
        let snapshot = try ActivityDatabase.savedTokenOverview(at: database)
        return try NativeHistoryScanner.scan(provider: provider, home: auditHome, overview: snapshot,
                                             progress: progress).report
    }

    public func coverage() throws -> HistoryCoverage {
        let state = try ActivityDatabase(readOnly: database).recoveryRecords()
        return HistoryCoverage(schema: "history-coverage/1", provider: "antigravity",
            entries: state.sessions.map { HistoryCoverage.evidence($0, archive: AntigravityRecovery.archive(root, $0.nativeID)) },
            totalSaved: state.count, asOf: state.date)
    }

    private func planURL(_ id: String) throws -> URL {
        guard id.utf8.count == 64, id.allSatisfy({ $0.isHexDigit }) else { throw RecoveryFailure.invalid }
        return plans.appendingPathComponent(id + ".json")
    }

    public func preview(planID: String) throws -> HistoryRecoveryPlan {
        let url = try planURL(planID)
        guard let data = ProjectMemoryReviewedChanges.stableBytes(path: url.path, limit: 4_194_304),
              TraceCrypto.digest(data) == planID else { throw RecoveryFailure.invalid }
        var plan = try BridgeJSON.decoder.decode(HistoryRecoveryPlan.self, from: data)
        guard plan.schema == "history-recovery-plan/1", plan.coverage.provider == "antigravity" else { throw RecoveryFailure.invalid }
        plan.id = planID
        return plan
    }

    public func scan(progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> HistoryRecoveryPlan {
        let (plan, _) = try inspect(progress: progress)
        var saved = plan
        saved.id = try persist(plan)
        return saved
    }

    private func persist(_ plan: some Encodable) throws -> String {
        let bytes = try BridgeJSON.compactEncoder.encode(plan)
        let id = TraceCrypto.digest(bytes)
        let url = try planURL(id)
        try manager.createDirectory(at: plans, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(plans.path, &st) == 0, st.st_uid == getuid(), st.st_mode & S_IFMT == S_IFDIR, st.st_mode & 0o077 == 0,
              bytes.count <= 4_194_304 else { throw RecoveryFailure.unsafe }
        try bytes.write(to: url, options: .withoutOverwriting)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return id
    }

    public func scanNative(_ provider: NativeHistoryAudit.Provider,
                           progress: @Sendable (Int, Int) -> Void = { _,_ in }) throws -> NativeRecoveryPlan {
        let overview = try ActivityDatabase.savedTokenOverview(at: database)
        let review = try NativeHistoryScanner.scan(provider: provider, home: auditHome, overview: overview, progress: progress)
        var plan = NativeRecoveryPlan(schema: "native-recovery-plan/1", audit: review.report,
                                      fingerprint: try review.fingerprint(), nonce: UUID())
        plan.id = try persist(plan)
        return plan
    }

    public func nativePreview(planID: String) throws -> NativeRecoveryPlan? {
        let url = try planURL(planID)
        guard let data = ProjectMemoryReviewedChanges.stableBytes(path: url.path, limit: 4_194_304),
              TraceCrypto.digest(data) == planID else { throw RecoveryFailure.invalid }
        guard var plan = try? BridgeJSON.decoder.decode(NativeRecoveryPlan.self, from: data) else { return nil }
        guard plan.schema == "native-recovery-plan/1", plan.id.isEmpty else { throw RecoveryFailure.invalid }
        plan.id = planID
        return plan
    }

    public func receipts() throws -> [HistoryRecoveryReceipt] {
        try ActivityDatabase(readOnly: database).recoveryReceipts()
    }

    public func apply(planID: String, confirmed: Bool) throws -> HistoryRecoveryReceipt {
        guard confirmed else { throw RecoveryFailure.denied }
        let db = try ActivityDatabase(readOnly: database)
        let receipts = try db.recoveryReceipts()
        if let prior = receipts.first(where: { $0.planID == planID && $0.undoOf == nil }) {
            guard !receipts.contains(where: { $0.undoOf == prior.id }) else { throw RecoveryFailure.stale }
            return prior
        }
        if let plan = try nativePreview(planID: planID) {
            guard plan.canApply else { throw RecoveryFailure.noChanges }
            var ledger = try ActivityDatabase.savedTokenOverview(at: database)
            guard plan.audit.asOf <= ledger.generatedAt, plan.audit.asOf <= Date() else { throw RecoveryFailure.stale }
            // Freeze eligibility at preview time. Never extend this batch to newly quiet files.
            ledger.generatedAt = plan.audit.asOf
            let fresh = try NativeHistoryScanner.scan(provider: plan.audit.provider, home: auditHome, overview: ledger)
            guard fresh.report.skipped == 0, !fresh.proposals.isEmpty,
                  try fresh.fingerprint() == plan.fingerprint,
                  fresh.report.matchesChanges(plan.audit) else { throw RecoveryFailure.stale }
            try Task.checkCancellation()
            return try ActivityDatabase(url: database, recoveryOnly: true).applyNative(plan, review: fresh)
        }
        let saved = try preview(planID: planID)
        guard !saved.eligible.isEmpty else { throw RecoveryFailure.noChanges }
        let (current, edits) = try inspect(restrictingTo: Set(saved.eligible.map(\.id)))
        guard current.eligible.sorted(by: { $0.id < $1.id }) == saved.eligible.sorted(by: { $0.id < $1.id }),
              current.additions == saved.additions, edits.count == saved.eligible.count else { throw RecoveryFailure.stale }
        try Task.checkCancellation()
        let writer = try ActivityDatabase(url: database, recoveryOnly: true)
        return try writer.applyRecovery(plan: saved, edits: edits)
    }

    public func undo(receiptID: String, confirmed: Bool) throws -> HistoryRecoveryReceipt {
        guard confirmed else { throw RecoveryFailure.denied }
        guard UUID(uuidString: receiptID)?.uuidString.lowercased() == receiptID else { throw RecoveryFailure.invalid }
        _ = try ActivityDatabase(readOnly: database)
        return try ActivityDatabase(url: database, recoveryOnly: true).undoRecovery(id: receiptID)
    }

    private func inspect(restrictingTo wanted: Set<String>? = nil,
                         progress: (Int, Int) -> Void = { _, _ in }) throws -> (HistoryRecoveryPlan, [RecoveryEdit]) {
        let state = try ActivityDatabase(readOnly: database).recoveryRecords()
        let now = Date()
        let index = AntigravityActivityCollector.readIndex(root.appendingPathComponent("conversation_summaries.db"), now: now)
        guard !index.sessions.isEmpty || index.health.status == "ready" else { throw RecoveryFailure.busy }
        let matches = Dictionary(uniqueKeysWithValues: index.sessions.map { ($0.id, $0) })
        let targets = state.sessions.filter { wanted?.contains($0.id) ?? true }
        var items: [HistoryRecoveryPlan.Item] = []
        var edits: [RecoveryEdit] = []
        var sum = HistoryRecoveryPlan.Counts()
        var remaining = 256 * 1_024 * 1_024
        for (i, old) in targets.enumerated() {
            try Task.checkCancellation()
            progress(i, targets.count)
            let archived = AntigravityRecovery.archive(root, old.nativeID)
            let coverage = HistoryCoverage.evidence(old, archive: archived)
            let digest = try AntigravityRecovery.fingerprint(old)
            var sources: [String: String] = [:]
            func row(_ status: HistoryRecoveryPlan.Status, _ reason: String,
                     proposed: HistoryCoverage.Entry? = nil, additions: HistoryRecoveryPlan.Counts = .init()) -> HistoryRecoveryPlan.Item {
                .init(id: old.id, title: old.title, status: status, reason: reason, sources: sources, ledgerDigest: digest,
                      coverage: coverage, proposed: proposed ?? coverage, additions: additions)
            }
            guard let native = matches[old.id], !native.isChild, !old.isChild, native.nativeID == old.nativeID,
                  native.projectPath == old.projectPath, native.antigravityProject == old.antigravityProject else {
                items.append(row(.conflict, "Missing, ambiguous or inherited conversation identity.")); continue
            }

            do {
                let source = try AntigravityRecovery.Source(root: root, id: old.nativeID, remaining: &remaining)
                sources = source.hashes
                guard !sources.isEmpty else {
                    if !old.turns.isEmpty { items.append(row(.retained, "Saved evidence retained; no readable export.")) }
                    else if archived { items.append(row(.unsupported, "Binary archive preserved. No structured export.")) }
                    else { items.append(row(.unavailable, "No structured export on this Mac.")) }
                    continue
                }
                sources["Index record"] = try AntigravityRecovery.fingerprint(native)
                var combined = old
                let blank = AntigravityRecovery.blank(native)
                for name in ["transcript.jsonl", "overview.txt"] {
                    guard let data = source.files[name] else { continue }
                    let segment = try AntigravityRecovery.parse(data, session: blank, now: now)
                    if name == "overview.txt" {
                        guard let upper = segment.antigravityLastTranscriptStep, let count = native.nativeTrajectorySteps,
                              upper < count, segment.updatedAt <= native.updatedAt else { throw RecoveryFailure.conflict }
                    }
                    combined = try AntigravityRecovery.join(combined, segment)
                }
                let existing = Set(old.turns.map(\.id))
                let added = combined.turns.filter { !existing.contains($0.id) }
                if added.isEmpty { items.append(row(.retained, "Already recorded.")); continue }
                let count = try Self.changeCounts(added, in: combined, now: now,
                    errors: (combined.antigravityDiagnostics?.errorRows ?? 0) - (old.antigravityDiagnostics?.errorRows ?? 0))
                guard count.responses > 0 || count.errors > 0 else {
                    items.append(row(.unavailable, "No response or error evidence.")); continue
                }
                combined.observedAt = now
                combined.historyComplete = false
                let detail = HistoryCoverage.evidence(combined)
                let reason = count.responses == 0 ? "Failed attempts only; no model usage." :
                    (existing.isEmpty ? "Dated activity available." : "Additional segment. Missing steps stay unknown.")
                items.append(row(.ready, reason, proposed: detail, additions: count))
                sum.add(count)
                edits.append(.init(before: old, after: combined, additions: added))
            } catch is CancellationError { throw CancellationError() }
            catch {
                items.append(row(.conflict, "Unsafe, conflicting, incomplete or over-limit source. Saved history kept."))
            }
        }
        progress(targets.count, targets.count)
        let coverage = HistoryCoverage(schema: "history-coverage/1", provider: "antigravity", entries: items.map(\.coverage),
            totalSaved: state.count, asOf: state.date)
        return (.init(schema: "history-recovery-plan/1", id: "", scannedAt: now, coverage: coverage, items: items, additions: sum), edits)
    }

    static func changeCounts(_ added: [ActivityTurn], in session: ActivitySession, now: Date, errors: Int) throws -> HistoryRecoveryPlan.Counts {
        var delta = session
        delta.turns = added
        let report = ActivityAccounting.build(overview: .init(generatedAt: now, sessions: [delta]), from: nil, to: now)
        guard report.isValid, report.totals.tokensKnown == nil, report.totals.activeSeconds == nil, errors >= 0 else {
            throw RecoveryFailure.conflict
        }
        let usage = AntigravityReportedUsage.summarize(report: report, sessions: [delta]).first
        return .init(turns: added.count, responses: report.totals.observedModelSteps,
                     requests: usage?.toolRequests.total ?? 0, errors: errors, output: usage?.output.total ?? 0)
    }
}
