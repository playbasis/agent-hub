import Foundation

/// The page to read before resuming a long goal: what is verified and how far,
/// what changed course, which decisions still stand, what is open, and the
/// cheapest useful check. Built from the outcome ledger, the transcripts'
/// patterns and the recorded activity; it states what the evidence shows, says
/// how much of the project that covers, and can be copied into either harness.
public struct ResumeBrief: Equatable, Sendable {
    public var project: String
    public var name: String
    public var generatedAt: Date
    public var coverage: String
    public var verified: [String]
    public var changedCourse: [String]
    public var decisions: [String]
    public var open: [String]
    public var nextCheck: String?
    public var changedSinceLastCheck: [String]
    /// Passing evidence another session can rely on instead of redoing: what was
    /// shown, where, when, and where to find it.
    public var reusable: [String] = []
    /// Patterns seen in the transcripts that aren't a change of course.
    public var patterns: [String] = []
    /// What can be claimed now that couldn't be at an earlier point; nil when not compared.
    public var proofDiff: ProofDiff? = nil
    /// How the project got here, worked out afterwards; empty when there is nothing to say.
    public var route: [String] = []
    /// What each claim's local check proves, with the receipt behind it; claims with no target are absent.
    public var verification: [String] = []

    public init(project: String, name: String, generatedAt: Date, coverage: String, verified: [String], changedCourse: [String], decisions: [String], open: [String],
                nextCheck: String?, changedSinceLastCheck: [String]) {
        self.project = project; self.name = name; self.generatedAt = generatedAt; self.coverage = coverage; self.verified = verified; self.changedCourse = changedCourse
        self.decisions = decisions; self.open = open; self.nextCheck = nextCheck; self.changedSinceLastCheck = changedSinceLastCheck
    }

    public var isEmpty: Bool { verified.isEmpty && changedCourse.isEmpty && decisions.isEmpty && open.isEmpty && nextCheck == nil && patterns.isEmpty && verification.isEmpty }

    /// The brief as text, in the page's order: what changed, what still
    /// holds, how the route went, what's open, and the next check. Sections
    /// with nothing in them are left out; what isn't recorded is one line.
    public var markdown: String {
        var out = "# Project brief: \(name)\n\n"
        out += "_Generated \(ISO8601DateFormatter().string(from: generatedAt)) from this Mac's saved agent records. \(coverage)_\n"
        func section(_ title: String, _ lines: [String]) {
            guard !lines.isEmpty else { return }
            out += "\n## \(title)\n"
            for line in lines { out += "- \(line)\n" }
        }
        if let diff = proofDiff {
            out += "\n## What changed: " + diff.headline.prefix(1).lowercased() + diff.headline.dropFirst() + "\n"
            for line in diff.lines { out += "- \(line)\n" }
            for note in diff.notes { out += "_\(note)_\n" }
        }
        section("Verified", verified)
        section("What each check proves (build, environment and named test)", verification)
        section("Evidence worth reusing", reusable)
        section("Decisions that still hold (don't reopen without new information)", decisions)
        section("Changed since the last verification", changedSinceLastCheck)
        section("Changed course", changedCourse)
        section("How we got here (" + RouteTrace.label.prefix(1).lowercased() + RouteTrace.label.dropFirst().dropLast() + ")", route)
        section("Open", open)
        section("Patterns observed (not causes)", patterns)
        out += "\n## Next useful check\n- \(nextCheck ?? "No check history to suggest from.")\n"
        var missing: [String] = []
        if verified.isEmpty { missing.append("nothing is recorded as verified") }
        if decisions.isEmpty { missing.append("no decisions are recorded") }
        if !missing.isEmpty { out += "\n_Not recorded yet: " + missing.joined(separator: "; ") + "._\n" }
        out += "\nEvidence here is what the records show, not a verdict on the work.\n"
        return out
    }

    public static func build(project: String, name: String, claims: [ClaimStatus], decisions: [ProjectDecision], analysis: ProjectAnalysis?,
                             repository: ActivityRepository?, now: Date) -> ResumeBrief {
        var verified: [String] = [], changed: [String] = [], open: [String] = [], reusable: [String] = [], patterns: [String] = []
        var sinceCheck: [String] = [], verification: [String] = []
        var targetNext: String?
        for status in claims {
            let rung = status.highest.title.lowercased()
            let standing = status.claim.criterionVersion > 1 ? " (criterion revised \(status.claim.criterionVersion - 1)×)" : ""
            let gaps = status.unevidencedBelow.isEmpty ? "" : "; nothing recorded for " + status.unevidencedBelow.map { $0.title.lowercased() }.joined(separator: ", ")
            if status.highest == .claimed { open.append("\(status.claim.title): claimed, no passing evidence yet\(standing)") }
            else { verified.append("\(status.claim.title): \(rung)\(standing)\(gaps)") }
            let passing = status.evidence.filter { $0.result == .pass && $0.provenance.canRaiseARung && $0.criterionVersion == status.claim.criterionVersion }
            for evidence in passing.suffix(2).reversed() {
                let details = [evidence.environment, Self.day(evidence.at), evidence.reference].compactMap { $0 }.joined(separator: ", ")
                reusable.append("\(status.claim.title), \(evidence.rung.title.lowercased()): \(evidence.summary) (\(details))")
            }
            // Commits after this claim's own last passing evidence.
            if let repository, let last = passing.map(\.at).max() {
                let newer = repository.commits.filter { $0.timestamp > last }.sorted { $0.timestamp > $1.timestamp }
                if !newer.isEmpty { sinceCheck.append("\(status.claim.title): \(newer.count) \(newer.count == 1 ? "commit" : "commits") since its last passing evidence (\(Self.day(last))): " + newer.prefix(3).map { String($0.subject.prefix(70)) }.joined(separator: "; ")) }
            }
            if let boundary = status.boundary, status.highest != .claimed { open.append("\(status.claim.title): \(boundary.missing.lowercased())") }
            let proof = status.verification
            if proof.governsLocalCheck {
                var line = "\(status.claim.title): \(proof.headline). \(proof.detail)"
                let ids = proof.countedReceipts.map(\.id)
                if !ids.isEmpty { line += " Receipt: " + ids.joined(separator: ", ") }
                verification.append(line)
                if proof.state != .passed {
                    open.append("\(status.claim.title): \(proof.headline.lowercased())")
                    if targetNext == nil { targetNext = "\(status.claim.title): \(proof.nextCheck)" }
                }
            } else if !proof.unboundEntries.isEmpty {
                verification.append("\(status.claim.title): earlier local-check entries name no build, environment or test, so they show what was declared, not what a check proved.")
            }
            let failedRungs = status.rungs.filter { if case .failed = $0.value { return true } else { return false } }.keys
            let localFailureShown = proof.state == .failed
            if failedRungs.contains(where: { !(localFailureShown && $0 == .checkedLocally) }) {
                open.append("\(status.claim.title): a check failed after it passed earlier; recheck before relying on it")
            }
            for change in status.changes { changed.append("\(status.claim.title): criterion changed to version \(change.version)" + (change.rationale.map { ", because \($0)" } ?? "")) }
            if !status.staleEvidence.isEmpty { changed.append("\(status.claim.title): \(status.staleEvidence.count) earlier \(status.staleEvidence.count == 1 ? "result was" : "results were") measured against the previous criterion") }
        }
        var next: String?
        if let analysis {
            for finding in analysis.findings.prefix(6) {
                switch finding.kind {
                case .passedAfterCheckChanged:
                    changed.append("\(finding.subject): \(finding.summary) (\(Self.day(finding.at)))")
                case .repeatedFailureUnchanged:
                    open.append("\(finding.subject): \(finding.summary), over \(Self.duration(finding.elapsedSeconds ?? 0)) and \(finding.modelRequests ?? 0) model requests")
                case .rereadAfterCompaction:
                    patterns.append("A compaction on \(Self.day(finding.at)): \(finding.summary)")
                }
            }
            // The cheapest useful check: a check whose last run failed, else the fastest one run before.
            let failing = analysis.checks.filter { $0.lastFailed == true }.sorted { ($0.medianSeconds ?? .infinity) < ($1.medianSeconds ?? .infinity) }
            if let check = failing.first {
                next = "Rerun \(check.name): its last recorded run failed (\(Self.day(check.lastRunAt)))" + (check.medianSeconds.map { ", and it usually takes about \(Self.duration($0))" } ?? "")
            } else if let fastest = analysis.checks.filter({ $0.medianSeconds != nil && $0.passed > 0 }).min(by: { $0.medianSeconds! < $1.medianSeconds! }) {
                next = "Run \(fastest.name): it has passed \(fastest.passed) of \(fastest.runs) recorded runs and takes about \(Self.duration(fastest.medianSeconds!))"
            }
        }
        var brief = ResumeBrief(project: project, name: name, generatedAt: now, coverage: analysis?.coverage ?? "No sessions analyzed for patterns yet.",
                           verified: verified, changedCourse: changed, decisions: decisions.map { $0.title + ($0.rationale.map { " (\($0))" } ?? "") + ($0.reopenIf.map { ". Reopen if: \($0)" } ?? "") },
                           open: open, nextCheck: targetNext ?? next, changedSinceLastCheck: sinceCheck)
        brief.reusable = Array(reusable.prefix(12)); brief.patterns = patterns; brief.verification = verification
        return brief
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.dateFormat = "MMM d"; formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    public static func duration(_ seconds: Double) -> String {
        if seconds < 90 { return "\(Int(seconds.rounded())) s" }
        if seconds < 5_400 { return "\(Int((seconds / 60).rounded())) min" }
        if seconds < 172_800 { return String(format: "%.1f h", seconds / 3_600) }
        return String(format: "%.1f days", seconds / 86_400)
    }
}
