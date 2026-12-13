import Foundation
import CryptoKit

/// A pattern worth a second look in how a session went, with the events it
/// rests on and what was observed around it. It states what the records show
/// and never why: an interval between two events is not called waste, and a
/// compaction is not blamed for what followed it.
public struct SessionFinding: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A check failed, the check's own file was edited, and it then passed.
        case passedAfterCheckChanged
        /// The same check failed several times in a row with no file changed between runs.
        case repeatedFailureUnchanged
        /// After a compaction, files already read before it were read again.
        case rereadAfterCompaction
    }

    public struct NumberChange: Codable, Equatable, Sendable {
        public var from: String
        public var to: String
    }

    public struct Ref: Codable, Equatable, Sendable {
        public var sessionID: String
        /// The provider's own ID for the record (a tool call), when it has one.
        public var recordID: String?
        public var at: Date
        public var note: String
    }

    public var id: String
    public var kind: Kind
    public var sessionID: String
    public var at: Date
    /// The check or area it is about: "tools/laps-test.mjs".
    public var subject: String
    public var summary: String
    /// Before/after numbers in the edited check, e.g. 8 → 16.
    public var numberChanges: [NumberChange]
    /// How many times, files, or runs the pattern spans.
    public var count: Int
    /// What the records show between the first and last event, never a cost of the pattern.
    public var elapsedSeconds: Double?
    public var modelRequests: Int?
    public var tokens: Int?
    public var evidence: [Ref]
}

/// One check as it ran in a session: how often, how it ended last, how long it takes.
public struct CheckSummary: Codable, Equatable, Identifiable, Sendable {
    public var key: String
    public var runs: Int
    public var failed: Int
    public var passed: Int
    public var lastRunAt: Date
    /// Nil when the last run's output said neither.
    public var lastFailed: Bool?
    /// From the run being issued to its result arriving, median of those with both.
    public var medianSeconds: Double?
    public init(key: String, runs: Int, failed: Int, passed: Int, lastRunAt: Date, lastFailed: Bool?, medianSeconds: Double?) {
        self.key = key; self.runs = runs; self.failed = failed; self.passed = passed; self.lastRunAt = lastRunAt; self.lastFailed = lastFailed; self.medianSeconds = medianSeconds
    }
    public var id: String { key }
    /// A readable name: "tools/laps-test.mjs", "npm run test:physics".
    public var name: String { key.hasPrefix("file:") ? String(key.dropFirst(5)) : key.hasPrefix("cmd:") ? String(key.dropFirst(4)) : key }
}

/// What was learned from one transcript, and how much of it was read.
/// A file a session changed and when: a path and a time, never the change itself.
public struct TranscriptEdit: Equatable, Sendable {
    public var at: Date
    /// Relative to the session's folder when it lies inside it.
    public var file: String
    public init(at: Date, file: String) { self.at = at; self.file = file }
}

public struct TranscriptAnalysis: Equatable, Sendable {
    public var sessionID: String
    public var findings: [SessionFinding]
    public var checks: [CheckSummary] = []
    public var context: ContextProfile? = nil
    /// Every file change the transcript shows (editor tools, shell edits, patches), newest 3,000.
    public var edits: [TranscriptEdit] = []
    public var checkRuns: Int
    public var failedCheckRuns: Int
    public var compactions: Int
    /// The file was longer than the read budget, so only part of it was analysed.
    public var isPartial: Bool
}

public enum TranscriptFindings {
    public static let maximumBytes = 160 * 1_024 * 1_024
    static let maximumLineBytes = 2 * 1_024 * 1_024
    /// A re-read this long after a compaction is a new piece of work, not recovery.
    static let rereadWindow: TimeInterval = 45 * 60
    static let minimumRepeats = 3

    private struct Event {
        enum Kind {
            case check(key: String, id: String, inputs: String)
            case checkResult(id: String, verdict: ShellEdits.Verdict)
            case edit(file: String, isCheckFile: Bool, numbers: [SessionFinding.NumberChange], id: String)
            case read(file: String)
            case compaction
        }
        var at: Date
        var kind: Kind
    }

    // MARK: Reading

    /// Reads a Claude Code transcript once, keeping paths, times, counts and numeric
    /// before/after pairs of edited checks only.
    public static func analyzeClaude(url: URL, sessionID: String, project: String?, verifiers: ProjectVerifiers = .none) -> TranscriptAnalysis? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let partial = size > UInt64(maximumBytes)
        try? handle.seek(toOffset: partial ? size - UInt64(maximumBytes) : 0)
        var events: [Event] = []
        var pendingChecks: [String: String] = [:]
        var tokensByMessage: [String: (at: Date, tokens: Int)] = [:]
        var contextByMessage: [String: ContextPoint] = [:]
        var carry = Data()
        var skipFirst = partial
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func date(_ value: Any?) -> Date? {
            guard let text = value as? String else { return nil }
            return formatter.date(from: text) ?? plain.date(from: text)
        }
        func consume(_ line: Data) {
            guard line.count <= maximumLineBytes,
                  let root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let at = date(root["timestamp"]) else { return }
            if (root["type"] as? String) == "system", (root["subtype"] as? String) == "compact_boundary" {
                events.append(Event(at: at, kind: .compaction)); return
            }
            guard let message = root["message"] as? [String: Any], let blocks = message["content"] as? [[String: Any]] else { return }
            if (root["type"] as? String) == "assistant" {
                if let usage = message["usage"] as? [String: Any], let id = (message["id"] as? String) ?? (root["requestId"] as? String) {
                    let total = ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
                    tokensByMessage[id] = (at, total)
                    // What this request read: fresh input plus the cached context.
                    let read = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
                    contextByMessage[id] = ContextPoint(at: at, tokens: max(contextByMessage[id]?.tokens ?? 0, read))
                }
                for block in blocks where (block["type"] as? String) == "tool_use" {
                    guard let name = block["name"] as? String, let toolID = block["id"] as? String else { continue }
                    let input = block["input"] as? [String: Any] ?? [:]
                    switch name.lowercased() {
                    case "bash":
                        guard let command = input["command"] as? String else { continue }
                        // Files the command edits (through python, sed or a redirect), in the
                        // order a one-line command does things: edit first, then run.
                        if let shell = ShellEdits.edit(in: command) {
                            for (offset, file) in shell.files.enumerated() {
                                let relative = relativePath(file.hasPrefix("/") ? file : (project.map { $0 + "/" + file } ?? file), project: project)
                                let isCheck = CommandClassifier.looksLikeACheckFile(file) || verifiers.matches(relative) != nil
                                events.append(Event(at: at.addingTimeInterval(-0.01), kind: .edit(file: relative, isCheckFile: isCheck, numbers: isCheck ? shell.numberChanges : [], id: toolID + "#\(offset)")))
                            }
                        }
                        if CommandClassifier.category(command: command, verifiers: verifiers) == CommandClassifier.testsCategory,
                           let key = checkKey(ShellEdits.splitHeredocs(command).script, verifiers: verifiers) {
                            events.append(Event(at: at, kind: .check(key: key, id: toolID, inputs: checkInputs(command)))); pendingChecks[toolID] = key
                        }
                    case "edit", "multiedit", "write", "notebookedit":
                        guard let path = (input["file_path"] as? String) ?? (input["notebook_path"] as? String) else { continue }
                        let relative = relativePath(path, project: project)
                        let isCheck = CommandClassifier.looksLikeACheckFile(path) || verifiers.matches(relative) != nil
                        var changes: [SessionFinding.NumberChange] = []
                        if isCheck {
                            if name.lowercased() == "edit" { changes = numberChanges(old: input["old_string"] as? String, new: input["new_string"] as? String) }
                            else if name.lowercased() == "multiedit", let edits = input["edits"] as? [[String: Any]] {
                                changes = edits.flatMap { numberChanges(old: $0["old_string"] as? String, new: $0["new_string"] as? String) }
                            }
                        }
                        events.append(Event(at: at, kind: .edit(file: relative, isCheckFile: isCheck, numbers: changes, id: toolID)))
                    case "read":
                        if let path = input["file_path"] as? String { events.append(Event(at: at, kind: .read(file: relativePath(path, project: project)))) }
                    default: break
                    }
                }
            } else if (root["type"] as? String) == "user" {
                for block in blocks where (block["type"] as? String) == "tool_result" {
                    guard let id = block["tool_use_id"] as? String, pendingChecks[id] != nil else { continue }
                    var text = ""
                    if let value = block["content"] as? String { text = value }
                    else if let parts = block["content"] as? [[String: Any]] { text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n") }
                    events.append(Event(at: at, kind: .checkResult(id: id, verdict: ShellEdits.verdict(output: text, isError: (block["is_error"] as? Bool) == true))))
                }
            }
        }
        while let chunk = try? handle.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty {
            carry.append(chunk)
            var start = carry.startIndex
            while let newline = carry[start...].firstIndex(of: 10) {
                let line = carry[start ..< newline]
                if skipFirst { skipFirst = false } else if !line.isEmpty, line.count <= maximumLineBytes, mightMatter(line) { consume(Data(line)) }
                start = carry.index(after: newline)
            }
            carry = Data(carry[start...])
            if carry.count > maximumLineBytes { carry = Data() }
        }
        if !carry.isEmpty, !skipFirst, mightMatter(carry) { consume(carry) }
        let tokens = tokensByMessage
        events.sort { $0.at < $1.at }
        return analyze(events: events, sessionID: sessionID, tokensByMessage: tokens, partial: partial, contexts: Array(contextByMessage.values))
    }

    // MARK: Codex

    /// Reads a Codex rollout once. Codex records each command with its exit code and
    /// output, and each file change as a diff, so the same patterns can be found.
    public static func analyzeCodex(url: URL, sessionID: String, project: String?, verifiers: ProjectVerifiers = .none) -> TranscriptAnalysis? {
        guard let file = try? CodexRollout(url.path) else { return nil }
        return analyzeCodex(file: file, sessionID: sessionID, project: project, verifiers: verifiers)
    }

    static func analyzeCodex(file: CodexRollout, sessionID: String, project: String?, verifiers: ProjectVerifiers = .none,
                             byteLimit: Int = maximumBytes) -> TranscriptAnalysis? {
        guard byteLimit > 0, file.size > 0 else { return nil }
        let budget = min(UInt64(byteLimit), file.size)
        // A compressed seek would inflate the entire omitted prefix. Keep a
        // bounded prefix instead and report partial coverage, never a full read.
        let startOffset = file.compressed ? 0 : file.size - budget
        do { try file.seek(toOffset: startOffset) } catch { return nil }
        var partial = file.size > budget
        var events: [Event] = []
        var pendingChecks: [String: String] = [:]
        var tokens: [String: (at: Date, tokens: Int)] = [:]
        var contexts: [ContextPoint] = []
        var counter = 0
        var carry = Data()
        var skipFirst = startOffset > 0
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func date(_ value: Any?) -> Date? {
            guard let text = value as? String else { return nil }
            return formatter.date(from: text) ?? plain.date(from: text)
        }
        func milliseconds(_ value: Any?) -> Date? { (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1_000) } }
        func consume(_ line: Data) {
            guard let root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { partial = true; return }
            guard (root["type"] as? String) == "event_msg", let payload = root["payload"] as? [String: Any], let kind = payload["type"] as? String,
                  let stamp = date(root["timestamp"]) else { return }
            if kind == "token_count" {
                if let info = payload["info"] as? [String: Any], let last = info["last_token_usage"] as? [String: Any], let total = (last["total_tokens"] as? NSNumber)?.intValue {
                    counter += 1; tokens["t\(counter)"] = (stamp, total)
                    if let read = (last["input_tokens"] as? NSNumber)?.intValue { contexts.append(ContextPoint(at: stamp, tokens: read)) }
                }
                return
            }
            guard kind == "item_completed", let item = payload["item"] as? [String: Any], let type = (item["type"] as? String)?.lowercased() else { return }
            let finished = milliseconds(payload["completed_at_ms"]) ?? stamp
            // Codex writes the item's own duration; the start stamp can equal the finish.
            let recorded = (item["duration"] as? [String: Any]).map { (($0["secs"] as? NSNumber)?.doubleValue ?? 0) + (($0["nanos"] as? NSNumber)?.doubleValue ?? 0) / 1e9 }
            let started = recorded.map { finished.addingTimeInterval(-$0) } ?? (milliseconds(payload["started_at_ms"]) ?? finished)
            let id = (item["id"] as? String) ?? "c\(counter)"
            switch type {
            case "contextcompaction": events.append(Event(at: finished, kind: .compaction))
            case "filechange":
                guard let changes = item["changes"] as? [String: Any] else { return }
                for (offset, entry) in changes.sorted(by: { $0.key < $1.key }).enumerated() {
                    let relative = relativePath(entry.key, project: project)
                    let isCheck = CommandClassifier.looksLikeACheckFile(entry.key) || verifiers.matches(relative) != nil
                    var numbers: [SessionFinding.NumberChange] = []
                    if isCheck, let change = entry.value as? [String: Any], (change["type"] as? String) == "update", let diff = change["content"] as? String {
                        var removed: [String] = [], added: [String] = []
                        for row in diff.split(separator: "\n", omittingEmptySubsequences: false) {
                            if row.hasPrefix("---") || row.hasPrefix("+++") { continue }
                            if row.hasPrefix("-") { removed.append(String(row.dropFirst())) } else if row.hasPrefix("+") { added.append(String(row.dropFirst())) }
                        }
                        numbers = numberChanges(old: removed.joined(separator: "\n"), new: added.joined(separator: "\n"))
                    }
                    events.append(Event(at: finished, kind: .edit(file: relative, isCheckFile: isCheck, numbers: numbers, id: id + "#\(offset)")))
                }
            case "commandexecution":
                let command: String
                if let list = item["command"] as? [String] { command = list.count >= 3 && ["bash", "zsh", "sh"].contains((list[0] as NSString).lastPathComponent) ? list[2] : list.joined(separator: " ") }
                else { command = (item["command"] as? String) ?? "" }
                guard !command.isEmpty else { return }
                if let shell = ShellEdits.edit(in: command) {
                    for (offset, file) in shell.files.enumerated() {
                        let relative = relativePath(file.hasPrefix("/") ? file : (project.map { $0 + "/" + file } ?? file), project: project)
                        let isCheck = CommandClassifier.looksLikeACheckFile(file) || verifiers.matches(relative) != nil
                        events.append(Event(at: started.addingTimeInterval(-0.01), kind: .edit(file: relative, isCheckFile: isCheck, numbers: isCheck ? shell.numberChanges : [], id: id + "#e\(offset)")))
                    }
                }
                for file in ShellEdits.readFiles(in: command) { events.append(Event(at: started, kind: .read(file: relativePath(file.hasPrefix("/") ? file : (project.map { $0 + "/" + file } ?? file), project: project)))) }
                if CommandClassifier.category(command: command, verifiers: verifiers) == CommandClassifier.testsCategory,
                   let key = checkKey(ShellEdits.splitHeredocs(command).script, verifiers: verifiers) {
                    events.append(Event(at: started, kind: .check(key: key, id: id, inputs: checkInputs(command)))); pendingChecks[id] = key
                    let exit = (item["exit_code"] as? NSNumber)?.intValue ?? 0
                    let failedStatus = ["failed", "error", "errored"].contains(((item["status"] as? String) ?? "").lowercased())
                    let output = (item["aggregated_output"] as? String) ?? (item["stdout"] as? String) ?? ""
                    events.append(Event(at: finished, kind: .checkResult(id: id, verdict: ShellEdits.verdict(output: output, isError: exit != 0 || failedStatus))))
                }
            default: break
            }
        }
        while file.offset < startOffset + budget {
            let remaining = Int(startOffset + budget - file.offset)
            guard let chunk = try? file.read(upToCount: min(remaining, 256 * 1_024)), !chunk.isEmpty else { return nil }
            carry.append(chunk)
            var start = carry.startIndex
            while let newline = carry[start...].firstIndex(of: 10) {
                let line = carry[start ..< newline]
                if skipFirst { skipFirst = false }
                else if line.count > maximumLineBytes { partial = true }
                else if !line.isEmpty, line.range(of: Data("\"item_completed\"".utf8)) != nil || line.range(of: Data("\"token_count\"".utf8)) != nil { consume(Data(line)) }
                start = carry.index(after: newline)
            }
            carry = Data(carry[start...])
            if carry.count > maximumLineBytes { carry = Data(); skipFirst = true; partial = true }
        }
        guard file.isCurrent() else { return nil }
        if !carry.isEmpty { partial = true }
        events.sort { $0.at < $1.at }
        return analyze(events: events, sessionID: sessionID, tokensByMessage: tokens, partial: partial, contexts: contexts)
    }

    /// Cheap filter before decoding: only records that can carry what is kept.
    private static func mightMatter(_ line: Data.SubSequence) -> Bool {
        for marker in ["\"tool_use\"", "\"tool_result\"", "\"compact_boundary\"", "\"usage\""] where line.range(of: Data(marker.utf8)) != nil { return true }
        return false
    }

    // MARK: Detecting

    private static func analyze(events: [Event], sessionID: String, tokensByMessage: [String: (at: Date, tokens: Int)], partial: Bool, contexts: [ContextPoint] = []) -> TranscriptAnalysis {
        // Pair each check with its result.
        struct Run { var key: String; var id: String; var at: Date; var failed: Bool?; var resultAt: Date?; var inputs: String }
        var byID: [String: Run] = [:]
        var conflictingCalls = Set<String>(), conflictingResults = Set<String>()
        for event in events {
            guard case .check(let key, let id, let inputs) = event.kind else { continue }
            if let earlier = byID[id] {
                if earlier.key != key || earlier.inputs != inputs { conflictingCalls.insert(id) }
            } else {
                byID[id] = Run(key: key, id: id, at: event.at, failed: nil, resultAt: nil, inputs: inputs)
            }
        }
        for event in events {
            guard case .checkResult(let id, let verdict) = event.kind,
                  !conflictingCalls.contains(id), !conflictingResults.contains(id),
                  var run = byID[id], event.at >= run.at else { continue }
            let failed: Bool? = verdict == .unknown ? nil : verdict == .failed
            if run.resultAt == nil {
                run.resultAt = event.at
                run.failed = failed
            } else if run.failed != failed {
                // Repeated identical records are one check. Conflicting
                // copies cannot be settled by whichever one arrived last.
                conflictingResults.insert(id)
                run.failed = nil
                run.resultAt = nil
            }
            byID[id] = run
        }
        let runs = byID.values.filter { !conflictingCalls.contains($0.id) }.sorted {
            $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at
        }
        let resolved = runs.filter { $0.failed != nil }
        let summaries = Dictionary(grouping: runs, by: \.key).map { key, group -> CheckSummary in
            let ordered = group.sorted { $0.at < $1.at }
            let durations = ordered.compactMap { run in run.resultAt.map { $0.timeIntervalSince(run.at) } }.filter { $0 >= 0 }.sorted()
            return CheckSummary(key: key, runs: ordered.count, failed: ordered.filter { $0.failed == true }.count, passed: ordered.filter { $0.failed == false }.count,
                                lastRunAt: ordered.last?.at ?? .distantPast, lastFailed: ordered.last?.failed, medianSeconds: durations.isEmpty ? nil : durations[durations.count / 2])
        }.sorted { $0.key < $1.key }
        func between(_ a: Date, _ b: Date) -> (requests: Int, tokens: Int) {
            let inside = tokensByMessage.values.filter { $0.at > a && $0.at <= b }
            return (inside.count, inside.reduce(0) { $0 + $1.tokens })
        }
        var findings: [SessionFinding] = []
        let stamp = ISO8601DateFormatter()

        // A check changed between its failure and its pass.
        for key in Set(resolved.map(\.key)).sorted() {
            let mine = runs.filter { $0.key == key }
            // A file check matches edits to its own file; a command check (`make check`,
            // `npm test`) matches edits to any check file, since it runs them.
            let file = key.hasPrefix("file:") ? String(key.dropFirst(5)) : nil
            var lastFailureByInput: [String: Run] = [:]
            var seen = Set<String>()
            for run in mine {
                if run.failed == true { lastFailureByInput[run.inputs] = run; continue }
                guard let failure = lastFailureByInput.removeValue(forKey: run.inputs),
                      run.failed == false, let failedAt = failure.resultAt, failedAt < run.at else { continue }
                let edits = events.compactMap { event -> (at: Date, numbers: [SessionFinding.NumberChange], id: String, file: String)? in
                    guard case .edit(let editedFile, let isCheck, let numbers, let id) = event.kind, isCheck, event.at > failedAt, event.at < run.at else { return nil }
                    if let file, editedFile != file { return nil }
                    return (event.at, numbers, id, editedFile)
                }
                let numbers = edits.flatMap(\.numbers)
                let changedChecks = Set(edits.map(\.file))
                let other = events.contains { if case .edit(let f, let isCheck, _, _) = $0.kind { return !isCheck && $0.at > failure.at && $0.at < run.at && !changedChecks.contains(f) } else { return false } }
                // For a whole suite, editing tests alongside a fix is ordinary; it is a finding
                // only when a number in a check moved or nothing but checks changed.
                let telling = file != nil || !numbers.isEmpty || !other
                if !edits.isEmpty, telling, seen.insert(run.id).inserted {
                    let usage = between(failure.at, run.at)
                    var summary = "Passed after the check itself was edited"
                    if let first = numbers.first { summary += numbers.count == 1 ? ": \(first.from) → \(first.to)" : ": \(numbers.prefix(3).map { "\($0.from) → \($0.to)" }.joined(separator: ", "))" }
                    if !other { summary += ". No other file changed in between" }
                    let subject = file ?? (changedChecks.count == 1 ? changedChecks.first! : "\(String(key.dropFirst(4))) (\(changedChecks.count) check files)")
                    if file == nil { summary = summary.replacingOccurrences(of: "the check itself was edited", with: "a check file it runs was edited") }
                    findings.append(SessionFinding(id: "\(sessionID)|check-changed|\(run.id)", kind: .passedAfterCheckChanged, sessionID: sessionID, at: run.at, subject: subject,
                                                   summary: summary, numberChanges: numbers, count: edits.count, elapsedSeconds: run.at.timeIntervalSince(failure.at),
                                                   modelRequests: usage.requests, tokens: usage.tokens,
                                                   evidence: [SessionFinding.Ref(sessionID: sessionID, recordID: failure.id, at: failure.at, note: "failed"),
                                                              SessionFinding.Ref(sessionID: sessionID, recordID: edits[0].id, at: edits[0].at, note: "check edited"),
                                                              SessionFinding.Ref(sessionID: sessionID, recordID: run.id, at: run.at, note: "passed")]))
                }
            }
        }

        // The same check failing again and again with nothing changed.
        let edits = events.compactMap { event -> Date? in if case .edit = event.kind { return event.at } else { return nil } }
        for key in Set(resolved.map(\.key)).sorted() {
            let mine = runs.filter { $0.key == key }
            var streak: [Run] = []
            func close() {
                if streak.count >= minimumRepeats, let first = streak.first, let last = streak.last {
                    let usage = between(first.at, last.at)
                    findings.append(SessionFinding(id: "\(sessionID)|repeat|\(first.id)", kind: .repeatedFailureUnchanged, sessionID: sessionID, at: last.at,
                                                   subject: key.hasPrefix("file:") ? String(key.dropFirst(5)) : key,
                                                   summary: "Failed \(streak.count) times in a row, run the same way, with no recorded edit between runs", numberChanges: [], count: streak.count,
                                                   elapsedSeconds: last.at.timeIntervalSince(first.at), modelRequests: usage.requests, tokens: usage.tokens,
                                                   evidence: streak.prefix(6).map { SessionFinding.Ref(sessionID: sessionID, recordID: $0.id, at: $0.at, note: "failed") }))
                }
                streak = []
            }
            for run in mine {
                if run.failed == true {
                    // Unchanged inputs: the same command, and no recorded edit between runs.
                    if let previous = streak.last, previous.inputs != run.inputs || edits.contains(where: { $0 > previous.at && $0 < run.at }) { close() }
                    streak.append(run)
                } else { close() }
            }
            close()
        }

        // Files read again after a compaction.
        let compactions = events.filter { if case .compaction = $0.kind { return true } else { return false } }.map(\.at)
        for (position, compactedAt) in compactions.enumerated() {
            let nextAt = position + 1 < compactions.count ? compactions[position + 1] : .distantFuture
            var before = Set<String>()
            var after: [(file: String, at: Date)] = []
            for event in events {
                guard case .read(let file) = event.kind else { continue }
                if event.at < compactedAt { before.insert(file) }
                else if event.at < nextAt, event.at.timeIntervalSince(compactedAt) <= rereadWindow { after.append((file, event.at)) }
            }
            let again = after.filter { before.contains($0.file) }
            let distinct = Set(again.map(\.file))
            guard distinct.count >= 3 else { continue }
            // Files in different folders can share a name (SKILL.md); name each once, with a count.
            let byName = Dictionary(distinct.map { (($0 as NSString).lastPathComponent, 1) }, uniquingKeysWith: +)
            let names = byName.keys.sorted().prefix(5).map { byName[$0]! > 1 ? "\($0) ×\(byName[$0]!)" : $0 }.joined(separator: ", ")
            let usage = between(compactedAt, again.last?.at ?? compactedAt)
            findings.append(SessionFinding(id: "\(sessionID)|reread|\(stamp.string(from: compactedAt))", kind: .rereadAfterCompaction, sessionID: sessionID, at: compactedAt,
                                           subject: "after compaction", summary: "\(distinct.count) of \(Set(after.map(\.file)).count) files read in the next 45 minutes had been read before the compaction (\(names)\(byName.count > 5 ? " and more" : ""))",
                                           numberChanges: [], count: distinct.count, elapsedSeconds: nil, modelRequests: usage.requests, tokens: usage.tokens,
                                           evidence: [SessionFinding.Ref(sessionID: sessionID, recordID: nil, at: compactedAt, note: "context compacted")]))
        }
        findings.sort { $0.at < $1.at }
        var analysis = TranscriptAnalysis(sessionID: sessionID, findings: findings, checks: summaries, checkRuns: runs.count, failedCheckRuns: resolved.filter { $0.failed == true }.count,
                                  compactions: compactions.count, isPartial: partial)
        analysis.context = ContextForensics.profile(sessionID: sessionID, requests: contexts, compactions: compactions)
        var seenEdits = Set<String>()
        let allEdits = events.compactMap { event -> TranscriptEdit? in
            guard case .edit(let file, _, _, _) = event.kind, !file.isEmpty, seenEdits.insert("\(event.at.timeIntervalSince1970)|\(file)").inserted else { return nil }
            return TranscriptEdit(at: event.at, file: file)
        }
        analysis.edits = Array(allEdits.suffix(3_000))
        return analysis
    }

    // MARK: Helpers

    /// What identifies a check across runs: the script it runs, or the package script / make target.
    /// The exact way a check was run, so runs with different filters or arguments
    /// are never treated as the same input. Hash the entire invocation, not the
    /// first few characters or whitespace-normalized quoted parameters.
    static func checkInputs(_ command: String) -> String {
        SHA256.hash(data: Data(command.utf8)).description
    }

    static func checkKey(_ command: String, verifiers: ProjectVerifiers) -> String? {
        if let match = verifiers.matches(command) { return "file:" + match.match }
        for words in CommandClassifier.split(command.prefix(2_000)) where CommandClassifier.runsACheck(words) {
            if let file = words.first(where: { CommandClassifier.looksLikeACheckFile($0) }) { return "file:" + file.lowercased().replacingOccurrences(of: "./", with: "") }
            let program = (words.first.map { ($0 as NSString).lastPathComponent.lowercased() }) ?? "check"
            let args = words.dropFirst().filter { !$0.hasPrefix("-") }
            // The subcommand names the check; `run <script>` names the script. Filters and paths don't.
            // `npm run test:laps` is the check in the file the project's own script runs.
            if ["run", "run-script"].contains(args.first ?? ""), args.count >= 2, let script = verifiers.verifiers.first(where: { $0.name == args[1] }) {
                return "file:" + script.match
            }
            let rest = (["run", "run-script"].contains(args.first ?? "") ? Array(args.prefix(2)) : Array(args.prefix(1))).joined(separator: " ")
            return "cmd:" + program + (rest.isEmpty ? "" : " " + rest)
        }
        return nil
    }

    static func relativePath(_ path: String, project: String?) -> String {
        guard let project, path.hasPrefix(project + "/") else { return path }
        return String(path.dropFirst(project.count + 1)).lowercased()
    }

    /// The numbers that changed when two versions of some line differ only in digits:
    /// `maxHits = 8` → `maxHits = 16` gives 8 → 16, even when the new text adds a
    /// comment or other lines around it. Lines are matched by their text with the
    /// digits blanked; nothing else about the text is kept.
    static func numberChanges(old: String?, new: String?) -> [SessionFinding.NumberChange] {
        guard let old, let new, old.count <= 20_000, new.count <= 20_000, old != new else { return [] }
        guard let regex = try? NSRegularExpression(pattern: #"-?\d+(?:\.\d+)?"#) else { return [] }
        func parts(_ text: String) -> (skeleton: String, numbers: [String]) {
            let range = NSRange(text.startIndex..., in: text)
            let numbers = regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            return (regex.stringByReplacingMatches(in: text, range: range, withTemplate: "#"), numbers)
        }
        func lines(_ text: String) -> [String] {
            // A line break may be a real newline or the two characters \n inside a quoted string.
            text.replacingOccurrences(of: "\\n", with: "\n").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let a = parts(old), b = parts(new)
        if a.skeleton == b.skeleton, a.numbers.count == b.numbers.count {
            return zip(a.numbers, b.numbers).filter { $0 != $1 }.prefix(8).map { SessionFinding.NumberChange(from: $0, to: $1) }
        }
        let newLines = lines(new)
        let newSet = Set(newLines)
        var changes: [SessionFinding.NumberChange] = []
        for oldLine in lines(old) where !newSet.contains(oldLine) {
            let o = parts(oldLine)
            guard o.numbers.count > 0, o.skeleton.filter({ !"# \t".contains($0) }).count >= 3 else { continue }
            guard let match = newLines.first(where: { line in let n = parts(line); return n.skeleton == o.skeleton && n.numbers != o.numbers }) else { continue }
            changes += zip(o.numbers, parts(match).numbers).filter { $0 != $1 }.map { SessionFinding.NumberChange(from: $0, to: $1) }
            if changes.count >= 8 { break }
        }
        return Array(changes.prefix(8))
    }
}
