import Foundation

/// Where each line of work stands against the last verified deployment.
///
/// A sailor's *fix* is a confirmed position; *dead reckoning* is a position
/// inferred since then. Here a fix is a recorded production release whose
/// revision Git can find. A commit is covered when some fixed revision
/// contains it. Commits no fix contains are dead reckoning: they may be fine,
/// but nothing recorded has checked them in production yet. Git ancestry is the
/// only test: a change copied into a release by another route (a rebuilt or
/// squashed commit) still counts as uncovered here, and the reading says so.
public struct PositionFix: Sendable, Equatable {
    public struct Fix: Sendable, Equatable {
        public var release: ProjectProfile.Release
        public var observed: Date
    }

    /// Git facts for one worktree, read against the profile's fixes.
    public struct Reading: Sendable, Equatable {
        public var path: String
        /// Commits reachable from HEAD that no fixed revision contains.
        public var uncovered: Int?
        /// Commit time of the oldest and newest uncovered commits.
        public var oldestUncovered: Date?
        public var newestUncovered: Date?
        /// Fixed revisions that contain HEAD: everything here has been deployed.
        public var coveredBy: Set<String> = []
        /// Fixed revisions that HEAD contains.
        public var contains: Set<String> = []
        /// Fixed revisions this repository doesn't have, so it can't compare them.
        public var unknownRevisions: Set<String> = []
        public var problem: String?

        public init(path: String, uncovered: Int? = nil, oldestUncovered: Date? = nil, newestUncovered: Date? = nil,
                    coveredBy: Set<String> = [], contains: Set<String> = [], unknownRevisions: Set<String> = [], problem: String? = nil) {
            self.path = path; self.uncovered = uncovered; self.oldestUncovered = oldestUncovered; self.newestUncovered = newestUncovered
            self.coveredBy = coveredBy; self.contains = contains; self.unknownRevisions = unknownRevisions; self.problem = problem
        }
    }

    public enum State: Sendable, Equatable {
        /// A fixed revision contains HEAD (the newest such fix).
        case covered(Fix)
        /// Commits no fix contains. `lastFix` is the newest fix this line is built on, if any.
        case deadReckoning(commits: Int, since: Date?, lastFix: Fix?)
        case unknown(String)
    }

    public struct Line: Sendable, Equatable {
        public var worktree: ProjectProfile.Worktree
        public var state: State
        /// "Everything here is in the Dec 6 deployment" / "15 commits since …".
        public var summary: String
        /// What Git can't say, in plain words; nil when nothing is missing.
        public var caveat: String?
    }

    /// The newest fix across the project, whatever line it came from.
    public var latest: Fix?
    public var lines: [Line]
    public var zone: TimeZone

    /// One sentence for the top of the page: the last fix, then the line that
    /// has gone longest without one.
    public var headline: String {
        guard let latest else { return "No production release with a Git revision is recorded, so there is no fix to measure from." }
        let fix = "Last verified deployment: \(latest.release.service), \(Self.when(latest.observed, zone: zone))."
        let drifting = lines.compactMap { line -> (Line, Int, Date?)? in
            if case .deadReckoning(let commits, let since, _) = line.state, commits > 0 { return (line, commits, since) }
            return nil
        }
        guard let oldest = drifting.min(by: { ($0.2 ?? .distantFuture) < ($1.2 ?? .distantFuture) }) else {
            let read = lines.filter { if case .unknown = $0.state { return false }; return true }.count
            return read == 0 ? fix : fix + " Every worktree read is covered by a deployment."
        }
        let since = oldest.2.map { ", the oldest from \(Self.when($0, zone: zone))" } ?? ""
        return fix + " \(oldest.0.worktree.name) has \(Self.commits(oldest.1)) not in any deployment\(since)."
    }

    /// Fixes are production releases with a Git revision; planned releases aren't observations.
    public static func fixes(in profile: ProjectProfile) -> [Fix] {
        profile.production.compactMap { release in
            guard release.basis != .plan, Self.isRevision(release.revision),
                  let observed = ProjectProfile.date(release.observedAt, in: profile.zone) else { return nil }
            return Fix(release: release, observed: observed)
        }
        .sorted { $0.observed > $1.observed }
    }

    public static func build(profile: ProjectProfile, readings: [Reading], now: Date) -> PositionFix {
        let zone = profile.zone
        let fixes = Self.fixes(in: profile)
        let byPath = Dictionary(readings.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let lines = (profile.worktrees ?? []).map { worktree -> Line in
            guard !fixes.isEmpty else {
                return Line(worktree: worktree, state: .unknown("No fix recorded"), summary: "No verified deployment to compare with", caveat: nil)
            }
            guard let reading = byPath[worktree.path] else {
                return Line(worktree: worktree, state: .unknown("Not read yet"), summary: "Not read yet", caveat: nil)
            }
            if let problem = reading.problem {
                return Line(worktree: worktree, state: .unknown(problem), summary: problem, caveat: nil)
            }
            let known = fixes.filter { !reading.unknownRevisions.contains($0.release.revision) }
            guard !known.isEmpty else {
                return Line(worktree: worktree, state: .unknown("Revisions not in this repository"),
                            summary: "None of the deployed revisions are in this repository", caveat: nil)
            }
            let caveat = reading.unknownRevisions.isEmpty ? nil
                : "\(reading.unknownRevisions.count) deployed revision\(reading.unknownRevisions.count == 1 ? " isn’t" : "s aren’t") in this repository, so commits they contain may count as uncovered."
            if let fix = known.first(where: { reading.coveredBy.contains($0.release.revision) }) {
                return Line(worktree: worktree, state: .covered(fix),
                            summary: "Everything here is in the \(fix.release.service) deployment from \(when(fix.observed, zone: zone))", caveat: caveat)
            }
            guard let commits = reading.uncovered else {
                return Line(worktree: worktree, state: .unknown("Git couldn’t count commits"), summary: "Git couldn’t count commits", caveat: caveat)
            }
            let last = known.first { reading.contains.contains($0.release.revision) }
            var summary: String
            if commits == 0 {
                summary = "Everything here is in a recorded deployment"
            } else if let last {
                summary = "\(Self.commits(commits)) not in any deployment; built on the \(last.release.service) deployment from \(when(last.observed, zone: zone))"
            } else {
                summary = "\(Self.commits(commits)) not in any deployment; this line includes no recorded deployment"
            }
            if commits > 0, let oldest = reading.oldestUncovered {
                summary += " · oldest \(Self.age(oldest, now: now, zone: zone))"
            }
            var note = caveat
            if commits > 0 && last == nil {
                let copy = "Changes copied into a release by another route (cherry-pick, squash or rebuild) still count here."
                note = [caveat, copy].compactMap { $0 }.joined(separator: " ")
            }
            return Line(worktree: worktree, state: .deadReckoning(commits: commits, since: reading.oldestUncovered, lastFix: last),
                        summary: summary, caveat: note)
        }
        return PositionFix(latest: fixes.first, lines: lines, zone: zone)
    }

    /// A short line under the last recorded deployment: how far the work has
    /// gone beyond what any deployment contains. Nil before anything is read.
    public var sinceFix: String? {
        guard latest != nil else { return nil }
        let read = lines.filter { if case .unknown = $0.state { return false }; return true }
        guard !read.isEmpty else { return nil }
        let drifting = read.compactMap { line -> (Line, Int, Date?)? in
            if case .deadReckoning(let commits, let since, _) = line.state, commits > 0 { return (line, commits, since) }
            return nil
        }
        guard let oldest = drifting.min(by: { ($0.2 ?? .distantFuture) < ($1.2 ?? .distantFuture) }) else {
            return read.count == 1 ? "The worktree read is in a deployment" : "All \(read.count) worktrees read are in a deployment"
        }
        let count = drifting.count == read.count ? "All \(read.count) worktrees" : "\(drifting.count) of \(read.count) worktrees"
        let since = oldest.2.map { " since \(Self.when($0, zone: zone))" } ?? ""
        return "\(count) have commits not in any deployment; \(oldest.0.worktree.name) has \(Self.commits(oldest.1))\(since)"
    }

    /// Plain text for `bridge overview` and Copy overview.
    public var text: String {
        var out = ["## Position", headline, ""]
        for line in lines {
            out.append("- \(line.worktree.name): \(line.summary)")
            if let caveat = line.caveat { out.append("  \(caveat)") }
        }
        if lines.isEmpty { out.append("- The profile lists no worktrees.") }
        return out.joined(separator: "\n")
    }

    // MARK: Wording

    static func commits(_ count: Int) -> String { count == 1 ? "1 commit" : "\(count) commits" }

    /// "Dec 6" in the project's zone; never a year (the user's calendar may not be Gregorian).
    static func when(_ date: Date, zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }

    static func age(_ date: Date, now: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "today" }
        if days == 1 { return "yesterday" }
        if days < 14 { return "\(days) days ago" }
        return "\(days / 7) weeks ago"
    }

    static func isRevision(_ text: String) -> Bool {
        (7...64).contains(text.count) && text.allSatisfy { $0.isHexDigit }
    }
}

/// Reads each worktree against the profile's fixes with read-only Git
/// (no fetch, no hooks, no optional locks).
public struct PositionFixReader: Sendable {
    public typealias Git = WorktreeReader.Git
    private let git: Git

    public init(git: Git? = nil) { self.git = git ?? WorktreeReader.runGit }

    public func read(_ profile: ProjectProfile) async -> [PositionFix.Reading] {
        let revisions = Array(Set(PositionFix.fixes(in: profile).map(\.release.revision))).sorted()
        var readings: [PositionFix.Reading] = []
        for worktree in profile.worktrees ?? [] {
            if Task.isCancelled { break }
            readings.append(await read(worktree.path, revisions: revisions))
        }
        return readings
    }

    func read(_ path: String, revisions: [String]) async -> PositionFix.Reading {
        var reading = PositionFix.Reading(path: path)
        guard FileManager.default.fileExists(atPath: path) else { reading.problem = "Folder not found"; return reading }
        guard let head = await git(path, ["rev-parse", "--verify", "HEAD"]), head.status == 0 else { reading.problem = "Not a Git worktree"; return reading }
        var known: [String] = []
        for revision in revisions {
            guard let exists = await git(path, ["cat-file", "-e", "\(revision)^{commit}"]) else { reading.problem = "Git didn’t answer"; return reading }
            if exists.status == 0 { known.append(revision) } else { reading.unknownRevisions.insert(revision) }
        }
        for revision in known {
            // Exit 0: ancestor; 1: not; anything else: can't say, so neither set gets it.
            if let up = await git(path, ["merge-base", "--is-ancestor", revision, "HEAD"]), up.status == 0 { reading.contains.insert(revision) }
            if let down = await git(path, ["merge-base", "--is-ancestor", "HEAD", revision]), down.status == 0 { reading.coveredBy.insert(revision) }
        }
        guard !known.isEmpty, reading.coveredBy.isEmpty else { return reading }
        let exclude = ["HEAD", "--not"] + known
        if let count = await git(path, ["rev-list", "--count"] + exclude), count.status == 0 {
            reading.uncovered = Int(count.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if (reading.uncovered ?? 0) > 0 {
            // Oldest first: a capped read still starts with the oldest commit.
            if let oldest = await git(path, ["log", "--reverse", "--format=%ct"] + exclude), oldest.status == 0 {
                reading.oldestUncovered = Self.time(oldest.output.split(separator: "\n").first)
            }
            if let newest = await git(path, ["log", "-1", "--format=%ct"] + exclude), newest.status == 0 {
                reading.newestUncovered = Self.time(newest.output.split(separator: "\n").first)
            }
        }
        return reading
    }

    static func time(_ line: Substring?) -> Date? {
        line.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }.map(Date.init(timeIntervalSince1970:))
    }
}
