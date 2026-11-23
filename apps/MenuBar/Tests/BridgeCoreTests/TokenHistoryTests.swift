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

    private func session(_ provider: AgentName, model: String, daysAgo: Int, tokens: Int?, id: String) -> ActivitySession {
        let at = day(daysAgo)
        let usage = TokenUsage(input: tokens, output: 0, total: tokens, provenance: .providerReported)
        let step = ActivityModelStep(id: "\(id)-s", timestamp: at, model: model, usage: usage)
        let turn = ActivityTurn(id: "\(id)-t", startedAt: at.addingTimeInterval(-60), completedAt: at.addingTimeInterval(60), durationSeconds: 120,
                                status: "completed", model: model, usage: usage, modelSteps: [step], modelStepsComplete: true)
        return ActivitySession(id: "\(provider.rawValue):\(id)", provider: provider, nativeID: id, title: id, projectPath: "/work/app",
                               createdAt: at.addingTimeInterval(-60), updatedAt: at.addingTimeInterval(60), observedAt: now,
                               runtimeState: "idle", models: [model], turns: [turn], source: "test")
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
        XCTAssertNil(TokenHistory.build(series: series, models: [], sourcesPartial: false, now: now, timeZone: utc))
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
        moved.turns[0].modelSteps = [ActivityModelStep(id: "late-s", timestamp: shifted, model: "gpt-6.1-sol", usage: TokenUsage(input: 700, output: 0, total: 700, provenance: .providerReported))]
        let bangkok = TimeZone(identifier: "Asia/Bangkok")!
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
        XCTAssertEqual(history.firstDay, calendar.startOfDay(for: day(6)), "The archive extends the line back")
        // A larger imported number on the shared day adds only the difference.
        let bigger = importFile([("claude", "Claude Code · earlier history", [isoDay(5): 1_800])])
        let topped = try XCTUnwrap(TokenHistory.build(overview: overview([recorded]), now: now, timeZone: utc, imported: bigger))
        XCTAssertEqual(topped.total, 1_800)
        XCTAssertEqual(topped.importedTokens, 800)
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
