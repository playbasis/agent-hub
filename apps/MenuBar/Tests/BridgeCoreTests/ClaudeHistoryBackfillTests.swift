@testable import BridgeCore
import Foundation
import XCTest

final class ClaudeHistoryBackfillTests: XCTestCase {
    private func line(_ id: String, output: Int, padding: Int = 0) -> String {
        "{\"type\":\"assistant\",\"sessionId\":\"s1\",\"timestamp\":\"2026-12-01T00:00:00Z\",\"requestId\":\"\(id)\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-sonnet-5-6\",\"content\":[{\"type\":\"text\",\"text\":\"\(String(repeating: "x", count: padding))\"}],\"usage\":{\"input_tokens\":1,\"output_tokens\":\(output),\"cache_read_input_tokens\":0,\"cache_creation_input_tokens\":0}}}\n"
    }

    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("claude-backfill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("p"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testALargeTranscriptIsCountedInFullAndAppendsAreAdded() async throws {
        let root = try root()
        let file = root.appendingPathComponent("p/s1.jsonl")
        try Data((line("a", output: 10, padding: 3_000_000) + line("b", output: 20, padding: 3_000_000)).utf8).write(to: file)
        let collector = ClaudeActivityCollector(root: root)
        let first = await collector.collect(now: Date())
        XCTAssertEqual(first.sessions.first?.turns.compactMap(\.usage.output).reduce(0, +), 30)
        XCTAssertEqual(first.sessions.first?.historyComplete, true)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line("c", output: 30).utf8))
        try handle.close()
        let second = await collector.collect(now: Date().addingTimeInterval(120))
        XCTAssertEqual(second.sessions.first?.turns.compactMap(\.usage.output).reduce(0, +), 60)
    }

    func testStoredRequestCopiesAreNeitherPromptsNorResponses() async throws {
        let root = try root()
        let blob = "{\"type\":\"api-request-blob\",\"hash\":\"h\",\"sessionId\":\"s1\",\"message\":{\"role\":\"user\",\"content\":\"copy\"}}\n"
        try Data((line("a", output: 10) + blob + blob.replacingOccurrences(of: "\"user\"", with: "\"assistant\"")).utf8)
            .write(to: root.appendingPathComponent("p/s1.jsonl"))
        let session = await ClaudeActivityCollector(root: root).collect(now: Date()).sessions.first
        XCTAssertEqual(session?.turns.count, 1)
        XCTAssertEqual(session?.historyComplete, true)
    }

    func testTheTitleClaudeChoseNamesTheSession() async throws {
        let root = try root()
        let titles = "{\"type\":\"agent-name\",\"sessionId\":\"s1\",\"agentName\":\"helper\"}\n"
            + "{\"type\":\"ai-title\",\"sessionId\":\"s1\",\"aiTitle\":\"Fix the importer\"}\n"
        let file = root.appendingPathComponent("p/s1.jsonl")
        try Data((titles + line("a", output: 1)).utf8).write(to: file)
        let title = await ClaudeActivityCollector(root: root).collect(now: Date()).sessions.first?.title
        XCTAssertEqual(title, "Fix the importer")
    }

    func testAnUnreadableOldFileDoesNotStayQueued() async throws {
        let root = try root()
        let file = root.appendingPathComponent("p/s1.jsonl")
        try Data(line("a", output: 10).utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90 * 86_400), .posixPermissions: 0], ofItemAtPath: file.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        let collector = ClaudeActivityCollector(root: root, ledger: root.appendingPathComponent("ledger.json"))
        _ = await collector.collect(now: Date())
        await collector.didCommit()
        let next = await collector.collect(now: Date().addingTimeInterval(120))
        XCTAssertFalse(next.health.message.contains("Still reading"))
        XCTAssertFalse(next.health.message.contains("could not be read"))
    }

    func testOlderTranscriptsAreReadOnceAfterTheySave() async throws {
        let root = try root()
        let file = root.appendingPathComponent("p/s1.jsonl")
        try Data(line("a", output: 10).utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90 * 86_400)], ofItemAtPath: file.path)
        let ledger = root.appendingPathComponent("ledger.json")
        let collector = ClaudeActivityCollector(root: root, ledger: ledger)
        let first = await collector.collect(now: Date())
        XCTAssertEqual(first.sessions.count, 1)
        // Not saved yet, so a failed save reads it again.
        let retry = await collector.collect(now: Date().addingTimeInterval(120))
        XCTAssertEqual(retry.sessions.count, 1)
        await collector.didCommit()
        let later = await ClaudeActivityCollector(root: root, ledger: ledger).collect(now: Date())
        XCTAssertEqual(later.sessions.count, 0)
    }
}
