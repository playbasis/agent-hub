import XCTest
@testable import BridgeCore

/// Invented, months-long token history for the Token History screenshot, and
/// for trying the page on a Mac with little history. One lightweight session
/// per provider per day; nothing here is read from disk. Write it with
/// `make screenshots` or:
///   BRIDGE_TOKEN_HISTORY_FIXTURE_OUT=/absolute/path.json swift test --filter TokenHistoryFixtureTests
enum TokenHistoryFixture {
    /// About ten months ending at `now`: Claude Code from the start, Codex
    /// joining part-way and growing, quieter weekends, one week off.
    static func overview(now requested: Date, days: Int = 300, seed: UInt64 = 20_261_121) -> ActivityOverview {
        let now = Date(timeIntervalSince1970: requested.timeIntervalSince1970.rounded(.down))
        var dice = DemoActivity.Dice(seed: seed)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        let today = utc.startOfDay(for: now)
        var sessions: [ActivitySession] = []
        for offset in stride(from: days - 1, through: 0, by: -1) {
            let day = utc.date(byAdding: .day, value: -offset, to: today) ?? today
            let weekday = utc.component(.weekday, from: day)
            let weekend = weekday == 1 || weekday == 7
            let age = Double(days - 1 - offset) / Double(days - 1)
            if offset > 60 && offset < 70 { continue } // a week and a bit off
            for provider in [AgentName.claude, .codex] {
                // Claude Code: steady, drifting up. Codex: arrives at ~35% of the way in, then climbs.
                var scale: Double
                if provider == .claude { scale = 40_000_000 + 330_000_000 * pow(age, 1.4) }
                else if age < 0.35 { continue }
                else { scale = 90_000_000 + 1_250_000_000 * pow((age - 0.35) / 0.65, 1.7) }
                scale *= weekend ? dice.double(0.15 ... 0.5) : dice.double(0.55 ... 1.35)
                if dice.chance(0.06) { scale *= dice.double(0.1 ... 0.3) }
                let models = provider == .claude ? DemoActivity.claudeModels : DemoActivity.codexModels
                let model = dice.weighted(models)
                let steps = 3
                let id = "th-\(provider.rawValue)-\(offset)"
                let begin = day.addingTimeInterval(Double(dice.int(8 ... 15)) * 3_600)
                guard begin < now.addingTimeInterval(-3_600) else { continue }
                var usage: [ActivityModelStep] = []
                var sum = 0
                for step in 0 ..< steps {
                    let total = max(1_000, Int(scale / Double(steps) * dice.double(0.7 ... 1.3)))
                    sum += total
                    let part = TokenUsage(input: total, output: 0, total: total, provenance: .providerReported)
                    usage.append(ActivityModelStep(id: "\(id)-s\(step)", timestamp: begin.addingTimeInterval(Double(60 * (step + 1))), model: model,
                                                   usage: part, evidence: "demo-token-history/1", usageIsPartial: false))
                }
                let turn = ActivityTurn(id: "\(id)-t", startedAt: begin, completedAt: begin.addingTimeInterval(300), durationSeconds: 300, status: "completed",
                                        model: model, usage: TokenUsage(input: sum, output: 0, total: sum, provenance: .providerReported),
                                        usageIsPartial: false, modelSteps: usage, modelStepsComplete: true)
                sessions.append(ActivitySession(id: "\(provider.rawValue):\(id)", provider: provider, nativeID: id, title: "Work on \(day)",
                                                projectPath: "/Users/example/code/storefront-web", createdAt: begin, updatedAt: begin.addingTimeInterval(300),
                                                observedAt: now, runtimeState: "idle", models: [model], turns: [turn], historyComplete: true,
                                                source: "demo-token-history/1"))
            }
        }
        let health = ["claude", "codex"].map {
            ActivitySourceHealth(id: $0, status: "ready", checkedAt: now, lastSuccessAt: now, message: "Synthetic demo data; no real activity.")
        }
        return ActivityOverview(generatedAt: now, sessions: sessions, sources: health)
    }
}

extension TokenHistoryFixture {
    /// An invented billing export for the months before the second provider
    /// arrives, to show how imported history is labelled.
    static func importFile(now requested: Date, days: Int = 300, seed: UInt64 = 20_261_122) -> TokenHistoryImport {
        var dice = DemoActivity.Dice(seed: seed)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        let today = utc.startOfDay(for: Date(timeIntervalSince1970: requested.timeIntervalSince1970.rounded(.down)))
        let formatter = DateFormatter()
        formatter.calendar = utc; formatter.timeZone = utc.timeZone; formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        var series: [String: Int] = [:]
        for offset in stride(from: days - 1, through: 0, by: -1) {
            let age = Double(days - 1 - offset) / Double(days - 1)
            guard age < 0.42, offset > 0, let day = utc.date(byAdding: .day, value: -offset, to: today) else { continue }
            let weekday = utc.component(.weekday, from: day)
            if weekday == 1 || weekday == 7, dice.chance(0.6) { continue }
            series[formatter.string(from: day)] = Int((60_000_000 + 380_000_000 * age / 0.42) * dice.double(0.6 ... 1.3))
        }
        return TokenHistoryImport(source: "Invented billing export", series: [TokenHistoryImport.Series(id: "azure-openai", label: "Azure OpenAI", days: series)])
    }
}

final class TokenHistoryFixtureTests: XCTestCase {
    func testTheInventedHistoryHasTheShapeTheScreenshotNeeds() throws {
        let now = Date(timeIntervalSince1970: 1_800_014_400)
        let history = try XCTUnwrap(TokenHistory.build(overview: TokenHistoryFixture.overview(now: now), now: now, timeZone: TimeZone(identifier: "UTC")!))
        XCTAssertGreaterThan(history.spanDays, 250)
        XCTAssertEqual(Set(history.providers.map(\.id)), ["claude", "codex"])
        XCTAssertGreaterThan(history.total, 10_000_000_000, "Billions, so the compact numbers read as a milestone")
        XCTAssertEqual(history.undatedTokens, 0)
    }

    func testTheInventedImportIsAValidImport() throws {
        let now = Date(timeIntervalSince1970: 1_800_014_400)
        let file = TokenHistoryFixture.importFile(now: now)
        let again = try TokenHistoryImport.validated(JSONEncoder().encode(file), now: now)
        XCTAssertEqual(again.series.first?.id, "azure-openai")
        XCTAssertGreaterThan(again.totalTokens, 5_000_000_000)
    }

    /// Opt-in writer used by `make screenshots`.
    func testWriteTokenImportFixture() throws {
        guard let path = ProcessInfo.processInfo.environment["BRIDGE_TOKEN_IMPORT_FIXTURE_OUT"], path.hasPrefix("/") else {
            throw XCTSkip("Opt-in: set BRIDGE_TOKEN_IMPORT_FIXTURE_OUT to an absolute path for the synthetic import JSON")
        }
        let now = ProcessInfo.processInfo.environment["BRIDGE_DEMO_NOW"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? Date()
        let url = URL(fileURLWithPath: path)
        try BridgeJSON.compactEncoder.encode(TokenHistoryFixture.importFile(now: now)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Opt-in writer used by `make screenshots`.
    func testWriteTokenHistoryFixture() throws {
        guard let path = ProcessInfo.processInfo.environment["BRIDGE_TOKEN_HISTORY_FIXTURE_OUT"], path.hasPrefix("/") else {
            throw XCTSkip("Opt-in: set BRIDGE_TOKEN_HISTORY_FIXTURE_OUT to an absolute path for the synthetic token history JSON")
        }
        let now = ProcessInfo.processInfo.environment["BRIDGE_DEMO_NOW"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? Date()
        let url = URL(fileURLWithPath: path)
        try BridgeJSON.compactEncoder.encode(TokenHistoryFixture.overview(now: now)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
