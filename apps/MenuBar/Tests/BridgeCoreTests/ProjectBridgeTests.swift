import Foundation
import XCTest
@testable import BridgeCore

/// The Bridge reads the ship's log, Git and the plan, and states only what they
/// record: a note is an author's account, it carries its age and the commits
/// that landed after it, and what can't be known is said rather than guessed.
final class ProjectBridgeTests: XCTestCase {
    private let zone = TimeZone(identifier: "Asia/Bangkok")!
    private let now = ISO8601DateFormatter().date(from: "2026-12-08T12:00:00Z")!   // 19:00 in Bangkok

    // MARK: Fixtures

    private func folder() throws -> URL {
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true).appendingPathComponent("bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func write(_ entries: [String: String], into root: URL) throws {
        let log = root.appendingPathComponent(".agent-hub/log")
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
        for (name, text) in entries { try Data(text.utf8).write(to: log.appendingPathComponent(name + ".json")) }
    }

    private func watch(_ id: String, agent: String, at: String, revision: String? = nil, summary: String = "Left things tidy.",
                       next: [String] = [], halfDone: [String] = [], unsure: [String] = [], verified: [(String, String)] = []) -> String {
        func list(_ values: [String]) -> String { "[" + values.map { "\"\($0)\"" }.joined(separator: ",") + "]" }
        let state = revision.map { ",\"state\":{\"revision\":\"\($0)\",\"branch\":\"main\",\"uncommitted\":0}" } ?? ""
        let proof = "[" + verified.map { "{\"what\":\"\($0.0)\",\"how\":\"\($0.1)\"}" }.joined(separator: ",") + "]"
        return """
        {"schema":"ship-log/1","id":"\(id)","type":"end-of-watch","at":"\(at)","author":{"agent":"\(agent)"},"summary":"\(summary)",
         "done":["Did a thing"],"verified":\(proof),"half_done":\(list(halfDone)),"next":\(list(next)),"unsure":\(list(unsure)),"learned":[]\(state)}
        """
    }

    private func decision(_ id: String, agent: String = "claude-code", at: String, status: String, choice: String = "Do it",
                          reversible: Bool, decidedBy: String? = nil, resolves: String? = nil, summary: String = "Pick a way forward.") -> String {
        let by = decidedBy.map { ",\"decided_by\":\"\($0)\"" } ?? ""
        let resolution = resolves.map { ",\"resolves\":\"\($0)\"" } ?? ""
        let undo = reversible ? ",\"undo\":\"Revert the change.\"" : ""
        return """
        {"schema":"ship-log/1","id":"\(id)","type":"decision","at":"\(at)","author":{"agent":"\(agent)"},"summary":"\(summary)","status":"\(status)",
         "options":[{"name":"Do it"},{"name":"Wait"}],"choice":"\(choice)","reasoning":"It is the smaller step.","reversible":\(reversible)\(by)\(resolution)\(undo)}
        """
    }

    private func read(_ root: URL, label: String = "main") -> ShipLog {
        ShipLogReader.read([ShipLogWorktree(label: label, path: root.path)])
    }

    private func build(_ log: ShipLog?, handover: ProjectOverview.Handover? = nil, currency: [String: ProjectBridge.Currency] = [:],
                       sessions: [ActivitySession] = [], paths: [String] = []) -> ProjectBridge {
        ProjectBridge.build(name: "Acme", zone: zone, position: nil, log: log, handover: handover, currency: currency, sessions: sessions, paths: paths, now: now)
    }

    private func handover() throws -> ProjectOverview.Handover {
        let plan = ProjectHandover(recordedAt: "2026-12-07", targetDate: "2026-12-20", summary: "Hand the reviewer build to the operations team.",
                                   documentPath: "/w/acme/HANDOVER.md", documentSHA256: String(repeating: "a", count: 64), evidence: [],
                                   openGates: [.init(title: "Rollback rehearsal", owner: "Operations lead", nextProof: "A rehearsal receipt dated after the last deploy")])
        let target = try XCTUnwrap(ProjectProfile.date("2026-12-20", in: zone))
        let due = try XCTUnwrap(ProjectProfile.date("2026-12-12", in: zone))
        let milestone = ProjectProfile.Milestone(title: "Reviewer sign-off", due: "2026-12-12", owner: nil, promises: "Review", notPromised: nil, missingProof: nil, source: .init(path: "/w/acme/plan.md"))
        let evidence = ProjectOverview.Evidence(source: .init(path: "/w/acme/plan.md"), state: .missing, observed: due, age: "observed today", changedSinceObserved: false)
        let row = ProjectOverview.MilestoneRow(milestone: milestone, due: due, daysLeft: 4, evidence: evidence, dueText: "Dec 12", isPlanningTarget: true)
        return ProjectOverview.Handover(plan: plan, target: target, today: now, now: now, documentState: .missing, facts: [], milestones: [row])
    }

    // MARK: What the notes say, and how current they are

    func testEachAgentsLatestNoteLeadsWithItsAgeAndWhatMovedSince() throws {
        let root = try folder()
        try write([
            "20261207T020000Z-claude-code": watch("20261207T020000Z-claude-code", agent: "claude-code", at: "2026-12-07T02:00:00Z", revision: "aaaa111", summary: "Old note"),
            "20261208T090000Z-claude-code": watch("20261208T090000Z-claude-code", agent: "claude-code", at: "2026-12-08T09:00:00Z", revision: "bbbb222",
                                                  summary: "Position fix reads deployments.", next: ["Install the build"], halfDone: ["Chip wrapping"], unsure: ["Squashed merges"]),
            "20261208T114500Z-codex": watch("20261208T114500Z-codex", agent: "codex", at: "2026-12-08T11:45:00Z", summary: "Handover tidy.", next: ["Run the rehearsal"]),
        ], into: root)
        let log = read(root)
        let bridge = build(log, currency: ["20261208T090000Z-claude-code": .moved(commits: 3), "20261208T114500Z-codex": .unknown("No revision.")])

        XCTAssertEqual(bridge.watches.map(\.agent), ["codex", "claude-code"], "Newest note first, one per agent")
        XCTAssertEqual(bridge.watches[1].summary, "Position fix reads deployments.", "The latest note stands for the agent, not the earlier one")
        XCTAssertEqual(bridge.watches[1].age, "3 hours ago")
        XCTAssertEqual(bridge.watches[1].written, "Dec 8, 16:00", "Shown in the project's zone, without a year")
        XCTAssertEqual(bridge.watches[1].currencyText, "3 commits since this note")
        XCTAssertTrue(bridge.watches[1].mayBeOutOfDate)
        XCTAssertEqual(bridge.watches[1].halfDone, ["Chip wrapping"])
        XCTAssertEqual(bridge.watches[0].age, "15 min ago")
        XCTAssertFalse(bridge.watches[0].mayBeOutOfDate, "Not knowing isn't the same as stale, but it isn't called current either")
        XCTAssertEqual(bridge.watches[0].currencyText, "No revision.")
        XCTAssertEqual(build(log).watches.map(\.currencyText), ["Not read yet", "Not read yet"], "Nothing is called current before Git has been asked")
    }

    func testHeadingShowsWhatNotesSayNextWithTheirCaveatsAndTheTargetAsADateSomeoneChose() throws {
        let root = try folder()
        try write([
            "20261208T090000Z-claude-code": watch("20261208T090000Z-claude-code", agent: "claude-code", at: "2026-12-08T09:00:00Z", next: ["Install the build", "Run the rehearsal"]),
            "20261208T114500Z-codex": watch("20261208T114500Z-codex", agent: "codex", at: "2026-12-08T11:45:00Z", next: ["Run the rehearsal", "Tidy the handover"]),
        ], into: root)
        let bridge = build(read(root), handover: try handover(),
                           currency: ["20261208T090000Z-claude-code": .moved(commits: 1), "20261208T114500Z-codex": .unchanged])

        XCTAssertEqual(bridge.heading.target, "Dec 20 · a date someone chose, not a forecast")
        XCTAssertFalse(bridge.heading.targetPassed)
        XCTAssertEqual(bridge.heading.summary, "Hand the reviewer build to the operations team.")
        XCTAssertEqual(bridge.heading.targets, ["Dec 12 · Reviewer sign-off"])
        // Codex wrote last, so its note comes first; a step two agents share appears once, and a caveat once per note.
        XCTAssertEqual(bridge.heading.agentsSay.map(\.agent), ["codex", "claude-code"])
        XCTAssertEqual(bridge.heading.agentsSay.map(\.items), [["Run the rehearsal", "Tidy the handover"], ["Install the build"]])
        XCTAssertEqual(bridge.heading.agentsSay.map(\.caveat), [nil, "1 commit since this note"])
        XCTAssertEqual(bridge.heading.agentsSay.map(\.mayBeOutOfDate), [false, true])
        XCTAssertEqual(bridge.heading.agentsSay.map(\.age), ["15 min ago", "3 hours ago"])
        XCTAssertFalse(bridge.heading.isEmpty)
        XCTAssertTrue(build(nil).heading.isEmpty)
    }

    func testForecastIsNeverGuessed() {
        let bridge = build(nil)
        XCTAssertEqual(bridge.forecast.headline, "Not forecast yet")
        XCTAssertTrue(bridge.forecast.why.contains("the Hub doesn’t guess"))
        XCTAssertEqual(bridge.reading.howToStart, nil, "No reading, nothing to say about starting a log")
    }

    // MARK: What needs the captain

    func testOpenProposalsUnreviewedIrreversibleChoicesAndGatesAreAsks() throws {
        let root = try folder()
        try write([
            "20261208T080000Z-claude-code": decision("20261208T080000Z-claude-code", at: "2026-12-08T08:00:00Z", status: "proposed", reversible: false, summary: "Publish under a stable name."),
            "20261208T081000Z-codex": decision("20261208T081000Z-codex", agent: "codex", at: "2026-12-08T08:10:00Z", status: "made", reversible: false, decidedBy: "agent", summary: "Dropped the old export."),
            "20261207T080000Z-claude-code": decision("20261207T080000Z-claude-code", at: "2026-12-07T08:00:00Z", status: "proposed", reversible: true, summary: "Already answered."),
            "20261207T090000Z-human": decision("20261207T090000Z-human", agent: "human", at: "2026-12-07T09:00:00Z", status: "made", reversible: true, decidedBy: "captain",
                                               resolves: "20261207T080000Z-claude-code", summary: "Approved."),
        ], into: root)
        let bridge = build(read(root), handover: try handover())

        XCTAssertEqual(bridge.asks.map(\.kind), [.proposal, .needsLook, .gate])
        let proposal = bridge.asks[0]
        XCTAssertEqual(proposal.title, "Publish under a stable name.")
        XCTAssertEqual(proposal.from, "claude-code · 4 hours ago")
        XCTAssertEqual(proposal.options, ["Do it", "Wait"])
        XCTAssertEqual(proposal.canBeUndone, false)
        XCTAssertEqual(proposal.howToAnswer, "Tell an agent your ruling and ask it to log a decision that resolves 20261208T080000Z-claude-code.")
        XCTAssertTrue(proposal.detail.hasPrefix("Recommends: Do it."))
        XCTAssertEqual(bridge.asks[1].detail, "Chose: Do it. This can’t be undone, and no one has ruled on it.")
        XCTAssertEqual(bridge.asks[2].title, "Rollback rehearsal")
        XCTAssertEqual(bridge.asks[2].from, "Owner: Operations lead")
        XCTAssertNil(bridge.asks[2].canBeUndone, "Undoing doesn't apply to a gate")
        XCTAssertFalse(bridge.asks.contains { $0.title == "Already answered." }, "A proposal a ruling resolved no longer waits")
    }

    // MARK: What changed

    func testChangesCoverTheWindowNewestFirstAndCountWhatIsNotListed() throws {
        let root = try folder()
        var files: [String: String] = [
            "20261130T000000Z-claude-code": watch("20261130T000000Z-claude-code", agent: "claude-code", at: "2026-11-30T00:00:00Z", summary: "Too old to list."),
            "20261208T100000Z-human": decision("20261208T100000Z-human", agent: "human", at: "2026-12-08T10:00:00Z", status: "made", reversible: true, decidedBy: "captain", summary: "Keep the old name."),
            "20261208T110000Z-claude-code": watch("20261208T110000Z-claude-code", agent: "claude-code", at: "2026-12-08T11:00:00Z", summary: "Wrote the reader.",
                                                  verified: [("Tests pass", "make check, exit 0")]),
        ]
        for hour in 1...9 {
            let id = String(format: "20261207T%02d0000Z-codex", hour)
            files[id] = watch(id, agent: "codex", at: String(format: "2026-12-07T%02d:00:00Z", hour), summary: "Note \(hour)")
        }
        try write(files, into: root)
        let changes = build(read(root)).changes

        XCTAssertEqual(changes.days, 7)
        XCTAssertEqual(changes.total, 11, "Eleven entries fall in the seven days; the 30 November one doesn't")
        XCTAssertEqual(changes.handovers, 10)
        XCTAssertEqual(changes.decisions, 1)
        XCTAssertEqual(changes.entries.count, ProjectBridge.listedChanges)
        XCTAssertEqual(changes.entries.map(\.summary).prefix(2), ["Wrote the reader.", "Keep the old name."])
        XCTAssertEqual(changes.entries[0].checked, ["Tests pass — make check, exit 0"], "What the author says it checked, as written, never as the Hub's finding")
        XCTAssertEqual(changes.entries[1].kind, .decided)
        XCTAssertEqual(changes.entries[1].agent, "captain")
        XCTAssertEqual(changes.entries[1].detail, "Chose: Do it")
        XCTAssertFalse(changes.entries.contains { $0.summary == "Too old to list." })
    }

    func testAnEmptyOrMissingLogSaysHowToStartAndReportsWhatCouldNotBeRead() throws {
        let root = try folder()
        let empty = build(read(root))
        XCTAssertEqual(empty.reading.entries, 0)
        XCTAssertTrue(empty.reading.howToStart?.contains("bridge shiplog init") == true)
        XCTAssertTrue(empty.watches.isEmpty)

        try write(["20261208T090000Z-claude-code": watch("20261208T090000Z-claude-code", agent: "claude-code", at: "2026-12-08T09:00:00Z"),
                   "broken": "{not json"], into: root)
        let reading = build(read(root)).reading
        XCTAssertEqual(reading.entries, 1)
        XCTAssertNil(reading.howToStart)
        XCTAssertEqual(reading.notes.count, 1, "A file that couldn't be read is reported, not skipped silently")
        XCTAssertTrue(reading.notes[0].hasPrefix("broken.json in main: "))
    }

    // MARK: Who is working

    func testActiveSessionsAreThoseLastSeenRecentlyInTheProjectsFolders() {
        func session(_ id: String, _ path: String?, minutes: Double, parent: String? = nil) -> ActivitySession {
            ActivitySession(id: id, provider: .claude, nativeID: id, title: "Title \(id)", projectPath: path,
                            createdAt: now.addingTimeInterval(-7_200), updatedAt: now.addingTimeInterval(-minutes * 60), parentSessionID: parent, source: "test")
        }
        let sessions = [session("recent", "/w/acme/app", minutes: 5), session("exact", "/w/acme", minutes: 20), session("old", "/w/acme", minutes: 90),
                        session("elsewhere", "/w/other", minutes: 1), session("sibling", "/w/acme-two", minutes: 1), session("child", "/w/acme", minutes: 1, parent: "recent"),
                        session("unplaced", nil, minutes: 1)]
        let active = build(nil, sessions: sessions, paths: ["/w/acme", "/w/acme/"]).active
        XCTAssertEqual(active.map(\.id), ["recent", "exact"])
        XCTAssertEqual(active.map(\.age), ["5 min ago", "20 min ago"])
        XCTAssertEqual(active.map(\.agent), ["claude", "claude"])
    }

    func testAgeIsPlainAndNeverACalendarDate() {
        func age(_ seconds: Double) -> String { ProjectBridge.age(now.addingTimeInterval(-seconds), now: now) }
        XCTAssertEqual(age(30), "just now")
        XCTAssertEqual(age(600), "10 min ago")
        XCTAssertEqual(age(3_700), "1 hour ago")
        XCTAssertEqual(age(7 * 3_600), "7 hours ago")
        XCTAssertEqual(age(30 * 3_600), "yesterday")
        XCTAssertEqual(age(5 * 86_400), "5 days ago")
        XCTAssertEqual(age(15 * 86_400), "2 weeks ago")
        XCTAssertEqual(ProjectBridge.age(nil, now: now), "time unknown")
        XCTAssertEqual(ProjectBridge.stamp(now, zone: zone), "Dec 8, 19:00")
    }

    // MARK: Reading the commits after a note, against real Git

    func testReaderCountsCommitsAfterANoteAndSaysWhenItCannotCompare() async throws {
        try prepareIsolatedProbeDirectory()
        let repo = try folder()
        func git(_ args: String...) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"] + args
            process.environment = ["GIT_CONFIG_NOSYSTEM": "1", "HOME": repo.path]
            let out = Pipe(); process.standardOutput = out; process.standardError = Pipe()
            try process.run(); process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, args.joined(separator: " "))
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git("init", "-q", "-b", "main")
        _ = try git("commit", "-q", "--allow-empty", "-m", "base")
        let noted = String(try git("rev-parse", "HEAD").prefix(10))
        _ = try git("commit", "-q", "--allow-empty", "-m", "after 1")
        _ = try git("commit", "-q", "--allow-empty", "-m", "after 2")
        let head = String(try git("rev-parse", "HEAD").prefix(10))
        _ = try git("checkout", "-q", "-b", "side", noted)
        _ = try git("commit", "-q", "--allow-empty", "-m", "side work")
        let side = String(try git("rev-parse", "HEAD").prefix(10))
        _ = try git("checkout", "-q", "main")

        try write([
            "20261208T090000Z-claude-code": watch("20261208T090000Z-claude-code", agent: "claude-code", at: "2026-12-08T09:00:00Z", revision: noted),
            "20261208T100000Z-codex": watch("20261208T100000Z-codex", agent: "codex", at: "2026-12-08T10:00:00Z", revision: head),
            "20261208T110000Z-gemini": watch("20261208T110000Z-gemini", agent: "gemini", at: "2026-12-08T11:00:00Z", revision: side),
            "20261208T113000Z-grok": watch("20261208T113000Z-grok", agent: "grok", at: "2026-12-08T11:30:00Z", revision: "dddd4444dddd"),
            "20261208T114000Z-human": watch("20261208T114000Z-human", agent: "human", at: "2026-12-08T11:40:00Z"),
        ], into: repo)
        let result = await ProjectBridgeReader().read([ShipLogWorktree(label: "main", path: repo.path)])

        XCTAssertEqual(result.currency["20261208T090000Z-claude-code"], .moved(commits: 2))
        XCTAssertEqual(result.currency["20261208T100000Z-codex"], .unchanged)
        if case .unknown(let why)? = result.currency["20261208T110000Z-gemini"] { XCTAssertTrue(why.contains("different branch"), why) } else { XCTFail("a note from another branch can't be compared") }
        if case .unknown(let why)? = result.currency["20261208T113000Z-grok"] { XCTAssertTrue(why.contains("isn’t in this repository"), why) } else { XCTFail("an unknown revision is said, not guessed") }
        if case .unknown(let why)? = result.currency["20261208T114000Z-human"] { XCTAssertTrue(why.contains("no usable revision"), why) } else { XCTFail("a note without a revision can't be compared") }

        let bridge = build(result.log, currency: result.currency)
        XCTAssertEqual(bridge.watches.first { $0.agent == "claude-code" }?.currencyText, "2 commits since this note")
        XCTAssertEqual(bridge.watches.first { $0.agent == "codex" }?.currencyText, "No commits since this note")
    }

    /// The parser already refuses a revision that isn't lowercase hex; the reader checks again, because the text is about to become a Git argument.
    func testReaderNeverPassesNonRevisionTextToGit() async {
        func placed(_ revision: String) -> ShipLog.Placed {
            let watch = ShipLogEntry.Watch(state: .init(revision: revision, branch: nil, uncommitted: nil), done: [], verified: [], halfDone: [], next: [], unsure: [], learned: [])
            let entry = ShipLogEntry(id: "20261208T090000Z-claude-code", at: "2026-12-08T09:00:00Z", author: .init(agent: "claude-code", model: nil, session: nil),
                                     summary: "x", body: .endOfWatch(watch), document: .null)
            return ShipLog.Placed(entry: entry, worktrees: ["main"])
        }
        let calls = CallLog()
        let reader = ProjectBridgeReader(git: { _, args in await calls.add(args); return (status: 0, output: "0") })
        let worktrees = [ShipLogWorktree(label: "main", path: "/w/acme")]
        for hostile in ["--upload-pack=evil", "-1", "HEAD", "abc", String(repeating: "a", count: 65), "abcdef;rm"] {
            let currency = await reader.currency(of: placed(hostile), worktrees: worktrees)
            if case .unknown = currency {} else { XCTFail("\(hostile) must not be compared") }
        }
        let none = await calls.all
        XCTAssertTrue(none.isEmpty, "Nothing that isn't a hex revision reaches Git: \(none)")
        let fine = await reader.currency(of: placed("abcdef1"), worktrees: worktrees)
        XCTAssertEqual(fine, .unchanged)
        let recorded = await calls.all
        XCTAssertEqual(recorded.first, ["cat-file", "-e", "abcdef1^{commit}"])
    }
}

private actor CallLog {
    private(set) var all: [[String]] = []
    func add(_ args: [String]) { all.append(args) }
}
