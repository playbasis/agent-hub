import XCTest
@testable import BridgeCore

final class ProjectWorkstreamAccountingTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private func session(_ id: String, path: String?, provider: AgentName = .codex, total: Int = 10) -> ActivitySession {
        let turn = ActivityTurn(id: "turn-\(id)", startedAt: time.addingTimeInterval(-20), completedAt: time.addingTimeInterval(-10),
                                status: "completed", usage: TokenUsage(input: total, total: total, provenance: .providerReported))
        return ActivitySession(id: id, provider: provider, nativeID: id, title: id, projectPath: path,
                               createdAt: time.addingTimeInterval(-40), updatedAt: time, observedAt: time,
                               turns: [turn], historyComplete: true, source: "fixture")
    }
    private func profile() -> ProjectProfile {
        ProjectProfile(schema: "project-profile/1", project: "/example/root", name: "Example", production: [],
            worktrees: [.init(name: "Main", path: "/example/root", workstream: "Integration"),
                        .init(name: "Search", path: "/example/next", workstream: "Search"),
                        .init(name: "Practice sweep", path: "/example/practice-sweep", workstream: "Editorial")])
    }
    private func canonical(_ path: String?) -> String? {
        guard let path else { return nil }
        return path == "/example/unmapped" ? "/example/root" : path
    }
    func testExplicitPathsProjectCanonicalReceiptsAndExcludeConflicts() throws {
        let a = session("codex:a", path: "/example/root", total: 10)
        let b = session("claude:b", path: "/example/next/subdir", provider: .claude, total: 20)
        let u = session("codex:u", path: "/example/unmapped")
        let x = session("codex:x", path: "/example/practice-sweep")
        let y = session("codex:x", path: "/example/next")
        let foreign = session("codex:foreign", path: "/example/elsewhere")
        let overview = ActivityOverview(generatedAt: time, sessions: [a, a, b, u, x, y, foreign])
        let got = ProjectWorkstreamAccounting.build(profile: profile(), overview: overview,
                                                     from: time.addingTimeInterval(-60), to: time.addingTimeInterval(1),
                                                     canonical: canonical)
        let rows = Dictionary(uniqueKeysWithValues: got.rows.map { ($0.name, $0) })
        XCTAssertEqual(rows["Integration"]?.sessionIDs, ["codex:a"])
        XCTAssertEqual(rows["Search"]?.sessionIDs, ["claude:b"])
        XCTAssertEqual(rows["Integration"]?.report.totals.tokensKnown, 10)
        XCTAssertEqual(rows["Search"]?.report.totals.tokensKnown, 20)
        XCTAssertEqual(got.unassignedSessionIDs, ["codex:u"])
        XCTAssertEqual(got.ambiguousSessionIDs, ["codex:x"])
        XCTAssertFalse(got.rows.contains { $0.sessionIDs.contains("codex:foreign") })
    }
    func testConflictingFoldersAndLongestNestedPathNeverDoubleCount() {
        var p = profile()
        p.worktrees?.append(.init(name: "Nested", path: "/example/root/nested", workstream: "Search"))
        let nested = session("codex:n", path: "/example/root/nested")
        let conflict = session("codex:n", path: "/unrelated")
        let r = ProjectWorkstreamAccounting.build(profile: p, overview: ActivityOverview(generatedAt: time, sessions: [nested]),
                                                   from: nil, to: time.addingTimeInterval(1), canonical: canonical)
        XCTAssertEqual(r.rows.first { $0.name == "Search" }?.sessionIDs, ["codex:n"])
        let r2 = ProjectWorkstreamAccounting.build(profile: p, overview: ActivityOverview(generatedAt: time, sessions: [nested, conflict]),
                                                    from: nil, to: time.addingTimeInterval(1), canonical: canonical)
        XCTAssertEqual(r2.ambiguousSessionIDs, ["codex:n"])
        XCTAssertTrue(r2.rows.allSatisfy { $0.sessionIDs.isEmpty })
        let unmapped = session("codex:n", path: "/example/unmapped")
        let r3 = ProjectWorkstreamAccounting.build(profile: p, overview: ActivityOverview(generatedAt: time, sessions: [nested, unmapped]),
                                                    from: nil, to: time.addingTimeInterval(1), canonical: canonical)
        XCTAssertEqual(r3.ambiguousSessionIDs, ["codex:n"])
        XCTAssertTrue(r3.rows.allSatisfy { $0.sessionIDs.isEmpty })
    }

    func testHistoryOnlyAliasDoesNotBecomeACurrentWorktreeOrGuessByName() throws {
        var p = profile()
        p.historyAliases = [.init(path: "/example/missing-checkout", workstream: "Historical",
                                  note: "Operator-confirmed historical folder")]
        try p.validate()
        let historical = session("codex:historical", path: "/example/missing-checkout")
        let lookalike = session("codex:lookalike", path: "/example/missing-checkout-2")
        let overview = ActivityOverview(generatedAt: time, sessions: [historical, lookalike])
        let result = ProjectWorkstreamAccounting.build(profile: p, overview: overview,
                                                        from: nil, to: time.addingTimeInterval(1), canonical: canonical)
        XCTAssertEqual(result.rows.first { $0.name == "Historical" }?.sessionIDs, ["codex:historical"])
        XCTAssertFalse(result.rows.contains { $0.sessionIDs.contains("codex:lookalike") })
        let page = ProjectOverview.build(profile: p, readings: [], now: time, fileState: { _ in .missing })
        XCTAssertEqual(page.development.count, 3, "A history alias is not an extant worktree or a migration scan")
        let encoded = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(ProjectProfile.self, from: encoded).historyAliases, p.historyAliases)
    }

    func testDrilldownUsesOnlyParticipatingSessionIDsFromFrozenReport() throws {
        let included = session("codex:included", path: "/example/root")
        var outside = session("codex:outside", path: "/example/root")
        outside.goal = nil
        outside.turns[0].startedAt = time.addingTimeInterval(-3_000)
        outside.turns[0].completedAt = time.addingTimeInterval(-2_990)
        let overview = ActivityOverview(generatedAt: time, sessions: [included, outside])
        let result = ProjectWorkstreamAccounting.build(profile: profile(), overview: overview,
                                                       from: time.addingTimeInterval(-60), to: time.addingTimeInterval(1), canonical: canonical)
        let row = try XCTUnwrap(result.rows.first { $0.name == "Integration" })
        XCTAssertEqual(row.sessionIDs, ["codex:included", "codex:outside"], "Assigned is broader than the window")
        XCTAssertEqual(row.report.totals.sessions, 1)
        XCTAssertEqual(ProjectWorkstreamAccounting.participatingSessions(row: row, in: [outside, included, included]).map(\.id),
                       ["codex:included"], "The visible list is the counted window, deduplicated by ID")
        XCTAssertTrue(ProjectWorkstreamAccounting.participatingSessions(row: row, in: [outside]).isEmpty,
                      "A missing counted session is never substituted")
    }

    func testDrilldownUsesAccountingObservationOrderingAtWirePrecision() throws {
        var older = session("codex:duplicate", path: "/example/root", total: 10)
        older.title = "older update"
        older.observedAt = time.addingTimeInterval(0.0002)
        older.updatedAt = time.addingTimeInterval(-2)
        var newer = session("codex:duplicate", path: "/example/root", total: 20)
        newer.title = "newer update"
        newer.observedAt = time.addingTimeInterval(0.0001)
        newer.updatedAt = time.addingTimeInterval(-1)
        XCTAssertEqual(ActivityAccountingPrecision.date(older.observedAt), ActivityAccountingPrecision.date(newer.observedAt))
        for observations in [[older, newer], [newer, older]] {
            let overview = ActivityOverview(generatedAt: time, sessions: observations)
            let result = ProjectWorkstreamAccounting.build(profile: profile(), overview: overview,
                from: nil, to: time.addingTimeInterval(1), canonical: canonical)
            let row = try XCTUnwrap(result.rows.first { $0.name == "Integration" })
            XCTAssertEqual(row.report.totals.tokensKnown, 20)
            XCTAssertEqual(ProjectWorkstreamAccounting.participatingSessions(row: row, in: observations).first?.title,
                           "newer update")
        }
    }

    func testFrozenAccountingMatchesOnlyExactScopeAndPreservesRecordedMetrics() throws {
        var p = profile()
        p.historyAliases = [.init(path: "/example/removed", workstream: "Search")]
        let main = session("codex:a", path: "/example/root", total: 10)
        let historical = session("claude:b", path: "/example/removed", provider: .claude, total: 20)
        let source = ActivityOverview(generatedAt: time, sessions: [main, historical])
        let from = time.addingTimeInterval(-60), to = time.addingTimeInterval(1)
        let result = ProjectWorkstreamAccounting.build(profile: p, overview: source, from: from, to: to, canonical: canonical)
        let frozen = ProjectWorkstreamSnapshot.capture(profile: p, result: result, sourceRevision: 42)
        XCTAssertTrue(frozen.matches(profile: p, from: from, to: to, sourceSnapshotAt: time, sourceRevision: 42))
        XCTAssertFalse(frozen.matches(profile: p, from: nil, to: to, sourceSnapshotAt: time, sourceRevision: 42))
        XCTAssertFalse(frozen.matches(profile: p, from: from, to: to, sourceSnapshotAt: time, sourceRevision: 43))
        XCTAssertFalse(frozen.matches(profile: p, from: from, to: to, sourceSnapshotAt: time.addingTimeInterval(1), sourceRevision: 42))
        var other = p
        other.historyAliases = []
        XCTAssertFalse(frozen.matches(profile: other, from: from, to: to, sourceSnapshotAt: time, sourceRevision: 42))
        let restored = try JSONDecoder().decode(ProjectWorkstreamSnapshot.self, from: JSONEncoder().encode(frozen))
        XCTAssertEqual(restored, frozen)
        XCTAssertTrue(restored.hasSameScope(as: frozen))
        let legacy = ProjectWorkstreamSnapshot(schema: frozen.schema, project: frozen.project,
            periodStart: frozen.periodStart, periodEnd: frozen.periodEnd,
            sourceSnapshotAt: frozen.sourceSnapshotAt, sourceRevision: frozen.sourceRevision,
            mappings: [.init(kind: "session-alias", path: "codex:old", workstream: "Search",
                             source: "/fixture/old", sourceDigest: String(repeating: "a", count: 64))],
            rows: frozen.rows, unassignedAcrossHistory: 0, ambiguousAcrossHistory: 0)
        XCTAssertTrue(legacy.includesLegacySessionAllocation)
        XCTAssertFalse(legacy.hasSameScope(as: frozen))
        XCTAssertFalse(legacy.hasSameScope(as: legacy), "Legacy whole-thread allocations cannot become comparable by matching each other")
        XCTAssertEqual(restored.rows.first { $0.name == "Integration" }?.tokens, 10)
        XCTAssertEqual(restored.rows.first { $0.name == "Search" }?.tokens, 20)
        XCTAssertTrue(restored.mappings.contains { $0.kind == "history-alias" && $0.path == "/example/removed" })
        XCTAssertTrue(restored.markdownLines.contains { $0.contains("cost is unavailable") })
        let changedWindow = ProjectWorkstreamAccounting.build(profile: p, overview: source, from: nil, to: to, canonical: canonical)
        let otherScope = ProjectWorkstreamSnapshot.capture(profile: p, result: changedWindow, sourceRevision: 42)
        XCTAssertFalse(restored.hasSameScope(as: otherScope), "different windows must not be compared as equivalent")
        let overview = OverviewSnapshot(cutoff: to, timeZone: "Asia/Bangkok", items: [], period: .daily, workstreams: frozen)
        let journal = BriefJournal(url: nil)
        try journal.save(project: p.project, name: p.name, markdown: overview.markdown, at: to, overviewSnapshot: overview)
        XCTAssertEqual(journal.entries(project: p.project, canonical: { $0 }).first?.overviewSnapshot?.workstreams, frozen)
    }

    func testConflictingExplicitHistoryAliasIsAmbiguousAndInvalidNamesAreRejected() throws {
        var p = profile()
        p.historyAliases = [.init(path: "/example/next", workstream: "Different")]
        let overview = ActivityOverview(generatedAt: time, sessions: [session("codex:n", path: "/example/next")])
        let result = ProjectWorkstreamAccounting.build(profile: p, overview: overview, from: nil, to: time.addingTimeInterval(1), canonical: canonical)
        XCTAssertEqual(result.ambiguousSessionIDs, ["codex:n"])
        XCTAssertTrue(result.rows.allSatisfy { $0.sessionIDs.isEmpty })
        p.historyAliases = [.init(path: "relative", workstream: "Historical")]
        XCTAssertThrowsError(try p.validate())
        p.historyAliases = [.init(path: "/example/missing", workstream: "  ")]
        XCTAssertThrowsError(try p.validate())
    }

    func testExactSessionBindingsNeedSourceAndNeverSweepTheSharedFolder() throws {
        var p = profile()
        p.sessionAliases = [
            .init(sessionID: "codex:proof", workstream: "Release", source: .init(path: "/source/receipt"), sourceDigest: String(repeating: "a", count: 64)),
            .init(sessionID: "codex:not-seen", workstream: "Release", source: .init(path: "/source/receipt"), sourceDigest: String(repeating: "a", count: 64)),
            .init(sessionID: "codex:missing-source", workstream: "Release", source: .init(path: "/source/missing"), sourceDigest: String(repeating: "a", count: 64))
        ]
        try p.validate()
        let proven = session("codex:proof", path: "/example/shared")
        let unrelated = session("codex:unrelated", path: "/example/shared")
        let missingSource = session("codex:missing-source", path: "/example/shared")
        let overview = ActivityOverview(generatedAt: time, sessions: [proven, unrelated, missingSource])
        let result = ProjectWorkstreamAccounting.build(profile: p, overview: overview, from: nil,
            to: time.addingTimeInterval(1), canonical: canonical,
            aliasEvidence: { $0.source.path != "/source/missing" ? .matched : .unavailable })
        XCTAssertNil(result.rows.first { $0.name == "Release" }, "A related thread does not allocate all its turns to that workstream")
        XCTAssertTrue(result.relatedLinks.contains { $0.alias.sessionID == "codex:proof" && $0.evidence == .matched && $0.sessionAvailable })
        XCTAssertFalse(result.rows.contains { $0.sessionIDs.contains("codex:unrelated") })
        XCTAssertEqual(result.unavailableAliasSessionIDs, ["codex:missing-source"])
        XCTAssertEqual(result.missingAliasSessionIDs, ["codex:not-seen"])
        let frozen = ProjectWorkstreamSnapshot.capture(profile: p, result: result, sourceRevision: 1)
        XCTAssertFalse(frozen.mappings.contains { $0.kind == "session-alias" }, "Related-only links cannot be frozen as valid accounting evidence")
        XCTAssertNil(frozen.unavailableAliasesAcrossHistory)
        XCTAssertNil(frozen.missingAliasesAcrossHistory)
    }

    func testSessionBindingDisagreesWithWorktreeOrProviderAndNeverGuessesChildren() {
        var p = profile()
        p.sessionAliases = [
            .init(sessionID: "codex:conflict", workstream: "Release", source: .init(path: "/source/receipt"), sourceDigest: String(repeating: "a", count: 64)),
            .init(sessionID: "codex:provider", workstream: "Release", source: .init(path: "/source/receipt"), sourceDigest: String(repeating: "a", count: 64)),
            .init(sessionID: "codex:parent", workstream: "Release", source: .init(path: "/source/receipt"), sourceDigest: String(repeating: "a", count: 64))
        ]
        let conflict = session("codex:conflict", path: "/example/next")
        let provider = session("codex:provider", path: "/example/shared", provider: .claude)
        let parent = session("codex:parent", path: "/example/shared")
        var child = session("codex:child", path: "/example/shared")
        child.parentSessionID = parent.id
        let result = ProjectWorkstreamAccounting.build(profile: p,
            overview: ActivityOverview(generatedAt: time, sessions: [conflict, provider, parent, child]),
            from: nil, to: time.addingTimeInterval(1), canonical: canonical, aliasEvidence: { _ in .matched })
        XCTAssertTrue(result.ambiguousSessionIDs.isEmpty)
        XCTAssertEqual(result.rows.first { $0.name == "Search" }?.sessionIDs, ["codex:conflict"], "Folder attribution remains independent of related-only labels")
        XCTAssertNil(result.rows.first { $0.name == "Release" })
        XCTAssertTrue(result.relatedLinks.contains { $0.alias.sessionID == "codex:provider" && !$0.providerMatches })
        XCTAssertTrue(result.relatedLinks.contains { $0.alias.sessionID == "codex:parent" && $0.providerMatches })
        XCTAssertFalse(result.rows.contains { $0.sessionIDs.contains("codex:child") })
    }

    func testSessionEvidenceRequiresExactBytesAndRejectsMissingOrLinkedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("proof.json")
        let data = Data("codex:proof trusted".utf8)
        try data.write(to: path)
        let alias = ProjectProfile.SessionAlias(sessionID: "codex:proof", workstream: "Release",
            source: .init(path: path.path), sourceDigest: TraceCrypto.digest(data))
        XCTAssertEqual(ProjectWorkstreamAccounting.aliasEvidence(alias), .matched)
        try Data("changed".utf8).write(to: path)
        XCTAssertEqual(ProjectWorkstreamAccounting.aliasEvidence(alias), .changed)
        let wrongBytes = Data("codex:someone-else".utf8)
        try wrongBytes.write(to: path)
        var wrongIdentity = alias
        wrongIdentity.sourceDigest = TraceCrypto.digest(wrongBytes)
        XCTAssertEqual(ProjectWorkstreamAccounting.aliasEvidence(wrongIdentity), .unverified)
        let link = dir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        var linked = alias
        linked.source = .init(path: link.path)
        XCTAssertEqual(ProjectWorkstreamAccounting.aliasEvidence(linked), .unavailable)
        linked.source = .init(path: dir.appendingPathComponent("missing").path)
        XCTAssertEqual(ProjectWorkstreamAccounting.aliasEvidence(linked), .unavailable)
    }

    func testSessionEvidenceMatchesSentencePeriodButRejectsIdentifierContinuations() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("receipt.json")
        let native = "12345678-1234-4123-8123-123456789abc"
        let cases: [(String, ProjectWorkstreamAccounting.AliasEvidence)] = [
            (#"{"thread":"\#(native)"}"#, .matched),
            ("The owner is \(native). Next step follows.", .matched),
            ("The owner is \(native).", .matched),
            ("The owner is \(native).suffix", .unverified),
            ("The owner is \(native)-suffix", .unverified),
            ("The owner is prefix\(native).", .unverified),
            ("The owner is prefix.\(native).", .unverified)
        ]
        for (text, expected) in cases {
            let data = Data(text.utf8)
            try data.write(to: file)
            let alias = ProjectProfile.SessionAlias(sessionID: "codex:" + native, workstream: "Related",
                source: .init(path: file.path), sourceDigest: TraceCrypto.digest(data))
            XCTAssertEqual(ProjectWorkstreamAccounting.aliasEvidence(alias), expected, text)
        }
    }

    func testRelatedLinkNeverPollutesFrozenAccountingWhenEvidenceChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("evidence.json")
        let data = Data(#"{"thread":"proof"}"#.utf8)
        try data.write(to: file)
        var p = profile()
        p.sessionAliases = [.init(sessionID: "codex:proof", workstream: "Related", source: .init(path: file.path), sourceDigest: TraceCrypto.digest(data))]
        let unrelatedTurn = session("codex:proof", path: "/example/shared", total: 999)
        let input = ActivityOverview(generatedAt: time, sessions: [unrelatedTurn])
        let first = ProjectWorkstreamAccounting.build(profile: p, overview: input, from: nil, to: time.addingTimeInterval(1), canonical: canonical)
        XCTAssertEqual(first.relatedLinks.first?.evidence, .matched)
        XCTAssertFalse(first.rows.contains { $0.sessionIDs.contains("codex:proof") })
        let frozen = ProjectWorkstreamSnapshot.capture(profile: p, result: first, sourceRevision: 1)
        XCTAssertFalse(frozen.mappings.contains { $0.kind == "session-alias" })
        XCTAssertFalse(frozen.markdownLines.joined().contains(file.path))
        try Data(#"{"thread":"different"}"#.utf8).write(to: file)
        let changed = ProjectWorkstreamAccounting.build(profile: p, overview: input, from: nil, to: time.addingTimeInterval(1), canonical: canonical)
        XCTAssertEqual(changed.relatedLinks.first?.evidence, .changed)
        XCTAssertEqual(changed.unavailableAliasSessionIDs, ["codex:proof"])
        XCTAssertFalse(changed.rows.contains { $0.sessionIDs.contains("codex:proof") })
        XCTAssertEqual(frozen, ProjectWorkstreamSnapshot.capture(profile: p, result: changed, sourceRevision: 1), "Mutable related-only evidence cannot make the same accounting snapshot appear freshly verified")
    }
}
