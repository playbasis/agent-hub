import Darwin
import Foundation
import XCTest
@testable import BridgeCore

final class ProjectMemoryTranscriptInspectionTests: XCTestCase {
    private typealias Inspector = ProjectMemoryTranscriptInspection
    private let id = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private let other = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    private let date = "2026-11-29T01:00:00Z"

    private func temp() throws -> URL {
        // Foundation may abbreviate /private/var even after resolving symlinks.
        // The production reader deliberately rejects symlink path components.
        let resolved = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func codexHeader(_ identifier: UUID) -> String {
        #"{"type":"session_meta","payload":{"id":"\#(identifier.uuidString)"}}"#
    }
    private func codex(_ text: String, session: UUID? = nil, channel: String = "final") throws -> String {
        var row: [String: Any] = [
            "timestamp": date, "type": "response_item",
            "payload": ["type": "message", "role": "assistant", "phase": channel,
                        "content": [["type": "output_text", "text": text]]]
        ]
        if let session { row["session_id"] = session.uuidString }
        return String(decoding: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys), as: UTF8.self)
    }
    private func claude(_ content: Any, id: UUID? = nil, meta: Bool = false, compacted: Bool = false) throws -> String {
        var row: [String: Any] = ["timestamp": date, "type": "user", "isMeta": meta, "isCompactSummary": compacted,
                                  "message": ["role": "user", "content": content]]
        if let id { row["sessionId"] = id.uuidString }
        return String(decoding: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys), as: UTF8.self)
    }
    private func profile(_ url: URL, first: String, provider: Inspector.Provider = .codex) throws -> ProjectProfile {
        var value = try JSONDecoder().decode(ProjectProfile.self, from: Data(#"{"schema":"project-profile/1","project":"/synthetic","name":"Synthetic","production":[],"memoryProjectID":"pilot"}"#.utf8))
        value.transcriptApprovals = [.init(id: "pilot-source", provider: provider, sessionID: id,
                                           path: url.path, firstRecordDigest: TraceCrypto.digest(first))]
        return value
    }
    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
    private func inspect(_ profile: ProjectProfile, after: Inspector.Cursor? = nil) -> Inspector.Reading {
        Inspector.inspect(profile: profile, approvalID: "pilot-source", after: after)
    }

    func testCodexMetadataNoPayloadAndQuoteDoesNotBecomeDecisionOrReceipt() throws {
        let url = try temp().appendingPathComponent("codex.jsonl"), header = codexHeader(id)
        let quote = try codex("Owner said: “approved the move” PRIVATE-PAYLOAD")
        let proposal = try codex("We should move the database.")
        let secret = try codex("Approved. password=EXAMPLE_SENSITIVE_VALUE")
        let hidden = try codex("We approved it", channel: "analysis")
        let content = [header, quote, proposal, secret, hidden, #"{"type":"event_msg","payload":{"type":"token_count"}}"#, "not JSON", try codex("We observed a successful readback.")].joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: url)
        let p = try profile(url, first: header)
        let result = inspect(p)
        XCTAssertEqual(result.state, .caughtUp)
        XCTAssertEqual(result.mentions.map(\.hint), [.quotation, .proposal, .observation])
        XCTAssertEqual(result.mentions.map(\.line), [2, 3, 8])
        let first = try XCTUnwrap(result.mentions.first)
        XCTAssertEqual(first.byteOffset, header.utf8.count + 1)
        XCTAssertEqual(first.recordedAt, ISO8601.date(date))
        XCTAssertEqual(result.unreadableRecords, 1)
        XCTAssertEqual(result, inspect(p))
        let json = try BridgeJSON.encoder.encode(result)
        let serialized = String(decoding: json, as: UTF8.self)
        for forbidden in ["PRIVATE-PAYLOAD", "EXAMPLE_SENSITIVE_VALUE", "move the database", "receiptDigest", "confirmedDecision"] {
            XCTAssertFalse(serialized.contains(forbidden))
        }
        XCTAssertEqual(try BridgeJSON.decoder.decode(Inspector.Reading.self, from: json), result)
    }

    func testIncompleteLineAdvancesOnlyAfterNewlineAndNeverReemits() throws {
        let url = try temp().appendingPathComponent("append.jsonl"), header = codexHeader(id)
        let first = try codex("Recorded first outcome."), second = try codex("Recorded second outcome.")
        try Data("\(header)\n\(first)\n\(second)".utf8).write(to: url)
        let p = try profile(url, first: header)
        let reading = inspect(p)
        XCTAssertEqual(reading.state, .awaitingLine)
        XCTAssertEqual(reading.mentions.map(\.line), [2])
        let cursor = try XCTUnwrap(reading.cursor)
        try append("\n", to: url)
        let following = inspect(p, after: cursor)
        XCTAssertEqual(following.state, .caughtUp)
        XCTAssertEqual(following.mentions.map(\.line), [3])
        let caughtUp = inspect(p, after: try XCTUnwrap(following.cursor))
        XCTAssertTrue(caughtUp.mentions.isEmpty)
        XCTAssertEqual(caughtUp.cursor, following.cursor)
    }

    func testRepeatedQuotesAreOnlyDistinctMessageLocators() throws {
        let url = try temp().appendingPathComponent("quotes.jsonl"), header = codexHeader(id)
        let echo = try codex("> Operator approved this deployment, says the recap.")
        let content = ([header] + Array(repeating: echo, count: 10)).joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: url)
        let p = try profile(url, first: header)
        let result = inspect(p)
        XCTAssertEqual(Set(result.mentions.map(\.hint)), [.quotation])
        XCTAssertEqual(Set(result.mentions.map(\.id)).count, 10)
        XCTAssertEqual(result.mentions.map(\.line), Array(2...11))
        XCTAssertTrue(inspect(p, after: try XCTUnwrap(result.cursor)).mentions.isEmpty)
    }

    func testDistinctWrongScopeWrongSessionChangedAndMissing() throws {
        let url = try temp().appendingPathComponent("scope.jsonl"), header = codexHeader(id)
        let first = try codex("Recorded first outcome.")
        try Data("\(header)\n\(first)\n".utf8).write(to: url)
        let p = try profile(url, first: header)
        let cursor = try XCTUnwrap(inspect(p).cursor)
        var different = p; different.memoryProjectID = "different"
        XCTAssertEqual(inspect(different, after: cursor).state, .unauthorized)
        different = p; different.transcriptApprovals = []
        XCTAssertEqual(inspect(different).state, .unauthorized)
        try append(codex("Selected unrelated option.", session: other) + "\n", to: url)
        let wrong = inspect(p, after: cursor)
        XCTAssertEqual(wrong.state, .wrongSession)
        XCTAssertTrue(wrong.mentions.isEmpty)
        XCTAssertNil(wrong.cursor)
        try Data("\(header)\n\(try codex("Started instead."))\n".utf8).write(to: url)
        XCTAssertEqual(inspect(p, after: cursor).state, .changed)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(inspect(p).state, .missing)
        let wrongHeader = codexHeader(other)
        try Data("\(wrongHeader)\n".utf8).write(to: url)
        XCTAssertEqual(inspect(p).state, .changed)
        XCTAssertEqual(inspect(try profile(url, first: wrongHeader)).state, .wrongSession)
    }

    func testClaudeRequiresExactIdentityAndOnlyVisibleNonToolText() throws {
        let url = try temp().appendingPathComponent("claude.jsonl")
        let first = try claude("Observed result.", id: id)
        let rows = [first,
                    try claude("Decided to deploy.", meta: true),
                    try claude("The operator approved everything.", id: id, compacted: true),
                    try claude("Decided to deploy with no identity."),
                    try claude([["type": "tool_result", "text": "Decided"]], id: id),
                    try claude([["type": "text", "text": "Bearer"], ["type": "text", "text": "secret_example_token"]], id: id),
                    try claude("Decided what to test next.", id: id)]
        try Data((rows.joined(separator: "\n") + "\n").utf8).write(to: url)
        let p = try profile(url, first: first, provider: .claude)
        let reading = inspect(p)
        XCTAssertEqual(reading.provider, .claude)
        XCTAssertEqual(reading.mentions.map(\.speaker), [.user, .user])
        XCTAssertEqual(reading.mentions.map(\.hint), [.observation, .decisionLanguage])
        XCTAssertEqual(reading.mentions.map(\.line), [1, 7])
        let wrong = try claude("Recorded something else.", id: other)
        try append(wrong + "\n", to: url)
        XCTAssertEqual(inspect(p, after: reading.cursor).state, .wrongSession)
    }

    func testBoundedBatchAndUnsafeSource() throws {
        let directory = try temp(), url = directory.appendingPathComponent("many.jsonl"), header = codexHeader(id)
        let item = try codex("Recorded one line.")
        try Data((([header] + Array(repeating: item, count: 150)).joined(separator: "\n") + "\n").utf8).write(to: url)
        let p = try profile(url, first: header)
        let page = inspect(p)
        XCTAssertEqual(page.state, .moreToRead)
        XCTAssertEqual(page.mentions.count, 127)
        let remainder = inspect(p, after: try XCTUnwrap(page.cursor))
        XCTAssertEqual(remainder.state, .caughtUp)
        let all = page.mentions + remainder.mentions
        XCTAssertEqual(Set(all.map(\.id)).count, 150)
        XCTAssertEqual(all.map(\.line), Array(2...151))
        let link = directory.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertEqual(inspect(try profile(link, first: header)).state, .unreadable)
        var duplicate = p
        try duplicate.transcriptApprovals?.append(XCTUnwrap(p.transcriptApprovals?.first))
        XCTAssertThrowsError(try duplicate.validate())
    }
}
