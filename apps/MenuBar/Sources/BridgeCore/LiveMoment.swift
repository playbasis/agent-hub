import Foundation

/// One thing a provider's own local record says happened, at the time it says
/// it happened. Moments are a transient, in-memory view of the tail of an
/// already-known session file. They are metadata only: no command text, tool
/// arguments, output, prompt or reasoning ever enters this type, and they are
/// never persisted, summed into accounting or added to the `activity/1`
/// contract.
public struct LiveMoment: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case request, reply, modelStep, tool, fileChange, handoff, helperJoined
        /// A later record about a helper that already exists: it finished, was
        /// interrupted, or the lead interacted with it. `toolName` holds which.
        case helperUpdate
        case plan, compaction, question, turnStarted, turnFinished
        /// Bytes that were deliberately skipped (too large, or too far behind).
        case gap
    }

    public enum Outcome: String, Sendable {
        case succeeded, failed, interrupted, denied
        /// Requested but no result recorded yet. This is not proof that it is
        /// running: it may also be waiting for approval, or the record is lost.
        case open
        case unknown
    }

    public var id: String
    public var provider: AgentName
    public var sessionID: String
    public var turnID: String?
    public var kind: Kind
    /// Same vocabulary as `ActivityTurn.categories` ("tests", "execution", …).
    public var category: String?
    public var startedAt: Date
    /// Nil while `outcome == .open`, and for instantaneous records.
    public var endedAt: Date?
    public var outcome: Outcome
    /// A file name, never a path, and never a credential-like name.
    public var artifact: String?
    /// Native tool name (e.g. "Bash"). A name, not content.
    public var toolName: String?
    /// Explicit thread/session identifiers named by the provider. Never inferred.
    public var relatedSessionIDs: [String]
    /// The provider's own ID for the tool call or item ("call_…", "toolu_…"),
    /// the same one a turn's native detail page carries, so a mark can open the
    /// exact operation. An identifier, not content.
    public var nativeItemID: String?

    public init(id: String, provider: AgentName, sessionID: String, turnID: String? = nil, kind: Kind,
                category: String? = nil, startedAt: Date, endedAt: Date? = nil, outcome: Outcome = .unknown,
                artifact: String? = nil, toolName: String? = nil, relatedSessionIDs: [String] = [], nativeItemID: String? = nil) {
        self.id = id; self.provider = provider; self.sessionID = sessionID; self.turnID = turnID
        self.kind = kind; self.category = category; self.startedAt = startedAt; self.endedAt = endedAt
        self.outcome = outcome; self.artifact = artifact; self.toolName = toolName
        self.relatedSessionIDs = relatedSessionIDs
        self.nativeItemID = nativeItemID
    }

    /// The moment the record stops changing, used for ordering and expiry.
    public var lastActivityAt: Date { endedAt ?? startedAt }

    public var isOpen: Bool { outcome == .open }

    /// The saved turn this moment's native turn ID belongs to, if the session
    /// has it. Saved turn IDs carry a provider prefix ("codex:turn:<id>").
    public func matchingTurnID(in savedTurnIDs: [String]) -> String? {
        Self.matchingTurnID(provider: provider, turnID: turnID, in: savedTurnIDs)
    }

    public static func matchingTurnID(provider: AgentName, turnID: String?, in savedTurnIDs: [String]) -> String? {
        guard let turnID, !turnID.isEmpty else { return nil }
        // Match only the collector's explicit provider-specific encoding.
        // Arbitrary suffix matches can point at a different provider or turn.
        let canonical: String
        switch provider {
        case .codex: canonical = "codex:turn:\(turnID)"
        case .claude: canonical = "claude-request:\(turnID)"
        default: return nil
        }
        return savedTurnIDs.first { $0 == canonical || $0 == turnID }
    }

    /// Version of the provider-record interpretation. A parser that no longer
    /// recognises a provider's shape must say so instead of guessing.
    public static let adapterVersion = 1
}

/// A bounded, in-memory set of recent moments for one session. Updating an id
/// replaces it, so a Claude tool call that was open becomes closed in place.
public struct LiveMomentRing: Equatable, Sendable {
    /// Large enough for the busiest two hours the lane can show; bounded so a
    /// runaway transcript can't grow it.
    public static let defaultCapacity = 4_000
    /// The longest window the lane offers. Keeping less would make the 30 min
    /// and 2 hours choices show the same few minutes squeezed to one edge.
    public static let defaultWindow: TimeInterval = TraceWindow.twoHours.seconds
    /// How long after an open call a model step or reply must be recorded to
    /// show the session carried on without its result (streamed parallel calls
    /// land within seconds of each other).
    static let supersededMargin: TimeInterval = 60

    public private(set) var moments: [LiveMoment] = []
    /// Moments dropped to stay inside the bounds. Shown as a lower bound.
    public private(set) var evicted = 0
    private let capacity: Int
    private let window: TimeInterval

    public init(capacity: Int = LiveMomentRing.defaultCapacity, window: TimeInterval = LiveMomentRing.defaultWindow) {
        self.capacity = max(1, capacity)
        self.window = max(1, window)
    }

    /// Returns true when the visible content changed, so callers can skip a
    /// publish for identical input.
    @discardableResult
    public mutating func apply(_ updates: [LiveMoment], now: Date) -> Bool {
        let before = moments
        let beforeEvicted = evicted
        for update in updates {
            if let index = moments.firstIndex(where: { $0.id == update.id }) {
                // A later record never reopens a closed moment.
                if moments[index].isOpen || !update.isOpen { moments[index] = update }
            } else {
                moments.append(update)
            }
        }
        prune(now: now)
        return before != moments || beforeEvicted != evicted
    }

    public mutating func prune(now: Date) {
        moments.sort { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        let cutoff = now.addingTimeInterval(-window)
        // A call that is open past the window while newer settled records follow
        // it was superseded: the session carried on without ever writing its
        // result (an interrupted or rejected call, a lost line). Calling it
        // "open for 99 hours" would be false, and its hollow bar would stretch
        // across a lane whatever time scale is chosen. It stops being open and
        // ages out like any other old record.
        // Proof that it moved on is a model step, reply, new request or turn
        // boundary recorded well after the call began: none of those can
        // happen while a call is still waiting for its result. A parallel
        // call finishing is not proof, so it doesn't count.
        let progressKinds: Set<LiveMoment.Kind> = [.modelStep, .reply, .request, .turnStarted, .turnFinished]
        if let newestProgress = moments.filter({ progressKinds.contains($0.kind) }).map(\.startedAt).max() {
            for index in moments.indices where moments[index].isOpen && moments[index].startedAt < cutoff
                && newestProgress > moments[index].startedAt.addingTimeInterval(Self.supersededMargin) {
                moments[index].outcome = .unknown
                moments[index].endedAt = moments[index].startedAt
            }
        }
        // Open calls otherwise outlive the time window when capacity permits:
        // forgetting them could hide something that might still be waiting.
        let kept = moments.filter { $0.isOpen || $0.lastActivityAt >= cutoff }
        evicted += moments.count - kept.count
        moments = kept
        if moments.count > capacity {
            var excess = moments.count - capacity
            var survivors: [LiveMoment] = []
            for moment in moments {
                if excess > 0, !moment.isOpen { excess -= 1; evicted += 1; continue }
                survivors.append(moment)
            }
            // If open calls alone exceed capacity, retain the newest ones.
            // Otherwise an incomplete or malformed transcript could grow this
            // supposedly bounded in-memory ring without limit.
            if excess > 0 {
                survivors.removeFirst(excess)
                evicted += excess
            }
            moments = survivors
        }
    }
}
