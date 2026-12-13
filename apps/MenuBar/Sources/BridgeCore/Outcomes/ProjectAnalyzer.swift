import Foundation

/// The patterns and check history of a project's recent Claude Code sessions,
/// read from their own transcripts, with how much of the project that covers.
public struct ProjectAnalysis: Equatable, Sendable {
    public var project: String
    public var findings: [SessionFinding]
    public var checks: [CheckSummary]
    public var sessionsConsidered: Int
    public var sessionsAnalysed: Int
    /// Recent sessions of this project with no transcript on this Mac.
    public var sessionsWithoutTranscript: Int
    /// Codex sessions in the project that were not analysed (no rollout found, or past the read budget).
    public var codexSessions: Int
    public var codexAnalysed: Int = 0
    public var isPartial: Bool
    public var analysedAt: Date
    /// The sessions that read the most, as a curve with their compactions.
    public var contexts: [ContextProfile] = []
    /// Sessions that had enough requests to draw; `contexts` shows the largest few.
    public var contextSessions = 0
    /// Every file change the analysed sessions show, with the session it came from. The route
    /// uses these because the activity records fill a turn's changed files only for a few tools.
    public var edits: [SessionEdit] = []
    /// The sessions whose transcripts were read, so a caller can say what the edits cover.
    public var analysedSessionIDs: Set<String> = []

    public struct SessionEdit: Equatable, Sendable {
        public var sessionID: String
        public var at: Date
        public var file: String
        public init(sessionID: String, at: Date, file: String) { self.sessionID = sessionID; self.at = at; self.file = file }
    }
    public var helpers: HelperAccounting.Result? = nil
    public var sessionStats: [SessionOutcomeStats] = []

    public init(project: String, findings: [SessionFinding], checks: [CheckSummary], sessionsConsidered: Int, sessionsAnalysed: Int, sessionsWithoutTranscript: Int,
                codexSessions: Int, isPartial: Bool, analysedAt: Date) {
        self.project = project; self.findings = findings; self.checks = checks; self.sessionsConsidered = sessionsConsidered; self.sessionsAnalysed = sessionsAnalysed
        self.sessionsWithoutTranscript = sessionsWithoutTranscript; self.codexSessions = codexSessions; self.isPartial = isPartial; self.analysedAt = analysedAt
    }

    public var coverage: String {
        var parts = ["\(sessionsAnalysed) of \(sessionsConsidered) Claude Code sessions analyzed"]
        if codexAnalysed > 0 || codexSessions > 0 { parts.append("\(codexAnalysed) of \(codexAnalysed + codexSessions) Codex sessions analyzed") }
        if sessionsWithoutTranscript > 0 { parts.append("\(sessionsWithoutTranscript) without a transcript on this Mac") }
        if isPartial { parts.append("some sessions could not be read in full") }
        return parts.joined(separator: " · ")
    }
}

public enum ProjectAnalyzer {
    public static let defaultClaudeRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true)
    public static let maximumSessions = 30

    private static let lock = NSLock()
    private struct CacheKey: Hashable {
        var path: String
        var size: UInt64
        var modified: Date
        var rolloutStamp: CodexRollout.Stamp? = nil
    }
    private static var cache: [CacheKey: TranscriptAnalysis] = [:]

    /// Analyses the newest sessions of a project. Reads local transcript files only,
    /// nothing is sent anywhere, and no text is kept beyond paths, times and numbers.
    public static let defaultCodexRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions", isDirectory: true)
    /// Codex projects can hold thousands of helper sessions; this bounds the read.
    public static let codexByteBudget: UInt64 = 600 * 1_024 * 1_024

    public static func analyze(sessions: [ActivitySession], project: String, claudeRoot: URL = defaultClaudeRoot, codexRoot: URL = defaultCodexRoot, repository: ActivityRepository? = nil, now: Date = Date()) -> ProjectAnalysis {
        let mine = sessions.filter { ProjectIdentity.shared.canonical($0.projectPath) == project }
        let claude = mine.filter { $0.provider == .claude && $0.parentSessionID == nil }.sorted { $0.updatedAt > $1.updatedAt }
        let verifiersByFolder = Dictionary(grouping: mine.compactMap(\.projectPath), by: { $0 }).keys.reduce(into: [String: ProjectVerifiers]()) { $0[$1] = ProjectVerifiers.load(project: $1) }
        let verifiers = ProjectVerifiers(verifiers: ([project] + verifiersByFolder.keys.sorted()).flatMap { ProjectVerifiers.load(project: $0).verifiers }.reduce(into: [ProjectVerifiers.Verifier]()) { list, v in
            if !list.contains(where: { $0.match == v.match }) { list.append(v) }
        })
        let index = transcriptIndex(root: claudeRoot)
        var analyses: [TranscriptAnalysis] = []
        var missing = 0
        for session in claude.prefix(maximumSessions) {
            guard let url = index[session.nativeID] else { missing += 1; continue }
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let key = CacheKey(path: url.path, size: (attributes?[.size] as? NSNumber)?.uint64Value ?? 0, modified: (attributes?[.modificationDate] as? Date) ?? .distantPast)
            lock.lock(); let cached = cache[key]; lock.unlock()
            if let cached { analyses.append(cached); continue }
            guard let result = TranscriptFindings.analyzeClaude(url: url, sessionID: session.id, project: session.projectPath ?? project, verifiers: verifiers) else { missing += 1; continue }
            lock.lock(); if cache.count > 128 { cache.removeAll() }; cache[key] = result; lock.unlock()
            analyses.append(result)
        }
        // Codex: parents and their helpers, newest first, inside a byte budget.
        let codex = mine.filter { $0.provider == .codex }.sorted { $0.updatedAt > $1.updatedAt }
        let rollouts = codex.isEmpty ? [:] : codexIndex(root: codexRoot)
        var spent: UInt64 = 0
        var incompleteRead = false
        var codexAnalysed: [TranscriptAnalysis] = []
        for session in codex {
            if Task.isCancelled { incompleteRead = true; break }
            guard let url = rollouts[session.nativeID] else { continue }
            guard let file = try? CodexRollout(url.path) else { incompleteRead = true; continue }
            // Use the exact same opened file for identity, decoded-byte budget and analysis.
            let size = file.size
            let key = CacheKey(path: file.path, size: size, modified: .distantPast, rolloutStamp: file.stamp)
            lock.lock(); let cached = cache[key]; lock.unlock()
            if let cached { codexAnalysed.append(cached); continue }
            guard spent + min(size, UInt64(TranscriptFindings.maximumBytes)) <= codexByteBudget else { incompleteRead = true; continue }
            spent += min(size, UInt64(TranscriptFindings.maximumBytes))
            guard let result = TranscriptFindings.analyzeCodex(file: file, sessionID: session.id, project: session.projectPath ?? project, verifiers: verifiers) else {
                incompleteRead = true
                continue
            }
            lock.lock(); if cache.count > 256 { cache.removeAll() }; cache[key] = result; lock.unlock()
            codexAnalysed.append(result)
        }
        let all = analyses + codexAnalysed
        var value = ProjectAnalysis(project: project, findings: ranked(all.flatMap(\.findings)), checks: merge(all.flatMap(\.checks)),
                                    sessionsConsidered: claude.count, sessionsAnalysed: analyses.count, sessionsWithoutTranscript: missing,
                                    codexSessions: max(0, codex.count - codexAnalysed.count), isPartial: incompleteRead || all.contains(where: \.isPartial), analysedAt: now)
        value.codexAnalysed = codexAnalysed.count
        let profiles = all.compactMap { analysis in analysis.context.map { profile -> ContextProfile in var p = profile; p.partial = analysis.isPartial; return p } }
        value.contextSessions = profiles.count
        value.analysedSessionIDs = Set(all.map(\.sessionID))
        value.edits = all.flatMap { analysis in analysis.edits.map { ProjectAnalysis.SessionEdit(sessionID: analysis.sessionID, at: $0.at, file: $0.file) } }
        value.contexts = Array(profiles.sorted { $0.totalRead > $1.totalRead }.prefix(4))
        // Token figures come from the activity accounting, as on every other page.
        let accounting = ActivityAccounting.build(overview: ActivityOverview(generatedAt: now, sessions: mine), sessionIDs: Set(mine.map(\.id)), from: nil, to: now).bySession()
        let tokens = accounting.mapValues { $0.totals.usage.tokensKnown }
        value.helpers = HelperAccounting.build(project: project, sessions: mine, repository: repository, tokensBySession: tokens)
        let byID = Dictionary(all.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        value.sessionStats = mine.compactMap { session -> SessionOutcomeStats? in
            guard let analysis = byID[session.id] else { return nil }
            let durations = session.turns.compactMap(\.durationSeconds).filter { $0.isFinite && $0 >= 0 && $0 <= 86_400 }
            return SessionOutcomeStats(sessionID: session.id, provider: session.provider, model: session.models.first ?? session.turns.compactMap(\.model).first,
                                       project: project, kind: MatchedComparison.dominantKind(session), tokens: tokens[session.id] ?? nil, turns: session.turns.count,
                                       checkPasses: analysis.checks.reduce(0) { $0 + $1.passed }, checkFailures: analysis.checks.reduce(0) { $0 + $1.failed },
                                       interruptedTurns: session.turns.filter { $0.status == "interrupted" }.count,
                                       isHelper: session.parentSessionID != nil, agentSeconds: durations.isEmpty ? nil : durations.reduce(0, +))
        }
        return value
    }

    /// A changed number in a check is the most telling kind of finding; then the rest, newest first.
    static func ranked(_ findings: [SessionFinding]) -> [SessionFinding] {
        findings.sorted { lhs, rhs in
            let l = lhs.numberChanges.isEmpty ? 1 : 0, r = rhs.numberChanges.isEmpty ? 1 : 0
            if l != r { return l < r }
            return (lhs.at, lhs.id) > (rhs.at, rhs.id)
        }
    }

    static func merge(_ summaries: [CheckSummary]) -> [CheckSummary] {
        Dictionary(grouping: summaries, by: \.key).map { key, group -> CheckSummary in
            let latest = group.max { $0.lastRunAt < $1.lastRunAt }!
            let medians = group.compactMap(\.medianSeconds).sorted()
            return CheckSummary(key: key, runs: group.reduce(0) { $0 + $1.runs }, failed: group.reduce(0) { $0 + $1.failed }, passed: group.reduce(0) { $0 + $1.passed },
                                lastRunAt: latest.lastRunAt, lastFailed: latest.lastFailed, medianSeconds: medians.isEmpty ? nil : medians[medians.count / 2])
        }.sorted { ($0.lastRunAt, $0.key) > ($1.lastRunAt, $1.key) }
    }

    /// One logical rollout per ID, whether plain, compressed, or both during migration.
    static func codexIndex(root: URL) -> [String: URL] {
        var result: [String: URL] = [:]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return result }
        for case let url as URL in enumerator {
            guard !Task.isCancelled else { break }
            let plain = url.pathExtension == "zst" ? url.deletingPathExtension() : url
            guard plain.pathExtension == "jsonl" else { continue }
            let stem = plain.deletingPathExtension().lastPathComponent
            guard stem.hasPrefix("rollout-"), stem.count >= 36 else { continue }
            let id = String(stem.suffix(36))
            if let previous = result[id] {
                if previous.pathExtension != url.pathExtension {
                    if previous.pathExtension == "jsonl" { continue }
                } else if previous.path >= url.path { continue }
            }
            result[id] = url
        }
        return result
    }

    /// native session id → transcript, by the file names under the Claude projects folder.
    static func transcriptIndex(root: URL) -> [String: URL] {
        var result: [String: URL] = [:]
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return result }
        for folder in folders {
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "jsonl" { result[file.deletingPathExtension().lastPathComponent] = file }
        }
        return result
    }
}
