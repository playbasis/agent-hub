import Foundation
import XCTest
import libzstd
@testable import BridgeCore

final class CodexOutcomeRolloutTests: XCTestCase {
    private let id = "10000000-0000-4000-8000-000000000001"
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var plain: URL { root.appendingPathComponent("rollout-example-\(id).jsonl") }
    private var archive: URL { plain.appendingPathExtension("zst") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func compress(_ bytes: Data) throws -> Data {
        var frame = Data(count: ZSTD_compressBound(bytes.count))
        let length = frame.withUnsafeMutableBytes { buffer in
            bytes.withUnsafeBytes { source in
                ZSTD_compress(buffer.baseAddress, buffer.count, source.baseAddress, source.count, 1)
            }
        }
        guard ZSTD_isError(length) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return Data(frame.prefix(length))
    }

    private func fixture(_ model: String) -> Data {
        Data("""
        {"type":"turn_context","timestamp":"2026-01-01T00:00:00Z","payload":{"turn_id":"t","model":"\(model)"}}
        {"type":"event_msg","timestamp":"2026-01-01T00:00:10Z","payload":{"type":"item_completed","turn_id":"t","item":{"id":"c","type":"CommandExecution","command":"swift test","exit_code":1,"status":"failed"}}}

        """.utf8)
    }

    private func project() -> ProjectAnalysis {
        let session = ActivitySession(id: "codex:\(id)", provider: .codex, nativeID: id, title: "Fixture",
                                      projectPath: "/example/project", createdAt: .now, updatedAt: .now, source: "test")
        return ProjectAnalyzer.analyze(sessions: [session], project: "/example/project", claudeRoot: root, codexRoot: root)
    }

    private func telemetry() -> AgentTelemetry {
        CodexTranscriptReader.telemetry(sessionID: id, turnID: "t", startedAt: Date(timeIntervalSince1970: 0), root: root)
    }

    func testCompressedOutcomeAndPostRunProbePreferTheSingleLiveCopy() throws {
        let bytes = fixture("archive-model")
        try compress(bytes).write(to: archive)
        let result = project()
        XCTAssertEqual(result.codexAnalysed, 1)
        XCTAssertEqual(result.checks.first?.failed, 1)
        XCTAssertFalse(result.isPartial)
        XCTAssertEqual(telemetry().identity.resolvedModel, "archive-model")
        let fromLogicalPath = try XCTUnwrap(TranscriptFindings.analyzeCodex(url: plain, sessionID: id, project: nil))
        try fixture("current-model").write(to: plain)
        XCTAssertEqual(ProjectAnalyzer.codexIndex(root: root)[id]?.resolvingSymlinksInPath(), plain.resolvingSymlinksInPath())
        XCTAssertEqual(telemetry().identity.resolvedModel, "current-model")
        XCTAssertEqual(project().checks.first?.runs, 1)
        XCTAssertEqual(TranscriptFindings.analyzeCodex(url: plain, sessionID: id, project: nil), fromLogicalPath)
    }

    func testDecodedBudgetAndCorruptArchiveCannotClaimCompleteResults() throws {
        let bytes = fixture("example")
        let frame = try compress(bytes + Data(repeating: 0x20, count: 200_000))
        try frame.write(to: archive)
        let file = try CodexRollout(archive.path)
        let result = try XCTUnwrap(TranscriptFindings.analyzeCodex(file: file, sessionID: id, project: nil, byteLimit: bytes.count))
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(file.offset, UInt64(bytes.count))
        XCTAssertEqual(result.checks.first?.failed, 1)
        try Data(frame.dropLast()).write(to: archive, options: .atomic)
        XCTAssertNil(TranscriptFindings.analyzeCodex(url: archive, sessionID: id, project: nil))
        XCTAssertNil(telemetry().nativeTurnID)
        let damaged = project()
        XCTAssertEqual(damaged.codexAnalysed, 0)
        XCTAssertTrue(damaged.isPartial)
        XCTAssertTrue(damaged.checks.isEmpty)
    }

    func testPostRunProbeRefusesOversizeCompressedTailAndDoesNotReuseCachedOutcome() throws {
        let bytes = fixture("example")
        try compress(bytes).write(to: archive)
        XCTAssertEqual(project().checks.first?.failed, 1)
        let oversized = try compress(bytes + Data(repeating: 0x20, count: 8 * 1_024 * 1_024))
        try oversized.write(to: archive, options: .atomic)
        let probe = telemetry()
        XCTAssertNil(probe.nativeTurnID)
        XCTAssertTrue(probe.warnings.contains { $0.contains("budget") })
        try Data(oversized.dropLast()).write(to: archive, options: .atomic)
        let result = project()
        XCTAssertTrue(result.isPartial)
        XCTAssertEqual(result.codexAnalysed, 0)
        XCTAssertTrue(result.checks.isEmpty)
    }
}
