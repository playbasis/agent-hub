import Foundation
import XCTest
import libzstd
@testable import BridgeCore

final class CodexCompressionTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var plain: URL { root.appendingPathComponent("rollout-test.jsonl") }
    private var compressed: URL { plain.appendingPathExtension("zst") }
    private let clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func frame(_ bytes: Data) throws -> Data {
        var encoded = Data(count: ZSTD_compressBound(bytes.count))
        let count = encoded.withUnsafeMutableBytes { dst in
            bytes.withUnsafeBytes { src in ZSTD_compress(dst.baseAddress, dst.count, src.baseAddress, src.count, 1) }
        }
        guard ZSTD_isError(count) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return Data(encoded.prefix(count))
    }

    private func history(model: String = "gpt-6.3-astra") -> Data {
        Data("""
        {"type":"session_meta","payload":{"cli_version":"0.177.4","id":"example"}}
        {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<skills_instructions>do-not-retain</skills_instructions>"}]}}
        {"type":"event_msg","timestamp":"2026-12-01T00:00:00Z","payload":{"type":"task_started","turn_id":"a","started_at":1796083200}}
        {"type":"turn_context","payload":{"turn_id":"a","model":"\(model)","effort":"high"}}
        {"type":"event_msg","payload":{"type":"item_completed","turn_id":"a","item":{"type":"CommandExecution","id":"item","command":"cat /example/skills/demo/SKILL.md"}}}
        {"type":"event_msg","timestamp":"2026-12-01T00:00:05Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":80,"cached_input_tokens":20,"output_tokens":20,"total_tokens":100},"total_token_usage":{"total_tokens":100}}}}
        {"type":"event_msg","timestamp":"2026-12-01T00:00:06Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":80,"output_tokens":20,"total_tokens":100},"total_token_usage":{"total_tokens":100}}}}
        {"type":"event_msg","timestamp":"2026-12-01T00:00:07Z","payload":{"type":"task_complete","turn_id":"a","completed_at":1796083207}}

        """.utf8)
    }

    func testIncrementalArchiveUsesLogicalOffsetsAndVerifiesBeforePublishing() throws {
        let bytes = history()
        try frame(bytes).write(to: compressed)
        let store = CodexModelStepReader.Store()
        var previous: UInt64 = 0
        for _ in 0..<40 {
            let result = store.read(path: plain.path, deadline: Date().addingTimeInterval(3), maximumBytes: 77)
            XCTAssertLessThanOrEqual(result.bytesRead, 77)
            XCTAssertEqual(result.readOffset, previous + result.bytesRead)
            previous = result.readOffset
            if result.finished {
                XCTAssertEqual(previous, UInt64(bytes.count))
                let turn = try XCTUnwrap(result.turns["a"])
                XCTAssertEqual(turn.modelSteps.count, 1)
                XCTAssertEqual(turn.modelSteps.first?.model, "gpt-6.3-astra")
                XCTAssertEqual(turn.modelSteps.first?.usage.total, 100)
                XCTAssertEqual(turn.modelSteps.first?.usage.cachedInput, 20)
                XCTAssertEqual(turn.modelSteps.first?.evidence, "codex-usage-context-model/1")
                XCTAssertEqual(turn.skills.first?.name, "demo")
                XCTAssertEqual(store.read(path: compressed.path, deadline: Date().addingTimeInterval(1)).bytesRead, 0)
                return
            }
            XCTAssertTrue(result.hitBudget)
            XCTAssertTrue(result.turns.isEmpty)
        }
        XCTFail("Bounded passes must reach verified EOF.")
    }

    func testBothRepresentationsAndTruncationOrReplacement() throws {
        let archive = try frame(history())
        let store = CodexModelStepReader.Store()
        try archive.write(to: compressed)
        func steps() -> CodexModelStepReader.Result { store.read(path: plain.path, deadline: Date().addingTimeInterval(2)) }
        XCTAssertEqual(steps().turns["a"]?.model, "gpt-6.3-astra")
        XCTAssertEqual(CodexActivityTranscript.read(path: plain.path).turns["a"]?.observedToolCount, 1)
        XCTAssertEqual(CodexStartContextReader.read(path: plain.path)?.clientVersion, "0.177.4")
        try history(model: "live-model").write(to: plain)
        XCTAssertEqual(steps().turns["a"]?.model, "live-model")
        XCTAssertEqual(store.read(path: compressed.path, deadline: .distantFuture).turns["a"]?.model, "live-model")
        XCTAssertEqual(CodexActivityTranscript.read(path: plain.path).turns["a"]?.model, "live-model")
        try FileManager.default.removeItem(at: plain)
        for invalid in [Data(archive.dropLast()), archive + archive, Data("invalid".utf8)] {
            try invalid.write(to: compressed, options: .atomic)
            XCTAssertFalse(steps().finished)
            XCTAssertTrue(steps().turns.isEmpty)
            XCTAssertTrue(CodexActivityTranscript.read(path: plain.path).scanTruncated)
        }
        try archive.write(to: compressed, options: .atomic)
        XCTAssertTrue(store.read(path: plain.path, deadline: .distantPast).hitDeadline)
        XCTAssertTrue(store.read(path: plain.path, deadline: .distantFuture, maximumBytes: 100).hitBudget)
        try frame(history(model: "replacement")).write(to: compressed, options: .atomic)
        XCTAssertEqual(steps().turns["a"]?.model, "replacement")
        try FileManager.default.createSymbolicLink(at: plain, withDestinationURL: compressed)
        XCTAssertThrowsError(try CodexRollout(plain.path))
    }

    func testDecoderReadsMultipleBlocksAndChargesDecodedWindow() throws {
        var data = Data()
        for _ in 0..<7500 { data.append(Data((UUID().uuidString + "\n").utf8)) }
        data.append(history())
        try frame(data).write(to: compressed)
        let stream = try CodexRollout(plain.path)
        XCTAssertEqual(stream.size, UInt64(data.count))
        var decoded = Data()
        while let block = try stream.read(upToCount: 4093) { decoded.append(block) }
        XCTAssertEqual(decoded, data)
        XCTAssertEqual(CodexActivityTranscript.read(path: plain.path, maximumBytes: 4096).turns["a"]?.usage.total, 100)
    }

    func testMissingRolloutCannotAuthorizePruningOrDoubleBillAfterReturn() async throws {
        let db = try ActivityDatabase(url: root.appendingPathComponent("test.sqlite"))
        let collector = CodexActivityCollector(configuration: AgentConfiguration(), pagination: CodexDiscoveryPagination())
        let path = plain.path
        func collect(_ now: Date, includeTurn: Bool) async -> ActivityCollection {
            await collector.collect(now: now, knownSessions: []) { method, params in
                let thread: [String: Any] = ["id":"example", "path":path, "createdAt":1796083200, "updatedAt":1796083207]
                switch method {
                case "account/usage/read": return ["summary": [:]]
                case "thread/list": return ["data":params?["ancestorThreadId"] == nil ? [thread] : []]
                case "thread/read": return ["thread":thread]
                case "thread/goal/get": return ["goal":NSNull()]
                case "thread/turns/list": return ["data":includeTurn ? [["id":"a", "status":"completed"]] : []]
                default: XCTFail("unexpected request"); return [:]
                }
            }
        }
        for pass in 0...3 {
            if pass == 0 { try history().write(to: plain) }
            if pass == 1 { try FileManager.default.removeItem(at: plain) }
            if pass == 2 { try frame(history()).write(to: compressed) }
            if pass == 3 {
                let contextOnly = Data("{\"type\":\"turn_context\",\"payload\":{\"turn_id\":\"other\",\"model\":\"unknown\"}}\n".utf8)
                try frame(contextOnly).write(to: compressed, options: .atomic)
            }
            let now = clock.addingTimeInterval(Double(pass))
            let collection = await collect(now, includeTurn: pass == 0)
            if pass > 0 { XCTAssertEqual(collection.sessions.first?.historyComplete, false) }
            if pass == 3 { XCTAssertEqual(collection.sessions.first?.turns.count, 0) }
            if pass == 2 {
                XCTAssertEqual(collection.sessions.first?.turns.first?.toolCount, 1,
                               "Restored metadata must work even before the server projects turn rows.")
            }
            try db.merge([collection], now: now)
            let saved = try XCTUnwrap(db.overview().sessions.first)
            XCTAssertEqual(saved.turns.count, 1)
            XCTAssertEqual(saved.turns.first?.usage.total, 100)
            XCTAssertEqual(saved.turns.first?.modelSteps?.count, 1)
            XCTAssertEqual(saved.turns.first?.toolCount, 1)
        }
    }
}
