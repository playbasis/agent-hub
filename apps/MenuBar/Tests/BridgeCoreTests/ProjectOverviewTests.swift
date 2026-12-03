import XCTest
import Darwin
@testable import BridgeCore

final class ProjectOverviewTests: XCTestCase {
    private let zone = TimeZone(identifier: "Asia/Bangkok")!
    private var now: Date { ProjectProfile.date("2026-11-28T15:00:00+07:00", in: zone)! }

    func testEditorialCohortsKeepDistinctDenominatorsAndEvidenceAge() throws {
        var p = profile()
        p.editorial = [
            .init(title: "intake", environment: "production", observedAt: "2026-11-24",
                  measures: [.init(label: "candidates", count: 22, denominator: 39, note: nil)],
                  humanBoundary: "Editor approves", nextProof: "Partner ACK", source: .init(path: "/docs/intake")),
            .init(title: "review", environment: "local", observedAt: "2026-11-23",
                  measures: [.init(label: "held", count: 14, denominator: 31, note: nil),
                             .init(label: "ACK", count: nil, denominator: nil, note: "unknown")],
                  humanBoundary: nil, nextProof: nil, source: .init(path: "/docs/review"))
        ]
        try p.validate()
        let o = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .missing })
        XCTAssertEqual(o.editorial.count, 2)
        XCTAssertEqual(o.editorial[0].cohort.measures[0].denominator, 39)
        XCTAssertEqual(o.editorial[1].cohort.measures[0].denominator, 31)
        XCTAssertNil(o.editorial[1].cohort.measures[1].count)
        XCTAssertEqual(o.editorial[0].evidence.state, .missing)
        XCTAssertEqual(o.editorial[0].evidence.age, "observed 4 days ago")
        p.editorial?[0].measures[0].denominator = 21
        XCTAssertThrowsError(try p.validate())
    }

    func testOlderProfileDecodesWithoutEditorial() throws {
        let data = try JSONEncoder().encode(profile())
        XCTAssertNil(try JSONDecoder().decode(ProjectProfile.self, from: data).editorial)
        XCTAssertNil(try JSONDecoder().decode(ProjectProfile.self, from: data).memoryDecisions)
        XCTAssertNil(try JSONDecoder().decode(ProjectProfile.self, from: data).memoryProjectID)
        XCTAssertNil(try JSONDecoder().decode(ProjectProfile.self, from: data).memoryRegisterPath)
        XCTAssertNil(try JSONDecoder().decode(ProjectProfile.self, from: data).practiceSweepReadback)
        XCTAssertNil(try JSONDecoder().decode(ProjectProfile.self, from: data).searchBrowserHandoff)
        XCTAssertNil(try JSONDecoder().decode(ProjectProfile.self, from: data).searchAPISmoke)
    }

    func testSearchSourceConfigurationDecodesAndRejectsBadDigest() throws {
        let json = #"{"schema":"project-profile/1","project":"/synthetic","name":"Synthetic","production":[],"searchBrowserHandoff":{"path":"/synthetic/handoff.json","sourceDigest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","scopeProject":"synthetic","scopeEnvironment":"local"}}"#
        var p = try JSONDecoder().decode(ProjectProfile.self, from: Data(json.utf8))
        try p.validate()
        XCTAssertEqual(try JSONDecoder().decode(ProjectProfile.self, from: JSONEncoder().encode(p)).searchBrowserHandoff, p.searchBrowserHandoff)
        p.searchBrowserHandoff?.sourceDigest = "invalid"
        XCTAssertThrowsError(try p.validate())
    }

    func testPracticeReadbackConfigurationIsOptionalAndDigestValidated() throws {
        let json = #"{"schema":"project-profile/1","project":"/synthetic","name":"Synthetic","production":[],"practiceSweepReadback":{"path":"/synthetic/readback.json","sourceDigest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}"#
        var p = try JSONDecoder().decode(ProjectProfile.self, from: Data(json.utf8))
        try p.validate()
        XCTAssertEqual(try JSONDecoder().decode(ProjectProfile.self, from: JSONEncoder().encode(p)).practiceSweepReadback, p.practiceSweepReadback)
        p.practiceSweepReadback?.sourceDigest = "invalid"
        XCTAssertThrowsError(try p.validate())
    }

    func testMemoryDecisionConfigurationDecodesWithoutChangingOldProfiles() throws {
        let json = #"{"schema":"project-profile/1","project":"/synthetic","name":"Synthetic","production":[],"memoryDecisions":[{"kind":"searchDemo","title":"Review","outcome":"Review planned","owner":"Owner","environment":"local","observedAt":"2026-11-28","nextProof":"Check outcome","source":{"path":"/tmp/receipt"},"sourceDigest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]}"#
        let p = try JSONDecoder().decode(ProjectProfile.self, from: Data(json.utf8))
        try p.validate()
        XCTAssertEqual(p.memoryDecisions?.first?.environment, "local")
        XCTAssertEqual(p.memoryDecisions?.first?.observedAt, "2026-11-28")
        XCTAssertEqual(try JSONDecoder().decode(ProjectProfile.self, from: JSONEncoder().encode(p)).memoryDecisions, p.memoryDecisions)
    }

    func testCostSnapshotPreservesBasisScopeAndSourceEvidenceWithoutAddingCosts() throws {
        var p = profile()
        p.costContext = [
            .init(title: "Historical API estimate", scope: "A selected campaign", period: "Nov 21–24",
                  amount: "881.35", currency: "USD", basis: .apiEquivalentEstimate,
                  caveat: "Not a bill", observedAt: "2026-11-24", source: .init(path: "/docs/estimate")),
            .init(title: "Seat allocation", scope: "The same campaign", period: "Nov 21–24",
                  amount: "706.62", currency: "THB", basis: .allocatedEstimate,
                  caveat: "Do not add to API estimate", observedAt: "2026-11-24", source: .init(path: "/docs/seat"))
        ]
        let later = ProjectProfile.date("2026-11-27", in: zone)!
        let overview = ProjectOverview.build(profile: p, readings: [], now: now) { path in
            path == "/docs/seat" ? .missing : .present(modified: later)
        }
        let snapshot = OverviewSnapshot.capture(overview, period: .weekly)
        let costs = snapshot.items.filter { $0.category == "Cost context" }
        XCTAssertEqual(costs.count, 2)
        let api = try XCTUnwrap(costs.first { $0.title == "Historical API estimate" })
        XCTAssertTrue(api.description.contains("Estimated API equivalent · USD 881.35"))
        XCTAssertTrue(api.description.contains("Not a bill"))
        XCTAssertEqual(api.source, "/docs/estimate")
        XCTAssertEqual(api.sourceState, "changed since observation")
        let seat = try XCTUnwrap(costs.first { $0.title == "Seat allocation" })
        XCTAssertTrue(seat.description.contains("Estimated allocation · THB 706.62"))
        XCTAssertEqual(seat.sourceState, "missing")
        XCTAssertTrue(snapshot.markdown.contains("Do not add to API estimate"))
        XCTAssertFalse(snapshot.markdown.contains("1587.31"))
    }

    private func profile(worktrees: [ProjectProfile.Worktree] = [], milestones: [ProjectProfile.Milestone] = [],
                         facts: [ProjectProfile.Fact] = []) -> ProjectProfile {
        ProjectProfile(schema: ProjectProfile.schemaName, project: "/w/acme-web", name: "Acme Web", timeZone: "Asia/Bangkok", migrations: "db/migrations",
                       production: [
                        .init(service: "Reviewer", revision: "aaaa1111", environment: "production", observedAt: "2026-11-21", summary: "Reviewer aaaa1111 serving",
                              migration: "0099", basis: .deployReceipt, source: .init(path: "/docs/retro.md", line: 3)),
                        .init(service: "Partner API", revision: "bbbb2222", environment: "production", observedAt: "2026-11-21", summary: "API 1.1.0",
                              migration: "0099", basis: .deployReceipt, source: .init(path: "/docs/retro.md")),
                       ],
                       facts: facts, worktrees: worktrees, milestones: milestones, risks: [])
    }

    func testANewerWorktreeNeverChangesWhatIsInProduction() {
        let p = profile(worktrees: [.init(name: "Search", path: "/w/search", workstream: "Search")])
        let quiet = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .present(modified: nil) })
        let busy = ProjectOverview.build(profile: p, readings: [WorktreeReading(path: "/w/search", head: "cccc3333", branch: "search", uncommitted: 12,
                                                                                  contains: ["aaaa1111": true, "bbbb2222": true], latestMigration: "0105", readAt: now)],
                                         now: now, fileState: { _ in .present(modified: nil) })
        XCTAssertEqual(quiet.production, busy.production)
        XCTAssertEqual(busy.production.map(\.release.revision), ["aaaa1111", "bbbb2222"])
        XCTAssertEqual(busy.development.first?.relation, .includesProduction)
        XCTAssertNil(busy.development.first?.migrationGap, "Ahead of production is not a gap")
    }

    func testEvidenceShowsWhenItWasObservedNotWhenItWasRead() {
        let p = profile()
        let later = now.addingTimeInterval(86_400 * 2)
        let first = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .present(modified: nil) })
        let second = ProjectOverview.build(profile: p, readings: [], now: later, fileState: { _ in .present(modified: nil) })
        XCTAssertEqual(first.production[0].evidence.age, "observed 7 days ago")
        XCTAssertEqual(second.production[0].evidence.age, "observed 9 days ago", "Refreshing ages the evidence; it never makes it fresh")
        XCTAssertEqual(first.production[0].evidence.observed, second.production[0].evidence.observed)
    }

    func testAMissingOrLaterEditedSourceStaysVisible() {
        let p = profile()
        let missing = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .missing })
        XCTAssertEqual(missing.production.count, 2, "A missing source doesn't hide the claim")
        XCTAssertEqual(missing.production[0].evidence.state, .missing)
        let edited = ProjectOverview.build(profile: p, readings: [], now: now,
                                           fileState: { _ in .present(modified: ProjectProfile.date("2026-11-25", in: self.zone)) })
        XCTAssertTrue(edited.production[0].evidence.changedSinceObserved)
        let sameDay = ProjectOverview.build(profile: p, readings: [], now: now,
                                            fileState: { _ in .present(modified: ProjectProfile.date("2026-11-21T18:00:00+07:00", in: self.zone)) })
        XCTAssertFalse(sameDay.production[0].evidence.changedSinceObserved, "A day-precision observation covers that day")
        var timed = p; timed.production[0].observedAt = "2026-11-21T22:13:58+07:00"
        let written = ProjectOverview.build(profile: timed, readings: [], now: now,
                                            fileState: { _ in .present(modified: ProjectProfile.date("2026-11-21T22:14:30+07:00", in: self.zone)) })
        XCTAssertFalse(written.production[0].evidence.changedSinceObserved, "A receipt written just after the moment it records isn't an edit")
        let rewritten = ProjectOverview.build(profile: timed, readings: [], now: now,
                                              fileState: { _ in .present(modified: ProjectProfile.date("2026-11-22T09:00:00+07:00", in: self.zone)) })
        XCTAssertTrue(rewritten.production[0].evidence.changedSinceObserved)
    }

    func testWorktreesSayWhatTheyLackAndWhereMigrationsEnd() {
        let p = profile(worktrees: [.init(name: "Main", path: "/w/main", workstream: nil), .init(name: "Practice sweep", path: "/w/practice-sweep", workstream: "Editorial"),
                                    .init(name: "Gone", path: "/w/gone", workstream: nil), .init(name: "Unread", path: "/w/unread", workstream: nil)])
        let readings = [
            WorktreeReading(path: "/w/main", head: "1111", branch: "main", uncommitted: 0, contains: ["aaaa1111": true, "bbbb2222": true], latestMigration: "0099", readAt: now),
            WorktreeReading(path: "/w/practice-sweep", head: "2222", branch: "practice-sweep", uncommitted: 4, contains: ["aaaa1111": false, "bbbb2222": true], latestMigration: "0098", readAt: now),
            WorktreeReading(path: "/w/gone", problem: "Folder not found", readAt: now),
        ]
        let overview = ProjectOverview.build(profile: p, readings: readings, now: now, fileState: { _ in .missing })
        XCTAssertEqual(overview.development.map(\.relation), [.includesProduction, .missing(["Reviewer"]), .unknown, .unknown])
        XCTAssertEqual(overview.development[1].migrationGap, "Ends at migration 0098; production has 0099")
        XCTAssertEqual(overview.development[1].summary, "practice-sweep · 2222 · 4 uncommitted")
        XCTAssertEqual(overview.development[2].summary, "Folder not found")
        XCTAssertEqual(overview.development[3].summary, "Not read yet")
        XCTAssertEqual(overview.productionMigration, "0099")
    }

    func testAnUnknownRevisionIsUnknownNotMissing() {
        let p = profile(worktrees: [.init(name: "Search", path: "/w/search", workstream: nil)])
        let reading = WorktreeReading(path: "/w/search", head: "3", branch: "s", uncommitted: 0, contains: ["aaaa1111": true], readAt: now)
        XCTAssertEqual(ProjectOverview.build(profile: p, readings: [reading], now: now, fileState: { _ in .missing }).development[0].relation, .unknown)
    }

    func testTheWatchlistCountsDaysInTheProjectZone() {
        let source = ProjectProfile.Source(path: "/docs/plan.md", line: 39)
        let p = profile(milestones: [
            .init(title: "Later", due: "2026-12-12", owner: nil, promises: "x", notPromised: nil, missingProof: nil, source: source),
            .init(title: "Search demonstration", due: "2026-12-01", owner: "Ops", promises: "Local demo", notPromised: "Not a production release",
                  missingProof: ["Phone-width run"], source: source),
            .init(title: "Past", due: "2026-11-27", owner: nil, promises: "y", notPromised: nil, missingProof: nil, source: source),
        ])
        let overview = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .missing })
        XCTAssertEqual(overview.watchlist.map(\.milestone.title), ["Past", "Search demonstration", "Later"])
        XCTAssertEqual(overview.watchlist.map(\.dueText), ["1 day overdue", "In 3 days", "In 14 days"])
        // 23:30 UTC on Nov 28 is already Nov 29 in Bangkok.
        let late = ProjectProfile.date("2026-11-28T23:30:00Z", in: zone)!
        XCTAssertEqual(ProjectOverview.build(profile: p, readings: [], now: late, fileState: { _ in .missing }).watchlist[1].dueText, "In 2 days")
    }

    func testValidationRefusesWhatWouldMislead() throws {
        var p = profile()
        XCTAssertNoThrow(try p.validate())
        p.schema = "project-profile/2"
        XCTAssertThrowsError(try p.validate()) { XCTAssertEqual($0 as? ProjectProfile.Problem, .schema("project-profile/2")) }
        p = profile(); p.production[0].source.path = "docs/retro.md"
        XCTAssertThrowsError(try p.validate()) { XCTAssertEqual($0 as? ProjectProfile.Problem, .relativePath("docs/retro.md")) }
        p = profile(); p.production[0].observedAt = "2026-02-30"
        XCTAssertThrowsError(try p.validate()) { XCTAssertEqual($0 as? ProjectProfile.Problem, .date("2026-02-30")) }
    }

    func testTheStoreListsEveryProfileItSkipped() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoder = JSONEncoder()
        try encoder.encode(profile()).write(to: directory.appendingPathComponent("a.json"))
        try encoder.encode(profile()).write(to: directory.appendingPathComponent("b.json"))
        try Data("{".utf8).write(to: directory.appendingPathComponent("c.json"))
        var bad = profile(); bad.project = "/w/other"; bad.production[0].observedAt = "soon"
        try encoder.encode(bad).write(to: directory.appendingPathComponent("d.json"))
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("link.json"),
                                                   withDestinationURL: directory.appendingPathComponent("a.json"))
        XCTAssertEqual(mkfifo(directory.appendingPathComponent("pipe.json").path, 0o600), 0)
        try Data(repeating: 0, count: 1_000_000).write(to: directory.appendingPathComponent("large.json"))
        let loaded = ProjectProfileStore.load(from: directory)
        XCTAssertEqual(Array(loaded.profiles.keys), [ProjectProfileStore.canonical("/w/acme-web")])
        XCTAssertEqual(loaded.problems["b.json"], "Another profile already covers /w/acme-web")
        XCTAssertEqual(loaded.problems["c.json"], "Couldn't read it as project-profile/1 JSON")
        XCTAssertEqual(loaded.problems["d.json"], ProjectProfile.Problem.date("soon").errorDescription)
        for file in ["link.json", "pipe.json", "large.json"] {
            XCTAssertEqual(loaded.problems[file], "Not a readable, owned regular profile under 1 MB")
        }
    }

    func testTheReaderTreatsGitExitCodesHonestlyAndReadsMigrationsFromDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("db/migrations"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["0097_a.sql", "0098_b.sql", "README.md", "0010_old.sql"] { try Data().write(to: root.appendingPathComponent("db/migrations/\(name)")) }
        let reader = WorktreeReader { _, args in
            switch args.first {
            case "rev-parse": return (0, args.contains("--abbrev-ref") ? "practice-sweep\n" : "cafebabe00\n")
            case "status": XCTFail("Overview must not ask Git to run worktree filters"); return nil
            case "merge-base": return args[2] == "aaaa1111" ? (1, "") : (128, "fatal: Not a valid commit name")
            default: return nil
            }
        }
        let reading = await reader.read(profile(worktrees: [.init(name: "Practice sweep", path: root.path, workstream: nil)]), now: now)[0]
        XCTAssertEqual(reading.head, "cafebabe00")
        XCTAssertEqual(reading.branch, "practice-sweep")
        XCTAssertNil(reading.uncommitted)
        XCTAssertEqual(reading.contains, ["aaaa1111": false], "128 (unknown commit) is not a 'no'")
        XCTAssertEqual(reading.latestMigration, "0098")
        let missing = await reader.read(profile(worktrees: [.init(name: "Gone", path: "/nonexistent/\(UUID())", workstream: nil)]), now: now)[0]
        XCTAssertEqual(missing.problem, "Folder not found")
    }

    func testTheTextKeepsBasisAgeAndSourceOnEveryLine() {
        let p = profile(worktrees: [.init(name: "Practice sweep", path: "/w/practice-sweep", workstream: "Editorial")],
                        facts: [.init(title: "Partner import", detail: "A GET is not an import", status: .unconfirmed, basis: .partnerAcknowledgement,
                                      environment: "production", observedAt: "2026-11-24", source: .init(path: "/docs/hosted.json"))])
        let reading = WorktreeReading(path: "/w/practice-sweep", head: "cafebabe99", branch: "practice-sweep", uncommitted: 3, contains: ["aaaa1111": false, "bbbb2222": false],
                                      latestMigration: "0098", readAt: now)
        let text = ProjectOverview.build(profile: p, readings: [reading], now: now, fileState: { $0 == "/docs/hosted.json" ? .missing : .present(modified: nil) }).text
        XCTAssertTrue(text.contains("## In production (last recorded deployments and checks; not a live health check)"),
                      "Copied text must not read as a present-tense health claim")
        XCTAssertTrue(text.contains("Deploy receipt · observed 7 days ago · retro.md:3"))
        XCTAssertTrue(text.contains("UNCONFIRMED: Partner import (production)"))
        XCTAssertTrue(text.contains("Partner acknowledgement · observed 4 days ago · hosted.json · SOURCE MISSING"))
        XCTAssertTrue(text.contains("Practice sweep — Editorial: practice-sweep · cafebabe · 3 uncommitted; not built on the production commit for Reviewer, Partner API"))
        XCTAssertTrue(text.contains("⚠︎ Ends at migration 0098; production has 0099"))
    }

    func testChangesAreWhatWasObservedInTheWindowAndWeeksStartMonday() {
        var p = profile(facts: [.init(title: "Feeds verified", detail: nil, status: .verified, basis: .feedReadback, environment: nil, observedAt: "2026-11-24", source: .init(path: "/d/a.json")),
                                .init(title: "Old check", detail: nil, status: .held, basis: .localCheck, environment: nil, observedAt: "2026-11-10", source: .init(path: "/d/b.md"))])
        p.events = [.init(date: "2026-11-21", title: "Release B released", kind: .release, detail: nil, source: nil),
                    .init(date: "2026-11-06", title: "Safe backout", kind: .backout, detail: nil, source: .init(path: "/d/gp.html")),
                    .init(date: "2026-12-05", title: "Future", kind: .milestone, detail: nil, source: nil)]
        p.stages = [.init(name: "Editorial decision", state: .humanOwned, environment: "production", demonstrated: nil, observedAt: nil,
                          humanBoundary: "Jen decides", nextProof: nil, source: nil)]
        let overview = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .present(modified: nil) })
        XCTAssertEqual(overview.timeline.map(\.event.title), ["Safe backout", "Release B released", "Future"])
        XCTAssertEqual(overview.stages.first?.stage.state.label, "Human-owned by design")
        // Saturday Nov 28 in Bangkok: the week began Monday Nov 23.
        let week = overview.windowStart(.thisWeek, lastBrief: nil)!
        XCTAssertEqual(week, ProjectProfile.date("2026-11-23", in: zone))
        XCTAssertEqual(overview.changes(since: week).map(\.title), ["Feeds verified"], "Releases on Nov 21 and the future milestone are outside this week")
        let sinceBrief = overview.changes(since: ProjectProfile.date("2026-11-20", in: zone)!)
        XCTAssertEqual(Set(sinceBrief.map(\.title)), ["Feeds verified", "Reviewer at aaaa1111", "Partner API at bbbb2222", "Release B released"])
        XCTAssertEqual(sinceBrief.first?.title, "Feeds verified", "Newest first")
        XCTAssertNil(overview.windowStart(.sinceLastBrief, lastBrief: nil), "No saved brief: the view says so rather than guessing")
        XCTAssertEqual(overview.windowStart(.today, lastBrief: nil), ProjectProfile.date("2026-11-28", in: zone))
    }

    func testShowcaseDecodesAndRejectsRelativePathsAndOversizedLists() throws {
        var p = profile()
        p.showcase = .init(tagline: "A road racer", cover: .init(path: "/w/poster.jpg", caption: "Trailer", opens: "/w/trailer.mp4"),
                           gallery: [.init(path: "/w/a.png")], highlights: [.init(value: "4", label: "cars", source: .init(path: "/w/README.md", line: 3))])
        XCTAssertNoThrow(try p.validate())
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(ProjectProfile.self, from: data).showcase, p.showcase)
        var relative = p; relative.showcase?.cover?.opens = "trailer.mp4"
        XCTAssertThrowsError(try relative.validate()) { XCTAssertEqual($0 as? ProjectProfile.Problem, .relativePath("trailer.mp4")) }
        var crowded = p; crowded.showcase?.gallery = Array(repeating: .init(path: "/w/a.png"), count: 7)
        XCTAssertThrowsError(try crowded.validate()) { XCTAssertEqual($0 as? ProjectProfile.Problem, .showcase) }
        var blank = p; blank.showcase?.highlights = [.init(value: " ", label: "cars")]
        XCTAssertThrowsError(try blank.validate()) { XCTAssertEqual($0 as? ProjectProfile.Problem, .showcase) }
        XCTAssertNil(profile().showcase, "Profiles without a showcase are unchanged")
    }

    func testWhatChangedListsARecordedDeploymentOnceWhenAReleaseEventNamesItsRevision() {
        var p = profile()
        p.events = [.init(date: "2026-11-21", title: "Reviewer hotfix shipped (aaaa1111)", kind: .release, detail: nil, source: nil),
                    .init(date: "2026-11-21", title: "Rollback rehearsed for aaaa1111", kind: .verification, detail: nil, source: nil),
                    .init(date: "2026-11-21", title: "Release B released", kind: .release, detail: nil, source: nil)]
        let overview = ProjectOverview.build(profile: p, readings: [], now: now, fileState: { _ in .present(modified: nil) })
        let titles = overview.changes(since: ProjectProfile.date("2026-11-20", in: zone)!).map(\.title)
        XCTAssertFalse(titles.contains("Reviewer hotfix shipped (aaaa1111)"), "The deployment row already reports this release")
        XCTAssertTrue(titles.contains("Reviewer at aaaa1111"))
        XCTAssertTrue(titles.contains("Rollback rehearsed for aaaa1111"), "Only release events are folded into the deployment row")
        XCTAssertTrue(titles.contains("Release B released"), "A release event that names no listed revision stays")
        XCTAssertEqual(overview.timeline.count, 3, "How we got here keeps every event")
    }

    func testTodayListsMilestonesDueSoonAcrossProjects() {
        let source = ProjectProfile.Source(path: "/d/plan.md")
        var a = profile(milestones: [.init(title: "Demo", due: "2026-12-01", owner: nil, promises: "x", notPromised: nil, missingProof: nil, source: source),
                                     .init(title: "Far", due: "2027-02-01", owner: nil, promises: "x", notPromised: nil, missingProof: nil, source: source)])
        a.name = "Acme Web"
        var b = profile(milestones: [.init(title: "Rubric", due: "2026-11-30", owner: nil, promises: "y", notPromised: nil, missingProof: nil, source: source)])
        b.project = "/w/acme-db"; b.name = "Acme DB"
        let list = UpcomingMilestone.list(["/w/acme-web": a, "/w/acme-db": b], now: now)
        XCTAssertEqual(list.map(\.milestone.title), ["Rubric", "Demo"], "Soonest first; beyond two weeks is left out")
        XCTAssertEqual(list.map(\.dueText), ["In 2 days", "In 3 days"])
        XCTAssertEqual(list.first?.project, "/w/acme-db")
    }
}
