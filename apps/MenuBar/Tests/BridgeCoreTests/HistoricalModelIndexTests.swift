import Foundation
import XCTest
@testable import BridgeCore

final class HistoricalModelIndexTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func fixture() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func session(_ id: String, _ provider: AgentName, tokens: Int, at: Date? = nil) -> ActivitySession {
        let stamp = at ?? base.addingTimeInterval(-30)
        let usage = TokenUsage(input: tokens, output: 0, total: tokens, provenance: .providerReported)
        let step = ActivityModelStep(id: "step:\(id)", timestamp: stamp, model: "fixture-model", usage: usage)
        let turn = ActivityTurn(id: "turn:\(id)", startedAt: stamp, completedAt: stamp, usage: usage,
                                modelSteps: [step], modelStepsComplete: true)
        return ActivitySession(id: "\(provider.rawValue):\(id)", provider: provider, nativeID: id, title: "fixture",
                               createdAt: base.addingTimeInterval(-90), updatedAt: stamp, observedAt: base.addingTimeInterval(-10),
                               turns: [turn], historyComplete: true, source: "fixture")
    }

    private func collection(_ values: [ActivitySession], at now: Date) -> ActivityCollection {
        ActivityCollection(sessions: values, health: .init(id: "codex", status: "ready", checkedAt: now, message: "fixture"))
    }

    func testArchiveBeyondRosterAndIndependentProviderInvalidation() async throws {
        let folder = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("activity.sqlite")
        let writer = try ActivityDatabase(url: url)
        var claude = session("anchor", .claude, tokens: 7)
        var codex = session("anchor", .codex, tokens: 19)
        // A second harness can reuse a native step ID. A fork within the
        // same harness must not make another billable response appear.
        var fork = codex
        fork.id = "codex:fork"
        fork.nativeID = "fork"
        fork.parentSessionID = codex.id
        fork.createdAt = codex.createdAt.addingTimeInterval(5)
        let crowd = (0..<260).map { session("crowd-\($0)", .codex, tokens: 1) }
        try writer.merge([collection([claude, codex, fork] + crowd, at: base)], now: base)
        XCTAssertEqual(try writer.overview().sessions.count, 250)
        let index = HistoricalModelIndex(database: url)
        let before = try await index.load()
        XCTAssertEqual(before.sessionsScanned, 263)
        XCTAssertEqual(before.rebuiltPartitions, 2)
        XCTAssertEqual(before.observedSteps, 262)
        XCTAssertEqual(before.modelRows.first(where: { $0.id.provider == .codex })?.tokens, 279)
        XCTAssertEqual(before.modelRows.first(where: { $0.id.provider == .claude })?.tokens, 7)

        let full = try ActivityDatabase.savedAccountingOverview(at: url)
        let direct = ActivityAccounting.build(overview: full, from: nil, to: full.generatedAt)
        XCTAssertEqual(before.observedSteps, direct.summary.totalObservedSteps)
        XCTAssertEqual(before.modelRows.compactMap(\.tokens).reduce(0, +), direct.totals.tokensKnown)
        let coldProcess = HistoricalModelIndex(database: url)
        let reused = try await coldProcess.load()
        XCTAssertEqual(reused.rebuiltPartitions, 0, "A fresh instance uses the small persisted projection")
        XCTAssertEqual(reused.modelRows, before.modelRows)

        // Same as-of time and count, different evidence, from a second
        // SQLite connection. Metadata clocks are not cache invalidation.
        let otherWriter = try ActivityDatabase(url: url)
        codex.turns = []
        // Remove the copy too, so an inherited step cannot survive by becoming
        // newly owned in the fork when the original retracts the observation.
        fork.turns = []
        try otherWriter.merge([collection([codex, fork], at: base)], now: base)
        let revised = try await index.load()
        XCTAssertEqual(revised.asOf, before.asOf)
        XCTAssertEqual(revised.rebuiltPartitions, 1)
        XCTAssertEqual(revised.observedSteps, 261)
        XCTAssertEqual(revised.modelRows.first(where: { $0.id.provider == .codex })?.tokens, 260)
        XCTAssertEqual(revised.modelRows.first(where: { $0.id.provider == .claude })?.tokens, 7)
        claude.title = "Renamed"
        try otherWriter.merge([collection([claude], at: base)], now: base)
        let renamed = try await index.load(provider: .claude)
        XCTAssertEqual(renamed.sessionsScanned, 1)
        XCTAssertEqual(renamed.modelRows, revised.modelRows.filter { $0.id.provider == .claude })
    }

    func testClockAdvanceAdmitsFutureEvidenceOnceAndThenReuses() async throws {
        let folder = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("activity.sqlite")
        let writer = try ActivityDatabase(url: url)
        let future = session("later", .codex, tokens: 42, at: base.addingTimeInterval(1))
        try writer.merge([collection([future], at: base)], now: base)
        let index = HistoricalModelIndex(database: url)
        let early = try await index.load()
        XCTAssertEqual(early.observedSteps, 0)
        let after = base.addingTimeInterval(2)
        try writer.merge([collection([], at: after)], now: after)
        let late = try await index.load()
        XCTAssertEqual(late.rebuiltPartitions, 1)
        XCTAssertEqual(late.observedSteps, 1)
        try writer.merge([], now: base.addingTimeInterval(3))
        let fresh = try await index.load()
        XCTAssertEqual(fresh.rebuiltPartitions, 0)
        XCTAssertEqual(fresh.modelRows, late.modelRows)
    }

    func testDifferentDatabaseDoesNotReuseIdenticalProviderRevisions() async throws {
        let folder = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("activity.sqlite")
        let writer = try ActivityDatabase(url: url)
        try writer.merge([collection([session("same", .codex, tokens: 23)], at: base)], now: base)
        let index = HistoricalModelIndex(database: url)
        _ = try await index.load()
        let replacement = folder.appendingPathComponent("replacement.sqlite")
        let next = try ActivityDatabase(url: replacement)
        try next.merge([collection([session("same", .codex, tokens: 99)], at: base)], now: base)
        let reread = try await HistoricalModelIndex(database: replacement).load()
        XCTAssertEqual(reread.rebuiltPartitions, 1)
        XCTAssertEqual(reread.modelRows.first?.tokens, 99)
    }
}
