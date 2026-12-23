@testable import BridgeCore
import Foundation
import XCTest

/// Every name in `tests/fixtures/observed-labels.json` was seen in a real
/// agent history. `make audit-labels` finds new ones; this is where one fails
/// until it has a label.
final class ObservedLabelTests: XCTestCase {
    private func observed() throws -> [String: [String]] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("tests/fixtures/observed-labels.json"))
        return try JSONDecoder().decode([String: [String]].self, from: data)
    }

    func testEveryObservedToolHasACategory() throws {
        let tools = try XCTUnwrap(observed()["tools"])
        XCTAssertGreaterThan(tools.count, 150)
        XCTAssertEqual(tools.filter { ToolCatalog.category($0) == nil }, [], "add these to ToolCatalog")
    }

    func testEveryObservedClaudeRecordIsReadOrDeliberatelyNot() throws {
        let known = ClaudeActivityParser.readRecordTypes.union(ClaudeActivityParser.unusedRecordTypes)
            .union(ClaudeActivityParser.ignoredRecordTypes)
        XCTAssertEqual(try XCTUnwrap(observed()["claude_records"]).filter { !known.contains($0) }, [],
                       "read the record in ClaudeActivityParser or list why not")
    }

    func testEveryObservedModelReadsAsAName() throws {
        for entry in try XCTUnwrap(observed()["models"]) {
            let id = String(entry.drop { $0 != ":" }.dropFirst())
            let name = ModelNaming.display(id)
            XCTAssertNotEqual(name, id, entry)
            XCTAssertNotEqual(name, "Unknown model", entry)
        }
    }

    func testWrappersAndProviderNamesShareTheTable() {
        XCTAssertEqual(ToolCatalog.category("mcp__ccd_session__start_session"), "delegation")
        XCTAssertEqual(ToolCatalog.category("mcp__anything__get_something_new"), "inspection")
        XCTAssertNil(ToolCatalog.category("mcp__anything__frobnicate"))
        XCTAssertEqual(ToolCatalog.wrapperCategory("await tools.apply_patch(patch); await tools.exec_command({cmd:\"ls\"})"), "implementation")
        XCTAssertEqual(ToolCatalog.wrapperCategory("await tools.web__run({})"), "research")
        XCTAssertEqual(ToolCatalog.wrapperCategory("const a = 1"), "other tools")
    }

    func testClaudeThinkingTokensAreReasoning() {
        let usage = ClaudeActivityParser.mergeUsage(["input_tokens": 5, "output_tokens": 40,
            "output_tokens_details": ["thinking_tokens": 25]], previous: TokenUsage())
        XCTAssertEqual(usage.reasoning, 25)
    }

    func testAReplayedTurnTakesTheThreadsModel() {
        var cursor = CodexModelStepReader.AuditCursor()
        cursor.consume(["type": "session_meta", "payload": ["id": "s"]])
        cursor.consume(["type": "event_msg", "payload": ["type": "task_started", "turn_id": "rollout-2"]])
        cursor.consume(["type": "event_msg", "payload": ["type": "thread_settings_applied",
                                                         "thread_settings": ["model": "gpt-x"]]])
        XCTAssertEqual(cursor.finish().turns["rollout-2"]?.model, "gpt-x")
    }
}

/// Commands the rules left unnamed, found by comparing them with a second
/// opinion on their shapes (2026-12-23). Each was read and decided here.
final class ObservedCommandTests: XCTestCase {
    func testReadersAndRunnersAreNamed() {
        let expected: [String: String?] = [
            "git grep -n foo": "research", "git rev-parse HEAD": "research", "git -C x ls-files": "research",
            "sqlite3 -readonly db.sqlite 'select 1'": "research", "sqlite3 db.sqlite 'delete from t'": nil,
            "docker ps -a": "research", "docker run img": nil, "diff -u a b": "research", "pwd": "research",
            "pnpm vitest run a": "tests", "pnpm --filter web vitest": "tests", "npx tsc --noEmit": "tests", "tsc -p .": nil,
            "sed -i '' 's/a/b/' Sources/a.swift": nil, "git push origin x": nil,
            "pnpm typecheck": "tests", "pnpm docs:verify-logs": "tests", "pnpm lint:e2e": "tests", "pnpm build": nil,
            "swiftc -typecheck a.swift": "tests", "codesign --verify --deep A.app": "tests", "codesign -s - A.app": nil,
            "gh run view 1": "research", "gh pr checks 2": "research", "gh pr merge 2": nil, "doctl apps list": "research",
            "doctl apps update x": nil, "git worktree list": "research", "git worktree add x": nil, "git branch -a": "research",
            "git branch -D x": nil, "git remote -v": "research", "docker image ls": "research", "docker image rm x": nil,
        ]
        for (command, category) in expected {
            XCTAssertEqual(CommandClassifier.category(command: command), category, command)
        }
    }
}
