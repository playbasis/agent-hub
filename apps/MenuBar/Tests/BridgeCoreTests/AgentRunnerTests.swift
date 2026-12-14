@testable import BridgeCore
import Foundation
import XCTest

final class AgentRunnerTests: XCTestCase {
    func testClaudeRunnerUsesBoundedJSONModeAndSurfacesAuthenticationFailure() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bridge-claude-runner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let executable = directory.appendingPathComponent("fake-claude")
        let script = """
        #!/bin/sh
        case "$*" in
          *"--output-format json"*) ;;
          *) echo "expected --output-format json" >&2; exit 64 ;;
        esac
        case "$*" in
          *"--model sonnet"*) ;;
          *) echo "expected --model sonnet" >&2; exit 65 ;;
        esac
        case "$*" in
          *"--safe-mode"*"--no-chrome"*) ;;
          *) echo "expected isolated mode" >&2; exit 66 ;;
        esac
        printf '%s\\n' \
          '{"type":"result","is_error":true,"result":"OAuth access token has expired. Re-authenticate to continue.","session_id":"test-session"}'
        exit 1
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: executable.path
        )

        var configuration = AgentConfiguration()
        configuration.claudeCommand = executable.path
        configuration.subprocessTimeoutSeconds = 2
        let result = try await ClaudeRunner(configuration: configuration).run(
            project: directory,
            prompt: "probe",
            nativeSessionID: nil,
            bridgeSessionID: "test-bridge"
        )

        XCTAssertFalse(result.success)
        XCTAssertEqual(result.sessionID, "test-session")
        XCTAssertEqual(
            result.error,
            "OAuth access token has expired. Re-authenticate to continue."
        )
        XCTAssertEqual(result.diagnostics["timed_out"], .bool(false))
    }

    func testCoordinationPreflightRequiresBothLiveAgents() async throws {
        let directory = try makeExecutableDirectory()
        let claude = directory.appendingPathComponent("claude")
        let codex = directory.appendingPathComponent("codex")
        try writeExecutable(
            """
            #!/bin/sh
            printf '%s\\n' \
              '{"type":"result","is_error":false,"result":"CLAUDE_READY","session_id":"claude-session"}'
            """,
            to: claude
        )
        try writeExecutable(
            """
            #!/bin/sh
            printf '%s\\n' '{"type":"thread.started","thread_id":"codex-thread"}'
            printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"CODEX_READY"}}'
            """,
            to: codex
        )
        var configuration = AgentConfiguration()
        configuration.claudeCommand = claude.path
        configuration.codexCommand = codex.path

        try await CoordinationAgentPreflight.requireReady(
            configuration: configuration
        )
    }

    func testCodexRunnerIgnoresUserConfigurationAndRules() async throws {
        let directory = try makeExecutableDirectory()
        let codex = directory.appendingPathComponent("codex")
        try writeExecutable(
            """
            #!/bin/sh
            case "$*" in
              *"--ignore-user-config"*"--ignore-rules"*) ;;
              *) echo "expected isolated Codex flags" >&2; exit 66 ;;
            esac
            printf '%s\\n' '{"type":"thread.started","thread_id":"codex-session"}'
            printf '%s\\n' \
              '{"type":"item.completed","item":{"type":"agent_message","text":"CODEX_ISOLATED"}}'
            """,
            to: codex
        )
        var configuration = AgentConfiguration()
        configuration.codexCommand = codex.path

        let result = try await CodexRunner(configuration: configuration).run(
            project: directory,
            prompt: "probe",
            nativeSessionID: nil,
            bridgeSessionID: "test-bridge"
        )

        XCTAssertTrue(result.success)
        XCTAssertEqual(result.sessionID, "codex-session")
        XCTAssertEqual(result.output, "CODEX_ISOLATED")
    }

    func testAppServerClosingStdinDuringHandshakeReturnsError() async throws {
        let directory = try makeExecutableDirectory()
        let codex = directory.appendingPathComponent("codex")
        try writeExecutable("""
            #!/bin/sh
            read -r request
            exec 0<&-
            echo '{"id":1,"result":{}}'
            exec /bin/sleep 1
            """, to: codex)
        do {
            let session = try await CodexAppServerSession(executable: codex, currentDirectory: directory)
            session.close()
            XCTFail("A closed app-server pipe must fail the handshake")
        } catch let error as CodexAppServerSession.RPCError {
            XCTAssertFalse(error.message.contains("in time"))
        }
    }

    func testGPT62LaunchAndResumePreserveRequestedAndReportedTelemetry() async throws {
        let directory = try makeExecutableDirectory()
        let codex = directory.appendingPathComponent("codex")
        for model in [CodexModelPresets.sol62, CodexModelPresets.astra62] {
            try writeExecutable(
                """
                #!/bin/sh
                if [ "$1" = app-server ]; then printf '%s\\n' '{"id":2,"result":{}}'; exit 0; fi
                /bin/cat >/dev/null
                case "$*" in
                  *'--model \(model)'*'model_reasoning_effort="xhigh"'*) ;;
                  *) exit 64 ;;
                esac
                if [ "$2" = resume ]; then
                  case "$*" in *'sandbox_mode="read-only"'*'fixture-thread -') ;; *) exit 65 ;; esac
                  turn=second
                else
                  turn=first
                  printf '%s\\n' '{"type":"thread.started","thread_id":"fixture-thread"}'
                fi
                printf '{"type":"turn.started","turn_id":"%s","model":"\(model)","effort":"xhigh"}\\n' "$turn"
                printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"OK","model":"not-a-model","usage":{"total_tokens":999}}}'
                printf '{"type":"turn.completed","service_tier":%s,"usage":{"input_tokens":20,"cached_input_tokens":5,"cache_write_input_tokens":2,"output_tokens":7,"reasoning_output_tokens":3,"total_tokens":27}}\\n' "$([ "$turn" = first ] && printf '"ultrafast"' || printf null)"
                """, to: codex)
            var config = AgentConfiguration()
            config.codexCommand = codex.path
            config.codexModel = model
            config.codexReasoningEffort = "xhigh"
            config.codexSandbox = "read-only"
            let runner = CodexRunner(configuration: config)
            let first = try await runner.run(project: directory, prompt: "fixture", nativeSessionID: nil, bridgeSessionID: "fixture")
            let second = try await runner.run(project: directory, prompt: "fixture", nativeSessionID: first.sessionID, bridgeSessionID: "fixture")
            for result in [first, second] {
                XCTAssertTrue(result.success)
                XCTAssertEqual(result.sessionID, "fixture-thread")
                XCTAssertEqual(result.telemetry.identity.requestedModel, model)
                XCTAssertEqual(result.telemetry.identity.resolvedModel, model)
                XCTAssertEqual(result.telemetry.identity.requestedEffort, "xhigh")
                XCTAssertEqual(result.telemetry.identity.resolvedEffort, "xhigh")
                XCTAssertEqual(result.telemetry.usage.total, 27)
                XCTAssertEqual(result.telemetry.usage.cachedInput, 5)
                XCTAssertEqual(result.telemetry.usage.cacheWriteInput, 2)
                XCTAssertEqual(result.telemetry.usage.reasoning, 3)
            }
            XCTAssertEqual(first.telemetry.nativeTurnID, "first")
            XCTAssertEqual(first.telemetry.identity.serviceTier, "ultrafast")
            XCTAssertEqual(second.telemetry.nativeTurnID, "second")
            XCTAssertNil(second.telemetry.identity.serviceTier)
        }
    }

    func testNativeGPT62LaunchAndResumeThroughHubAdapter() async throws {
        guard ProcessInfo.processInfo.environment["HUB_VERIFY_CODEX_62"] == "1" else {
            throw XCTSkip("Explicit opt-in only: creates two disposable Codex threads and performs four read-only turns.")
        }
        let directory = try makeExecutableDirectory()
        for model in [CodexModelPresets.sol62, CodexModelPresets.astra62] {
            var config = AgentConfiguration()
            config.codexModel = model
            config.codexReasoningEffort = "low"
            config.codexSandbox = "read-only"
            config.codexSkipGitRepositoryCheck = true
            config.subprocessTimeoutSeconds = 45
            let runner = CodexRunner(configuration: config)
            let first = try await runner.run(project: directory, prompt: "Reply only with HUB_PROBE. Do not use tools.", nativeSessionID: nil, bridgeSessionID: "model-62-smoke")
            XCTAssertTrue(first.success, "\(model) launch failed: \(first.error.map { String($0.prefix(350)) } ?? "Unknown")")
            let session = try XCTUnwrap(first.sessionID)
            let second = try await runner.run(project: directory, prompt: "Reply only with HUB_RESUME. Do not use tools.", nativeSessionID: session, bridgeSessionID: "model-62-smoke")
            XCTAssertTrue(second.success, "\(model) resume failed: \(second.error.map { String($0.prefix(350)) } ?? "Unknown")")
            XCTAssertEqual(second.sessionID, session)
            let firstTurn = try XCTUnwrap(first.telemetry.nativeTurnID)
            let resumedTurn = try XCTUnwrap(second.telemetry.nativeTurnID)
            XCTAssertNotEqual(firstTurn, resumedTurn)
            for (phase, result) in [("launch", first), ("resume", second)] {
                let identity = result.telemetry.identity
                XCTAssertEqual(identity.requestedModel, model)
                XCTAssertEqual(identity.resolvedModel, model)
                XCTAssertEqual(identity.requestedEffort, "low")
                XCTAssertEqual(identity.resolvedEffort, "low")
                XCTAssertGreaterThan(result.telemetry.usage.total ?? 0, 0)
                print("HUB_CODEX_62 \(phase) \(model) effort=\(identity.resolvedEffort ?? "unreported") speed=\(identity.serviceTier ?? "unreported") tokens=\(result.telemetry.usage.total ?? 0)")
            }
        }
    }

    func testResumeTranscriptDoesNotBorrowPreviousSpeedEffortOrUsage() throws {
        let fixture = """
        {"type":"turn_context","timestamp":"2026-11-21T03:00:00Z","payload":{"turn_id":"old","model":"gpt-6.2-astra","effort":"max","service_tier":"ultrafast"}}
        {"type":"event_msg","payload":{"type":"token_count","turn_id":"old","info":{"last_token_usage":{"total_tokens":10000}}}}
        {"type":"turn_context","timestamp":"2026-11-21T04:00:00Z","payload":{"turn_id":"new","model":"gpt-6.2-sol","effort":"low"}}
        {"type":"event_msg","payload":{"type":"token_count","turn_id":"new","info":{"last_token_usage":{"total_tokens":5},"total_token_usage":{"total_tokens":10005}}}}
        {"type":"turn_context","timestamp":"2026-11-21T05:00:00Z","payload":{"turn_id":"other","model":"gpt-6.2-astra","effort":"max","speed":"fast"}}
        """
        let startedAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-21T03:59:00Z"))
        let lines = Data(fixture.utf8).split(separator: 0x0a)[...]
        let result = CodexTranscriptReader.telemetry(lines: lines, turnID: "new", startedAt: startedAt)
        XCTAssertEqual(result.nativeTurnID, "new")
        XCTAssertEqual(result.identity.resolvedModel, CodexModelPresets.sol62)
        XCTAssertEqual(result.identity.resolvedEffort, "low")
        XCTAssertNil(result.identity.serviceTier)
        XCTAssertNil(result.usage.total, "Neither cumulative usage nor the last checkpoint is a turn total")
        let noMatch = CodexTranscriptReader.telemetry(lines: lines, turnID: "old", startedAt: startedAt)
        XCTAssertNil(noMatch.nativeTurnID)
        XCTAssertNil(noMatch.identity.resolvedModel)
    }

    func testCoordinationPreflightStopsBeforeCodexWhenClaudeAuthFails() async throws {
        let directory = try makeExecutableDirectory()
        let claude = directory.appendingPathComponent("claude")
        let codex = directory.appendingPathComponent("codex")
        let codexMarker = directory.appendingPathComponent("codex-was-run")
        try writeExecutable(
            """
            #!/bin/sh
            printf '%s\\n' \
              '{"type":"result","is_error":true,"result":"OAuth access token has expired. Re-authenticate to continue.","session_id":"claude-session"}'
            exit 1
            """,
            to: claude
        )
        try writeExecutable(
            """
            #!/bin/sh
            touch "\(codexMarker.path)"
            printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"CODEX_READY"}}'
            """,
            to: codex
        )
        var configuration = AgentConfiguration()
        configuration.claudeCommand = claude.path
        configuration.codexCommand = codex.path

        do {
            try await CoordinationAgentPreflight.requireReady(
                configuration: configuration
            )
            XCTFail("Expected the expired Claude credential to fail preflight")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Claude live preflight failed"))
            XCTAssertTrue(error.localizedDescription.contains("OAuth access token has expired"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: codexMarker.path))
    }

    private func makeExecutableDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bridge-agent-preflight-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func writeExecutable(_ script: String, to url: URL) throws {
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }
}
