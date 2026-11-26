import Foundation

/// A session file the app already knows from its own collection pass.
public struct LiveTailSource: Equatable, Sendable {
    public var sessionID: String
    public var provider: AgentName
    public var url: URL
    public init(sessionID: String, provider: AgentName, url: URL) {
        self.sessionID = sessionID; self.provider = provider; self.url = url
    }
}

/// What the tail currently knows about one session file.
public struct LiveTailLane: Equatable, Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        case watching
        /// The file could not be read safely (missing, replaced by a link, not
        /// owned by the user). The moments kept are the last ones read.
        case unavailable
    }
    public var sessionID: String
    public var provider: AgentName
    public var status: Status
    public var moments: [LiveMoment]
    /// The route the agent has declared (its own plan or task list), if one
    /// was seen in the part of the file that was followed.
    public var plan: DeclaredPlan? = nil
    /// The provider's own goal record, where it writes one (Codex).
    public var goal: DeclaredGoal? = nil
    /// The provider's own token counter for the goal at recent updates, oldest
    /// first. Readings, not sums: the budget projection uses their difference.
    public var goalSamples: [RouteEstimate.UsageSample] = []
    /// When the provider's file was last modified.
    public var lastWrittenAt: Date?
    /// When this tail last looked successfully. Nil if it never has.
    public var lastCheckedAt: Date?
    /// Moments dropped to stay inside the memory bounds (a lower bound shown to
    /// the reader), plus stretches skipped because the file moved too fast.
    public var evicted: Int
    public var skippedStretches: Int
    public var id: String { sessionID }

    /// Both normal expiry and memory pressure can remove entries; skipped
    /// stretches additionally mean that some input was never parsed at all.
    public var coverageNotice: String? {
        guard evicted > 0 || skippedStretches > 0 else { return nil }
        return skippedStretches > 0
            ? "Some activity was skipped or is no longer shown."
            : "Earlier activity is no longer shown."
    }

    /// Equal in everything a reader sees except when it was last checked. A poll
    /// that found nothing new changes only that, and must not re-render a page.
    public func sameContent(as other: LiveTailLane) -> Bool {
        sessionID == other.sessionID && provider == other.provider && status == other.status && moments == other.moments
            && plan == other.plan && goal == other.goal && goalSamples == other.goalSamples && lastWrittenAt == other.lastWrittenAt && evicted == other.evicted && skippedStretches == other.skippedStretches
    }

    public func observations(now: Date) -> [LiveReading.Observation] {
        let readings = LiveReading.observations(moments: moments, now: now, lastWrittenAt: lastWrittenAt,
                                                lastCheckedAt: status == .watching ? lastCheckedAt : nil)
        guard status == .unavailable else { return readings }
        let message = moments.isEmpty ? "Live file unavailable" : "Live file unavailable; showing last recorded events"
        return [LiveReading.Observation(kind: .silence, text: message)] + readings.filter { $0.kind != .silence }
    }
}

public struct LiveTailSnapshot: Equatable, Sendable {
    public var lanes: [LiveTailLane] = []
    public init(lanes: [LiveTailLane] = []) { self.lanes = lanes }
    public func lane(_ sessionID: String) -> LiveTailLane? { lanes.first { $0.sessionID == sessionID } }

    public func sameContent(as other: LiveTailSnapshot) -> Bool {
        lanes.count == other.lanes.count && zip(lanes, other.lanes).allSatisfy { $0.sameContent(as: $1) }
    }
}

/// Follows the appended bytes of a few session files that the app already
/// knows, and turns them into `LiveMoment`s in memory.
///
/// It only opens regular files owned by the user, never follows a link, and
/// reads nothing but appended bytes. It starts no process, makes no network
/// request and calls no model. Nothing it holds is persisted. The caller
/// decides when to poll (only while a view is showing the result).
public actor LiveTail {
    public struct Limits: Sendable {
        public var maximumSources = 8
        /// How far back from the end of a newly followed file to read.
        /// Large enough to usually include the last plan the agent wrote, which
        /// can be older than the window the lane draws.
        public var initialBytes = 4 * 1_024 * 1_024
        /// Largest append consumed in one poll. A larger jump is skipped to the
        /// newest bytes and shown as a gap instead of reading faster.
        public var bytesPerPoll = 256 * 1_024
        public var ringCapacity = LiveMomentRing.defaultCapacity
        public var window = LiveMomentRing.defaultWindow
        public init() {}
    }

    private struct Parser {
        enum Backend { case codex(CodexMomentParser), claude(ClaudeMomentParser) }
        var backend: Backend
        mutating func parse(_ line: Data) -> LiveMomentParse {
            switch backend {
            case .codex(let parser): return parser.parse(line: line)
            case .claude(var parser):
                let result = parser.parse(line: line)
                backend = .claude(parser)
                return result
            }
        }
    }

    private struct State {
        var source: LiveTailSource
        var parser: Parser
        var ring: LiveMomentRing
        var plan: DeclaredPlan?
        var goal: DeclaredGoal?
        var goalSamples: [RouteEstimate.UsageSample] = []
        var identity: FileIdentity?
        var offset: UInt64 = 0
        var pending = Data()
        var discarding = false
        var status = LiveTailLane.Status.watching
        var lastWrittenAt: Date?
        var lastCheckedAt: Date?
        var skipped = 0
    }

    private var states: [String: State] = [:]
    private let limits: Limits

    public init(limits: Limits = Limits()) { self.limits = limits }

    /// Looks at each source once and returns the current picture. Sources that
    /// are no longer listed are forgotten, so memory follows what is on screen.
    public func poll(sources: [LiveTailSource], now: Date = Date()) -> LiveTailSnapshot {
        // Cancellation can arrive while a caller is waiting to enter this
        // actor, after the view has already requested a reset.
        guard !Task.isCancelled else { return LiveTailSnapshot() }
        let supported = sources.filter { $0.provider == .claude || $0.provider == .codex }
        let grouped = Dictionary(grouping: supported, by: \.sessionID)
        var seen = Set<String>()
        let wanted = Array(supported.filter { seen.insert($0.sessionID).inserted }.prefix(max(0, limits.maximumSources)))
        let ambiguous = Set(wanted.filter { source in
            grouped[source.sessionID]?.contains(where: { $0 != source }) == true
        }.map(\.sessionID))
        let ids = Set(wanted.map(\.sessionID)).subtracting(ambiguous)
        for id in states.keys where !ids.contains(id) { states.removeValue(forKey: id) }
        for source in wanted {
            guard !ambiguous.contains(source.sessionID) else { continue }
            // A session can be remapped to a different adapter even when the
            // path is unchanged. Never parse new records with an old provider.
            var state = states[source.sessionID].flatMap { $0.source == source ? $0 : nil } ?? fresh(source)
            step(&state, now: now)
            states[source.sessionID] = state
        }
        let available = snapshot(order: wanted.map(\.sessionID), now: now)
        let byID = Dictionary(uniqueKeysWithValues: available.lanes.map { ($0.sessionID, $0) })
        return LiveTailSnapshot(lanes: wanted.compactMap { source in
            if ambiguous.contains(source.sessionID) {
                return LiveTailLane(sessionID: source.sessionID, provider: .none, status: .unavailable,
                                    moments: [], lastWrittenAt: nil, lastCheckedAt: nil, evicted: 0, skippedStretches: 0)
            }
            return byID[source.sessionID]
        })
    }

    /// Stops following everything and releases what was held.
    public func reset() { states.removeAll() }

    public var followedSessionIDs: [String] { states.keys.sorted() }

    private func fresh(_ source: LiveTailSource) -> State {
        let parser: Parser
        switch source.provider {
        case .codex: parser = Parser(backend: .codex(CodexMomentParser(sessionID: source.sessionID)))
        default: parser = Parser(backend: .claude(ClaudeMomentParser(sessionID: source.sessionID)))
        }
        return State(source: source, parser: parser, ring: LiveMomentRing(capacity: limits.ringCapacity, window: limits.window))
    }

    private func snapshot(order: [String], now: Date) -> LiveTailSnapshot {
        LiveTailSnapshot(lanes: order.compactMap { id in
            guard let state = states[id] else { return nil }
            return LiveTailLane(sessionID: id, provider: state.source.provider, status: state.status, moments: state.ring.moments,
                                plan: state.plan, goal: state.goal, goalSamples: state.goalSamples, lastWrittenAt: state.lastWrittenAt, lastCheckedAt: state.lastCheckedAt,
                                evicted: state.ring.evicted, skippedStretches: state.skipped)
        })
    }

    private func step(_ state: inout State, now: Date) {
        let stat: FileStat
        do { stat = try LiveTailFile.stat(state.source.url) }
        catch { state.status = .unavailable; return }

        var gap = false
        if let identity = state.identity, identity != stat.identity || stat.size < state.offset {
            // Replaced or truncated: what was held no longer describes the file.
            state = fresh(state.source)
            gap = true
        }
        state.status = .watching
        state.identity = stat.identity
        state.lastWrittenAt = stat.modified
        let isNew = state.lastCheckedAt == nil || gap

        if gap {
            state.skipped += 1
            state.ring.apply([gapMoment(state.source, at: now, offset: 0)], now: now)
        }
        if isNew {
            let start = stat.size > UInt64(limits.initialBytes) ? stat.size - UInt64(limits.initialBytes) : 0
            state.offset = start
            // Starting mid-file: the first bytes are probably half a line.
            state.discarding = start > 0
        } else if stat.size - state.offset > UInt64(limits.bytesPerPoll) {
            state.offset = stat.size - UInt64(limits.bytesPerPoll)
            state.pending = Data(); state.discarding = true
            state.skipped += 1
            state.ring.apply([gapMoment(state.source, at: now, offset: state.offset)], now: now)
        }

        // A newly followed file's backfill is read in chunks within this one
        // look. Reading only one chunk and leaving the rest made the next poll
        // see a "too big a jump", skip ahead and draw a false gap.
        var budget = isNew ? limits.initialBytes : limits.bytesPerPoll
        while stat.size > state.offset, budget > 0 {
            let count = Int(min(stat.size - state.offset, UInt64(limits.bytesPerPoll), UInt64(budget)))
            do {
                let data = try LiveTailFile.read(state.source.url, expecting: stat.identity, offset: state.offset, count: count)
                guard !data.isEmpty else { break }
                state.offset += UInt64(data.count)
                budget -= data.count
                ingest(data, into: &state, now: now)
            } catch {
                state.status = .unavailable
                return
            }
        }
        state.lastCheckedAt = now
        state.ring.prune(now: now)
    }

    private func gapMoment(_ source: LiveTailSource, at now: Date, offset: UInt64) -> LiveMoment {
        LiveMoment(id: "gap:\(source.sessionID):\(offset)", provider: source.provider, sessionID: source.sessionID,
                   kind: .gap, startedAt: now, endedAt: now, outcome: .unknown)
    }

    private func ingest(_ data: Data, into state: inout State, now: Date) {
        var chunk = data
        if state.discarding {
            guard let newline = chunk.firstIndex(of: 10) else { return }
            chunk = Data(chunk[chunk.index(after: newline)...])
            state.discarding = false
        }
        let buffer = state.pending + chunk
        state.pending = Data()
        var updates: [LiveMoment] = []
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 10) {
            let line = Data(buffer[start..<newline])
            start = buffer.index(after: newline)
            guard !line.isEmpty else { continue }
            let result = state.parser.parse(line)
            updates += result.moments
            for change in result.planUpdates {
                var plan = state.plan ?? DeclaredPlan(source: state.source.provider)
                plan.apply(change)
                state.plan = plan
            }
            if let goal = result.goal, goal.at >= (state.goal?.at ?? .distantPast) {
                state.goal = goal
                if let tokens = goal.tokensUsed, goal.at > (state.goalSamples.last?.at ?? .distantPast) {
                    state.goalSamples.append(RouteEstimate.UsageSample(at: goal.at, tokens: tokens))
                    if state.goalSamples.count > 60 { state.goalSamples.removeFirst(state.goalSamples.count - 60) }
                }
            }
            if result.unreadable {
                updates.append(gapMoment(state.source, at: now, offset: state.offset - UInt64(buffer.count - start)))
            }
        }
        let rest = Data(buffer[start...])
        if rest.count > LiveMomentSupport.maximumLineBytes {
            state.discarding = true
            updates.append(gapMoment(state.source, at: now, offset: state.offset))
        } else {
            state.pending = rest
        }
        state.ring.apply(updates, now: now)
    }
}

struct FileIdentity: Equatable, Sendable {
    var device: Int32
    var inode: UInt64
}

struct FileStat: Sendable {
    var identity: FileIdentity
    var size: UInt64
    var modified: Date
}

/// Safe, read-only access to a single already-known file.
enum LiveTailFile {
    static func stat(_ url: URL) throws -> FileStat {
        var named = Darwin.stat()
        guard lstat(url.path, &named) == 0, named.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              named.st_uid == geteuid(), named.st_size >= 0 else {
            throw BridgeError.invalidRequest("The session file is not an owned regular file.")
        }
        return FileStat(identity: FileIdentity(device: named.st_dev, inode: UInt64(named.st_ino)), size: UInt64(named.st_size),
                        modified: Date(timeIntervalSince1970: TimeInterval(named.st_mtimespec.tv_sec) + TimeInterval(named.st_mtimespec.tv_nsec) / 1e9))
    }

    /// Reads up to `count` bytes at `offset`, only if the opened file is still
    /// the one that was inspected.
    static func read(_ url: URL, expecting identity: FileIdentity, offset: UInt64, count: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw BridgeError.invalidRequest("The session file could not be opened safely.") }
        defer { close(fd) }
        var opened = Darwin.stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), opened.st_uid == geteuid(),
              opened.st_dev == identity.device, UInt64(opened.st_ino) == identity.inode else {
            throw BridgeError.invalidRequest("The session file changed while it was being opened.")
        }
        var buffer = [UInt8](repeating: 0, count: max(0, count))
        let read = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) }
        guard read >= 0 else { throw BridgeError.invalidRequest("The session file could not be read.") }
        return Data(buffer.prefix(read))
    }
}
