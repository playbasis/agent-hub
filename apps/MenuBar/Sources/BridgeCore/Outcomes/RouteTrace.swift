import Foundation

/// How a project got to where it is, worked out afterwards from the records: the
/// shortest chain of turns that changed the files of a verified revision (the golden
/// path), and the places the route bent, each with what the record shows. It is
/// always labelled as reconstructed, never as the plan that was followed.
///
/// Divergences are signals with evidence, not causes. A turn off the golden path is
/// not shown to be waste: it may have read, checked or ruled out a route that made
/// the chain shorter, and "N% of turns are on the path" only locates effort.
public struct RouteTrace: Equatable, Sendable {
    public static let label = "Worked out afterwards from the evidence. It is not the plan that was followed."
    /// What these records can't say, shown beside the result.
    public static let limits = [
        "A commit's record doesn't say which branch it reached, so abandoned branches can't be told apart from merged work; work whose files no later commit touched is shown instead.",
        "A pause is shown with no cause, because the session records don't say why work stopped.",
        "Corrections appear only as turns a person interrupted; the records don't mark a later prompt as correcting an earlier one, and they don't say whether repeated changes to a file were rework.",
    ]

    public struct Step: Identifiable, Equatable, Sendable {
        public var id: String
        public var at: Date
        public var provider: AgentName
        public var sessionID: String
        public var sessionTitle: String
        public var isHelper: Bool
        /// Landed files this turn changed (at most four shown).
        public var files: [String]
    }

    public struct GoldenPath: Equatable, Sendable {
        /// The verified revisions the chain leads to.
        public var revisions: [String]
        public var verifiedAt: Date
        public var steps: [Step]
        public var landedFiles: Int
        /// Every turn that touched a landed file before the verification, including ones a later turn superseded.
        public var turnsTouchingLandedFiles: Int
        public var turnsBeforeVerification: Int
        public var sessionsOnPath: Int
        public var shareOfTurns: Double? { turnsBeforeVerification > 0 ? Double(steps.count) / Double(turnsBeforeVerification) : nil }

        public var summary: String {
            var text = "\(steps.count) \(steps.count == 1 ? "turn" : "turns") in \(sessionsOnPath) \(sessionsOnPath == 1 ? "session" : "sessions") made the last change to each of the \(landedFiles) \(landedFiles == 1 ? "file" : "files") of the verified revision"
            if let share = shareOfTurns { text += ", \(Int((share * 100).rounded()))% of the \(turnsBeforeVerification.formatted()) turns recorded before it was verified" }
            return text + ". That locates the effort that fed it; the rest isn't shown to be waste."
        }
    }

    public enum Kind: Int, CaseIterable, Comparable, Sendable {
        case criterionChanged, decisionReplaced, decisionMade, checkBarMoved, retriedAfterFailure, reverted, unlandedWork, repeatedChanges, oneThreadManyKinds, paused, interrupted, repeatedFailure, rereadAfterCompaction

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        public var title: String {
            switch self {
            case .criterionChanged: return "Standard changed"
            case .decisionReplaced: return "Decision replaced"
            case .decisionMade: return "Decision made"
            case .checkBarMoved: return "A check's bar moved"
            case .retriedAfterFailure: return "Retried after a failure"
            case .reverted: return "Reverted"
            case .unlandedWork: return "Changes no later commit touched"
            case .repeatedChanges: return "Same file changed again and again"
            case .oneThreadManyKinds: return "One thread, several kinds of work"
            case .paused: return "Paused"
            case .interrupted: return "Interrupted"
            case .repeatedFailure: return "Same failure repeated"
            case .rereadAfterCompaction: return "Re-read after a compaction"
            }
        }
    }

    public struct Divergence: Identifiable, Equatable, Sendable {
        public var id: String
        public var kind: Kind
        public var at: Date?
        public var summary: String
    }

    public var goldenPath: GoldenPath?
    public var divergences: [Divergence]
    /// Passing evidence from before the route changed that still counts under today's standard.
    public var reusable: [String]
    public var notes: [String]

    public var isEmpty: Bool { goldenPath == nil && divergences.isEmpty && reusable.isEmpty }

    /// For the brief: the path, then the most telling bend of each kind.
    public var briefLines: [String] {
        var lines: [String] = []
        if let path = goldenPath { lines.append("Golden path: " + path.summary) }
        for kind in Kind.allCases { if let first = divergences.first(where: { $0.kind == kind }) { lines.append("\(kind.title): \(first.summary)") } }
        for item in reusable.prefix(3) { lines.append("Still counts from the earlier route: \(item)") }
        return lines
    }

    /// `edits` are the file changes the analysed transcripts show; nil when the project hasn't
    /// been analysed. The activity records fill a turn's changed files for only a few tools, so
    /// both are used.
    /// A path inside the project, or nil when it can't be placed: shell edits record paths
    /// relative to wherever the command ran, so `./x` is `x` but `../x` can't be located.
    static func placed(_ path: String) -> String? {
        var value = path
        while value.hasPrefix("./") { value.removeFirst(2) }
        guard !value.isEmpty, !value.hasPrefix("../"), !value.contains("/../"), !value.hasPrefix("/") else { return nil }
        return value
    }

    public static func build(project: String, sessions: [ActivitySession], repository: ActivityRepository?, claims: [ClaimStatus], decisions: [ProjectDecision],
                             findings: [SessionFinding]?, edits: [ProjectAnalysis.SessionEdit]? = nil, analysedSessionIDs: Set<String>? = nil, now: Date) -> RouteTrace {
        let mine = sessions.filter { ProjectIdentity.shared.canonical($0.projectPath) == project }
        /// A path as the repository's commits name it. Edits are relative to the session's folder, which
        /// can be a subfolder of the repository or a worktree of it, so the path is made absolute and
        /// the longest known checkout root (a worktree, else the repository) is taken off.
        func repoRelative(_ path: String, _ session: ActivitySession) -> String? {
            var value = path
            while value.hasPrefix("./") { value.removeFirst(2) }
            guard !value.isEmpty, !value.hasPrefix("../"), !value.contains("/../") else { return nil }
            var absolute = value
            if !value.hasPrefix("/") { guard let folder = session.projectPath else { return value }; absolute = folder + "/" + value }
            func longest(_ roots: [String]) -> String? { roots.filter { absolute.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }.max { $0.count < $1.count } }
            // The repository's own checkouts first (a session in a subfolder keeps its subfolder in the path); a
            // folder the repository doesn't list, such as a removed worktree, falls back to the session's folder.
            guard let root = longest((repository?.worktrees.map(\.path) ?? []) + [repository?.root].compactMap { $0 }) ?? longest([session.projectPath, project].compactMap { $0 }) else { return nil }
            var relative = String(absolute.dropFirst(root.hasSuffix("/") ? root.count : root.count + 1))
            // A removed `.claude/worktrees/<name>/` checkout still names the same repository paths.
            if relative.hasPrefix(".claude/worktrees/") { relative = relative.split(separator: "/", maxSplits: 3).dropFirst(3).joined(separator: "/") }
            return relative.isEmpty ? nil : relative
        }
        func time(_ turn: ActivityTurn) -> Date? { turn.startedAt ?? turn.completedAt }
        let realTurns = mine.flatMap { session in session.turns.filter { !$0.id.hasSuffix(":pending-prompts") }.map { (session, $0) } }
        // Each transcript edit belongs to the recorded turn it happened in.
        var editedFiles: [String: Set<String>] = [:]
        var outsideTurns = 0
        if let edits {
            let sessionByID = Dictionary(mine.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Only turns with a recorded start can hold an edit: a turn dated by its end would take its predecessor's edits.
            let turnsBySession = Dictionary(grouping: realTurns.compactMap { pair in pair.1.startedAt.map { (pair.0.id, pair.1, $0) } }, by: { $0.0 }).mapValues { $0.sorted { $0.2 < $1.2 } }
            for edit in edits {
                guard let session = sessionByID[edit.sessionID], let relative = repoRelative(edit.file, session)?.lowercased() else { continue }
                let candidates = turnsBySession[edit.sessionID] ?? []
                guard let turn = candidates.last(where: { $0.2 <= edit.at.addingTimeInterval(1) }),
                      edit.at <= (turn.1.completedAt ?? turn.2).addingTimeInterval(120) else { outsideTurns += 1; continue }
                editedFiles["\(edit.sessionID)|\(turn.1.id)", default: []].insert(relative)
            }
        }
        func files(_ turn: ActivityTurn, _ session: ActivitySession) -> Set<String> {
            Set(turn.artifacts.compactMap { repoRelative($0.path, session)?.lowercased() }).union(editedFiles["\(session.id)|\(turn.id)"] ?? [])
        }
        var notes: [String] = []
        var divergences: [Divergence] = []
        let day = ResumeBrief.day

        // MARK: Golden path

        var goldenPath: GoldenPath?
        let commits = repository?.commits ?? []
        var verified: [ActivityCommit] = []
        var namedButNotFound: [String] = [], ambiguous: [String] = []
        for status in claims {
            // Only evidence that still stands: against today's standard, and not above a later failure.
            for evidence in status.evidence where evidence.result == .pass && evidence.provenance.canRaiseARung && evidence.criterionVersion == status.claim.criterionVersion && evidence.rung <= status.highest {
                guard let subject = evidence.subject?.trimmingCharacters(in: .whitespaces).lowercased(), subject.count >= 7 else { continue }
                let matches = commits.filter { !$0.id.isEmpty && ($0.id.lowercased().hasPrefix(subject) || subject.hasPrefix($0.id.lowercased())) }
                if matches.count == 1, let commit = matches.first { if !verified.contains(where: { $0.id == commit.id }) { verified.append(commit) } }
                else if matches.count > 1 { ambiguous.append(String(subject.prefix(12))) } else { namedButNotFound.append(String(subject.prefix(12))) }
            }
        }
        if let repository, !commits.isEmpty || repository.commitHistoryAvailable == true {
            if now.timeIntervalSince(repository.observedAt) > 24 * 3_600 { notes.append("Commits were last read on \(day(repository.observedAt)); commits since then aren't included.") }
        }
        if repository == nil || repository?.commitHistoryAvailable != true { notes.append("This project's commits haven't been read, so no golden path can be traced. Read commits to add them.") }
        else if verified.isEmpty {
            if !ambiguous.isEmpty { notes.append("Revision \(ambiguous[0]) matches more than one commit; record more of it so the path can be traced.") }
            else if !namedButNotFound.isEmpty { notes.append("Revision \(namedButNotFound[0]) isn't among the commits read, which cover the last 30 days, up to 300 non-merge commits.") }
            else { notes.append("No passing evidence names a revision, so no golden path can be traced. Record the revision when adding evidence.") }
        }
        else if let verifiedAt = verified.map(\.timestamp).max() {
            let landed = Set(verified.flatMap(\.paths).map { $0.lowercased() })
            struct Touch { var session: ActivitySession; var turn: ActivityTurn; var at: Date; var files: Set<String> }
            var touches: [Touch] = []
            for (session, turn) in realTurns {
                guard let at = time(turn), at <= verifiedAt else { continue }
                let hit = files(turn, session).intersection(landed)
                if !hit.isEmpty { touches.append(Touch(session: session, turn: turn, at: at, files: hit)) }
            }
            // From the latest turn back, keep a turn only if it made the last change to a landed file nothing later covers.
            var covered = Set<String>(), chain: [Touch] = []
            for touch in touches.sorted(by: { $0.at > $1.at }) where !touch.files.isSubset(of: covered) { chain.append(touch); covered.formUnion(touch.files) }
            chain.sort { $0.at < $1.at }
            if chain.isEmpty {
                notes.append(edits == nil
                    ? "No recorded turn shows a change to a file of the verified revision. The activity records name changed files for only a few tools; analyze this project's sessions to read every edit from the transcripts."
                    : "No analyzed turn changed a file of the verified revision, so no golden path can be traced. The change may have been made outside the analyzed sessions.")
            }
            else {
                goldenPath = GoldenPath(
                    revisions: verified.map { String($0.id.prefix(8)) + " " + String($0.subject.prefix(60)) }, verifiedAt: verifiedAt,
                    steps: chain.map { Step(id: "\($0.session.id)|\($0.turn.id)", at: $0.at, provider: $0.session.provider, sessionID: $0.session.id, sessionTitle: $0.session.title,
                                           isHelper: $0.session.parentSessionID != nil, files: Array($0.files.sorted().prefix(4))) },
                    landedFiles: covered.count, turnsTouchingLandedFiles: touches.count,
                    turnsBeforeVerification: realTurns.filter { time($0.1).map { $0 <= verifiedAt } ?? false }.count, sessionsOnPath: Set(chain.map(\.session.id)).count)
            }
        }

        if edits != nil, let analysedSessionIDs {
            let withTurns = mine.filter { !$0.turns.isEmpty }
            let read = withTurns.filter { analysedSessionIDs.contains($0.id) }.count
            if read < withTurns.count { notes.append("File changes were read from \(read.formatted()) of \(withTurns.count.formatted()) sessions, so the share of turns on the path is understated for the rest.") }
        }
        if outsideTurns > 0 { notes.append("\(outsideTurns.formatted()) recorded file \(outsideTurns == 1 ? "change" : "changes") fell outside any recorded turn and \(outsideTurns == 1 ? "isn't" : "aren't") on the path.") }

        // MARK: Where the route bent

        for status in claims {
            for change in status.changes {
                divergences.append(Divergence(id: "criterion|\(change.id)", kind: .criterionChanged, at: change.at,
                                              summary: "\(status.claim.title): \"\(change.previous)\" became \"\(change.criterion)\"" + (change.rationale.map { ", because \($0)" } ?? "") + " (\(day(change.at)))"))
            }
            for rung in OutcomeRung.allCases where rung > .claimed {
                let ordered = status.evidence.filter { $0.rung == rung && $0.provenance.canRaiseARung && $0.result != .inconclusive }.sorted { $0.at < $1.at }
                for failure in ordered where failure.result == .fail {
                    if let pass = ordered.first(where: { $0.result == .pass && $0.at > failure.at && $0.criterionVersion == failure.criterionVersion }) {
                        divergences.append(Divergence(id: "retry|\(failure.id)", kind: .retriedAfterFailure, at: pass.at,
                                                      summary: "\(status.claim.title), \(rung.title.lowercased()): failed on \(day(failure.at)), passed on \(day(pass.at)) against the same standard"))
                        break
                    }
                }
            }
        }
        let replacementIDs = Set(decisions.compactMap(\.supersededBy))
        let byID = Dictionary(decisions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var latestReplacement: Date?
        for decision in decisions {
            if let next = decision.supersededBy.flatMap({ byID[$0] }) {
                latestReplacement = max(latestReplacement ?? next.madeAt, next.madeAt)
                divergences.append(Divergence(id: "replaced|\(decision.id)", kind: .decisionReplaced, at: next.madeAt, summary: "\"\(decision.title)\" was replaced by \"\(next.title)\" (\(day(next.madeAt)))"))
            } else if !replacementIDs.contains(decision.id) {
                divergences.append(Divergence(id: "decision|\(decision.id)", kind: .decisionMade, at: decision.madeAt,
                                              summary: decision.title + (decision.rationale.map { ", because \($0)" } ?? "") + " (\(day(decision.madeAt)))"))
            }
        }
        if let findings {
            for finding in findings where finding.kind == .passedAfterCheckChanged { divergences.append(Divergence(id: "bar|\(finding.id)", kind: .checkBarMoved, at: finding.at, summary: "\(finding.subject): \(finding.summary) (\(day(finding.at)))")) }
            for finding in findings.filter({ $0.kind == .repeatedFailureUnchanged }).prefix(3) { divergences.append(Divergence(id: "repeat|\(finding.id)", kind: .repeatedFailure, at: finding.at, summary: "\(finding.subject): \(finding.summary) (\(day(finding.at)))")) }
            for finding in findings.filter({ $0.kind == .rereadAfterCompaction }).prefix(3) { divergences.append(Divergence(id: "reread|\(finding.id)", kind: .rereadAfterCompaction, at: finding.at, summary: "\(finding.summary) (\(day(finding.at)))")) }
        } else { notes.append("This project's sessions haven't been analyzed, so moved checks, repeated failures and re-reads aren't included.") }
        for commit in commits.filter({ $0.subject.hasPrefix("Revert") }).sorted(by: { $0.timestamp > $1.timestamp }).prefix(5) {
            divergences.append(Divergence(id: "revert|\(commit.id)", kind: .reverted, at: commit.timestamp, summary: "\(String(commit.subject.prefix(80))) (\(String(commit.id.prefix(8))), \(day(commit.timestamp)))"))
        }

        // Work whose files no later commit touched. Only inside what the commit scan covers: it reads
        // the last 30 days and up to 300 non-merge commits, and a commit with no paths can't vouch for any file.
        if let repository, repository.commitHistoryAvailable == true, commits.contains(where: { !$0.paths.isEmpty }) {
            var lastCommit: [String: Date] = [:]
            for commit in commits { for path in commit.paths { let key = path.lowercased(); lastCommit[key] = max(lastCommit[key] ?? commit.timestamp, commit.timestamp) } }
            var horizon = repository.observedAt.addingTimeInterval(-30 * 86_400)
            if commits.count >= ActivityGitReader.commitLimit, let oldest = commits.map(\.timestamp).min() { horizon = max(horizon, oldest) }
            var perSession: [String: (title: String, turns: Int, first: Date, last: Date)] = [:]
            var total = 0
            for (session, turn) in realTurns {
                // Only turns the scan could judge: after its window opens and before it was read, with a day for a commit to follow.
                guard let at = time(turn), at >= horizon, at <= repository.observedAt.addingTimeInterval(-24 * 3_600) else { continue }
                let changed = files(turn, session)
                guard !changed.isEmpty, !changed.contains(where: { (lastCommit[$0] ?? .distantPast) >= at }) else { continue }
                total += 1
                let existing = perSession[session.id]
                perSession[session.id] = (session.title, (existing?.turns ?? 0) + 1, min(existing?.first ?? at, at), max(existing?.last ?? at, at))
            }
            if total > 0 {
                let top = perSession.values.sorted { $0.turns > $1.turns }.prefix(3).map { "\($0.title) (\($0.turns), \(day($0.first)) to \(day($0.last)))" }.joined(separator: "; ")
                divergences.append(Divergence(id: "unlanded", kind: .unlandedWork, at: nil,
                                              summary: "\(total.formatted()) \(total == 1 ? "turn" : "turns") in \(perSession.count) \(perSession.count == 1 ? "session" : "sessions") since \(day(horizon)) changed files that no later commit touched: \(top). They may be uncommitted, discarded or kept elsewhere; this doesn't say which."))
            }
        } else if repository != nil { notes.append("Commit history wasn't read in full for this project, so work no commit touched can't be shown.") }

        // The same file changed in many turns: shown as a count, never as a verdict.
        var turnsPerFile: [String: [(at: Date, key: String, session: String)]] = [:]
        for (session, turn) in realTurns {
            guard let at = time(turn) else { continue }
            for file in files(turn, session) { turnsPerFile[file, default: []].append((at, "\(session.id)|\(turn.id)", session.id)) }
        }
        for (file, touches) in turnsPerFile.filter({ $0.value.count >= 5 }).sorted(by: { $0.value.count > $1.value.count }).prefix(3) {
            let first = touches.map(\.at).min() ?? now, last = touches.map(\.at).max() ?? now
            let sessionCount = Set(touches.map(\.session)).count
            divergences.append(Divergence(id: "repeat-file|\(file)", kind: .repeatedChanges, at: last,
                                          summary: "\(file) was changed in \(touches.count) turns across \(sessionCount) \(sessionCount == 1 ? "session" : "sessions") between \(day(first)) and \(day(last)). The record shows the repetition, not whether it was rework."))
        }

        // One thread carrying several kinds of work.
        let projectTurns = realTurns.count
        for session in mine where session.turns.count >= 20 && projectTurns > 0 && Double(session.turns.count) / Double(projectTurns) >= 0.3 {
            let sums = session.turns.reduce(into: [String: Int]()) { acc, turn in for (kind, count) in turn.categories where kind != "other" && kind != "other tools" { acc[kind, default: 0] += count } }
            let all = sums.values.reduce(0, +)
            let kinds = sums.filter { all > 0 && Double($0.value) / Double(all) >= 0.15 }.sorted { $0.value > $1.value }
            guard kinds.count >= 3 else { continue }
            let share = Int((Double(session.turns.count) / Double(projectTurns) * 100).rounded())
            let mix = kinds.map { "\($0.key) \(Int((Double($0.value) / Double(all) * 100).rounded()))%" }.joined(separator: ", ")
            divergences.append(Divergence(id: "thread|\(session.id)", kind: .oneThreadManyKinds, at: session.updatedAt,
                                          summary: "\"\(session.title)\" carried \(share)% of the project's turns across \(mix). The records show the mix, not whether it should have been split."))
        }

        // Long pauses between recorded work, with no cause claimed.
        let spans = realTurns.compactMap { pair -> (Date, Date)? in
            guard let start = time(pair.1) else { return nil }
            let end = pair.1.completedAt ?? start
            return ActivityAnalytics.isSuspectLength(start: start, end: max(start, end)) ? (start, start) : (start, max(start, end))
        }.sorted { $0.0 < $1.0 }
        var maxEnd: Date?, gaps: [(from: Date, to: Date)] = []
        for span in spans {
            if let previous = maxEnd, span.0.timeIntervalSince(previous) >= 36 * 3_600 { gaps.append((previous, span.0)) }
            maxEnd = max(maxEnd ?? span.1, span.1)
        }
        for gap in gaps.sorted(by: { $0.to.timeIntervalSince($0.from) > $1.to.timeIntervalSince($1.from) }).prefix(3) {
            divergences.append(Divergence(id: "pause|\(gap.from.timeIntervalSince1970)", kind: .paused, at: gap.from,
                                          summary: "No recorded work from \(day(gap.from)) to \(day(gap.to)) (\(ResumeBrief.duration(gap.to.timeIntervalSince(gap.from)))); the cause isn't recorded"))
        }

        let interrupted = realTurns.filter { $0.1.status == "interrupted" }.count
        if interrupted > 0, !realTurns.isEmpty {
            divergences.append(Divergence(id: "interrupted", kind: .interrupted, at: nil,
                                          summary: "\(interrupted.formatted()) of \(realTurns.count.formatted()) turns were interrupted before they finished"))
        }

        // Evidence from before the route changed that still counts under today's standard.
        var reusable: [String] = []
        if let latestReplacement {
            var found: [(at: Date, line: String)] = []
            for status in claims {
                for evidence in status.evidence where evidence.result == .pass && evidence.provenance.canRaiseARung && evidence.rung > .claimed && evidence.rung <= status.highest
                    && evidence.criterionVersion == status.claim.criterionVersion && evidence.at < latestReplacement {
                    let where_ = [evidence.environment, day(evidence.at)].compactMap { $0 }.joined(separator: ", ")
                    found.append((evidence.at, "\(status.claim.title), \(evidence.rung.title.lowercased()): \(evidence.summary) (\(where_))"))
                }
            }
            var seenLines = Set<String>()
            reusable = found.sorted { $0.at > $1.at }.map(\.line).filter { seenLines.insert($0).inserted }
        }

        divergences.sort { ($0.kind, $0.at ?? .distantPast, $0.id) < ($1.kind, $1.at ?? .distantPast, $1.id) }
        return RouteTrace(goldenPath: goldenPath, divergences: divergences, reusable: Array(reusable.prefix(8)), notes: notes)
    }
}
