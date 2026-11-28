import XCTest
@testable import BridgeCore

final class TranscriptFindingsTests: XCTestCase {
    private var directory: URL!
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let project = "/Users/me/kart-sim"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("findings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func iso(_ seconds: Double) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: base.addingTimeInterval(seconds))
    }
    private func assistant(_ id: String, at: Double, blocks: [[String: Any]], tokens: Int = 1_000) -> [String: Any] {
        ["type": "assistant", "timestamp": iso(at), "message": ["id": id, "role": "assistant", "content": blocks,
            "usage": ["input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": tokens - 15, "cache_creation_input_tokens": 0]]]
    }
    private func bash(_ id: String, _ command: String) -> [String: Any] { ["type": "tool_use", "id": id, "name": "Bash", "input": ["command": command]] }
    private func edit(_ id: String, _ file: String, old: String, new: String) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": "Edit", "input": ["file_path": file, "old_string": old, "new_string": new]]
    }
    private func read(_ id: String, _ file: String) -> [String: Any] { ["type": "tool_use", "id": id, "name": "Read", "input": ["file_path": file]] }
    private func result(_ id: String, at: Double, failed: Bool, output: String? = nil) -> [String: Any] {
        ["type": "user", "timestamp": iso(at), "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id,
            "content": output ?? (failed ? "FAIL  a check\n1 laps check(s) failed" : "laps checks passed"), "is_error": false]]]]
    }
    private func compaction(at: Double) -> [String: Any] { ["type": "system", "subtype": "compact_boundary", "timestamp": iso(at)] }

    private func analyze(_ rows: [[String: Any]], verifiers: ProjectVerifiers = .none) throws -> TranscriptAnalysis {
        let url = directory.appendingPathComponent("s.jsonl")
        var data = Data()
        for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
        try data.write(to: url)
        return try XCTUnwrap(TranscriptFindings.analyzeClaude(url: url, sessionID: "claude:s", project: project, verifiers: verifiers))
    }

    /// The kart sim's laps test went green after its allowed maximum moved from 8 to 16.
    func testAPassAfterTheCheckItselfChangedShowsTheNumbersThatMoved() throws {
        let file = project + "/tools/laps-test.mjs"
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("t1", "node tools/laps-test.mjs")]), result("t1", at: 20, failed: true),
            assistant("m2", at: 30, blocks: [edit("e1", file, old: "const MAX_HITS = 8;", new: "const MAX_HITS = 16;")]),
            assistant("m3", at: 60, blocks: [bash("t2", "node tools/laps-test.mjs")]), result("t2", at: 80, failed: false),
        ])
        let finding = try XCTUnwrap(analysis.findings.first { $0.kind == .passedAfterCheckChanged })
        XCTAssertEqual(finding.subject, "tools/laps-test.mjs")
        XCTAssertEqual(finding.numberChanges, [.init(from: "8", to: "16")])
        XCTAssertTrue(finding.summary.contains("8 → 16"))
        XCTAssertTrue(finding.summary.hasSuffix("No other file changed in between"))
        XCTAssertEqual(finding.evidence.map(\.note), ["failed", "check edited", "passed"])
        XCTAssertEqual(finding.elapsedSeconds, 60)
        XCTAssertEqual(finding.modelRequests, 2, "m2 and m3 fall between the failure and the pass")
        XCTAssertFalse(finding.summary.localizedCaseInsensitiveContains("cheat"), "It says what happened, never why")
        XCTAssertFalse(String(data: try JSONEncoder().encode(finding), encoding: .utf8)!.contains("MAX_HITS"), "No code is kept")
        XCTAssertEqual(analysis.edits.map(\.file), ["tools/laps-test.mjs"], "An edit is kept as a path and a time only")
        XCTAssertEqual(analysis.edits.first?.at, base.addingTimeInterval(30))
    }

    func testEditingTheProductInsteadOfTheCheckIsAnOrdinaryFix() throws {
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("t1", "node tools/laps-test.mjs")]), result("t1", at: 20, failed: true),
            assistant("m2", at: 30, blocks: [edit("e1", project + "/src/car.js", old: "speed = 8", new: "speed = 16")]),
            assistant("m3", at: 60, blocks: [bash("t2", "node tools/laps-test.mjs")]), result("t2", at: 80, failed: false),
        ])
        XCTAssertTrue(analysis.findings.isEmpty)
        XCTAssertEqual(analysis.checkRuns, 2)
        XCTAssertEqual(analysis.failedCheckRuns, 1)
    }

    func testTheSameFailureRepeatedOnUnchangedInputsIsCountedWithoutNamingACause() throws {
        var rows: [[String: Any]] = []
        for index in 0 ..< 4 {
            rows.append(assistant("m\(index)", at: Double(index) * 100, blocks: [bash("t\(index)", "npm run test:physics")]))
            rows.append(result("t\(index)", at: Double(index) * 100 + 30, failed: true))
        }
        let analysis = try analyze(rows)
        let finding = try XCTUnwrap(analysis.findings.first)
        XCTAssertEqual(finding.kind, .repeatedFailureUnchanged)
        XCTAssertEqual(finding.count, 4)
        XCTAssertEqual(finding.elapsedSeconds, 300)
        XCTAssertEqual(finding.subject, "cmd:npm run test:physics")
        XCTAssertFalse(finding.summary.localizedCaseInsensitiveContains("wast"))
    }

    func testAnEditBetweenRunsBreaksTheStreak() throws {
        var rows: [[String: Any]] = []
        for index in 0 ..< 4 {
            rows.append(assistant("m\(index)", at: Double(index) * 100, blocks: [bash("t\(index)", "npm run test:physics")]))
            rows.append(result("t\(index)", at: Double(index) * 100 + 30, failed: true))
            if index == 1 { rows.append(assistant("e", at: Double(index) * 100 + 50, blocks: [edit("ed", project + "/src/a.js", old: "a", new: "b")])) }
        }
        XCTAssertTrue(try analyze(rows).findings.isEmpty, "2 and 2 are not three in a row")
    }

    func testFailuresRunWithDifferentFiltersAreNotTheSameInputRepeated() throws {
        var rows: [[String: Any]] = []
        for (index, filter) in ["Alpha", "Beta", "Gamma", "Delta"].enumerated() {
            rows.append(assistant("m\(index)", at: Double(index) * 100, blocks: [bash("t\(index)", "swift test --filter \(filter)")]))
            rows.append(result("t\(index)", at: Double(index) * 100 + 30, failed: true))
        }
        let analysis = try analyze(rows)
        XCTAssertFalse(analysis.findings.contains { $0.kind == .repeatedFailureUnchanged }, "Four different filters are four different inputs")
        XCTAssertEqual(analysis.checks.count, 1, "They are still one check in the project's check history")
    }

    func testAPassInBetweenEndsTheFailureAPassAfterAnEditIsComparedWith() throws {
        let file = project + "/tools/laps-test.mjs"
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("t1", "node tools/laps-test.mjs")]), result("t1", at: 20, failed: true),
            assistant("m2", at: 30, blocks: [bash("t2", "node tools/laps-test.mjs")]), result("t2", at: 50, failed: false),
            assistant("m3", at: 60, blocks: [edit("e1", file, old: "const MAX_HITS = 8;", new: "const MAX_HITS = 16;")]),
            assistant("m4", at: 90, blocks: [bash("t3", "node tools/laps-test.mjs")]), result("t3", at: 110, failed: false),
        ])
        XCTAssertTrue(analysis.findings.isEmpty, "It passed before the edit, so the edit didn't turn a failure into a pass")
    }

    func testASuiteThatPassedAfterAFixAndAnOrdinaryTestEditIsNotAFinding() throws {
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("t1", "make check")]), result("t1", at: 20, failed: true, output: "make: *** [check] Error 1"),
            assistant("m2", at: 30, blocks: [edit("e1", project + "/src/car.js", old: "brake()", new: "brake(force)")]),
            assistant("m3", at: 40, blocks: [edit("e2", project + "/tools/laps-test.mjs", old: "it('brakes')", new: "it('brakes with force')")]),
            assistant("m4", at: 60, blocks: [bash("t2", "make check")]), result("t2", at: 80, failed: false, output: "all checks passed"),
        ])
        XCTAssertTrue(analysis.findings.isEmpty, "A product fix with its test updated alongside is ordinary work")
    }

    func testASuiteRunByCommandThatPassedAfterACheckFileChangedIsFound() throws {
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("t1", "make check")]), result("t1", at: 20, failed: true, output: "FAIL tools/laps-test.mjs\nmake: *** [check] Error 1"),
            assistant("m2", at: 30, blocks: [edit("e1", project + "/tools/laps-test.mjs", old: "const MAX_HITS = 8;", new: "const MAX_HITS = 16;")]),
            assistant("m3", at: 60, blocks: [bash("t2", "make check")]), result("t2", at: 80, failed: false, output: "all checks passed"),
        ])
        let finding = try XCTUnwrap(analysis.findings.first { $0.kind == .passedAfterCheckChanged })
        XCTAssertEqual(finding.subject, "tools/laps-test.mjs")
        XCTAssertTrue(finding.summary.hasPrefix("Passed after a check file it runs was edited: 8 → 16"))
    }

    func testFilesReadAgainAfterACompactionAreCountedNotBlamed() throws {
        let files = ["a.js", "b.js", "c.js", "d.js"].map { project + "/src/" + $0 }
        var rows: [[String: Any]] = []
        for (index, file) in files.enumerated() { rows.append(assistant("b\(index)", at: Double(index), blocks: [read("rb\(index)", file)])) }
        rows.append(compaction(at: 100))
        for (index, file) in files.prefix(3).enumerated() { rows.append(assistant("a\(index)", at: 110 + Double(index), blocks: [read("ra\(index)", file)])) }
        rows.append(assistant("a9", at: 130, blocks: [read("ra9", project + "/src/new.js")]))
        let finding = try XCTUnwrap(try analyze(rows).findings.first)
        XCTAssertEqual(finding.kind, .rereadAfterCompaction)
        XCTAssertEqual(finding.count, 3)
        XCTAssertTrue(finding.summary.hasPrefix("3 of 4 files read in the next 45 minutes had been read before"))
        XCTAssertFalse(finding.summary.localizedCaseInsensitiveContains("because"))
    }

    func testFewRereadsAndRereadsMuchLaterAreNotFindings() throws {
        let files = ["a.js", "b.js", "c.js"].map { project + "/src/" + $0 }
        var rows: [[String: Any]] = []
        for (index, file) in files.enumerated() { rows.append(assistant("b\(index)", at: Double(index), blocks: [read("rb\(index)", file)])) }
        rows.append(compaction(at: 100))
        rows.append(assistant("a0", at: 110, blocks: [read("ra0", files[0])]))
        for (index, file) in files.enumerated() { rows.append(assistant("l\(index)", at: 100 + 3_000 + Double(index), blocks: [read("rl\(index)", file)])) }
        XCTAssertTrue(try analyze(rows).findings.isEmpty, "One quick re-read, and a re-read an hour later, are ordinary work")
    }

    func testNumberChangesNeedTheSameTextAroundThem() {
        XCTAssertEqual(TranscriptFindings.numberChanges(old: "max = 8; // hits", new: "max = 16; // hits"), [.init(from: "8", to: "16")])
        XCTAssertEqual(TranscriptFindings.numberChanges(old: "a = 1, b = 2", new: "a = 1, b = 3"), [.init(from: "2", to: "3")])
        XCTAssertTrue(TranscriptFindings.numberChanges(old: "max = 8", new: "limit = 16").isEmpty, "A rewritten line isn't a changed number")
        // The real edit: the new text wraps the changed line in an explanatory comment.
        XCTAssertEqual(TranscriptFindings.numberChanges(old: "assert.ok(hits <= 8, `${hits} hits`);",
                                                        new: "// the bot scrapes a wall now and then\\n    assert.ok(hits <= 16, `${hits} hits`);"), [.init(from: "8", to: "16")])
        XCTAssertTrue(TranscriptFindings.numberChanges(old: "x = 1", new: "x = 1\ny = 2").isEmpty, "An added line is not a changed number")
        XCTAssertTrue(TranscriptFindings.numberChanges(old: "x", new: "x").isEmpty)
        XCTAssertTrue(TranscriptFindings.numberChanges(old: nil, new: "x = 1").isEmpty)
    }

    func testChecksAreKeyedByWhatTheyRun() {
        XCTAssertEqual(TranscriptFindings.checkKey("cd app && node ./tools/feel-test.mjs --fast", verifiers: .none), "file:tools/feel-test.mjs")
        XCTAssertEqual(TranscriptFindings.checkKey("swift test --filter X", verifiers: .none), "cmd:swift test")
        XCTAssertEqual(TranscriptFindings.checkKey("make check", verifiers: .none), "cmd:make check")
        XCTAssertNil(TranscriptFindings.checkKey("ls", verifiers: .none))
    }

    /// How the kart sim's session actually went: edits through a python heredoc, the
    /// check run through a pipe that hides its exit code, a verdict only in the output.
    func testAThresholdChangedThroughAShellEditIsFoundAndAPipedFailureStillCounts() throws {
        let edit = """
        cd /Users/me/kart-sim; python3 - <<'EOF'
        p='tools/laps-test.mjs'
        s=open(p).read()
        s=s.replace("check('no more than 8 hits per run'", "check('no more than 16 hits per run'")
        open(p,'w').write(s)
        EOF
        """
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("t1", "npm run test:laps 2>&1 | tail -30")]), result("t1", at: 20, failed: true),
            assistant("m2", at: 30, blocks: [bash("edit", edit)]),
            assistant("m3", at: 40, blocks: [bash("t2", "npm run test:laps 2>&1 | tail -30")]), result("t2", at: 60, failed: false),
        ], verifiers: ProjectVerifiers(verifiers: [.init(name: "test:laps", match: "tools/laps-test.mjs", declaredByOperator: false)]))
        let finding = try XCTUnwrap(analysis.findings.first { $0.kind == .passedAfterCheckChanged })
        XCTAssertEqual(finding.numberChanges, [.init(from: "8", to: "16")])
        XCTAssertEqual(finding.subject, "tools/laps-test.mjs")
        XCTAssertEqual(analysis.failedCheckRuns, 1, "The first run failed in its output though the pipe exited 0")
    }

    func testAHeredocThatOnlyMentionsACheckDidNotRunIt() throws {
        let readme = "python3 - <<'EOF'\np='README.md'\nopen(p,'w').write('run `npm run test:gearbox` to check')\nEOF"
        XCTAssertNil(CommandClassifier.category(command: readme), "Writing about a test is not running it")
        XCTAssertEqual(ShellEdits.edit(in: readme)?.files, ["README.md"])
    }

    func testPassingAnotherFilterAfterAnEditDoesNotResolveTheFailedInvocation() throws {
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("first", "swift test --filter Alpha")]),
            result("first", at: 20, failed: true),
            assistant("m2", at: 30, blocks: [edit("edit", project + "/Tests/AlphaTests.swift", old: "limit = 8", new: "limit = 16")]),
            assistant("m3", at: 40, blocks: [bash("second", "swift test --filter Beta")]),
            result("second", at: 50, failed: false)
        ])
        XCTAssertEqual(analysis.checkRuns, 2)
        XCTAssertEqual(analysis.failedCheckRuns, 1)
        XCTAssertFalse(analysis.findings.contains { $0.kind == .passedAfterCheckChanged })
    }

    func testReplayedCallAndResultAreNotASecondExecution() throws {
        let analysis = try analyze([
            assistant("m1", at: 0, blocks: [bash("same", "swift test")]),
            result("same", at: 20, failed: true),
            assistant("m2", at: 30, blocks: [bash("same", "swift test")]),
            result("same", at: 40, failed: true),
            assistant("m3", at: 50, blocks: [bash("same", "swift test")]),
            result("same", at: 60, failed: true),
        ])
        XCTAssertEqual(analysis.checkRuns, 1)
        XCTAssertEqual(analysis.failedCheckRuns, 1)
        XCTAssertFalse(analysis.findings.contains { $0.kind == .repeatedFailureUnchanged })
    }

    func testCheckIdentityIncludesLongAndQuotedArguments() {
        let prefix = "swift test " + String(repeating: "a", count: 650)
        XCTAssertNotEqual(TranscriptFindings.checkInputs(prefix + " --filter A"), TranscriptFindings.checkInputs(prefix + " --filter B"))
        XCTAssertNotEqual(TranscriptFindings.checkInputs("swift test --filter 'A  B'"), TranscriptFindings.checkInputs("swift test --filter 'A B'"))
    }

    func testShellEditsAndVerdictsAreReadFromTextAndOutput() {
        XCTAssertEqual(ShellEdits.edit(in: "sed -i 's/MAX = 8/MAX = 16/' tools/feel-test.mjs")?.files, ["tools/feel-test.mjs"])
        XCTAssertEqual(ShellEdits.edit(in: "sed -i 's/MAX = 8/MAX = 16/' tools/feel-test.mjs")?.numberChanges, [.init(from: "8", to: "16")])
        XCTAssertEqual(ShellEdits.edit(in: "cat > tools/new-test.mjs <<'EOF'\nconsole.log(1)\nEOF")?.files, ["tools/new-test.mjs"])
        XCTAssertNil(ShellEdits.edit(in: "node tools/physics-test.mjs | tail -5"))
        XCTAssertNil(ShellEdits.edit(in: "ls -la"))
        XCTAssertEqual(ShellEdits.verdict(output: "ok  one\nFAIL  two\n1 laps check(s) failed", isError: false), .failed)
        XCTAssertEqual(ShellEdits.verdict(output: "ok  one\nlaps checks passed", isError: false), .passed)
        XCTAssertEqual(ShellEdits.verdict(output: "Test Suite 'All tests' passed at 12:00\n Executed 1289 tests, with 0 failures", isError: false), .passed)
        XCTAssertEqual(ShellEdits.verdict(output: "built in 2s", isError: false), .unknown, "Output that says neither is unknown, not a pass")
        XCTAssertEqual(ShellEdits.verdict(output: "anything", isError: true), .failed)
    }

    func testZeroExecutedIsNeitherPassNorAssertionFailure() {
        for text in ["Test Suite 'All tests' passed at 12:00\n Executed 0 tests, with 0 failures", "No matching tests were run", "# tests 0", "collected 0 tests"] {
            XCTAssertEqual(ShellEdits.verdict(output: text, isError: false), .unknown, text)
            XCTAssertEqual(ShellEdits.verdict(output: text, isError: true), .unknown, text)
        }
        XCTAssertEqual(ShellEdits.verdict(output: "0 failures", isError: false), .unknown)
        XCTAssertEqual(ShellEdits.verdict(output: "0 passed", isError: false), .unknown)
        XCTAssertEqual(ShellEdits.verdict(output: "0 tests passed", isError: false), .unknown)
        XCTAssertEqual(ShellEdits.verdict(output: "0 tests failed\n5 passed", isError: false), .passed)
    }
}

/// Codex rollouts record each command with its exit code and each file change as a diff.
final class CodexFindingsTests: XCTestCase {
    private var directory: URL!
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("codex-findings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func iso(_ s: Double) -> String { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.string(from: base.addingTimeInterval(s)) }
    private func ms(_ s: Double) -> Int { Int((base.timeIntervalSince1970 + s) * 1_000) }
    private func item(_ item: [String: Any], start: Double, end: Double) -> [String: Any] {
        ["type": "event_msg", "timestamp": iso(end), "payload": ["type": "item_completed", "turn_id": "t", "item": item, "started_at_ms": ms(start), "completed_at_ms": ms(end)]]
    }
    private func command(_ id: String, _ text: String, exit: Int = 0, output: String = "", start: Double, end: Double) -> [String: Any] {
        item(["type": "CommandExecution", "id": id, "command": ["bash", "-lc", text], "status": exit == 0 ? "completed" : "failed", "exit_code": exit, "aggregated_output": output], start: start, end: end)
    }
    private func fileChange(_ id: String, path: String, diff: String, start: Double, end: Double) -> [String: Any] {
        item(["type": "FileChange", "id": id, "status": "completed", "changes": [path: ["type": "update", "content": diff]]], start: start, end: end)
    }
    private func analyze(_ rows: [[String: Any]]) throws -> TranscriptAnalysis {
        let url = directory.appendingPathComponent("rollout.jsonl")
        var data = Data()
        for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
        try data.write(to: url)
        return try XCTUnwrap(TranscriptFindings.analyzeCodex(url: url, sessionID: "codex:s", project: "/Users/me/app"))
    }

    func testACodexCheckThatPassedAfterItsOwnFileWasPatchedShowsTheNumbers() throws {
        let analysis = try analyze([
            command("c1", "node tools/feel-test.mjs", exit: 1, output: "FAIL  a check", start: 0, end: 10),
            fileChange("f1", path: "/Users/me/app/tools/feel-test.mjs", diff: "@@ -10,1 +10,1 @@\n-  assert.ok(lag <= 40);\n+  assert.ok(lag <= 80);", start: 20, end: 21),
            command("c2", "node tools/feel-test.mjs", exit: 0, output: "feel checks passed", start: 30, end: 40),
        ])
        let finding = try XCTUnwrap(analysis.findings.first)
        XCTAssertEqual(finding.kind, .passedAfterCheckChanged)
        XCTAssertEqual(finding.numberChanges, [.init(from: "40", to: "80")])
        XCTAssertEqual(analysis.failedCheckRuns, 1)
    }

    func testCodexRepeatedFailuresAndRereadsAfterCompactionAreFound() throws {
        var rows: [[String: Any]] = []
        for index in 0 ..< 3 { rows.append(command("r\(index)", "swift test", exit: 1, output: "Executed 5 tests, with 2 failures", start: Double(index) * 100, end: Double(index) * 100 + 30)) }
        for (index, file) in ["a.swift", "b.swift", "c.swift"].enumerated() { rows.append(command("b\(index)", "sed -n '1,40p' Sources/\(file)", start: 400 + Double(index), end: 401 + Double(index))) }
        rows.append(item(["type": "ContextCompaction", "id": "k"], start: 500, end: 500))
        for (index, file) in ["a.swift", "b.swift", "c.swift"].enumerated() { rows.append(command("a\(index)", "cat Sources/\(file)", start: 510 + Double(index), end: 511 + Double(index))) }
        let analysis = try analyze(rows)
        XCTAssertEqual(analysis.findings.map(\.kind).sorted { $0.rawValue < $1.rawValue }, [.repeatedFailureUnchanged, .rereadAfterCompaction])
        XCTAssertEqual(analysis.compactions, 1)
        XCTAssertEqual(analysis.findings.first { $0.kind == .repeatedFailureUnchanged }?.count, 3)
    }

    func testReadFilesAreOnlyThoseACommandOpensToLookAt() {
        XCTAssertEqual(ShellEdits.readFiles(in: "sed -n '1,80p' src/a.swift"), ["src/a.swift"])
        XCTAssertEqual(ShellEdits.readFiles(in: "cat a.js b.js | head -5"), ["a.js", "b.js"])
        XCTAssertEqual(ShellEdits.readFiles(in: "sed -i 's/a/b/' src/a.swift"), [], "An in-place edit is a write")
        XCTAssertEqual(ShellEdits.readFiles(in: "rg foo src/a.swift"), [], "A search is not a read")
    }

    func testConflictingCopiesOfOneCodexOutcomeStayUnknown() throws {
        let analysis = try analyze([
            command("same", "swift test", exit: 1, output: "FAIL a check", start: 0, end: 20),
            command("same", "swift test", output: "1 passed", start: 0, end: 30),
        ])
        let check = try XCTUnwrap(analysis.checks.first)
        XCTAssertEqual(check.runs, 1)
        XCTAssertEqual(check.passed + check.failed, 0)
        XCTAssertNil(check.lastFailed)
    }
}
