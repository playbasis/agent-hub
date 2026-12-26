@testable import BridgeCore
import Foundation
import XCTest

final class FastISO8601Tests: XCTestCase {
    func testFastPathMatchesTheFormatterAndDefersUnusualForms() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 20_000 {
            let date = Date(timeIntervalSince1970: Double.random(in: -1_000_000_000 ... 4_000_000_000, using: &generator))
            for text in [ISO8601.withFractional.string(from: date), ISO8601.withoutFractional.string(from: date)] {
                let expected = text.count == 24 ? ISO8601.withFractional.date(from: text) : ISO8601.withoutFractional.date(from: text)
                XCTAssertEqual(ISO8601.fastDate(text), expected, text)
            }
        }
        // Zone offsets, other fraction lengths and lenient calendar dates use the formatter.
        for text in ["2026-11-06T07:12:34+07:00", "2026-11-06T07:12:34.5Z", "2026-02-29T00:00:00Z", "2026-11-06 07:12:34Z"] {
            XCTAssertNil(ISO8601.fastDate(text), text)
            XCTAssertEqual(ISO8601.date(text), ISO8601.withFractional.date(from: text) ?? ISO8601.withoutFractional.date(from: text), text)
        }
        XCTAssertEqual(ISO8601.fastDate("1969-12-31T23:59:59.999Z"), ISO8601.withFractional.date(from: "1969-12-31T23:59:59.999Z"))
    }
}

final class ActivityReadCacheTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func session(_ id: String, turns: Int, observed: Double) -> ActivitySession {
        let values = (0 ..< turns).map { index in
            ActivityTurn(id: "\(id):\(index)", startedAt: base.addingTimeInterval(Double(index) * 60), completedAt: base.addingTimeInterval(Double(index) * 60 + 30),
                         status: "completed", usage: TokenUsage(total: 10, provenance: .providerReported))
        }
        return ActivitySession(id: id, provider: .codex, nativeID: id, title: id, projectPath: "/p", createdAt: base,
                               updatedAt: base.addingTimeInterval(Double(turns) * 60), observedAt: base.addingTimeInterval(observed),
                               turns: values, historyComplete: true, source: "fixture")
    }

    func testOverviewReusesUnchangedSessionsAndSeesEveryWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("read-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("activity.sqlite")
        let health = ActivitySourceHealth(id: "codex", status: "ready", message: "Fixture")
        let app = try ActivityDatabase(url: url)
        try app.merge([ActivityCollection(sessions: [session("a", turns: 1, observed: 1), session("b", turns: 1, observed: 1)], health: health)], now: base)
        XCTAssertEqual(try app.overview().sessions.first { $0.id == "a" }?.turns.count, 1)

        // This connection's own write is seen.
        try app.merge([ActivityCollection(sessions: [session("a", turns: 2, observed: 2)], health: health)], now: base)
        let afterOwnWrite = try app.overview()
        XCTAssertEqual(afterOwnWrite.sessions.first { $0.id == "a" }?.turns.count, 2)
        XCTAssertEqual(afterOwnWrite.sessions.first { $0.id == "b" }?.turns.count, 1)

        // Another connection's write (the CLI) is seen too.
        let cli = try ActivityDatabase(url: url)
        try cli.merge([ActivityCollection(sessions: [session("b", turns: 3, observed: 3), session("c", turns: 1, observed: 3)], health: health)], now: base)
        let afterOtherWrite = try app.overview()
        XCTAssertEqual(afterOtherWrite.sessions.first { $0.id == "b" }?.turns.count, 3)
        XCTAssertNotNil(afterOtherWrite.sessions.first { $0.id == "c" })
        XCTAssertEqual(try app.overview(), afterOtherWrite, "An unchanged database reads back identically")
    }

    private let health = ActivitySourceHealth(id: "codex", status: "ready", message: "Fixture")

    private func database() throws -> (ActivityDatabase, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("turn-reuse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("activity.sqlite")
        return (try ActivityDatabase(url: url), url)
    }

    private func merge(_ database: ActivityDatabase, _ sessions: ActivitySession...) throws {
        try database.merge([ActivityCollection(sessions: sessions, health: health)], now: base)
    }

    private func loaded(_ database: ActivityDatabase, _ id: String) throws -> ActivitySession {
        try XCTUnwrap(database.overview().sessions.first { $0.id == id })
    }

    /// Where the turns live: equal addresses mean the array was reused. Keep
    /// the earlier session alive while comparing, so no address is recycled.
    private func storage(_ session: ActivitySession) -> UnsafeRawPointer? {
        session.turns.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
    }

    /// Fixed `updatedAt`, so that only what a test changes differs in the row.
    private func pinned(_ id: String, turns: Int, observed: Double = 1) -> ActivitySession {
        var value = session(id, turns: turns, observed: observed)
        value.updatedAt = base.addingTimeInterval(10_000_000)
        return value
    }

    func testRowOnlyChangeReusesTurnsAndMatchesAFreshLoad() throws {
        let (app, url) = try database()
        var original = pinned("a", turns: 2)
        original.models = ["row-model"]
        original.turns[0].model = "turn-model"
        original.turns[1].effort = "high"
        original.turns[1].modelSteps = [ActivityModelStep(id: "s1", timestamp: base, model: "step-model", effort: "low"),
                                        ActivityModelStep(id: "s2", timestamp: base, model: "step-model")]
        original.turns[1].modelStepsComplete = true // Or a replay rewrites the turn.
        let long = pinned("long", turns: 3_001)
        try merge(app, original, long)
        let first = try loaded(app, "a"), firstLong = try loaded(app, "long")
        XCTAssertEqual(first.models, ["row-model", "step-model", "turn-model"])
        XCTAssertEqual(first.efforts, ["high", "low"])

        var seen = original, seenLong = long
        seen.observedAt = base.addingTimeInterval(2); seenLong.observedAt = seen.observedAt
        // A row value that goes away must not survive in the reused session.
        seen.models = []
        try merge(app, seen, seenLong)
        let second = try loaded(app, "a"), secondLong = try loaded(app, "long")
        XCTAssertEqual(second.observedAt, seen.observedAt)
        XCTAssertEqual(second.models, ["step-model", "turn-model"])
        XCTAssertEqual(storage(second), storage(first))
        XCTAssertEqual(storage(secondLong), storage(firstLong))
        XCTAssertEqual(secondLong.turns.count, 3_000)
        XCTAssertFalse(secondLong.historyComplete)
        XCTAssertEqual(secondLong.warnings, ["Display is limited to 3,000 retained turns."])
        let reused = try app.overview()
        XCTAssertEqual(try ActivityDatabase(url: url).overview(), reused)
    }

    func testTurnChangesAreReadEvenWhenTheRowIsUnchanged() throws {
        let (app, url) = try database()
        let original = pinned("a", turns: 2)
        try merge(app, original, pinned("b", turns: 1))
        let first = try loaded(app, "a"), other = try loaded(app, "b")

        var edited = original
        edited.turns[0].usage = TokenUsage(total: 20, provenance: .providerReported)
        try merge(app, edited)
        let second = try loaded(app, "a")
        XCTAssertEqual(second.turns.map(\.usage.total), [20, 10])
        XCTAssertEqual(storage(try loaded(app, "b")), storage(other), "Another session keeps its turns")

        // A complete snapshot drops a turn without changing the stored row.
        var shorter = edited
        shorter.turns.removeLast()
        try merge(app, shorter)
        let third = try loaded(app, "a")
        XCTAssertEqual(third.turns.map(\.id), ["a:0"])
        XCTAssertEqual(first.turns.count, 2)
        XCTAssertEqual(try ActivityDatabase(url: url).overview(), try app.overview())
    }

    func testAnotherConnectionsWriteDropsEverySession() throws {
        let (app, url) = try database()
        try merge(app, pinned("a", turns: 1), pinned("b", turns: 1))
        let first = try loaded(app, "a"), other = try loaded(app, "b")
        var edited = pinned("a", turns: 1)
        edited.turns[0].usage = TokenUsage(total: 30, provenance: .providerReported)
        try merge(try ActivityDatabase(url: url), edited)
        XCTAssertEqual(try loaded(app, "a").turns.first?.usage.total, 30)
        XCTAssertNotEqual(storage(try loaded(app, "b")), storage(other))
        XCTAssertEqual(first.turns.first?.usage.total, 10)
    }

    func testRecoveryAndUndoOnThisConnectionDropEverySession() throws {
        let (app, _) = try database()
        let target = ActivitySession(id: "antigravity:n", provider: .antigravity, nativeID: "n", title: "n", createdAt: base,
                                     updatedAt: base, observedAt: base, source: "fixture")
        try merge(app, target, pinned("b", turns: 1))
        let other = try loaded(app, "b")
        XCTAssertEqual(try loaded(app, "antigravity:n").turns, [])

        let before = try XCTUnwrap(app.recoveryRecords().sessions.first)
        let turn = ActivityTurn(id: "recovered", startedAt: base, status: "completed")
        var after = before
        after.turns = [turn]
        let coverage = HistoryCoverage.evidence(before)
        let item = HistoryRecoveryPlan.Item(id: before.id, title: "n", status: .ready, reason: "Fixture", sources: [:],
                                            ledgerDigest: try AntigravityRecovery.fingerprint(before), coverage: coverage,
                                            proposed: coverage, additions: .init(turns: 1))
        let plan = HistoryRecoveryPlan(schema: "history-recovery-plan/1", id: "plan", scannedAt: base,
                                       coverage: HistoryCoverage(schema: "history-coverage/1", provider: "antigravity",
                                                                 entries: [coverage], totalSaved: 1, asOf: base),
                                       items: [item], additions: .init(turns: 1))
        let receipt = try app.applyRecovery(plan: plan, edits: [RecoveryEdit(before: before, after: after, additions: [turn])])
        XCTAssertEqual(try loaded(app, "antigravity:n").turns.map(\.id), ["recovered"])
        let applied = try loaded(app, "b")
        XCTAssertNotEqual(storage(applied), storage(other))

        _ = try app.undoRecovery(id: receipt.id)
        XCTAssertEqual(try loaded(app, "antigravity:n").turns, [])
        XCTAssertNotEqual(storage(try loaded(app, "b")), storage(applied))
    }
}

final class AccountingDigestTests: XCTestCase {
    func testFingerprintIsTakenWhenTheReportIsAssembled() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let usage = TokenUsage(total: 42, provenance: .providerReported)
        let step = ActivityModelStep(id: "digest-step", timestamp: now.addingTimeInterval(-5), model: "fixture-model", usage: usage)
        let turn = ActivityTurn(id: "digest-turn", startedAt: now.addingTimeInterval(-10), completedAt: now.addingTimeInterval(-1),
                                usage: usage, modelSteps: [step], modelStepsComplete: true)
        let session = ActivitySession(id: "digest-session", provider: .codex, nativeID: "n", title: "t", projectPath: "/p",
                                      createdAt: now.addingTimeInterval(-10), updatedAt: now, observedAt: now, turns: [turn],
                                      historyComplete: true, source: "fixture")
        let overview = ActivityOverview(generatedAt: now, sessions: [session])
        let report = ActivityAccounting.build(overview: overview, from: now.addingTimeInterval(-3_600), to: now)
        var edited = ActivityAccounting.build(overview: overview, from: now.addingTimeInterval(-3_600), to: now)
        edited.warnings.append("A later note")
        XCTAssertEqual(edited.evidenceDigest, report.evidenceDigest, "Later edits don't change the assembled fingerprint")
        XCTAssertEqual(report.evidenceDigest.count, 64)
        let decoded = try BridgeJSON.decoder.decode(ActivityAccounting.Report.self, from: BridgeJSON.compactEncoder.encode(report))
        XCTAssertEqual(decoded.evidenceDigest, report.evidenceDigest)
        let json = try XCTUnwrap(String(data: BridgeJSON.compactEncoder.encode(report), encoding: .utf8))
        XCTAssertTrue(json.contains("\"evidenceDigest\":\"\(report.evidenceDigest)\""))
        var fixed = report
        fixed.evidenceDigest = "custom"
        XCTAssertEqual(fixed.evidenceDigest, "custom")
        XCTAssertEqual(report.evidenceDigest.count, 64, "Copies don't share an override")
    }
}
