import Darwin
import Foundation

/// Grok Build's own per-turn token records, read from the files it keeps for
/// each session: `usage.json` (tokens per turn and model) and `meta.json`
/// (folder and dates). Turn start times come from Grok's local log when it
/// still holds them. Conversations, credentials and databases are never opened.
actor GrokActivityCollector {
    static let source = "grok-local-usage/1"
    static let evidence = "grok-turn-usage/1"
    private static let sessionLimit = 2_000
    private static let usageBytes = 8 * 1024 * 1024
    private static let metaBytes = 256 * 1024
    private static let logBytes = 16 * 1024 * 1024
    private static let turnLimit = 20_000

    private let home: URL?

    init(home: URL? = nil) {
        if let home { self.home = home }
        else if TestIsolation.isRunning { self.home = nil }
        else if let custom = ProcessInfo.processInfo.environment["GROK_HOME"], custom.hasPrefix("/") {
            self.home = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            self.home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok", isDirectory: true)
        }
    }

    /// Nil when Grok Build has never run here: a tool that isn't installed is
    /// not a gap in this Mac's history.
    func collect(now: Date = Date()) -> ActivityCollection? {
        guard let home, FileManager.default.fileExists(atPath: home.path) else { return nil }
        let root = home.appendingPathComponent("agent-host/sessions", isDirectory: true)
        let olderLayout = Self.olderSessions(home.appendingPathComponent("sessions", isDirectory: true))
        func result(_ sessions: [ActivitySession], _ status: String, _ message: String) -> ActivityCollection {
            let older = olderLayout == 0 ? "" : " \(olderLayout) \(olderLayout == 1 ? "session uses" : "sessions use") an older Grok format that isn't counted."
            return ActivityCollection(sessions: sessions, health: ActivitySourceHealth(id: "grok",
                status: olderLayout > 0 && status == "ok" ? "partial" : status, checkedAt: now,
                lastSuccessAt: status == "unavailable" ? nil : now, message: message + older))
        }
        guard FileManager.default.fileExists(atPath: root.path) else { return result([], "ok", "No Grok Build sessions on this Mac yet.") }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            return result([], "unavailable", "Grok Build's session folder could not be read.")
        }
        // Newest first, so the cap can only ever leave out the oldest sessions.
        let dated: [(name: String, changed: Date)] = names.filter { UUID(uuidString: $0) != nil }.map { name in
            let file = root.appendingPathComponent(name + "/usage.json")
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            return (name, values?.contentModificationDate ?? .distantPast)
        }
        let native: [String] = dated.sorted { $0.changed == $1.changed ? $0.name < $1.name : $0.changed > $1.changed }.map(\.name)
        let starts = Self.turnStarts(home.appendingPathComponent("logs/unified.jsonl"))
        var sessions: [ActivitySession] = [], unreadable = 0
        for name in native.prefix(Self.sessionLimit) {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            // A session with no usage file has not finished a turn yet.
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("usage.json").path) else { continue }
            guard let usage = Self.read(folder: folder, name: "usage.json", limit: Self.usageBytes),
                  let session = Self.session(id: name, usage: usage,
                      meta: Self.read(folder: folder, name: "meta.json", limit: Self.metaBytes), starts: starts, now: now)
            else { unreadable += 1; continue }
            sessions.append(session)
        }
        let turns = sessions.reduce(0) { $0 + $1.turns.count }
        var message = sessions.isEmpty ? "No finished Grok Build turns on this Mac yet."
            : "\(turns.formatted()) \(turns == 1 ? "turn" : "turns") in \(sessions.count.formatted()) \(sessions.count == 1 ? "session" : "sessions"), with the tokens Grok recorded."
        if unreadable > 0 { message += " \(unreadable) could not be read and will be tried again." }
        if native.count > Self.sessionLimit { message += " Only the newest \(Self.sessionLimit.formatted()) sessions were read." }
        return result(sessions, unreadable > 0 || native.count > Self.sessionLimit ? "partial" : "ok", message)
    }

    // MARK: Records

    static func session(id: String, usage data: Data, meta metaData: Data?, starts: [String: Date], now: Date) -> ActivitySession? {
        guard let root = object(data), let recorded = root["turns"] as? [[String: Any]],
              (root["sessionId"] as? String).map({ $0 == id }) ?? true else { return nil }
        let sessionID = "grok:" + id
        let meta = metaData.flatMap(object) ?? [:]
        var turns: [ActivityTurn] = [], seen = Set<String>(), skipped = 0
        for value in recorded.suffix(turnLimit) {
            guard let turn = turn(value, sessionID: sessionID, starts: starts, now: now), seen.insert(turn.id).inserted else { skipped += 1; continue }
            turns.append(turn)
        }
        let ends = turns.compactMap(\.completedAt)
        let created = milliseconds(meta["createdAtMs"], now: now) ?? turns.compactMap { $0.startedAt ?? $0.completedAt }.min()
        guard let created else { return nil }
        let updated = max(created, ends.max() ?? milliseconds(meta["updatedAtMs"], now: now) ?? created)
        let project = (meta["workspacePaths"] as? [String])?.first { $0.hasPrefix("/") && $0.utf8.count <= 4_096 }
        let title = (meta["title"] as? String ?? meta["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = "\(project.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Grok") · \(id.suffix(8))"
        // Grok's own turn count says whether this file still holds every turn.
        // Only then may a missing turn replace one that was saved before.
        let count = integer((root["session"] as? [String: Any])?["turnCount"])
        let complete = skipped == 0 && count == recorded.count && recorded.count <= turnLimit
        var warnings = ["Token counts are Grok Build's own. Its tool calls and reasoning effort are not read."]
        if !complete { warnings.append("Some turns in this session are missing or could not be read.") }
        return ActivitySession(id: sessionID, provider: .grok, nativeID: id,
            title: title.flatMap { $0.isEmpty ? nil : TraceRedactor.redact($0, maximumCharacters: 160) } ?? fallback,
            projectPath: project, createdAt: created, updatedAt: updated, observedAt: now,
            models: Array(Set(turns.flatMap { ($0.modelSteps ?? []).compactMap(\.model) })).sorted(),
            turns: turns, historyComplete: complete, source: source, warnings: warnings)
    }

    /// `inputTokens` counts the whole prompt, cache reads included; the Hub
    /// stores what was new. `outputTokens` already includes reasoning.
    static func tokens(_ value: [String: Any]) -> TokenUsage {
        guard let input = integer(value["inputTokens"]), let output = integer(value["outputTokens"]) else { return TokenUsage() }
        let read = integer(value["cachedReadTokens"]), written = integer(value["cacheCreationTokens"]) ?? 0
        let cached = read ?? 0
        let sum = input.addingReportingOverflow(output), reused = cached.addingReportingOverflow(written)
        let total = integer(value["totalTokens"]) ?? (sum.overflow ? nil : sum.partialValue)
        guard let total else { return TokenUsage() }
        // A split that doesn't add up is not shown; the total Grok recorded is.
        // Without the cache-read count there is no telling new input from reread.
        guard read != nil, !sum.overflow, sum.partialValue == total, !reused.overflow, reused.partialValue <= input else {
            return TokenUsage(total: total, provenance: .providerReported)
        }
        return TokenUsage(input: input - reused.partialValue, output: output, cachedInput: cached, cacheWriteInput: written,
                          reasoning: integer(value["reasoningTokens"]), total: total, provenance: .providerReported)
    }

    private static func turn(_ value: [String: Any], sessionID: String, starts: [String: Date], now: Date) -> ActivityTurn? {
        guard let end = (value["endedAt"] as? String).flatMap(date), end <= now.addingTimeInterval(300) else { return nil }
        // Forked and resumed sessions repeat inherited turns. Grok's own turn ID
        // is the same in every copy, so the turn is only counted once.
        let native = (value["turnId"] as? String).flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
        guard let key = native ?? integer(value["turnNumber"]).map({ "\(sessionID):\($0)" }) else { return nil }
        let start = native.flatMap { starts[$0] }.flatMap { $0 <= end ? $0 : nil }
        let suspect = start.map { ActivityAnalytics.isSuspectLength(start: $0, end: end) } ?? false
        let models = (value["modelUsage"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
        let steps = models.sorted { $0.key < $1.key }.map { model, usage in
            ActivityModelStep(id: "grok:turn:\(key):\(model)", timestamp: end, model: String(model.prefix(160)),
                              usage: tokens(usage), evidence: evidence, usageIsPartial: false)
        }
        // Tokens are recorded per turn and model, not per request. When a model
        // was called more than once, one record stands for several requests.
        let oneCallEach = !models.isEmpty && models.values.allSatisfy { integer($0["modelCalls"]) == 1 }
        return ActivityTurn(id: "grok:turn:\(key)", startedAt: start, completedAt: end,
            durationSeconds: suspect ? nil : start.map { end.timeIntervalSince($0) }, status: "completed",
            model: value["primaryModelId"] as? String ?? (models.count == 1 ? models.keys.first : nil),
            usage: tokens(value), usageIsPartial: false, modelSteps: steps, modelStepsComplete: oneCallEach)
    }

    /// When each turn began, from the end of Grok's log. The log is trimmed by
    /// Grok, so an older turn keeps its finish time and has no known start.
    static func turnStarts(_ url: URL) -> [String: Date] {
        guard let data = read(folder: url.deletingLastPathComponent(), name: url.lastPathComponent, limit: logBytes, tail: true) else { return [:] }
        let marker = Data("agent-host live turn started".utf8)
        var starts: [String: Date] = [:]
        for line in data.split(separator: 10) where line.range(of: marker) != nil {
            guard let root = object(Data(line)), root["msg"] as? String == "agent-host live turn started",
                  let id = (root["ctx"] as? [String: Any])?["turn_id"] as? String, UUID(uuidString: id) != nil,
                  let at = (root["ts"] as? String).flatMap(date) else { continue }
            starts[id] = min(starts[id] ?? at, at)
        }
        return starts
    }

    /// Sessions kept in Grok's earlier folder layout, which has no per-turn
    /// token file the Hub knows how to read. Counted so the gap is visible.
    private static func olderSessions(_ root: URL) -> Int {
        let manager = FileManager.default
        var count = 0
        for group in ((try? manager.contentsOfDirectory(atPath: root.path)) ?? []).prefix(sessionLimit) {
            let folder = root.appendingPathComponent(group, isDirectory: true)
            for name in ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).prefix(sessionLimit)
            where UUID(uuidString: name) != nil && manager.fileExists(atPath: folder.appendingPathComponent(name + "/summary.json").path) { count += 1 }
        }
        return count
    }

    // MARK: Reading

    /// A regular file this account owns, never through a link, up to `limit` bytes.
    private static func read(folder: URL, name: String, limit: Int, tail: Bool = false) -> Data? {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        if Int(info.st_size) > limit {
            guard tail, (try? handle.seek(toOffset: UInt64(Int(info.st_size) - limit))) != nil else { return nil }
        }
        return try? handle.read(upToCount: limit)
    }

    private static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let exact = Int(exactly: number.doubleValue), exact >= 0 else { return nil }
        return exact
    }

    private static func milliseconds(_ value: Any?, now: Date) -> Date? {
        integer(value).map { Date(timeIntervalSince1970: Double($0) / 1_000) }.flatMap { $0.timeIntervalSince1970 > 0 && $0 <= now.addingTimeInterval(300) ? $0 : nil }
    }

    /// Grok writes microseconds, which the system parser rejects; keep three digits.
    static func date(_ text: String) -> Date? {
        guard text.utf8.count <= 64 else { return nil }
        let trimmed = text.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = trimmed.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.date(from: trimmed)
    }
}
