import Foundation

/// Passive metadata adapter. It never starts Claude or reads its credential store.
/// Collection covers a bounded set of recent local transcripts, not the account.
public struct ClaudeActivityCollector: Sendable {
    private let cache: ClaudeActivityCache

    /// `ledger` records which older transcripts have been read in full, so
    /// history is backfilled once and again when the reader changes.
    public init(root: URL? = nil, ledger: URL? = nil) {
        cache = ClaudeActivityCache(root: root ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true), ledger: ledger)
    }

    /// Call after the collected sessions were saved.
    func didCommit() async { await cache.didCommit() }

    public func collect(now: Date = Date()) async -> ActivityCollection {
        await cache.collect(now: now)
    }
}

private actor ClaudeActivityCache {
    private let root: URL
    private var previous: ActivityCollection?
    private var files: [String: CachedFile] = [:]
    private let fileLimit = 40
    private let enumerationLimit = 25_000
    /// Older transcripts read per refresh, beyond the recent ones.
    private let backfillBytes = 96 * 1_024 * 1_024
    private let ledger: URL?
    private var done: [String: String] = [:]
    private var pending: [String: String] = [:]

    private struct CachedFile {
        var signature: String
        var session: ActivitySession?
        var identifier: String
        var offset: UInt64
        /// The bytes just before `offset`, to tell an appended file from a rewritten one.
        var mark: Data
        var accumulator: ClaudeActivityParser.Accumulator
    }

    private struct Ledger: Codable { var reader: String; var files: [String: String] }
    /// Change this when the reader starts extracting something new.
    static let readerVersion = "claude-reader/3"

    init(root: URL, ledger: URL?) {
        self.root = root
        self.ledger = ledger
        if let ledger, let data = try? Data(contentsOf: ledger),
           let saved = try? JSONDecoder().decode(Ledger.self, from: data), saved.reader == Self.readerVersion {
            done = saved.files
        }
    }

    func didCommit() {
        guard let ledger, !pending.isEmpty else { return }
        done.merge(pending) { _, new in new }
        pending = [:]
        if let data = try? JSONEncoder().encode(Ledger(reader: Self.readerVersion, files: done)) {
            try? data.write(to: ledger, options: .atomic)
        }
    }

    private func load(_ url: URL, identifier: String, signature: String, previous: CachedFile?,
                      modified: Date, now: Date) throws -> CachedFile {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        func mark(_ end: UInt64) throws -> Data {
            let size = min(end, 256)
            try handle.seek(toOffset: end - size)
            return try handle.read(upToCount: Int(size)) ?? Data()
        }
        var accumulator = ClaudeActivityParser.Accumulator(url: url)
        var offset: UInt64 = 0
        if let previous, previous.identifier == identifier, previous.offset <= length,
           try mark(previous.offset) == previous.mark {
            accumulator = previous.accumulator
            offset = previous.offset
        }
        let read = try ClaudeActivityParser.consume(handle, from: offset, into: &accumulator)
        var complete = accumulator
        if !read.rest.isEmpty { complete.consume(read.rest) }
        return CachedFile(signature: signature,
            session: complete.session(truncated: false, fallbackDate: modified, observedAt: now),
            identifier: identifier, offset: read.end, mark: try mark(read.end), accumulator: accumulator)
    }

    func collect(now: Date) -> ActivityCollection {
        if let previous, (0..<60).contains(now.timeIntervalSince(previous.health.checkedAt)) {
            return previous
        }
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else {
            return save(ActivityCollection(sessions: [], health: ActivitySourceHealth(
                id: "claude.activity", status: "unavailable", checkedAt: now,
                message: "No local Claude project transcripts found. Connection state is unknown.")))
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey,
            .contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey]
        var enumerationError = false
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                enumerationError = true; return true
            }) else {
            return save(ActivityCollection(sessions: [], health: ActivitySourceHealth(
                id: "claude.activity", status: "unavailable", checkedAt: now,
                message: "Local Claude transcripts could not be enumerated.")))
        }
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        var candidates: [(url: URL, modified: Date, signature: String, identifier: String, size: Int)] = []
        var visited = 0
        var enumerationBound = false
        for case let url as URL in enumerator {
            visited += 1
            if visited > enumerationLimit { enumerationBound = true; break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                enumerationError = true; continue
            }
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            guard values.isRegularFile == true, url.pathExtension == "jsonl",
                  url.lastPathComponent != "journal.jsonl",
                  let modified = values.contentModificationDate else { continue }
            let identifier = String(describing: values.fileResourceIdentifier)
            let signature = "\(modified.timeIntervalSince1970):\(values.fileSize ?? -1):\(identifier)"
            candidates.append((url, modified, signature, identifier, values.fileSize ?? 0))
        }
        candidates.sort { $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified > $1.modified }
        let selected = Array(candidates.filter { $0.modified >= cutoff }.prefix(fileLimit))
        // The ledger compares without the file identifier, which is not stable across restarts.
        func stamp(_ modified: Date, _ size: Int) -> String { "\(modified.timeIntervalSince1970):\(size)" }
        var older: [(url: URL, modified: Date, signature: String, identifier: String, size: Int)] = []
        if ledger != nil {
            let recent = Set(selected.map(\.url.path))
            var budget = backfillBytes
            for candidate in candidates where budget > 0 && !recent.contains(candidate.url.path)
                && done[candidate.url.path] != stamp(candidate.modified, candidate.size) {
                older.append(candidate)
                budget -= max(candidate.size, 1)
            }
        }
        pending = [:]
        var sessions: [String: ActivitySession] = [:]
        var paths: [String: String] = [:]
        var nextFiles: [String: CachedFile] = [:]
        var failed = 0
        for (index, candidate) in (selected + older).enumerated() {
            let cached: CachedFile
            if let old = files[candidate.url.path], old.signature == candidate.signature {
                cached = old
            } else {
                do {
                    cached = try load(candidate.url, identifier: candidate.identifier, signature: candidate.signature,
                        previous: files[candidate.url.path], modified: candidate.modified, now: now)
                } catch {
                    failed += 1
                    // An unreadable old file must not hold the backfill queue; it is retried when it changes.
                    if index >= selected.count { pending[candidate.url.path] = stamp(candidate.modified, candidate.size) }
                    continue
                }
            }
            // Backfilled files are read once; only recent ones stay in memory.
            if index < selected.count { nextFiles[candidate.url.path] = cached }
            pending[candidate.url.path] = stamp(candidate.modified, candidate.size)
            if var session = cached.session {
                session.observedAt = now
                // Copied transcripts sometimes retain native identity. Keep one view.
                if sessions[session.id].map({ $0.updatedAt <= session.updatedAt }) ?? true {
                    sessions[session.id] = session
                    paths[session.id] = candidate.url.path
                }
            }
        }
        files = nextFiles
        let sorted = sessions.values.sorted { $0.updatedAt > $1.updatedAt }
        let partialFiles = sorted.filter { !$0.historyComplete }.count
        var coverage = "Local transcript metadata only: \(selected.count) recent files, modified within 14 days; refreshes at most once per minute. Live runtime state and human prompt origin may be unknown."
        let waiting = ledger == nil ? 0 : candidates.filter { done[$0.url.path] != stamp($0.modified, $0.size) && pending[$0.url.path] == nil }.count
        if waiting > 0 { coverage += " Still reading \(waiting) older files." }
        else if ledger == nil, candidates.filter({ $0.modified >= cutoff }).count > fileLimit { coverage += " Limited to the newest \(fileLimit) files." }
        if partialFiles > 0 { coverage += " \(partialFiles) sessions have partial history; measurements are lower bounds." }
        if failed > 0 || enumerationError { coverage += " Some files could not be read." }
        if enumerationBound { coverage += " Directory discovery reached its safety bound." }
        return save(ActivityCollection(sessions: sorted, health: ActivitySourceHealth(
            id: "claude.activity", status: sorted.isEmpty ? "unavailable" : "partial",
            checkedAt: now, lastSuccessAt: sorted.isEmpty ? previous?.health.lastSuccessAt : now,
            message: coverage), sourceFiles: paths))
    }

    private func save(_ collection: ActivityCollection) -> ActivityCollection {
        previous = collection
        return collection
    }
}

struct ClaudeActivityParser {
    private struct Request {
        var turn: ActivityTurn
        var tools: [String: (category: String, artifact: ActivityArtifact?)] = [:]
        var skills: [String: ActivitySkillUse] = [:]
        /// When the work this request answers began: the human prompt, or the
        /// end of the request before it when a tool result triggered it.
        var began: Date?
        var lastSnapshot: Date?
    }

    static let turnLimit = 20_000
    /// Every record type seen in local transcripts is in one of these three
    /// lists; a new one fails `ObservedLabelTests`.
    static let readRecordTypes: Set<String> = ["assistant", "user", "attachment", "system", "summary",
        "agent-name", "ai-title", "custom-title", "relocated"]
    /// Bookkeeping with no model work, names or timings the app reports.
    static let unusedRecordTypes: Set<String> = ["api-request", "api-request-route", "api-request-shape",
        "artifact-autoreact-ledger", "artifact-comment-monitor", "atis-latch", "bridge-session", "call-started",
        "cost-state", "data-flow-incomplete", "data-flow-records", "denial-counts", "derived-from",
        "file-history-delta", "file-history-snapshot", "frame-link", "last-prompt", "mode", "permission-mode",
        "pr-link", "queue-operation", "session-owner", "tools-used"]
    /// A stored copy of what was sent to the model. It carries a `role`, so
    /// reading it as a message invents prompts and responses.
    static let ignoredRecordTypes: Set<String> = ["api-request-blob"]

    static func read(_ url: URL, byteLimit: Int, fallbackDate: Date, observedAt: Date) throws -> ActivitySession? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        var accumulator = Accumulator(url: url)
        guard length > UInt64(byteLimit) else {
            let rest = try consume(handle, from: 0, into: &accumulator).rest
            if !rest.isEmpty { accumulator.consume(rest) }
            return accumulator.session(truncated: false, fallbackDate: fallbackDate, observedAt: observedAt)
        }
        // Preserve initial identity/cwd metadata, and the instruction files
        // and skill list recorded at the start, as well as the recent tail.
        try handle.seek(toOffset: 0)
        let head = try handle.read(upToCount: 524_288) ?? Data()
        if let newline = head.lastIndex(of: 10) {
            for line in head.prefix(through: newline).split(separator: 10) { accumulator.consume(Data(line), metadataOnly: true) }
        }
        try handle.seek(toOffset: length - UInt64(byteLimit))
        let tail = try handle.read(upToCount: byteLimit) ?? Data()
        if let newline = tail.firstIndex(of: 10) {
            for line in tail.suffix(from: tail.index(after: newline)).split(separator: 10) { accumulator.consume(Data(line)) }
        }
        return accumulator.session(truncated: true, fallbackDate: fallbackDate, observedAt: observedAt)
    }

    /// Streams whole lines from `offset`. Returns where the last whole line
    /// ended and any unterminated final line.
    static func consume(_ handle: FileHandle, from offset: UInt64, into accumulator: inout Accumulator) throws -> (end: UInt64, rest: Data) {
        try handle.seek(toOffset: offset)
        var rest = Data()
        var end = offset
        while true {
            let more = try autoreleasepool { () -> Bool in
                guard let chunk = try handle.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty else { return false }
                guard let last = chunk.lastIndex(of: 10) else { rest.append(chunk); return true }
                var whole = rest
                whole.append(chunk[chunk.startIndex...last])
                for line in whole.split(separator: 10) { accumulator.consume(Data(line)) }
                end += UInt64(whole.count)
                rest = Data(chunk[chunk.index(after: last)...])
                return true
            }
            if !more { return (end, rest) }
        }
    }

    /// Everything read so far from one transcript, so a growing file only
    /// needs its appended lines.
    struct Accumulator {
        private let parentFromPath: String?
        private let agentFromPath: String
        private let child: Bool
    private var nativeID: String?
    private var project: String?
    private var title: String?
    private var titleRank = 0
    private var earliest: Date?
    private var latest: Date?
    private var requests: [String: Request] = [:]
    private var promptIDs: Set<String> = []
    private var pendingPrompts = 0
    private var pendingHumans: Int?
    private var pendingTimestamp: Date?
    // Skill tool calls by tool ID, so the injected skill text that follows
    // can report its size. Slash-invoked skills wait for their response.
    private var skillOwners: [String: String] = [:]
    private var pendingSkills: [ActivitySkillUse] = []
    // What the session started with: sizes and paths, never contents.
    private var startContext = ActivityStartContext()
    private var sawStart = false
    private var clientVersion: String?
    private var malformed = false
    private var unknownTimestamp = false
    private var unknownIdentity = false
    private var hasTranscript = false
    // The newest user record and whether a person wrote it, and the newest
    // request, so a request can be dated from what triggered it.
    private var lastUser: (at: Date, isPrompt: Bool)?
    private var verifiers = ProjectVerifiers.none
    private var verifiersLoaded = false
    private var lastRequestID: String?
    private var explicitParent: String?

        init(url: URL) {
            let components = url.pathComponents
            let subagentIndex = components.firstIndex(of: "subagents")
            parentFromPath = subagentIndex.flatMap { $0 > 0 ? components[$0 - 1] : nil }
            agentFromPath = url.deletingPathExtension().lastPathComponent
            child = subagentIndex != nil || agentFromPath.hasPrefix("agent-")
        }

        private mutating func name(_ value: String, rank: Int) {
            guard rank >= titleRank else { return }
            title = TraceRedactor.redact(value, maximumCharacters: 120); titleRank = rank
        }

        mutating func consume(_ line: Data, metadataOnly: Bool = false) {
        guard let root = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
            malformed = true; return
        }
        let message = root["message"] as? [String: Any] ?? root
        let type = ClaudeActivityParser.string(root["type"]) ?? ClaudeActivityParser.string(message["role"])
        if let type, ClaudeActivityParser.ignoredRecordTypes.contains(type) { return }
        let timestamp = ClaudeActivityParser.date(root["timestamp"]) ?? ClaudeActivityParser.date(root["created_at"])
        if let timestamp {
            earliest = min(earliest ?? timestamp, timestamp)
            latest = max(latest ?? timestamp, timestamp)
        }
        nativeID = ClaudeActivityParser.string(root["sessionId"]) ?? ClaudeActivityParser.string(root["session_id"]) ?? nativeID
        // A session belongs to the folder it started in; later lines
        // follow the shell as it moves into subfolders.
        project = project ?? ClaudeActivityParser.path(root["cwd"])
        explicitParent = ClaudeActivityParser.string(root["parentSessionId"]) ?? ClaudeActivityParser.string(root["parent_session_id"]) ?? explicitParent
        if type == "summary", let value = ClaudeActivityParser.string(root["summary"]) { name(value, rank: 1) }
        if type == "agent-name", let value = ClaudeActivityParser.string(root["agentName"]) { name(value, rank: 2) }
        if type == "ai-title", let value = ClaudeActivityParser.string(root["aiTitle"]) { name(value, rank: 3) }
        if let custom = ClaudeActivityParser.string(root["customTitle"]) ?? ClaudeActivityParser.string(root["custom_title"]) { name(custom, rank: 4) }
        if let moved = ClaudeActivityParser.path(root["relocatedCwd"]) { project = project ?? moved }
        if let version = ClaudeActivityParser.string(root["version"]), version.count <= 40 { clientVersion = version }
        // Start-of-session records sit in the head; later ones mean a file changed.
        if type == "attachment", let attachment = root["attachment"] as? [String: Any] {
            if ClaudeActivityParser.record(attachment, timestamp: timestamp, into: &startContext) { sawStart = true }
            return
        }

        // Never attach an old head prompt to a tail response across a gap.
        if metadataOnly { return }

        if type == "user" || ClaudeActivityParser.string(message["role"]) == "user" {
            hasTranscript = true
            if let loaded = ClaudeActivityParser.skillText(message) {
                // Only the folder and the text's length are kept.
                let directory = ClaudeActivityParser.path(loaded.directory).map { TraceRedactor.redact($0, maximumCharacters: 1_024) }
                if let toolID = ClaudeActivityParser.string(root["sourceToolUseID"]), let owner = skillOwners[toolID],
                   var request = requests[owner], var use = request.skills[toolID] {
                    use.path = directory ?? use.path
                    use.loadedCharacters = loaded.characters
                    request.skills[toolID] = use
                    request.turn.skills = request.skills.values.sorted { $0.id < $1.id }
                    requests[owner] = request
                } else if let directory, let name = SkillReference.name(forSkillDirectory: loaded.directory) {
                    let id = ClaudeActivityParser.string(root["uuid"]) ?? TraceCrypto.digest(Data(line))
                    pendingSkills.append(ActivitySkillUse(id: "claude-skill:\(id)", name: name, trigger: .command,
                        path: directory, timestamp: timestamp, loadedCharacters: loaded.characters))
                }
                return
            }
            let prompt = ClaudeActivityParser.isPrompt(root: root, message: message)
            if let timestamp { lastUser = (timestamp, prompt) }
            // A marker Claude Code writes when a person stops the work.
            if ClaudeActivityParser.isInterruptMarker(message), let id = lastRequestID, var request = requests[id], request.turn.status != "completed" {
                request.turn.status = "interrupted"
                requests[id] = request
            }
            // The marker is the system saying so, not a person asking again.
            if ClaudeActivityParser.isInterruptMarker(message) { return }
            guard prompt else { return }
            let key = ClaudeActivityParser.string(root["uuid"]) ?? ClaudeActivityParser.string(root["promptId"]) ?? TraceCrypto.digest(Data(line))
            guard promptIDs.insert(key).inserted else { return }
            pendingPrompts += 1
            pendingTimestamp = pendingTimestamp ?? timestamp
            if ClaudeActivityParser.isHumanPrompt(root: root) { pendingHumans = (pendingHumans ?? 0) + 1 }
            return
        }
        guard type == "assistant" || ClaudeActivityParser.string(message["role"]) == "assistant" else { return }
        hasTranscript = true
        let model = ClaudeActivityParser.string(message["model"]) ?? ClaudeActivityParser.string(root["model"])
        guard model != "<synthetic>", model != "synthetic" else { return }
        if !verifiersLoaded, let project {
            // A worktree (even a removed one) uses the checks its main checkout declares too.
            verifiers = ProjectVerifiers.merged([project, ProjectIdentity.shared.canonical(project)].compactMap { $0 }); verifiersLoaded = true
        }
        let requestID = ClaudeActivityParser.string(root["requestId"]) ?? ClaudeActivityParser.string(root["request_id"])
            ?? ClaudeActivityParser.string(message["id"]) ?? ClaudeActivityParser.string(root["uuid"])
        guard let requestID else { unknownIdentity = true; return }
        if timestamp == nil { unknownTimestamp = true }
        var request = requests[requestID] ?? Request(turn: ActivityTurn(
            id: "claude-request:\(requestID)", startedAt: timestamp, status: "observed",
            promptCount: 0, model: model))
        if requests[requestID] == nil {
            // Dated from its trigger: the prompt, or the previous request's
            // end for a tool result, so tool time is not lost between them.
            if let trigger = lastUser, let timestamp, trigger.at <= timestamp {
                let previousEnd = lastRequestID.flatMap { requests[$0]?.lastSnapshot }
                request.began = trigger.isPrompt ? trigger.at : min(previousEnd ?? trigger.at, trigger.at)
            }
        }
        lastRequestID = requestID
        if let timestamp { request.lastSnapshot = max(request.lastSnapshot ?? timestamp, timestamp) }
        if requests[requestID] == nil, pendingPrompts > 0 {
            request.turn.promptCount = pendingPrompts
            request.turn.humanPromptCount = pendingHumans
            pendingPrompts = 0; pendingHumans = nil; pendingTimestamp = nil
        }
        if requests[requestID] == nil, !pendingSkills.isEmpty {
            for use in pendingSkills { request.skills[use.id] = use }
            pendingSkills = []
        }
        request.turn.model = model ?? request.turn.model
        request.turn.effort = ClaudeActivityParser.string(root["effort"]) ?? ClaudeActivityParser.string(message["effort"]) ?? request.turn.effort
        if let usage = message["usage"] as? [String: Any] ?? root["usage"] as? [String: Any] {
            request.turn.usage = ClaudeActivityParser.mergeUsage(usage, previous: request.turn.usage)
        }
        // A response snapshot's timestamp is an observation, not a start/end pair.
        if let milliseconds = ClaudeActivityParser.number(root["duration_ms"]) ?? ClaudeActivityParser.number(message["duration_ms"]), milliseconds >= 0,
           let timestamp, milliseconds / 1_000 <= timestamp.timeIntervalSince1970 {
            request.turn.durationSeconds = milliseconds / 1_000
            request.turn.completedAt = timestamp
            request.turn.startedAt = timestamp.addingTimeInterval(-milliseconds / 1_000)
        }
        if let reason = ClaudeActivityParser.string(message["stop_reason"]), reason == "end_turn" || reason == "stop_sequence" {
            request.turn.status = "completed"
        }
        let blocks = message["content"] as? [[String: Any]] ?? []
        for (index, block) in blocks.enumerated() where ClaudeActivityParser.string(block["type"]) == "tool_use" {
            guard let name = ClaudeActivityParser.string(block["name"]) else { continue }
            let toolID = ClaudeActivityParser.string(block["id"]) ?? "\(ClaudeActivityParser.string(message["id"]) ?? requestID):\(index):\(name)"
            request.tools[toolID] = (ClaudeActivityParser.category(name, input: block["input"] as? [String: Any], verifiers: verifiers), ClaudeActivityParser.artifact(block, name: name, project: project, id: toolID))
            // Streamed snapshots repeat blocks; keep the size learned since.
            if request.skills[toolID] == nil, let use = ClaudeActivityParser.skillUse(block, name: name, id: toolID, timestamp: timestamp) {
                request.skills[toolID] = use
                if use.trigger == .tool { skillOwners[toolID] = requestID }
            }
        }
        if message["content"] != nil || !request.tools.isEmpty { request.turn.toolCount = request.tools.count }
        request.turn.categories = request.tools.values.reduce(into: [:]) { $0[$1.category, default: 0] += 1 }
        request.turn.artifacts = request.tools.values.compactMap(\.artifact).sorted { $0.id < $1.id }
        // Content-bearing responses establish a measured list, even empty.
        if message["content"] != nil || !request.skills.isEmpty {
            request.turn.skills = request.skills.values.sorted { $0.id < $1.id }
        }
        requests[requestID] = request
        }

        func session(truncated: Bool, fallbackDate: Date, observedAt: Date) -> ActivitySession? {
            guard hasTranscript else { return nil }
            let parent = explicitParent ?? (child ? (parentFromPath ?? nativeID) : nil)
            let identity = child ? "\(parent ?? "unknown")/\(agentFromPath)" : (nativeID ?? agentFromPath)
            let sessionID = "claude:\(identity)"
            var turns = requests.values.map { request -> ActivityTurn in
                var turn = request.turn
                // A request with no provider-reported duration gets the span the
                // transcript itself shows: from what triggered it to its last
                // record. It includes waiting on tools, as Codex turns do; it is
                // never invented when the records can't show it.
                if turn.durationSeconds == nil, let began = request.began, let end = request.lastSnapshot, end > began {
                    turn.startedAt = began
                    turn.completedAt = end
                    // A span over a day keeps its ends, so accounting flags it as
                    // suspect and leaves it out of time, but it gets no duration.
                    if !ActivityAnalytics.isSuspectLength(start: began, end: end) { turn.durationSeconds = end.timeIntervalSince(began) }
                }
                return turn
            }
            if pendingPrompts > 0 {
                turns.append(ActivityTurn(id: "\(sessionID):pending-prompts", startedAt: pendingTimestamp,
                    status: "submission_observed", promptCount: pendingPrompts, humanPromptCount: pendingHumans,
                    skills: pendingSkills.isEmpty ? nil : pendingSkills))
            }
            turns.sort { ($0.startedAt ?? .distantPast, $0.id) < ($1.startedAt ?? .distantPast, $1.id) }
            let turnBound = turns.count > ClaudeActivityParser.turnLimit
            if turnBound { turns = Array(turns.suffix(ClaudeActivityParser.turnLimit)) }
            // Namespace even provider request IDs to prevent parent/child collisions.
            turns = turns.map { var turn = $0; turn.id = "\(sessionID):\(turn.id)"; return turn }
            // Versions that record instruction files leave no record when there
            // are none, but only a whole transcript shows that. Sub-agents
            // inherit theirs without a record of their own.
            var startContext = startContext
            startContext.instructionsRecorded = startContext.instructionsRecorded
                || (!child && !truncated && InstructionReference.claudeRecordsInstructions(clientVersion))
            startContext.clientVersion = clientVersion
            var warnings = ["Local transcript observations do not establish whether Claude is currently running. Human origin is unknown unless explicitly recorded."]
            if truncated { warnings.append("Large transcript: initial metadata and the latest part only. Counts are lower bounds.") }
            if turnBound { warnings.append("Only the latest 20,000 observed requests are retained.") }
            if malformed { warnings.append("Incomplete or unrecognized JSON lines were skipped; refresh will retry changed files.") }
            if unknownTimestamp || unknownIdentity { warnings.append("Some request timestamps or identities were unavailable.") }
            let fallbackTitle = "\(project.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Claude") · \(identity.suffix(8))"
            return ActivitySession(id: sessionID, provider: .claude, nativeID: identity,
                title: title ?? fallbackTitle, projectPath: project,
                createdAt: earliest ?? fallbackDate, updatedAt: latest ?? fallbackDate, observedAt: observedAt,
                runtimeState: "unknown", parentSessionID: parent.map { "claude:\($0)" },
                models: Array(Set(turns.compactMap(\.model))).sorted(),
                efforts: Array(Set(turns.compactMap(\.effort))).sorted(), turns: turns,
                historyComplete: !truncated && !turnBound && !malformed && !unknownIdentity && !unknownTimestamp,
                source: "claude-local-transcript/1", warnings: warnings,
                startContext: sawStart || clientVersion != nil ? startContext : nil)
        }
    }

    /// Claude Code records the instruction files it loaded (path, kind and
    /// text) and the skill list it showed. Only lengths and paths are kept.
    private static func record(_ attachment: [String: Any], timestamp: Date?, into context: inout ActivityStartContext) -> Bool {
        switch string(attachment["type"]) {
        case "instructions":
            let loads = (attachment["files"] as? [[String: Any]] ?? []).compactMap { file -> ActivityInstructionLoad? in
                guard let raw = path(file["path"]) else { return nil }
                let characters = (file["content"] as? String)?.count ?? 0
                return ActivityInstructionLoad(path: TraceRedactor.redact(raw, maximumCharacters: 1_024),
                                               kind: InstructionReference.claudeKind(string(file["type"])), characters: characters,
                                               parent: path(file["parent"]).map { TraceRedactor.redact($0, maximumCharacters: 1_024) },
                                               firstSeen: timestamp, lastSeen: timestamp)
            }
            context = context.merging(ActivityStartContext(instructions: loads, instructionsRecorded: true))
            return true
        case "skill_listing":
            guard attachment["isInitial"] as? Bool == true, context.skillListCharacters == nil else { return false }
            context.skillListCharacters = (attachment["content"] as? String)?.count
            context.skillListCount = integer(attachment["skillCount"])
            return true
        default:
            return false
        }
    }

    /// Claude Code injects a loaded skill as a meta user message that starts
    /// with its folder. Returns that folder and the text's size, nothing else.
    private static func skillText(_ message: [String: Any]) -> (directory: String, characters: Int)? {
        let prefix = "Base directory for this skill: "
        let text: String?
        if let content = message["content"] as? String { text = content }
        else { text = (message["content"] as? [[String: Any]])?.first { string($0["type"]) == "text" }.flatMap { $0["text"] as? String } }
        guard let text, text.hasPrefix(prefix) else { return nil }
        let line = text.dropFirst(prefix.count).prefix { $0 != "\n" }
        return (String(line).trimmingCharacters(in: .whitespaces), text.count)
    }

    /// The Skill tool names the skill it loads; a write to a SKILL.md edits one.
    private static func skillUse(_ block: [String: Any], name: String, id: String, timestamp: Date?) -> ActivitySkillUse? {
        let input = block["input"] as? [String: Any]
        if name == "Skill" {
            guard let skill = string(input?["skill"]) ?? string(input?["command"]), let clean = SkillReference.sanitizedName(skill) else { return nil }
            return ActivitySkillUse(id: id, name: clean, trigger: .tool, timestamp: timestamp)
        }
        guard ["write", "edit", "multiedit"].contains(name.lowercased()), let file = path(input?["file_path"]),
              let skill = SkillReference.name(forSkillFile: file) else { return nil }
        return ActivitySkillUse(id: id, name: skill, trigger: .edit, path: TraceRedactor.redact(file, maximumCharacters: 1_024), timestamp: timestamp)
    }

    /// Whether the transcript explicitly says a person wrote a prompt. Real
    /// transcripts write `turnOrigin: "human"` for these (and `userType` is
    /// "external" for everything, so it proves nothing); older records used a
    /// "human" source. A prompt with no such marker stays unclassified, never
    /// assumed human just because no machine marker was written.
    static func isHumanPrompt(root: [String: Any]) -> Bool {
        if root["isCompactSummary"] as? Bool == true || root["isMeta"] as? Bool == true { return false }
        if string(root["promptSource"]).map({ ["sdk", "system"].contains($0) }) == true { return false }
        return string(root["source"]) == "human" || string(root["userType"]) == "human" || string(root["turnOrigin"]) == "human"
    }

    /// "[Request interrupted by user]" and its tool-use variant.
    static func isInterruptMarker(_ message: [String: Any]) -> Bool {
        let text: String
        if let value = message["content"] as? String { text = value }
        else if let blocks = message["content"] as? [[String: Any]], let first = blocks.first(where: { string($0["type"]) == "text" }),
                let value = string(first["text"]) { text = value }
        else { return false }
        return text.hasPrefix("[Request interrupted by user")
    }

    static func isPrompt(root: [String: Any], message: [String: Any]) -> Bool {
        guard root["isMeta"] as? Bool != true, root["toolUseResult"] == nil,
              root["sourceToolAssistantUUID"] == nil else { return false }
        if let content = message["content"] as? String { return !content.isEmpty }
        guard let blocks = message["content"] as? [[String: Any]] else { return false }
        guard !blocks.contains(where: { string($0["type"]) == "tool_result" }) else { return false }
        return blocks.contains { ["text", "image", "document"].contains(string($0["type"]) ?? "") }
    }

    static func mergeUsage(_ value: [String: Any], previous: TokenUsage) -> TokenUsage {
        var usage = previous
        usage.input = integer(value["input_tokens"]) ?? usage.input
        usage.output = integer(value["output_tokens"]) ?? usage.output
        usage.cachedInput = integer(value["cache_read_input_tokens"]) ?? usage.cachedInput
        let creation = value["cache_creation"] as? [String: Any]
        let components = [integer(creation?["ephemeral_5m_input_tokens"]), integer(creation?["ephemeral_1h_input_tokens"])]
        usage.cacheWriteInput = integer(value["cache_creation_input_tokens"])
            ?? sum(components)
            ?? usage.cacheWriteInput
        usage.reasoning = integer((value["output_tokens_details"] as? [String: Any])?["thinking_tokens"])
            ?? integer(value["reasoning_tokens"]) ?? integer(value["reasoning_output_tokens"]) ?? usage.reasoning
        if let total = integer(value["total_tokens"]) {
            usage.total = total
            usage.provenance = .providerReported
        }
        else if let input = usage.input, let output = usage.output,
                let cache = usage.cachedInput, let write = usage.cacheWriteInput {
            // Claude reports cache separately; reasoning is an output subset.
            usage.total = sum([input, output, cache, write])
            usage.provenance = .derived
        }
        else if usage.total == nil && [usage.input, usage.output, usage.cachedInput, usage.cacheWriteInput, usage.reasoning].contains(where: { $0 != nil }) {
            usage.provenance = .providerReported
        }
        return usage
    }

    /// - Parameters:
    ///   - input: the tool call's arguments, examined only for a shell command's
    ///     purpose and never kept.
    ///   - verifiers: the project's own checks, so `node tools/slalom.mjs` counts
    ///     as the check it is.
    static func category(_ name: String, input: [String: Any]? = nil, verifiers: ProjectVerifiers = .none) -> String {
        if name.lowercased() == "bash", let command = input?["command"] as? String,
           let purpose = CommandClassifier.category(command: command, verifiers: verifiers) { return purpose }
        return ToolCatalog.category(name) ?? "other"
    }

    private static func artifact(_ block: [String: Any], name: String, project: String?, id: String) -> ActivityArtifact? {
        guard ["write", "edit", "multiedit", "notebookedit"].contains(name.lowercased()),
              let input = block["input"] as? [String: Any],
              let raw = path(input["file_path"]) ?? path(input["notebook_path"]), let project else { return nil }
        let projectURL = URL(fileURLWithPath: project).standardizedFileURL
        let fileURL = (raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : projectURL.appendingPathComponent(raw)).standardizedFileURL
        let prefix = projectURL.path.hasSuffix("/") ? projectURL.path : projectURL.path + "/"
        guard fileURL.path.hasPrefix(prefix) else { return nil }
        let relative = String(fileURL.path.dropFirst(prefix.count))
        let sensitive = [".env", ".ssh", ".aws", ".gnupg", "credentials", "credentials.json", "auth.json", "id_rsa", "id_ed25519"]
        guard !relative.split(separator: "/").contains(where: { component in
            sensitive.contains(String(component).lowercased()) || component.lowercased().hasPrefix(".env.")
        }) else { return nil }
        return ActivityArtifact(id: "claude-tool:\(id)", path: relative, status: "edit_requested")
    }

    private static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }
    private static func path(_ value: Any?) -> String? {
        guard let value = string(value), value.count <= 2_048,
              value.rangeOfCharacter(from: .controlCharacters) == nil, !value.contains("://") else { return nil }
        return value
    }
    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite { return value.doubleValue }
        if let value = value as? String, let number = Double(value), number.isFinite { return number }
        return nil
    }
    private static func integer(_ value: Any?) -> Int? {
        guard let number = number(value), number >= 0, number < Double(Int.max), number.rounded(.towardZero) == number else { return nil }
        return Int(number)
    }
    private static func sum(_ values: [Int?]) -> Int? {
        var total = 0
        for value in values {
            guard let value else { return nil }
            let addition = total.addingReportingOverflow(value)
            guard !addition.overflow else { return nil }
            total = addition.partialValue
        }
        return total
    }
    private static func date(_ value: Any?) -> Date? {
        guard let value = string(value) else { return nil }
        guard let date = ISO8601.date(value),
              (0...253_402_300_799.0).contains(date.timeIntervalSince1970) else { return nil }
        return date
    }
}
