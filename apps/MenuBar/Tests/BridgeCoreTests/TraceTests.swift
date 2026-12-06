@testable import BridgeCore
import Foundation
import XCTest

final class TraceTests: XCTestCase {
    func testProviderProofIsScopedToRunAndChecksTheWholeLedger() throws {
        let store = try ProjectStore(projectPath: makeProject().path)
        func addProof(_ session: String) throws {
            _ = try store.appendTrace(record(provider: .claude, session: session))
            _ = try store.appendTrace(record(provider: .codex, session: session))
            var gemini = record(provider: .gemini, session: session)
            gemini.evidenceProviders = [.claude, .codex]
            _ = try store.appendTrace(gemini)
        }
        try addProof("first")
        XCTAssertTrue(store.currentTraceSummary(forSessionID: "first").dualProviderVerified)
        let noReceipt = store.currentTraceSummary(forSessionID: "second")
        XCTAssertEqual(noReceipt.bridgeSessionID, "second")
        XCTAssertEqual(noReceipt.records, 0)
        XCTAssertFalse(noReceipt.dualProviderVerified)
        _ = try store.appendTrace(record(provider: .claude, session: "second"))
        XCTAssertFalse(store.currentTraceSummary(forSessionID: "second").dualProviderVerified)
        XCTAssertTrue(store.currentTraceSummary(forSessionID: "first").dualProviderVerified)
        _ = try store.appendTrace(record(provider: .codex, session: "second"))
        var coordinator = record(provider: .gemini, session: "second")
        coordinator.evidenceProviders = [.claude, .codex]
        _ = try store.appendTrace(coordinator)
        XCTAssertTrue(store.currentTraceSummary(forSessionID: "second").dualProviderVerified)
        XCTAssertFalse(store.currentTraceSummary().dualProviderVerified, "Project totals do not assert a single-run proof")
        var incomplete = record(provider: .claude, session: "third")
        incomplete.completeness = .partial
        _ = try store.appendTrace(incomplete)
        // An unrelated partial run must not contaminate either completed run.
        XCTAssertTrue(store.currentTraceSummary(forSessionID: "first").dualProviderVerified)
        XCTAssertTrue(store.currentTraceSummary(forSessionID: "second").dualProviderVerified)
        XCTAssertFalse(store.currentTraceSummary(forSessionID: "third").dualProviderVerified)
        XCTAssertFalse(store.currentTraceSummary().dualProviderVerified)
        XCTAssertEqual(store.currentTraceSummary().records, 7)
        XCTAssertEqual(store.currentTraceSummary(forSessionID: "second").records, 3)

        // A broken earlier run still invalidates a later run's proof.
        let valid = try Data(contentsOf: store.traceFile)
        let damaged = String(decoding: valid, as: UTF8.self).replacingOccurrences(of: "success", with: "failure")
        try damaged.write(to: store.traceFile, atomically: true, encoding: .utf8)
        XCTAssertFalse(store.currentTraceSummary(forSessionID: "second").traceVerified)
        XCTAssertFalse(store.currentTraceSummary(forSessionID: "second").dualProviderVerified)
        XCTAssertFalse(store.currentTraceSummary(forSessionID: "first").dualProviderVerified)
        let export = try XCTUnwrap(JSONSerialization.jsonObject(with: store.sanitizedTraceExport()) as? [String: Any])
        let exported = try XCTUnwrap(export["summary"] as? [String: Any])
        XCTAssertEqual(exported["records"] as? Int, 7)
        XCTAssertEqual(exported["trace_verified"] as? Bool, false)
    }

    func testInvalidLedgerCannotClaimProviderProofInSummaryOrExport() throws {
        let store = try ProjectStore(projectPath: makeProject().path)
        _ = try store.appendTrace(record(provider: .claude, session: "fixture"))
        _ = try store.appendTrace(record(provider: .codex, session: "fixture"))
        _ = try store.appendTrace(record(provider: .grok, session: "fixture"))
        var coordinator = record(provider: .grok, session: "fixture")
        coordinator.evidenceProviders = [.claude, .codex, .grok]
        _ = try store.appendTrace(coordinator)
        XCTAssertTrue(store.currentTraceSummary().threeProviderVerified)
        let valid = try Data(contentsOf: store.traceFile)

        for damaged in [valid + Data("incomplete receipt\n".utf8),
                        Data(String(decoding: valid, as: UTF8.self).replacingOccurrences(of: "success", with: "failure").utf8)] {
            try damaged.write(to: store.traceFile, options: .atomic)
            let summary = store.currentTraceSummary()
            XCTAssertFalse(summary.traceVerified)
            XCTAssertFalse(summary.dualProviderVerified)
            XCTAssertFalse(summary.threeProviderVerified)
            XCTAssertFalse(store.verifyTrace())
            let export = try XCTUnwrap(JSONSerialization.jsonObject(with: store.sanitizedTraceExport()) as? [String: Any])
            let exportedSummary = try XCTUnwrap(export["summary"] as? [String: Any])
            XCTAssertEqual(exportedSummary["trace_verified"] as? Bool, false)
            XCTAssertEqual(exportedSummary["dual_provider_verified"] as? Bool, false)
            XCTAssertEqual(exportedSummary["three_provider_verified"] as? Bool, false)
        }
    }

    func testRepeatedTracePollReturnsSameVerifiedRollupAsFreshRead() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(at: project) }
        let baseStore = try ProjectStore(projectPath: project.path)
        var bytes = Data(), previous: String?
        for i in 1...256 {
            var row = record(provider: i.isMultiple(of: 2) ? .claude : .codex, session: "fixture")
            row.sequence = i; row.previousHash = previous; row.recordHash = ""
            row.recordHash = TraceCrypto.digest(Data((previous ?? "").utf8) + (try BridgeJSON.compactEncoder.encode(row)))
            bytes.append(try BridgeJSON.compactEncoder.encode(row)); bytes.append(0x0a)
            previous = row.recordHash
        }
        try bytes.write(to: baseStore.traceFile)
        var reads: [Double] = [], cached: [Double] = []
        for _ in 0..<3 {
            let store = try ProjectStore(projectPath: project.path)
            let t = ProcessInfo.processInfo.systemUptime
            let full = store.currentTraceSummary()
            let checked = ProcessInfo.processInfo.systemUptime
            let repeated = store.currentTraceSummary()
            let end = ProcessInfo.processInfo.systemUptime
            reads.append((checked-t)*1000); cached.append((end-checked)*1000)
            XCTAssertEqual(full.records, 256); XCTAssertTrue(full.traceVerified)
            XCTAssertEqual(repeated, full)
        }
        // Informational, not a machine-specific latency assertion.
        print("Trace summary benchmark: 256 verified receipts; fresh_median_ms=\(reads.sorted()[1]) cached_median_ms=\(cached.sorted()[1])")
    }

    func testPollingReusesVerifiedSummaryUntilLedgerActuallyChanges() throws {
        let project = try makeProject()
        let store = try ProjectStore(projectPath: project.path)
        XCTAssertEqual(store.currentTraceSummary(), store.currentTraceSummary())
        _ = try store.appendTrace(record(provider: .codex, session: "test"))
        let first = store.currentTraceSummary()
        XCTAssertEqual(first.records, 1)
        XCTAssertTrue(first.traceVerified)
        XCTAssertEqual(first, store.currentTraceSummary())
        let bytes = try Data(contentsOf: store.traceFile)
        let malformed = bytes + Data("not a receipt\n".utf8)
        try malformed.write(to: store.traceFile, options: .atomic)
        XCTAssertFalse(store.currentTraceSummary().traceVerified)
        try bytes.write(to: store.traceFile, options: .atomic)
        XCTAssertTrue(store.currentTraceSummary().traceVerified)
        let text = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "success", with: "failure")
        XCTAssertEqual(text.utf8.count, bytes.count)
        try text.write(to: store.traceFile, atomically: false, encoding: .utf8)
        XCTAssertFalse(store.currentTraceSummary().traceVerified)
        try FileManager.default.removeItem(at: store.traceFile)
        XCTAssertEqual(store.currentTraceSummary().records, 0)
    }

    func testTraceIsAppendOnlyHashChainedAndDetectsTampering() throws {
        let project = try makeProject()
        let store = try ProjectStore(projectPath: project.path)
        _ = try store.appendTrace(record(provider: .claude, session: "session"))
        _ = try store.appendTrace(record(provider: .codex, session: "session"))

        XCTAssertTrue(store.verifyTrace())
        XCTAssertEqual(store.traceRecords().map(\.sequence), [1, 2])
        XCTAssertEqual(
            store.traceRecords()[1].previousHash,
            store.traceRecords()[0].recordHash
        )

        var text = try String(contentsOf: store.traceFile, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"outcome\":\"success\"", with: "\"outcome\":\"failure\"")
        try text.write(to: store.traceFile, atomically: true, encoding: .utf8)
        XCTAssertFalse(store.verifyTrace())
    }

    func testTraceSummaryRequiresClaudeCodexAndGemini() throws {
        let project = try makeProject()
        let store = try ProjectStore(projectPath: project.path)
        _ = try store.appendTrace(record(provider: .claude, session: "session"))
        _ = try store.appendTrace(record(provider: .codex, session: "session"))
        XCTAssertFalse(store.currentTraceSummary().dualProviderVerified)
        var gemini = record(provider: .gemini, session: "session")
        gemini.evidenceProviders = [.claude, .codex]
        _ = try store.appendTrace(gemini)
        XCTAssertTrue(store.currentTraceSummary().dualProviderVerified)
        XCTAssertEqual(store.currentTraceSummary().totalTokens, 30)
    }

    func testRedactorRemovesCredentialsAndHomeUser() {
        let redacted = TraceRedactor.redact(
            "Authorization: Bearer abcdefghijklmnop path=/Users/someone/secret api_key=topsecret"
        )
        XCTAssertFalse(redacted.contains("abcdefghijklmnop"))
        XCTAssertFalse(redacted.contains("topsecret"))
        XCTAssertFalse(redacted.contains("/Users/someone"))
    }

    func testLegacyConfigurationGetsSafeTraceDefaults() throws {
        let data = Data("""
        {
          "schema_version":"1.0",
          "server":{"host":"127.0.0.1","port":8742,"bearer_token":"test","max_event_bytes":1024}
        }
        """.utf8)
        let configuration = try BridgeJSON.decoder.decode(BridgeConfiguration.self, from: data)
        XCTAssertTrue(configuration.trace.enabled)
        XCTAssertTrue(configuration.trace.requireDualProvider)
        XCTAssertEqual(configuration.agents.claudeEffort, "high")
        XCTAssertEqual(configuration.agents.codexReasoningEffort, "high")
    }

    private func record(provider: TraceProvider, session: String) -> TraceRecord {
        TraceRecord(
            id: UUID().uuidString,
            sequence: 0,
            timestamp: Date(),
            bridgeSessionID: session,
            turnID: UUID().uuidString,
            eventID: nil,
            provider: provider,
            nativeSessionID: nil,
            nativeTurnID: nil,
            identity: ProviderIdentity(requestedModel: "requested", resolvedModel: "requested"),
            usage: TokenUsage(input: 4, output: 6, total: 10, provenance: .providerReported),
            tools: [],
            durationMilliseconds: 100,
            timeToFirstTokenMilliseconds: nil,
            outcome: "success",
            exitCode: 0,
            completeness: .complete,
            warnings: [],
            budgetReserved: nil,
            budgetRemaining: nil,
            estimatedCostUSD: nil,
            costProvenance: .unavailable,
            adapterVersion: "test/1",
            previousHash: nil,
            recordHash: ""
        )
    }

    private func makeProject() throws -> URL {
        let project = FileManager.default.temporaryDirectory
            .appendingPathComponent("bridge-trace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: project) }
        return project
    }
}
