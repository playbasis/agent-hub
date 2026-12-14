import Foundation
import Darwin

/// Rebuildable all-date model projections, partitioned at the native ownership
/// boundary (harness). They contain aggregates, never native IDs or payloads.
public actor HistoricalModelIndex {
    private let database: URL
    private let cacheURL: URL
    private var current: Cache?
    private static let maximumCacheBytes = 4 * 1024 * 1024

    public init(database: URL = BridgePaths.applicationSupport.appendingPathComponent("activity.sqlite"), cacheURL: URL? = nil) {
        self.database = database
        self.cacheURL = cacheURL ?? database.deletingLastPathComponent().appendingPathComponent("historical-models.json")
    }

    public struct Model: Codable, Equatable, Sendable, Identifiable {
        public let id: ActivityModelAccounting.Key
        public let steps: Int?
        public let tokens: Int?
        public let output: Int?
        public let stepsArePartial: Bool
        public let tokensArePartial: Bool
        public let outputIsPartial: Bool
        public let tokenCoverage: String
        public let outputCoverage: String
        public let sessions: Int
        public let efforts: [ActivityModelAccounting.EffortCount]
        public let lastObserved: Date?

        fileprivate init(_ row: ActivityModelAccounting.Row) {
            id = row.key; steps = row.requestCount; tokens = row.tokens; output = row.output
            stepsArePartial = row.stepsArePartial; tokensArePartial = row.tokensArePartial; outputIsPartial = row.outputIsPartial
            tokenCoverage = row.tokenCoverage; outputCoverage = row.outputCoverage
            sessions = row.sessions; efforts = row.efforts; lastObserved = row.lastUsed
        }
    }

    public struct Snapshot: Codable, Equatable, Sendable {
        public var schema = "historical-models/1"
        public let asOf: Date
        public let sessionsScanned: Int
        public let observedSteps: Int
        public let unmeasuredTurns: Int
        public let undatedOrUnallocatedTurns: Int
        public let omittedMalformedSessions: Int
        public let modelRows: [Model]
        public let rebuiltPartitions: Int

        private enum CodingKeys: String, CodingKey {
            case schema, asOf, sessionsScanned, observedSteps, unmeasuredTurns, undatedOrUnallocatedTurns
            case omittedMalformedSessions, modelRows, rebuiltPartitions
        }
    }

    struct Cache: Codable {
        let version = 1
        let metricDefinitions = ActivityMetricDefinitions.version
        let epoch: String
        let asOf: Date
        let partitions: [Partition]
        /// Diagnostic for *this* build. Never serialized to disk as progress.
        var rebuilt = 0
        private enum CodingKeys: String, CodingKey { case version, metricDefinitions, epoch, asOf, partitions }
        // Explicitly decode version markers so earlier reducers cannot be
        // mistaken for current evidence after an application upgrade.
        init(epoch: String, asOf: Date, partitions: [Partition], rebuilt: Int) {
            self.epoch = epoch; self.asOf = asOf; self.partitions = partitions; self.rebuilt = rebuilt
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard try c.decode(Int.self, forKey: .version) == version,
                  try c.decode(String.self, forKey: .metricDefinitions) == metricDefinitions else {
                throw BridgeError.configuration("The saved model index needs to be rebuilt.")
            }
            epoch = try c.decode(String.self, forKey: .epoch)
            asOf = try c.decode(Date.self, forKey: .asOf)
            partitions = try c.decode([Partition].self, forKey: .partitions)
        }

        func snapshot(provider: AgentName?) -> Snapshot {
            let selected = partitions.filter { provider == nil || $0.provider == provider }
            let rows = selected.flatMap(\.models).sorted {
                if ($0.steps ?? 0) != ($1.steps ?? 0) { return ($0.steps ?? 0) > ($1.steps ?? 0) }
                return ($0.id.provider.rawValue, $0.id.model ?? "") < ($1.id.provider.rawValue, $1.id.model ?? "")
            }
            return Snapshot(asOf: asOf, sessionsScanned: selected.reduce(0) { $0 + $1.sessions },
                            observedSteps: selected.reduce(0) { $0 + $1.summary.totalObservedSteps },
                            unmeasuredTurns: selected.reduce(0) { $0 + $1.summary.unmeasuredTurns },
                            undatedOrUnallocatedTurns: selected.reduce(0) { $0 + $1.summary.unallocatedTurns },
                            omittedMalformedSessions: selected.reduce(0) { $0 + $1.omissions }, modelRows: rows,
                            rebuiltPartitions: rebuilt)
        }
    }

    struct Partition: Codable {
        let provider: AgentName
        let revision: String
        let asOf: Date
        let canAdvanceClock: Bool
        let sessions: Int
        let omissions: Int
        let summary: ActivityModelAccounting.Summary
        let models: [Model]

        func isReusable(at cutoff: Date) -> Bool {
            cutoff == asOf || (cutoff > asOf && canAdvanceClock)
        }

        static func build(provider: AgentName, revision: String, sessions: [ActivitySession], asOf: Date) throws -> Self {
            let normalized = ActivityAccountingPrecision.metadataSessions(sessions)
            guard normalized.allSatisfy({ $0.provider == provider }) else { throw BridgeError.configuration("Invalid model index partition.") }
            // A later cutoff can admit a formerly future-dated observation
            // or change eligibility for an open span. Don't advance an index
            // across any known date that was at/after its exclusive boundary.
            let canAdvance = normalized.allSatisfy { session in
                session.turns.allSatisfy { turn in
                    func past(_ date: Date?) -> Bool { date.map { ActivityAccountingPrecision.date($0).map { $0 < asOf } == true } ?? true }
                    let open = turn.completedAt == nil && ["running", "inprogress", "in_progress", "active", "thinking"].contains(turn.status.lowercased())
                    return (!open || session.observedAt < asOf)
                        && past(turn.startedAt) && past(turn.completedAt) && (turn.modelSteps ?? []).allSatisfy { past($0.timestamp) }
                }
            }
            try Task.checkCancellation()
            let result = ActivityModelAccounting.inspect(sessions: normalized, from: nil, to: asOf)
            try Task.checkCancellation()
            return .init(provider: provider, revision: revision, asOf: asOf, canAdvanceClock: canAdvance,
                         sessions: sessions.count, omissions: sessions.count - normalized.count,
                         summary: result.summary, models: result.rows.map(Model.init))
        }
    }

    /// An explicit saved-history read. Nothing here contacts a provider.
    /// The actor serializes builders; later callers reuse the completed build.
    public func load(provider: AgentName? = nil, force: Bool = false) throws -> Snapshot {
        try Task.checkCancellation()
        let previous = force ? nil : (current ?? readCache())
        let result = try ActivityDatabase.readHistoricalModels(at: database, using: previous)
        try Task.checkCancellation()
        current = result
        if result.rebuilt != 0 || result.asOf != previous?.asOf || force {
            if let data = try? BridgeJSON.compactEncoder.encode(result), data.count <= Self.maximumCacheBytes {
                // A read-only filesystem may disable persistence, not reporting.
                try? ActivityAccountingExport.write(data, to: cacheURL, overwrite: true)
            }
        }
        return result.snapshot(provider: provider)
    }

    private func readCache() -> Cache? {
        guard let parent = realpath(cacheURL.deletingLastPathComponent().path, nil) else { return nil }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + cacheURL.lastPathComponent
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              let data = ProjectMemoryReviewedChanges.stableBytes(path: path, limit: Self.maximumCacheBytes),
              let parsed = try? BridgeJSON.decoder.decode(Cache.self, from: data),
              parsed.partitions.count <= AgentName.allCases.count,
              Set(parsed.partitions.map(\.provider)).count == parsed.partitions.count else { return nil }
        // The local sidecar is disposable; refuse malformed counts before
        // they can affect row shares or integer aggregation.
        let limit = Int.max / 128
        guard parsed.partitions.allSatisfy({ p in
            [p.sessions, p.omissions, p.summary.totalObservedSteps, p.summary.unmeasuredTurns, p.summary.unallocatedTurns]
                .allSatisfy { (0..<limit).contains($0) }
            && p.models.allSatisfy { $0.id.provider == p.provider && (0..<limit).contains($0.steps ?? 0) }
        }) else { return nil }
        return parsed
    }
}
