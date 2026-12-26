import Foundation
import XCTest
@testable import BridgeCore

/// Cases the 2026-12-25 review found wrong. `scripts/jev_edge_cases.py` covers
/// the wider matrix; these keep the fixes from coming undone without it.
final class LabellingRulesTests: XCTestCase {
    func testCommandsAreLabelledByWhatRan() {
        let cases: [(String, String?)] = [
            ("uv run pytest", "tests"), ("poetry run pytest -q", "tests"), ("bundle exec rspec", "tests"), ("timeout 600 swift test", "tests"),
            ("bun run typecheck", "tests"), ("bunx vitest run", "tests"), ("pnpm playwright test", "tests"), ("cargo clippy -- -D warnings", "tests"),
            ("ruff check .", "tests"), ("prettier --check .", "tests"), ("./gradlew :app:testDebugUnitTest", "tests"), ("go vet ./...", "tests"),
            ("yarn workspace api test", "tests"), ("python3 -m mypy app", "tests"), ("make lint", "tests"), ("docker compose run --rm api pytest", "tests"),
            ("git diff -- src/foo.test.ts", "review"), ("git log --oneline -- scripts/check.sh", "review"), ("jj diff", "review"), ("gh pr diff 12", "review"),
            ("cat package.json 2>&1 | tail -20", "research"), ("cat scripts/check.sh", "research"),
            ("eslint --fix src", nil), ("cargo fmt", nil), ("ruff check --fix .", nil), ("echo \"run pytest later\" > notes.md", nil),
        ]
        for (command, expected) in cases { XCTAssertEqual(CommandClassifier.category(command: command), expected, command) }
        let verifiers = ProjectVerifiers(verifiers: [.init(name: "laps", match: "tools/laps-test.mjs", declaredByOperator: true)])
        XCTAssertEqual(CommandClassifier.category(command: "cat tools/laps-test.mjs", verifiers: verifiers), "research")
    }

    func testCheckOutputIsReadForWhatItSays() {
        let cases: [(String, ShellEdits.Verdict)] = [
            ("✘ Test addsUp() recorded an issue\n✔ 3 tests passed", .failed), ("===== 5 passed, 1 error in 1.20s =====", .failed),
            ("✓ jobs.test.ts > retries 2 failed jobs\nTests  12 passed (12)", .passed),
            ("Executed 0 tests, with 0 failures\n✔ Test run with 342 tests passed", .passed),
            ("Ran 12 tests in 0.3s\n\nOK", .passed), ("** TEST FAILED **", .failed), ("ok  \texample.com/app\t0.3s", .passed),
            (" 30 pass\n 2 fail\nRan 32 tests", .failed), ("00:04 +12 -2: Some tests failed.", .failed), ("✔ No problems found", .passed),
            ("\u{1B}[31msrc/a.ts: error TS2322: no\u{1B}[0m", .failed), ("Failed!  - Failed:     2, Passed:    10", .failed),
        ]
        for (output, expected) in cases { XCTAssertEqual(ShellEdits.verdict(output: output, isError: false), expected, output) }
        XCTAssertEqual(ShellEdits.verdict(output: "The user doesn't want to proceed with this tool use.", isError: true), .unknown)
    }

    func testEditsAreOnlyTheFilesWritten() {
        XCTAssertEqual(ShellEdits.edit(in: "sed -i '' 's/8/16/' src/config.js && node tools/laps-test.mjs")?.files, ["src/config.js"])
        XCTAssertNil(ShellEdits.edit(in: "rg \"=> utils.format\" src"))
        XCTAssertNil(ShellEdits.edit(in: "node -e \"a.map(x => x.name)\""))
    }

    func testLimitsAndRefusalsAreNotOrdinaryErrors() {
        for text in ["You've hit your usage limit.", "insufficient_quota: You exceeded your current quota", "You have reached your weekly limit · resets Tue 9am"] {
            XCTAssertTrue(EventNormalizer.containsRateLimit(text), text)
        }
        for text in ["Recursion limit reached: 1000", "The server resets at midnight, per the README."] { XCTAssertFalse(EventNormalizer.containsRateLimit(text), text) }
        XCTAssertTrue(GrokRunner.namesARefusedTool("Tool call rejected by permission rules: Bash(rm -rf)"))
        XCTAssertFalse(GrokRunner.namesARefusedTool("bash: ./run.sh: Permission denied"))
    }

    func testAMistypedAgentIsRefused() throws {
        XCTAssertEqual(try AgentName.requested(nil), .claude)
        XCTAssertEqual(try AgentName.requested("Grok"), .grok)
        XCTAssertThrowsError(try AgentName.requested("gemini"))
    }

    func testARedactorStillRemovesSecrets() {
        let text = TraceRedactor.redact("Bearer abc.def token=hunter2 sk-" + "abcdefghijklmnopqrst /Users/someone/x")
        XCTAssertEqual(text, "[REDACTED] [REDACTED] [REDACTED] /Users/[REDACTED]/x")
    }

    func testACopiedClaudeRequestIsCountedForOneSession() {
        func session(_ name: String, start: Double) -> ActivitySession {
            let id = "claude:\(name)", at = Date(timeIntervalSince1970: start)
            return ActivitySession(id: id, provider: .claude, nativeID: name, title: name, createdAt: at, updatedAt: at, observedAt: at,
                                   turns: [ActivityTurn(id: "\(id):claude-request:req_1", startedAt: at,
                                                        usage: TokenUsage(total: 100, provenance: .providerReported))], source: "test")
        }
        let sessions = [session("resumed", start: 200), session("first", start: 100)]
        let owned = ActivityAnalytics.ownedTurnsBySession(in: sessions)
        XCTAssertEqual(owned["claude:first"]?.count, 1)
        XCTAssertEqual(owned["claude:resumed"]?.count, 0)
        XCTAssertEqual(ActivityMetrics.uniqueTurns(sessions).count, 1)
    }

    func testAChildThatOutlivesItsParentCannotHangTheTurn() async throws {
        let started = Date()
        let output = try await ProcessRunner.run(executable: "/bin/sh", arguments: ["-c", "sleep 20 & echo done"],
            currentDirectory: FileManager.default.temporaryDirectory, stdin: "", timeoutSeconds: 30, maximumOutputCharacters: 1_000)
        XCTAssertEqual(output.stdout, "done\n")
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }
}
