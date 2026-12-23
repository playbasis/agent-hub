import XCTest
@testable import BridgeCore

final class TokenHistoryTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private lazy var calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = utc; return c }()
    /// 2027-01-15 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_800_014_400)

    private func day(_ offset: Int, hour: Double = 10) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .day, value: -offset, to: now)!).addingTimeInterval(hour * 3_600)
    }

    private func session(_ provider: AgentName, model: String?, daysAgo: Int, tokens: Int?, id: String) -> ActivitySession {
        let at = day(daysAgo)
        let usage = TokenUsage(input: tokens, output: 0, total: tokens, provenance: .providerReported)
        let step = ActivityModelStep(id: "\(id)-s", timestamp: at, model: model, usage: usage, evidence: "codex-usage-event-model/1")
        let turn = ActivityTurn(id: "\(id)-t", startedAt: at.addingTimeInterval(-60), completedAt: at.addingTimeInterval(60), durationSeconds: 120,
                                status: "completed", model: model, usage: usage, modelSteps: [step], modelStepsComplete: true)
        return ActivitySession(id: "\(provider.rawValue):\(id)", provider: provider, nativeID: id, title: id, projectPath: "/work/app",
                               createdAt: at.addingTimeInterval(-60), updatedAt: at.addingTimeInterval(60), observedAt: now,
                               runtimeState: "idle", models: model.map { [$0] } ?? [], turns: [turn], source: "test")
    }

    private func overview(_ sessions: [ActivitySession]) -> ActivityOverview { ActivityOverview(generatedAt: now, sessions: sessions) }

    private func sample() -> TokenHistory? {
        TokenHistory.build(overview: overview([
            session(.claude, model: "claude-opus-5-5", daysAgo: 20, tokens: 1_000, id: "a"),
            session(.claude, model: "claude-haiku-5-5", daysAgo: 20, tokens: 200, id: "b"),
            session(.codex, model: "gpt-6.1-sol", daysAgo: 18, tokens: 5_000, id: "c"),
            session(.claude, model: "claude-opus-5-5", daysAgo: 2, tokens: 3_000, id: "d"),
            session(.codex, model: "gpt-6.1-sol", daysAgo: 0, tokens: 800, id: "e"),
        ]), now: now, timeZone: utc)
    }

    func testSavedHistoryIsNotTheRecentSessionOrTurnWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.resolvingSymlinksInPath().appendingPathComponent("fixture.sqlite")
        XCTAssertThrowsError(try SavedTokenHistory.read(at: url, imported: nil))
        XCTAssertEqual(try ActivityDatabase.savedAccountingOverview(at: url), .empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let db = try ActivityDatabase(url: url)
        var first = session(.codex, model: "one", daysAgo: 20, tokens: 99, id: "old")
        first.historyComplete = true
        var sessions = (0..<250).map { session(.codex, model: "two", daysAgo: 1, tokens: 1, id: "s\($0)") }
        var child = session(.codex, model: "two", daysAgo: 0, tokens: 2, id: "child")
        child.parentSessionID = first.id
        child.turns.append(first.turns[0])
        sessions += [first, child]
        var long = session(.claude, model: "three", daysAgo: 0, tokens: 1, id: "long")
        long.turns = (0..<3001).map { index in
            var turn = long.turns[0]
            turn.id = "long-\(index)"
            turn.modelSteps?[0].id = "step-\(index)"
            return turn
        }
        sessions.append(long)
        let health = ActivitySourceHealth(id: "fixture", status: "ready", checkedAt: now, message: "Example")
        try db.merge([ActivityCollection(sessions: sessions, health: health)], now: now)
        let window = try db.overview()
        XCTAssertEqual(window.sessions.count, 250)
        XCTAssertEqual(window.sessions.first { $0.id == long.id }?.turns.count, 3000)
        let all = try XCTUnwrap(SavedTokenHistory.read(at: url, imported: nil, timeZone: utc))
        XCTAssertEqual(all.total, 250 + 99 + 2 + 3001)
        XCTAssertEqual(all.providers.first { $0.id == "codex" }?.tokens, 351)
        XCTAssertEqual(all.total, all.modelTotals.reduce(0) { $0 + $1.tokens })
        XCTAssertEqual(all.total, all.cumulative().last?.total)
        XCTAssertEqual(all, TokenHistory.build(overview: ActivityOverview(generatedAt: now, sessions: sessions, sources: [health]), now: now, timeZone: utc))
        let activity = ActivityReportingService(databaseURL: url)
        let full = try await activity.accountingOverview()
        XCTAssertEqual(full.sessions.count, sessions.count)
        XCTAssertEqual(full.sessions.first { $0.id == long.id }?.turns.count, 3001)
        let metrics = try ActivityAccountingQuery(window: .all).report(overview: full)
        let service = EconomicReportService(ledger: EconomicLedger(directory: directory.appendingPathComponent("ledger")),
                                            overview: { try await activity.accountingOverview() })
        let economics = try await service.output(.init(period: .all))
        XCTAssertEqual(metrics.totals.tokensKnown, all.total)
        XCTAssertEqual(economics.report.usage.tokens?.intValue, all.total)
        XCTAssertEqual(economics.report.snapshot.accountingFingerprint, try EconomicReportBuilder.fingerprint(metrics))
        XCTAssertEqual(economics.report.usage.modelSteps, 250 + 1 + 1 + 3001, "Do not count the child's inherited receipt twice")
        let original = try ActivityAccountingQuery(window: .all, session: first.id).report(overview: full)
        XCTAssertEqual(original.totals.tokensKnown, 99)
        XCTAssertEqual(try db.overview().sessions.count, 250)
        let linked = directory.appendingPathComponent("linked.sqlite")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: url)
        XCTAssertThrowsError(try SavedTokenHistory.read(at: linked, imported: nil))
        XCTAssertThrowsError(try ActivityDatabase.savedAccountingOverview(at: linked))
    }

    func testFileLocalTurnNumbersDoNotTransferReceiptsAcrossBackends() throws {
        var first = session(.codex, model: "alpha", daysAgo: 3, tokens: 11, id: "earlier")
        var second = session(.codex, model: "beta", daysAgo: 2, tokens: 13, id: "later")
        first.codexBackend = .azure
        second.codexBackend = .openai
        first.turns[0].id = "codex:turn:rollout-2"
        second.turns[0].id = first.turns[0].id
        // Different sessions can reach the same cumulative counter from
        // different baselines. The copied child below is still one step.
        first.turns[0].modelSteps?[0].id = "codex:step:rollout-2:0:100"
        second.turns[0].modelSteps?[0].id = "codex:step:rollout-2:0:100"
        var inherited = second
        inherited.id = "codex:child"
        inherited.nativeID = "child"
        inherited.parentSessionID = second.id
        let snapshot = overview([inherited, second, first])
        let report = ActivityAccounting.build(overview: snapshot, from: nil, to: now)
        XCTAssertEqual(report.nativeObservations.count, 3)
        XCTAssertEqual(report.receipts.filter(\.countsAsModelStep).count, 2)
        XCTAssertEqual(Set(report.receipts.map(\.nativeTurnID)), ["codex:turn:rollout-2"])
        let result = try XCTUnwrap(TokenHistory.build(overview: snapshot, now: now, timeZone: utc))
        XCTAssertEqual(result.providers.first { $0.id == "codex" }?.tokens, 13)
        XCTAssertEqual(result.providers.first { $0.id == "azure-openai" }?.tokens, 11)
        XCTAssertEqual(result.total, 24)
    }

    func testStartsAtTheFirstRecordedDayAndCountsOnlyDatedTokens() throws {
        let history = try XCTUnwrap(sample())
        XCTAssertEqual(history.total, 10_000)
        XCTAssertEqual(history.days.first?.start, calendar.startOfDay(for: day(20)), "The line starts where the data starts, not at a fixed date")
        XCTAssertEqual(history.days.last?.start, calendar.startOfDay(for: day(0)))
        XCTAssertEqual(history.spanDays, 21, "Every day between the first and last record is present")
        XCTAssertEqual(history.activeDays, 4)
        XCTAssertEqual(history.days.filter { $0.total == 0 }.count, 17, "A day with no record is zero in the line, not an active day")
        XCTAssertEqual(history.busiest?.total, 5_000)
    }

    func testUnrepresentableCombinedHistoryIsUnavailable() {
        let view = overview([session(.codex, model: "fixture", daysAgo: 1, tokens: 1, id: "a")])
        let report = ActivityAccounting.build(overview: view, from: nil, to: now)
        var series = report.series(granularity: .day, timeZone: utc)
        guard let i = series.points.firstIndex(where: { $0.byProvider["codex"] != nil }) else {
            return XCTFail("Missing fixture provider")
        }
        var maximum = series.points[i].usage
        maximum.tokensKnown = .max
        series.points[i].byProvider["claude"] = maximum
        XCTAssertNil(TokenHistory.build(series: series, sourcesPartial: false, now: now, timeZone: utc))
    }

    func testDuplicateDayBucketsFailClosed() throws {
        let view = overview([session(.codex, model: "fixture", daysAgo: 1, tokens: 17, id: "a")])
        var series = ActivityAccounting.build(overview: view, from: nil, to: now).series(granularity: .day, timeZone: utc)
        series.points.append(try XCTUnwrap(series.points.first))
        XCTAssertNil(TokenHistory.build(series: series, sourcesPartial: false, now: now, timeZone: utc))
    }

    func testProvidersAreRankedWithSharesAndTheirTopModel() throws {
        let history = try XCTUnwrap(sample())
        XCTAssertEqual(history.providers.map(\.id), ["codex", "claude"])
        XCTAssertEqual(history.providers.map(\.agent), [.codex, .claude])
        XCTAssertEqual(history.providers.map(\.name), ["Codex", "Claude Code"])
        XCTAssertEqual(history.providers[0].tokens, 5_800)
        XCTAssertEqual(history.providers[1].tokens, 4_200)
        XCTAssertEqual(history.providers.reduce(0) { $0 + $1.share }, 1, accuracy: 1e-9)
        XCTAssertEqual(history.providers[1].topModel, "claude-opus-5-5")
        XCTAssertEqual(try XCTUnwrap(history.providers[1].topModelShare), 4_000.0 / 4_200.0, accuracy: 1e-9)
        XCTAssertEqual(history.providers[0].activeDays, 2)
        XCTAssertEqual(history.providers[0].firstDay, calendar.startOfDay(for: day(18)), "Codex first appears 18 days ago")
    }

    func testTheRunningTotalEndsAtTheRealTotalEvenWhenThinned() throws {
        let history = try XCTUnwrap(sample())
        let full = history.cumulative()
        XCTAssertEqual(full.count, 21)
        XCTAssertEqual(full.last?.total, 10_000)
        XCTAssertEqual(full.last?.byProvider["claude"], 4_200)
        XCTAssertEqual(full.map(\.total), full.map(\.total).sorted(), "Never goes down")
        let thin = history.cumulative(maximumPoints: 5)
        XCTAssertEqual(thin.count, 5)
        XCTAssertEqual(thin.first?.start, full.first?.start)
        XCTAssertEqual(thin.last?.total, 10_000)
    }

    func testLastSevenDaysCoverTodayAndTheSixBefore() throws {
        let history = try XCTUnwrap(sample())
        XCTAssertEqual(history.lastSevenDays, 3_800, "Day 2 ago (3,000) and today (800); the day 18 ago is outside")
        XCTAssertEqual(history.lastSevenDayTotals, [0, 0, 0, 0, 3_000, 0, 800], "The same seven days, oldest first, for the trend")
        XCTAssertEqual(history.averagePerActiveDay, 2_500)
    }

    func testWeeksAndMonthsAddUpToTheTotal() throws {
        let history = try XCTUnwrap(sample())
        XCTAssertEqual(history.weeks().reduce(0) { $0 + $1.total }, 10_000)
        XCTAssertEqual(history.months().reduce(0) { $0 + $1.total }, 10_000)
        XCTAssertTrue(history.months().first!.start > history.months().last!.start || history.months().count == 1, "Newest month first")
    }

    func testNothingRecordedIsNilNotAnEmptyChart() {
        XCTAssertNil(TokenHistory.build(overview: overview([]), now: now, timeZone: utc))
        XCTAssertNil(TokenHistory.build(overview: overview([session(.claude, model: "m", daysAgo: 1, tokens: nil, id: "x")]), now: now, timeZone: utc),
                     "A record without a token count is unknown, never zero")
    }

    func testADayFollowsTheReadersTimeZoneNotAFixedOne() throws {
        // 18:00 UTC is already the next morning in Bangkok (UTC+7).
        let late = session(.codex, model: "gpt-6.1-sol", daysAgo: 3, tokens: 700, id: "late")
        var moved = late
        let shifted = day(3, hour: 18)
        moved.turns[0].modelSteps = [ActivityModelStep(id: "late-s", timestamp: shifted, model: "gpt-6.1-sol", usage: TokenUsage(input: 700, output: 0, total: 700, provenance: .providerReported), evidence: "codex-usage-event-model/1")]
        let bangkok = try XCTUnwrap(TimeZone(identifier: "Asia/Bangkok"))
        let inUTC = try XCTUnwrap(TokenHistory.build(overview: overview([moved]), now: now, timeZone: utc))
        let inBangkok = try XCTUnwrap(TokenHistory.build(overview: overview([moved]), now: now, timeZone: bangkok))
        XCTAssertNotEqual(inUTC.days.first?.start, inBangkok.days.first?.start)
        XCTAssertEqual(inUTC.total, inBangkok.total)
    }

    func testCompactNumbersUseDecimalUnits() {
        XCTAssertEqual(TokenHistory.compact(205_757_644_324), "206 B")
        XCTAssertEqual(TokenHistory.compact(20_454_083_377), "20.5 B")
        XCTAssertEqual(TokenHistory.compact(56_131_830_668), "56.1 B")
        XCTAssertEqual(TokenHistory.compact(299_000_000), "299 M")
        XCTAssertEqual(TokenHistory.compact(12_300), "12.3 K")
        XCTAssertEqual(TokenHistory.compact(842), "842")
        XCTAssertEqual(TokenHistory.compact(50_000_000_000), "50 B", "No trailing .0, so axis labels read evenly")
    }

    // MARK: Imported history

    private func importFile(_ series: [(String, String, [String: Int])], source: String = "Test export") -> TokenHistoryImport {
        TokenHistoryImport(source: source, series: series.map { TokenHistoryImport.Series(id: $0.0, label: $0.1, days: $0.2) })
    }

    private func isoDay(_ offset: Int) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = utc; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: day(offset))
    }

    func testAnOutsideProviderIsAddedWholeAndLabelledAsImported() throws {
        let imported = importFile([("azure-openai", "Azure OpenAI", [isoDay(30): 2_000, isoDay(29): 1_000])])
        let history = try XCTUnwrap(TokenHistory.build(overview: overview([session(.claude, model: "m", daysAgo: 2, tokens: 500, id: "a")]),
                                                       now: now, timeZone: utc, imported: imported))
        XCTAssertEqual(history.total, 3_500)
        XCTAssertEqual(history.importedTokens, 3_000)
        XCTAssertEqual(history.importSource, "Test export")
        let azure = try XCTUnwrap(history.providers.first { $0.isImported })
        XCTAssertEqual(azure.id, "import:azure-openai")
        XCTAssertEqual(azure.name, "Azure OpenAI")
        XCTAssertNil(azure.agent)
        XCTAssertEqual(history.firstDay, calendar.startOfDay(for: day(30)), "The line starts at the earliest imported day")
        XCTAssertEqual(history.cumulative().last?.total, 3_500)
        XCTAssertEqual(history.modelTotals.first { $0.providerID == azure.id }?.tokens, 3_000)
        XCTAssertNil(history.modelTotals.first { $0.providerID == azure.id }?.modelID)
    }

    func testAzureCodexUsesOnlyMatchingBackendAndDayForImportTopUps() throws {
        var azure = session(.codex, model: "gpt-6.1-sol", daysAgo: 1, tokens: 120, id: "az")
        azure.codexBackend = .azure
        var earlier = session(.codex, model: "gpt-6.1-sol", daysAgo: 2, tokens: 40, id: "earlier")
        earlier.codexBackend = .azure
        var direct = session(.codex, model: "gpt-6.1-sol", daysAgo: 1, tokens: 30, id: "direct")
        direct.codexBackend = .openai
        var other = session(.codex, model: "gpt-6.1-sol", daysAgo: 1, tokens: 15, id: "other")
        other.codexBackend = .other
        let observed = overview([azure, earlier, direct, other])
        let native = try XCTUnwrap(TokenHistory.build(overview: observed, now: now, timeZone: utc))
        XCTAssertEqual(native.total, 205)
        XCTAssertEqual(native.providers.first { $0.id == "azure-openai" }?.tokens, 160)
        XCTAssertEqual(native.providers.first { $0.id == "codex" }?.tokens, 30)
        XCTAssertEqual(native.providers.first { $0.id == "codex:other" }?.tokens, 15)
        let archive = importFile([
            ("azure-openai", "Azure OpenAI", [isoDay(1): 100, isoDay(2): 70, isoDay(3): 90]),
            ("codex", "Codex", [isoDay(1): 35]),
            ("separate", "Azure OpenAI", [isoDay(1): 11]),
        ])
        let view = try XCTUnwrap(TokenHistory.build(overview: observed, now: now, timeZone: utc, imported: archive))
        let entry = try XCTUnwrap(view.providers.first { $0.id == "azure-openai" })
        XCTAssertFalse(entry.isImported)
        XCTAssertEqual(entry.agent, .codex)
        XCTAssertEqual(entry.recordedTokens, 160)
        XCTAssertEqual(entry.importedTokens, 120)
        XCTAssertEqual(entry.tokens, 280)
        XCTAssertEqual(view.providers.first { $0.id == "codex" }?.tokens, 35)
        XCTAssertEqual(view.providers.first { $0.id == "import:separate" }?.tokens, 11)
        XCTAssertEqual(view.total, 341)
        XCTAssertEqual(view.modelTotals.reduce(0) { $0 + $1.tokens }, view.total)
        // Recorded detail names what was recorded on every day, including the
        // day the archive was larger; only what the archive added is unknown.
        XCTAssertEqual(view.modelTotals.first { $0.providerID == entry.id && $0.modelID != nil }?.tokens, 160)
        XCTAssertEqual(view.modelTotals.first { $0.providerID == entry.id && $0.modelID == nil }?.tokens, 120)
        XCTAssertEqual(view.modelTotals.first { $0.providerID == entry.id && $0.modelID == nil }?.byCause, [.archiveWithoutModels: 120])
    }

    /// Claude Code and Codex are recorded here too. Adding an archive on top
    /// would count the same days twice, so only the excess over the recorded
    /// count is added: the larger of the two is kept, never both.
    func testImportedHistoryForARecordedProviderOnlyTopsUpNeverDoubleCounts() throws {
        let recorded = session(.claude, model: "m", daysAgo: 5, tokens: 1_000, id: "a")
        let imported = importFile([("claude", "Claude Code · earlier history", [isoDay(5): 1_000, isoDay(4): 400, isoDay(6): 250])])
        let history = try XCTUnwrap(TokenHistory.build(overview: overview([recorded]), now: now, timeZone: utc, imported: imported))
        XCTAssertEqual(history.total, 1_650, "1,000 recorded + 400 on a day with no record + 250 on another; the shared day isn't doubled")
        XCTAssertEqual(history.importedTokens, 650)
        XCTAssertEqual(history.providers.count, 1, "A top-up stays part of its provider: one Claude Code series, not two")
        let claude = try XCTUnwrap(history.providers.first)
        XCTAssertEqual(claude.agent, .claude)
        XCTAssertEqual(claude.name, "Claude Code")
        XCTAssertFalse(claude.isImported)
        XCTAssertEqual(claude.tokens, 1_650)
        XCTAssertEqual(claude.importedTokens, 650)
        XCTAssertEqual(claude.recordedTokens, 1_000)
        XCTAssertEqual(try XCTUnwrap(claude.topModelShare), 1_000.0 / 1_650.0, accuracy: 1e-9)
        XCTAssertEqual(history.unclassifiedTokens, 650)
        XCTAssertEqual(history.firstDay, calendar.startOfDay(for: day(6)), "The archive extends the line back")
        // A larger imported number on the shared day adds only the difference.
        let bigger = importFile([("claude", "Claude Code · earlier history", [isoDay(5): 1_800])])
        let topped = try XCTUnwrap(TokenHistory.build(overview: overview([recorded]), now: now, timeZone: utc, imported: bigger))
        XCTAssertEqual(topped.total, 1_800)
        XCTAssertEqual(topped.importedTokens, 800)
        // The archive's larger day contains what was recorded: the recorded
        // 1,000 keep their model, and only the 800 the archive added is unknown.
        XCTAssertEqual(topped.unclassifiedTokens, 800)
        XCTAssertEqual(topped.unclassifiedByCause, [.archiveWithoutModels: 800])
        XCTAssertEqual(topped.providers[0].topModel, "m")
        XCTAssertEqual(topped.modelTotals.map(\.tokens), [1_000, 800])
    }

    func testAntigravityVariantLabelsReconcileAndDoNotCrossHarnesses() throws {
        let snapshots = overview([
            session(.antigravity, model: "gemini-4-neon-high", daysAgo: 2, tokens: 35, id: "high"),
            session(.antigravity, model: "gemini-4-neon-xhigh", daysAgo: 1, tokens: 15, id: "extra"),
            session(.codex, model: "gemini-4-neon-high", daysAgo: 1, tokens: 5, id: "other"),
            session(.codex, model: "gpt-6.1-sol", daysAgo: 1, tokens: 7, id: "sol-old"),
            session(.codex, model: "gpt-6.2-sol", daysAgo: 1, tokens: 3, id: "sol-new"),
        ])
        let history = try XCTUnwrap(TokenHistory.build(overview: snapshots, now: now, timeZone: utc))
        let google = try XCTUnwrap(history.modelTotals.first { $0.providerID == "antigravity" })
        XCTAssertEqual(google.modelID, "gemini-4-neon")
        XCTAssertEqual(google.rawModelIDs, ["gemini-4-neon-high", "gemini-4-neon-xhigh"])
        XCTAssertEqual(google.tokens, 50)
        XCTAssertEqual(history.total, 65)
        XCTAssertEqual(history.total, history.modelTotals.reduce(0) { $0 + $1.tokens })
        XCTAssertEqual(history.total, history.cumulative().last?.total)
        XCTAssertEqual(history.modelTotals.filter { $0.providerID == "codex" }.count, 3)
        let report = ActivityAccounting.build(overview: snapshots, from: nil, to: now)
        XCTAssertEqual(report.modelRows.first { $0.provider == .antigravity }?.name, "gemini-4-neon")
        XCTAssertEqual(report.modelRows.first { $0.provider == .antigravity }?.requests, 2)
        XCTAssertEqual(Set(report.receipts.filter { $0.provider == .antigravity }.compactMap(\.model)),
                       ["gemini-4-neon-high", "gemini-4-neon-xhigh"], "Canonical source receipts retain exact IDs")

        let imported = importFile([("antigravity", "Archive", [isoDay(2): 40])])
        let merged = try XCTUnwrap(TokenHistory.build(overview: snapshots, now: now, timeZone: utc, imported: imported))
        XCTAssertEqual(merged.total, 70)
        XCTAssertEqual(merged.unclassifiedTokens, 5, "The archive's day of 40 keeps the 35 recorded with their model; only its extra 5 is unknown")
        XCTAssertEqual(merged.unclassifiedByCause, [.archiveWithoutModels: 5])
        assertEveryTokenLabelledOnce(merged)
        XCTAssertEqual(merged.providers.filter { $0.agent == .antigravity }.map(\.tokens), [55])
    }

    func testOutputOnlyAntigravityDoesNotBecomeACumulativeTotal() throws {
        var google = session(.antigravity, model: "gemini-4-hydrogen-high", daysAgo: 1, tokens: nil, id: "google")
        google.turns[0].modelSteps?[0].usage.output = 90
        let codex = session(.codex, model: "gpt-6.2-astra", daysAgo: 1, tokens: 17, id: "codex")
        let history = try XCTUnwrap(TokenHistory.build(overview: overview([google, codex]), now: now, timeZone: utc))
        XCTAssertEqual(history.total, 17)
        XCTAssertTrue(history.hasAntigravityWithoutTotals)
        XCTAssertFalse(history.modelTotals.contains { $0.providerID == "antigravity" })
        XCTAssertEqual(history.antigravityModels.first?.model, "gemini-4-hydrogen")
        XCTAssertEqual(history.antigravityModels.first?.efforts, ["high"])
        XCTAssertEqual(history.antigravityModels.first?.output.total, 90)
        let only = try XCTUnwrap(TokenHistory.build(overview: overview([google]), now: now, timeZone: utc))
        XCTAssertTrue(only.days.isEmpty)
        XCTAssertTrue(only.modelTotals.isEmpty)
        XCTAssertEqual(only.antigravityModels.first?.steps, 1)
        XCTAssertEqual(only.antigravityModels.first?.output.total, 90)
    }

    func testMixedAntigravityTotalsKeepUnmeasuredActivityVisible() throws {
        let measured = session(.antigravity, model: "gemini-4-neon-high", daysAgo: 2, tokens: 35, id: "measured")
        var outputOnly = session(.antigravity, model: "gemini-4-hydrogen-high", daysAgo: 1, tokens: nil, id: "output-only")
        outputOnly.turns[0].modelSteps?[0].usage.output = 90
        let history = try XCTUnwrap(TokenHistory.build(overview: overview([measured, outputOnly]), now: now, timeZone: utc))
        XCTAssertEqual(history.total, 35, "Output alone is not a total.")
        XCTAssertEqual(history.modelTotals.reduce(0) { $0 + $1.tokens }, 35)
        XCTAssertTrue(history.hasAntigravityWithoutTotals)
        XCTAssertTrue(history.isPartial)
    }

    func testCodexTurnSettingIsNamedButOlderRecordsStayUnclassifiedWithoutChangingTotals() throws {
        var context = session(.codex, model: "context-a", daysAgo: 3, tokens: 10, id: "context")
        context.turns[0].modelSteps?[0].evidence = "codex-usage-context-model/1"
        let event = session(.codex, model: "event-b", daysAgo: 2, tokens: 20, id: "event")
        var legacy = session(.codex, model: "old-model", daysAgo: 1, tokens: 30, id: "legacy")
        legacy.turns[0].modelSteps?[0].evidence = "codex-usage-advance/1"
        let absent = session(.codex, model: nil, daysAgo: 1, tokens: 40, id: "absent")
        let snapshot = overview([context, event, legacy, absent])
        let report = ActivityAccounting.build(overview: snapshot, from: nil, to: now.addingTimeInterval(0.001))
        XCTAssertEqual(report.totals.tokensKnown, 100)
        XCTAssertEqual(report.modelRows.first { $0.name == "context-a" }?.tokens, 10)
        XCTAssertEqual(report.modelRows.first { $0.name == "old-model" }?.tokens, 30)
        let history = try XCTUnwrap(TokenHistory.build(overview: snapshot, now: now, timeZone: utc))
        XCTAssertEqual(history.total, 100)
        XCTAssertEqual(history.unclassifiedTokens, 70)
        XCTAssertEqual(history.unclassifiedByCause, [.olderRecords: 30, .noModel: 40])
        XCTAssertEqual(history.namedByBasis, [.turnSetting: 10, .usageRecord: 20])
        XCTAssertEqual(history.modelTotals.first { $0.modelID == "context-a" }?.byBasis, [.turnSetting: 10],
                       "The same tokens the Models page credits to the turn's model")
        XCTAssertEqual(history.modelTotals.first { $0.modelID == "event-b" }?.byBasis, [.usageRecord: 20])
        XCTAssertFalse(history.modelTotals.contains { $0.modelID == "old-model" })
        assertEveryTokenLabelledOnce(history)
    }

    /// An archive that splits its own days by model names those days; an
    /// archive label joins the recorded model it names, and what an archive
    /// day doesn't split stays unknown. Totals never move.
    func testAnArchiveSplitNamesOnlyTheDaysItSupplied() throws {
        var recorded = session(.codex, model: "gpt-5.5", daysAgo: 2, tokens: 300, id: "azure")
        recorded.codexBackend = .azure
        recorded.turns[0].modelSteps?[0].evidence = "codex-usage-context-model/1"
        var archive = importFile([("azure-openai", "Azure OpenAI", [isoDay(5): 1_000, isoDay(4): 500, isoDay(2): 200])])
        archive.series[0].models = [isoDay(5): ["GPT-5.5": 700, "o3 Deep Research": 250], isoDay(2): ["GPT-5.4": 200]]
        let before = try XCTUnwrap(TokenHistory.build(overview: overview([recorded]), now: now, timeZone: utc,
                                                      imported: importFile([("azure-openai", "Azure OpenAI", [isoDay(5): 1_000, isoDay(4): 500, isoDay(2): 200])])))
        let history = try XCTUnwrap(TokenHistory.build(overview: overview([recorded]), now: now, timeZone: utc, imported: archive))
        XCTAssertEqual(history.total, before.total, "A model split never changes a total")
        XCTAssertEqual(history.total, 1_800)
        let gpt55 = try XCTUnwrap(history.modelTotals.first { $0.modelID == "gpt-5.5" })
        XCTAssertEqual(gpt55.tokens, 1_000, "700 from the archive's own split joins the 300 recorded")
        XCTAssertEqual(gpt55.byBasis, [.turnSetting: 300, .archive: 700])
        XCTAssertEqual(history.modelTotals.first { $0.modelID == "o3 Deep Research" }?.byBasis, [.archive: 250])
        XCTAssertNil(history.modelTotals.first { $0.modelID == "GPT-5.4" },
                     "The recorded count won day 2, so the archive's split for that day isn't used")
        let unknown = try XCTUnwrap(history.modelTotals.first { $0.modelID == nil })
        XCTAssertEqual(unknown.byCause, [.archiveWithoutModels: 550], "50 unsplit on day 5 and all 500 of day 4")
        assertEveryTokenLabelledOnce(history)
    }

    func testAnImportedModelSplitIsCheckedAgainstItsDay() throws {
        func file(_ models: String) -> Data {
            Data(#"{"schema":"token-history-import/1","source":"x","series":[{"id":"azure-openai","label":"Azure","days":{"2026-03-01":100},"models":\#(models)}]}"#.utf8)
        }
        let checked = try TokenHistoryImport.validated(file(#"{"2026-03-01":{"GPT-5.5":60,"GPT-5.4":40}}"#), now: now)
        XCTAssertEqual(checked.series[0].models, ["2026-03-01": ["GPT-5.5": 60, "GPT-5.4": 40]])
        for bad in [#"{"2026-03-01":{"GPT-5.5":101}}"#, #"{"2026-03-02":{"GPT-5.5":1}}"#, #"{"2026-03-01":{"":1}}"#,
                    #"{"2026-03-01":{"GPT-5.5":1.5}}"#, #"{"2026-03-01":{"GPT-5.5":true}}"#, #"["GPT-5.5"]"#] {
            XCTAssertThrowsError(try TokenHistoryImport.validated(file(bad), now: now), bad)
        }
        let plain = try TokenHistoryImport.validated(Data(#"{"schema":"token-history-import/1","source":"x","series":[{"id":"a","label":"A","days":{"2026-03-01":5}}]}"#.utf8), now: now)
        XCTAssertNil(plain.series[0].models, "Files without a split read exactly as before")
    }

    /// Per-model detail that claims more than the day's recorded count is a
    /// contradiction, not a label: none of it is used and the day stays whole.
    func testModelDetailLargerThanTheRecordedDayIsNotUsed() throws {
        let view = overview([session(.codex, model: "gpt-6.1-sol", daysAgo: 1, tokens: 50, id: "a")])
        let report = ActivityAccounting.build(overview: view, from: nil, to: now)
        let dated = ActivityAccounting.tokenHistorySeries(report, timeZone: utc)
        var models = dated.models
        XCTAssertEqual(models.map(\.tokens), [50])
        models[0].tokens = 80
        let history = try XCTUnwrap(TokenHistory.build(series: dated.series, datedModels: models, datedUnnamed: dated.unnamed,
                                                       sourcesPartial: false, now: now, timeZone: utc))
        XCTAssertEqual(history.total, 50)
        XCTAssertEqual(history.unclassifiedByCause, [.unreconciled: 50])
        XCTAssertTrue(history.namedByBasis.isEmpty)
        assertEveryTokenLabelledOnce(history)
    }

    private func assertEveryTokenLabelledOnce(_ history: TokenHistory, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(history.modelTotals.reduce(0) { $0 + $1.tokens }, history.total, file: file, line: line)
        XCTAssertEqual(history.namedByBasis.values.reduce(0, +) + history.unclassifiedByCause.values.reduce(0, +), history.total, file: file, line: line)
        XCTAssertEqual(history.unclassifiedByCause.values.reduce(0, +), history.unclassifiedTokens, file: file, line: line)
        for row in history.modelTotals {
            XCTAssertEqual((row.modelID == nil ? row.byCause.values.reduce(0, +) : row.byBasis.values.reduce(0, +)), row.tokens, file: file, line: line)
        }
    }

    func testAnImportedLabelNeverCollidesWithARecordedProviderName() throws {
        let imported = importFile([("azure-openai", "Claude Code", [isoDay(9): 100])])
        let history = try XCTUnwrap(TokenHistory.build(overview: overview([session(.claude, model: "m", daysAgo: 2, tokens: 50, id: "a")]),
                                                       now: now, timeZone: utc, imported: imported))
        XCTAssertEqual(Set(history.providers.map(\.name)).count, history.providers.count, "Chart series are told apart by name")
        XCTAssertEqual(history.providers.first { $0.isImported }?.name, "Claude Code (imported)")
    }

    func testFutureImportedDaysAndAnImportOnItsOwnAreHandled() throws {
        let future = importFile([("azure-openai", "Azure OpenAI", [isoDay(-5): 9_999, isoDay(3): 10])])
        let alone = try XCTUnwrap(TokenHistory.build(overview: overview([]), now: now, timeZone: utc, imported: future))
        XCTAssertEqual(alone.total, 10, "A day in the future is ignored; with no recorded activity the import still stands alone")
    }

    func testAnImportedDayIsThatCalendarDayInTheReadersTimeZone() throws {
        let imported = importFile([("azure-openai", "Azure OpenAI", ["2026-03-14": 100])])
        let utcHistory = try XCTUnwrap(TokenHistory.build(overview: overview([]), now: now, timeZone: utc, imported: imported))
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let tokyoHistory = try XCTUnwrap(TokenHistory.build(overview: overview([]), now: now, timeZone: tokyo, imported: imported))
        var tokyoCalendar = Calendar(identifier: .gregorian); tokyoCalendar.timeZone = tokyo
        XCTAssertEqual(utcHistory.firstDay, calendar.date(from: DateComponents(year: 2026, month: 3, day: 14)))
        XCTAssertEqual(tokyoHistory.firstDay, tokyoCalendar.date(from: DateComponents(year: 2026, month: 3, day: 14)), "March 14 stays March 14 everywhere")
    }
}
