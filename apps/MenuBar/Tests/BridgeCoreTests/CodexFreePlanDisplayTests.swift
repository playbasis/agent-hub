@testable import BridgeCore
import Foundation
import XCTest

/// A Free ChatGPT account: a monthly window, refused models and runs that
/// record their tools only as `exec` wrappers.
final class CodexFreePlanDisplayTests: XCTestCase {
    private let clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let refusal = #"{"type":"error","status":400,"error":{"code":"model_not_found","message":"The 'gpt-x' model is not supported"}}"#

    private func line(_ type: String, _ payload: [String: Any]) -> [String: Any] {
        ["type": type, "payload": payload, "timestamp": ISO8601DateFormatter().string(from: clock)]
    }

    func testThirtyDayWindowIsMonthly() throws {
        let line = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":52,"windowDurationMins":43200},"secondary":null,"planType":"free"}}}"#
        let estimate = try CodexUsageParser.parse(line: line, now: clock)
        XCTAssertEqual(estimate.windows.first?.label, "Monthly limit")
        XCTAssertEqual(ActivityHighlights.windowName("Monthly limit"), "monthly limit")
    }

    func testARefusedRequestIsAFailedTurnWithItsModel() throws {
        for error in [["message": refusal], ["message": "x", "codex_error_info": "model_not_found"]] {
            var cursor = CodexModelStepReader.AuditCursor()
            cursor.consume(line("event_msg", ["type": "task_started", "turn_id": "t"]))
            cursor.consume(line("turn_context", ["turn_id": "t", "model": "gpt-x"]))
            cursor.consume(line("event_msg", ["type": "task_complete", "turn_id": "t", "error": error]))
            let telemetry = cursor.finish()
            XCTAssertEqual(telemetry.turns["t"]?.status, "failed")
            XCTAssertEqual(telemetry.turns["t"]?.failure, .modelUnavailable)

            let session = ActivitySession(id: "codex:s", provider: .codex, nativeID: "s", title: "Codex 01a1a665",
                                          createdAt: clock, updatedAt: clock, source: "test")
            let turn = try XCTUnwrap(CodexActivityParser.enrichModelSteps(session, telemetry: telemetry).turns.first)
            XCTAssertEqual(turn.status, "failed")
            XCTAssertEqual(turn.model, "gpt-x")
        }
        XCTAssertNil(ActivityTurnFailure.reported(NSNull()))
        XCTAssertEqual(ActivityTurnFailure.reported(["message": "stream disconnected"]), .other)
    }

    func testExecWrappersCountOnlyWithoutItemRecords() {
        var transcript = CodexActivityTranscript()
        transcript.consume(line("event_msg", ["type": "task_started", "turn_id": "t"]))
        let call = line("response_item", ["type": "custom_tool_call", "name": "exec", "call_id": "c1",
                                          "input": #"const r = await tools.exec_command({"cmd":"rg --files"});"#])
        transcript.consume(call)
        transcript.consume(call)
        XCTAssertEqual(transcript.turns["t"]?.observedToolCount, 1)
        XCTAssertEqual(transcript.turns["t"]?.observedCategories.values.reduce(0, +), 1)
        XCTAssertEqual(ToolCatalog.wrapperCategory("const a = 1"), "other tools")

        transcript.consume(line("event_msg", ["type": "item_completed", "turn_id": "t",
                                              "item": ["id": "i1", "type": "CommandExecution", "command": "rg --files"]]))
        XCTAssertEqual(transcript.turns["t"]?.observedToolCount, 1)
        XCTAssertEqual(transcript.turns["t"]?.observedCategories.values.reduce(0, +), 1)
    }

    func testAShortFileIsReadWholeAndALongOneKeepsItsWindow() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("window-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(count: 5 * 1_024 * 1_024).write(to: file)
        XCTAssertEqual(CodexActivityCollector.transcriptWindow(path: file.path, preferred: 1_024), 8 * 1_024 * 1_024)
        try Data(count: 9 * 1_024 * 1_024).write(to: file)
        XCTAssertEqual(CodexActivityCollector.transcriptWindow(path: file.path, preferred: 1_024), 1_024)
        XCTAssertEqual(CodexActivityCollector.transcriptWindow(path: nil, preferred: 1_024), 1_024)
    }

    func testOnlyTheLatestOutcomeMarksAModelRefused() {
        func turn(_ id: String, _ model: String, at seconds: Double, refused: Bool) -> ActivityTurn {
            var value = ActivityTurn(id: id, completedAt: clock.addingTimeInterval(seconds),
                                     status: refused ? "failed" : "completed", model: model)
            value.failure = refused ? .modelUnavailable : nil
            return value
        }
        let session = ActivitySession(id: "codex:s", provider: .codex, nativeID: "s", title: "t",
                                      createdAt: clock, updatedAt: clock,
                                      turns: [turn("1", "luna", at: 0, refused: true), turn("2", "luna", at: 60, refused: false),
                                              turn("3", "astra", at: 30, refused: true)], source: "test")
        XCTAssertEqual(CodexModelCatalog.refused(in: [session], now: clock.addingTimeInterval(120)), ["astra"])
        XCTAssertEqual(CodexModelCatalog.refused(in: [session], now: clock.addingTimeInterval(40 * 86_400)), [])
    }
}
