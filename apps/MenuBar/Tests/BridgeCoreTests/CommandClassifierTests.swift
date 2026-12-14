import XCTest
@testable import BridgeCore

final class CommandClassifierTests: XCTestCase {
    private func category(_ command: String, _ verifiers: ProjectVerifiers = .none) -> String? { CommandClassifier.category(command: command, verifiers: verifiers) }

    func testRecognizesNativeShellWrappersAndGitGlobalOptions() {
        XCTAssertEqual(category(#"/bin/zsh -lc 'rg -n "test .* failed" src | head -8'"#), "research")
        XCTAssertEqual(category(#"/bin/bash -lc "git --no-optional-locks -C /fixture/repo -c core.fsmonitor=false diff --stat""#), "review")
        XCTAssertEqual(CommandClassifier.category(arguments: ["/bin/bash", "-lc", "swift test --filter Example | tail -5"]), "tests")
        XCTAssertEqual(CodexActivityParser.category(["type": "commandExecution", "command": ["/bin/zsh", "-lc", "git -C 'work tree' status --short"]]), "review")
        XCTAssertEqual(CodexActivityParser.category(["type": "commandExecution", "command": ["/bin/zsh", "-lc", "do-something-unknown"]]), "other tools")
        XCTAssertNotEqual(category(#"git -C /fixture/repo commit -m "status""#), "review")
        XCTAssertNil(category(#"/bin/zsh -lc 'rg needle"#), "Do not infer intent from a damaged shell wrapper")
    }

    /// The kart sim's own checks, as Claude ran them.
    func testAProjectsOwnCheckScriptsAreChecksWhateverTheyAreCalled() {
        for command in ["node tools/physics-test.mjs", "node tools/keyboard-test.mjs --fast", "cd ~/kart-sim && node tools/laps-test.mjs", "npm run test:physics",
                        "npm test", "pnpm run test:feel", "yarn test", "npx playwright test", "npx vitest run", "pytest -q tests/", "swift test --filter X", "go test ./...",
                        "cargo test", "make check", "make test", "bash scripts/check.sh", "./scripts/verify-release.sh", "FOO=1 node tools/i18n-test.mjs 2>&1 | tail -20", "python3 test_models.py",
                        "node tools/models.spec.mjs"] {
            XCTAssertEqual(category(command), "tests", command)
        }
    }

    func testReadingOrBuildingOrMentioningTestsIsNotRunningThem() {
        XCTAssertNotEqual(category("rg test src/"), "tests", "Searching for the word is research")
        XCTAssertEqual(category("rg test src/"), "research")
        XCTAssertEqual(category("cat tests/physics.md"), "research")
        XCTAssertNil(category("npm run build"))
        XCTAssertNil(category("swift build"))
        XCTAssertNil(category("git commit -m \"add tests\""))
        XCTAssertNil(category("echo running the tests"))
        XCTAssertNil(category("node tools/course-report.mjs"), "Not recognisable as a check without the project saying so")
        XCTAssertEqual(category("git diff HEAD~1"), "review")
        XCTAssertEqual(category("git status -sb"), "review")
    }

    func testAGlobOrBareSuffixIsNotACheckFile() {
        XCTAssertFalse(CommandClassifier.looksLikeACheckFile(".test.ts"))
        XCTAssertFalse(CommandClassifier.looksLikeACheckFile("**/*.spec.js"))
        XCTAssertTrue(CommandClassifier.looksLikeACheckFile("src/review/reviewmodel.test.ts"))
    }

    func testDeclaredVerifiersMakeUnusualCheckNamesCount() {
        let verifiers = ProjectVerifiers(verifiers: [.init(name: "slalom", match: "tools/slalom.mjs", declaredByOperator: true)])
        XCTAssertEqual(category("node tools/slalom.mjs --laps 3", verifiers), "tests")
        XCTAssertNil(category("node tools/slalom.mjs --laps 3"), "Without the declaration it is just a script")
    }

    func testEveryCommandInAChainIsConsidered() {
        XCTAssertEqual(category("cd app && npm run build && node tools/crash-test.mjs"), "tests")
        XCTAssertEqual(category("echo start; swift test"), "tests")
    }

    func testPackageJsonScriptsAndAnOperatorFileDeclareVerifiers() throws {
        let project = FileManager.default.temporaryDirectory.appendingPathComponent("verifiers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: project) }
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".agent-hub"), withIntermediateDirectories: true)
        try Data("""
        {"scripts": {"dev": "vite", "test:slalom": "node tools/slalom.mjs", "test:physics": "node tools/physics-test.mjs", "build": "node tools/build-assets.mjs"}}
        """.utf8).write(to: project.appendingPathComponent("package.json"))
        try Data("""
        {"verifiers": [{"name": "course report", "match": "Tools/Course-Report.mjs"}, {"match": "x"}]}
        """.utf8).write(to: project.appendingPathComponent(".agent-hub/verifiers.json"))
        let loaded = ProjectVerifiers.load(project: project.path)
        XCTAssertEqual(loaded.matches("node tools/slalom.mjs")?.name, "test:slalom", "From the project's own test script")
        XCTAssertNil(loaded.matches("node tools/build-assets.mjs"), "A build script is not a check")
        XCTAssertEqual(loaded.matches("node tools/course-report.mjs")?.declaredByOperator, true, "Declared by the operator, matched case-insensitively")
        XCTAssertEqual(loaded.verifiers.count, 3, "A match shorter than three characters is ignored")
        XCTAssertEqual(ProjectVerifiers.load(project: nil), .none)
        XCTAssertEqual(ProjectVerifiers.load(project: "relative/path"), .none)
    }

    func testClaudeBashIsCategorisedByPurposeAndOtherToolsByName() {
        XCTAssertEqual(ClaudeActivityParser.category("Bash", input: ["command": "node tools/physics-test.mjs"]), "tests")
        XCTAssertEqual(ClaudeActivityParser.category("Bash", input: ["command": "ls -la"]), "research")
        XCTAssertEqual(ClaudeActivityParser.category("Bash", input: ["command": "vite build"]), "execution")
        XCTAssertEqual(ClaudeActivityParser.category("Bash"), "execution")
        XCTAssertEqual(ClaudeActivityParser.category("Edit"), "implementation")
    }
}

final class SuspectTurnTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func turn(_ id: String, hours: Double, tokens: Int) -> ActivityTurn {
        ActivityTurn(id: id, startedAt: base, completedAt: base.addingTimeInterval(hours * 3_600), durationSeconds: hours * 3_600, status: "completed",
                     usage: TokenUsage(input: tokens, output: 0, total: tokens, provenance: .providerReported))
    }

    func testATurnOverADayIsLeftOutOfTimeButItsTokensStillCount() {
        let period = ActivityAnalytics.period([turn("normal", hours: 2, tokens: 100), turn("stuck", hours: 36.5, tokens: 900)], sessions: 1, from: nil, to: nil)
        XCTAssertEqual(period.tokens, 1_000, "Tokens are real whatever the clock says")
        XCTAssertEqual(period.activeSeconds, 2 * 3_600, "A 36.5 h turn is not added to elapsed time")
        XCTAssertEqual(period.agentSeconds, 2 * 3_600)
        XCTAssertEqual(ActivityMetrics.elapsedSeconds([turn("stuck", hours: 25.9, tokens: 1)]), nil, "On its own it leaves no time to report rather than 25.9 h")
        XCTAssertEqual(ActivityMetrics.elapsedSeconds([turn("edge", hours: 24, tokens: 1)]), 24 * 3_600, "Exactly a day is allowed")
    }
}

/// Commands whose shapes JEV and the rules disagreed on, from real Claude Code and
/// Codex sessions (the shapes were sent to JEV; these are their equivalents).
final class JEVCalibrationTests: XCTestCase {
    private func category(_ command: String) -> String? { CommandClassifier.category(command: command) }

    func testAChecksRunThroughAWrapperOrAWorkspaceFilterIsStillACheck() {
        XCTAssertEqual(category("python3 tools/runner.py --label x -- node --import tsx --test src/a.test.ts"), "tests")
        XCTAssertEqual(category("python3 tools/runner.py -- pnpm check"), "tests")
        XCTAssertEqual(category("pnpm --filter @scope/web exec vitest run src/a.test.ts -t foo | tail -20"), "tests")
        XCTAssertEqual(category("pnpm --filter @scope/web test | tail -40"), "tests")
        XCTAssertEqual(category("pnpm exec playwright test -c cfg.ts --project=chromium | grep -A5 FAIL | head -30"), "tests")
        XCTAssertEqual(category("node --check src/index.js"), "tests")
        XCTAssertEqual(category("node --test src/"), "tests")
        XCTAssertEqual(category("python3 -B -m unittest discover -s tests -p 'test_*.py'"), "tests")
        XCTAssertEqual(category("python3 tools/release.py validate"), "tests")
        XCTAssertEqual(category("python3 tools/preflight-validate.py out/"), "tests")
    }

    func testRunningAScriptOrWritingAFileIsNotResearchEvenWhenPipedThroughHead() {
        XCTAssertNil(category("python3 tools/report.py | head -20"), "A script run, not a look")
        XCTAssertNil(category("cat > tools/new.py <<'EOF'\nprint(1)\nEOF\npython3 tools/new.py"))
        XCTAssertNil(category("mkdir -p docs ; cat > docs/a.md <<'EOF'\nx\nEOF"))
        XCTAssertNil(category("sed -i 's/a/b/' src/a.py ; grep -n b src/a.py"), "An in-place edit is a write")
        XCTAssertNil(category("echo done > out.txt"))
        XCTAssertNil(category("ssh host 'sudo systemctl restart x' <<'EOF'\nx\nEOF"))
    }

    func testPlainLookingStaysResearch() {
        XCTAssertEqual(category("rg -n foo src/ | head -20"), "research")
        XCTAssertEqual(category("cd app && ls -la && cat package.json"), "research")
        XCTAssertEqual(category("date -u"), "research")
        XCTAssertEqual(category("df -h /"), "research")
        XCTAssertEqual(category("sed -n '1,80p' src/a.swift"), "research")
        XCTAssertEqual(category("git diff HEAD~1"), "review")
    }
}
