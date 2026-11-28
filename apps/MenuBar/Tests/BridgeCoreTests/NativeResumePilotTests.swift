import Foundation
import WorkspaceContracts
import XCTest
@testable import BridgeCore

/// Internal opt-in verification, not a distributed consumer relay. Runs only
/// on the exact committed Resume fix in its own linked worktree.
final class NativeResumePilotTests: XCTestCase {
    private typealias Loop = NativeReviewLoop
    private static let revision = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
    private static let assertion = "testASlowResultForOneProjectNeverLandsOnAnother"

    private struct Finding: Codable, Sendable {
        let phase: Loop.Phase
        let verdict: String
        let coverage: String
    }
    private actor Findings {
        var rows: [Finding] = []
        func add(_ row: Finding) { rows.append(row) }
        func handoff() -> String? {
            rows.last.map { "Prior reviewer: \($0.verdict). Coverage it identified: \($0.coverage). Independently inspect the criterion." }
        }
    }

    func testRunOnExplicitCommittedRevision() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let requested = environment["HUB_NATIVE_RESUME_PILOT_SHA"],
              let evidencePath = environment["HUB_NATIVE_RESUME_PILOT_EVIDENCE"], evidencePath.hasPrefix("/") else {
            throw XCTSkip("Explicit opt-in: performs at most four native subscription turns on an isolated checkout.")
        }
        guard requested == Self.revision else { return XCTFail("Pilot is pinned to Claude's exact committed fix.") }
        // SwiftPM may set the test subprocess cwd to the package directory.
        var worktree = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { worktree.deleteLastPathComponent() }
        let evidence = URL(fileURLWithPath: evidencePath, isDirectory: true).resolvingSymlinksInPath()
        let lease = try await NativeReviewWorkspace.acquire(at: worktree)
        let original = try await lease.snapshot()
        XCTAssertEqual(original.head, requested)
        guard original.head == requested, !(evidence.path + "/").hasPrefix(lease.root.path + "/") else {
            return XCTFail("Use the pinned revision and an evidence directory outside the checkout.")
        }
        let bundle = Bundle(for: Self.self).bundleURL
        let test = try await ProcessRunner.run(executable: "/usr/bin/xcrun",
            arguments: ["xctest", "-XCTest", "BridgeCoreTests.ProjectBriefTests/" + Self.assertion, bundle.path],
            currentDirectory: lease.root, stdin: "", timeoutSeconds: 20, maximumOutputCharacters: 12_000,
            inheritedEnvironment: NativeReviewCLI.localEnvironment)
        let tested = try await lease.snapshot()
        let resultLine = (test.stdout + "\n" + test.stderr).split(whereSeparator: \.isNewline)
            .first { $0.contains(Self.assertion + "]' passed") }
        guard test.status == 0, !test.timedOut, let resultLine, original == tested else {
            return XCTFail("No fingerprint-matched passing result from the independent scope regression. No provider calls were started.")
        }
        let check = Loop.Check(criterionID: "resume-project-switch/v1", evidenceID: "host-project-brief-regression", target: tested, result: .passed)
        try CreditHistoryExport.write(BridgeJSON.encoder.encode(check), to: evidence.appendingPathComponent("host-regression.json"))
        try CreditHistoryExport.write(Data((String(resultLine) + "\n").utf8), to: evidence.appendingPathComponent("host-regression.log"))

        let bundleCodex = try CodexActivityCollector.reportingExecutable("codex").path
        let claude = try ExecutableLocator.resolve("claude").path
        let cli = NativeReviewCLI(codex: bundleCodex, claude: claude, workspace: lease.root,
                                  codexModel: "gpt-6.2-sol", claudeModel: "sonnet")
        let findings = Findings()
        let driver = NativeReviewDriver(dependencies: .init(now: { Date() }, snapshot: { try await lease.snapshot() },
            authenticate: { try await cli.authenticate($0) },
            execute: { turn in
                let observation = try await cli.run(turn)
                let reply = observation.handoff ?? ""
                let verdict = Self.tag("VERDICT", in: reply, allowed: ["SUPPORTED", "GAP", "UNKNOWN"])
                let scope = Self.tag("COVERAGE", in: reply,
                                     allowed: ["STATE_ONLY", "STATE_AND_COPY_SOURCE", "UI_UNPROVEN", "UNKNOWN"])
                await findings.add(Finding(phase: turn.ticket.phase, verdict: verdict, coverage: scope))
                // Do not forward free-form agent output. Only the finite
                // review labels the operator explicitly scoped to this pilot.
                return observation
            },
            approveHandoff: { _, _ in await findings.handoff() },
            checks: { _, target in target == check.target ? [check] : [] }))
        let result = try await driver.run(.init(
            goal: "Verify Claude's committed Resume project-switch fix. It is already implemented. Audit only; make no edits. Inspect ProjectBriefScope.swift, ResumeView.swift, and ProjectBriefTests.swift. Independently distinguish the reducer regression, code inspection of the copy-brief path, and a real UI test; no UI test has been performed.",
            criterion: "A starts analysis; switch to B; A finishes. B's displayed and copied brief must not contain A's results. The host has run the delayed-result reducer test, not a UI test. End with two exact lines: VERDICT=SUPPORTED, VERDICT=GAP, or VERDICT=UNKNOWN; and COVERAGE=STATE_ONLY, COVERAGE=STATE_AND_COPY_SOURCE, COVERAGE=UI_UNPROVEN, or COVERAGE=UNKNOWN. Choose one from each list, with no commas or formatting.",
            initialTarget: tested, deadline: Date().addingTimeInterval(480), maximumTurnSeconds: 95),
            in: lease, journalParent: evidence)
        let rows = await findings.rows
        try CreditHistoryExport.write(BridgeJSON.encoder.encode(rows), to: result.directory.appendingPathComponent("pilot-findings.json"))
        print("NATIVE_RESUME_PILOT \(result.directory.path)")
        XCTAssertTrue(result.exchangeFinished, "Inspect the saved admissions and receipts before any retry.")
        XCTAssertEqual(result.receipts.count, 4)
        XCTAssertTrue(result.receipts.allSatisfy { $0.ticket.input == tested && $0.output == tested })
    }

    private static func tag(_ key: String, in reply: String, allowed: Set<String>) -> String {
        let prefix = key + "="
        let values = reply.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        guard values.count == 1, let last = values.first, allowed.contains(last) else { return "UNKNOWN" }
        return last
    }
}
