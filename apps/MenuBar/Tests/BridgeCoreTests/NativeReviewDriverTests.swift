import Foundation
import WorkspaceContracts
import XCTest
@testable import BridgeCore

final class NativeReviewDriverTests: XCTestCase {
    private typealias Loop = NativeReviewLoop
    private static let codexID = "00000000-0000-4000-8000-000000000011"
    private static let claudeID = "00000000-0000-4000-8000-000000000022"
    private static let reference = Date(timeIntervalSince1970: 10_000)

    private actor Fixture {
        var commands: [NativeReviewCLI.Command] = []
        var tree = "untouched"
        let worktreeID = UUID()
        let parent: URL
        init(parent: URL) { self.parent = parent }
        func snapshot() -> Loop.Target { .init(worktreeID: worktreeID, head: "base", contentDigest: tree) }
        func simulateOutsideEdit() { tree = "changed-during-handoff" }
        func call(_ command: NativeReviewCLI.Command) throws -> ProcessOutput {
            if command.arguments == ["login", "status"] {
                return .init(status: 0, stdout: "", stderr: "Logged in using ChatGPT\n", timedOut: false)
            }
            if command.arguments == ["auth", "status", "--json"] {
                return .init(status: 0, stdout: #"{"loggedIn":true,"authMethod":"claude.ai"}"#, stderr: "", timedOut: false)
            }
            let runs = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            let journal = try XCTUnwrap(runs.first)
            XCTAssertTrue(FileManager.default.fileExists(atPath: journal.appendingPathComponent("\(commands.count + 1)-admitted.json").path))
            if !commands.isEmpty {
                XCTAssertTrue(FileManager.default.fileExists(atPath: journal.appendingPathComponent("\(commands.count)-receipt.json").path))
                XCTAssertTrue(command.input.contains("approved excerpt"))
            }
            commands.append(command)
            if command.executable == "fixture-codex" {
                tree = commands.count == 1 ? "patch-a" : "patch-b"
                return .init(status: 0, stdout: """
                {"type":"thread.started","thread_id":"\(NativeReviewDriverTests.codexID)"}
                {"type":"item.completed","item":{"type":"agent_message","text":"Synthetic reply, never persisted"}}
                {"type":"turn.completed","usage":{"total_tokens":123}}
                """, stderr: "", timedOut: false)
            }
            return .init(status: 0, stdout: """
            {"type":"result","is_error":false,"session_id":"\(NativeReviewDriverTests.claudeID)","result":"Synthetic review, never persisted"}
            """, stderr: "", timedOut: false)
        }
    }

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hub-review-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testFourCLIExchangesWithPrivateReceipts() async throws {
        let folder = try scratch()
        let fixture = Fixture(parent: folder)
        let cli = NativeReviewCLI(codex: "fixture-codex", claude: "fixture-claude", workspace: folder,
                                  codexModel: "gpt-6.2-sol", claudeModel: "sonnet", environment: { [:] }) { try await fixture.call($0) }
        let driver = NativeReviewDriver(dependencies: .init(now: { Self.reference },
            snapshot: { await fixture.snapshot() }, authenticate: { try await cli.authenticate($0) },
            execute: { try await cli.run($0) }, approveHandoff: { _, _ in "approved excerpt" }))
        let result = try await driver.run(.init(goal: "Fix the Resume project switch", criterion: "A never appears in B",
            initialTarget: await fixture.snapshot(), deadline: Self.reference.addingTimeInterval(60), maximumTurnSeconds: 20),
            journalParent: folder)
        XCTAssertTrue(result.exchangeFinished)
        XCTAssertEqual(result.receipts.count, 4)
        XCTAssertEqual(result.receipts.map(\.nativeSessionID), [Self.codexID, Self.claudeID, Self.codexID, Self.claudeID])
        XCTAssertEqual(result.receipts.map(\.reportedTokens), [123, nil, 123, nil])
        XCTAssertTrue(result.receipts.allSatisfy { $0.checks.isEmpty }, "CLI success is not a passing test")
        let commands = await fixture.commands
        XCTAssertEqual(commands.count, 4)
        XCTAssertTrue(commands[2].arguments.contains(Self.codexID))
        XCTAssertTrue(commands[3].arguments.contains(Self.claudeID))
        XCTAssertTrue(commands[1].arguments.contains("Read,Glob,Grep"))
        XCTAssertFalse(commands.flatMap(\.arguments).contains { $0.contains("gemini") || $0.contains("bypass") })
        let names = try FileManager.default.contentsOfDirectory(at: result.directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(names.count, 9)
        for file in names {
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(mode?.intValue, 0o600)
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("never persisted"))
            XCTAssertFalse(text.contains("approved excerpt"))
        }
    }

    func testSnapshotLostAfterExecutionLeavesAdmissionWithoutReceipt() async throws {
        actor Capture {
            var reads = 0
            let target = Loop.Target(worktreeID: UUID(), head: "base", contentDigest: "base")
            func read() throws -> Loop.Target {
                reads += 1
                guard reads == 1 else { throw CocoaError(.fileReadUnknown) }
                return target
            }
        }
        let folder = try scratch()
        let capture = Capture()
        let driver = NativeReviewDriver(dependencies: .init(now: { Self.reference },
            snapshot: { try await capture.read() }, authenticate: { _ in .nativeSubscription },
            execute: { _ in .init(sessionID: Self.codexID) }, approveHandoff: { _, _ in
                XCTFail("Do not continue after an unobserved write")
                return nil
            }))
        do {
            _ = try await driver.run(.init(goal: "fixture", criterion: "fixture", initialTarget: capture.target,
                deadline: Self.reference.addingTimeInterval(60), maximumTurnSeconds: 20), journalParent: folder)
            XCTFail("Expected the capture failure")
        } catch {}
        let directory = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["run.json", "1-admitted.json"])
    }

    func testApprovedHandoffDoesNotAdmitAnotherTurnAfterWorkspaceDrift() async throws {
        let folder = try scratch()
        let fixture = Fixture(parent: folder)
        let cli = NativeReviewCLI(codex: "fixture-codex", claude: "fixture-claude", workspace: folder,
                                  codexModel: "gpt-6.2-sol", claudeModel: "sonnet", environment: { [:] }) {
            try await fixture.call($0)
        }
        let driver = NativeReviewDriver(dependencies: .init(now: { Self.reference },
            snapshot: { await fixture.snapshot() }, authenticate: { try await cli.authenticate($0) },
            execute: { try await cli.run($0) }, approveHandoff: { _, _ in
                await fixture.simulateOutsideEdit()
                return "Approved excerpt; not authorization to review a different tree"
            }))
        let result = try await driver.run(.init(goal: "fixture", criterion: "Same tree through approval",
            initialTarget: await fixture.snapshot(), deadline: Self.reference.addingTimeInterval(60), maximumTurnSeconds: 20),
            journalParent: folder)
        XCTAssertEqual(result.stopped, .workspaceChanged)
        XCTAssertEqual(result.receipts.count, 1)
        let commands = await fixture.commands
        XCTAssertEqual(commands.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.directory.appendingPathComponent("2-admitted.json").path))
    }

    func testProviderRequiresTerminalResultAndReportsUnknownMetadataAsNil() {
        let event = #"{"type":"thread.started","thread_id":"00000000-0000-4000-8000-000000000011"}"#
        let partial = NativeReviewCLI.interpret(.init(status: 0, stdout: event, stderr: "", timedOut: false), provider: .codex)
        XCTAssertEqual(partial.failure, .failed)
        XCTAssertNil(partial.tokens)
        XCTAssertTrue(NativeReviewCLI.hasAlternateCredentials(["ANTHROPIC_API_KEY": "synthetic"]))
        XCTAssertFalse(NativeReviewCLI.hasAlternateCredentials(["PATH": "/usr/bin"]))
    }
}
