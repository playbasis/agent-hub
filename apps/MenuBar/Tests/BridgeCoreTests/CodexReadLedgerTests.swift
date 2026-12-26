import Foundation
import XCTest
@testable import BridgeCore

/// An unchanged, saved task is not read again; anything that moved is.
final class CodexReadLedgerTests: XCTestCase {
    private final class Fake: @unchecked Sendable {
        var updatedAt = 200
        var goal: Any = NSNull()
        var turnReads = 0
    }

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { [folder] in try? FileManager.default.removeItem(at: folder!) }
    }

    private func collect(_ fake: Fake, _ ledger: CodexReadLedger, saved: Set<String>) async -> ActivityCollection {
        let rollout = folder.appendingPathComponent("rollout.jsonl").path
        return await CodexActivityCollector(configuration: AgentConfiguration(), ledger: ledger, saved: saved)
            .collect(now: Date(timeIntervalSince1970: 1_800_000_000), knownSessions: []) { method, _ in
                switch method {
                case "thread/list": return ["data": [["id": "task"]]]
                case "thread/read": return ["thread": ["id": "task", "createdAt": 100, "updatedAt": fake.updatedAt, "path": rollout]]
                case "thread/goal/get": return ["goal": fake.goal]
                case "thread/turns/list": fake.turnReads += 1; return ["data": []]
                default: return ["data": []]
                }
            }
    }

    func testOnlyAnUnchangedSavedTaskIsSkipped() async throws {
        let rollout = folder.appendingPathComponent("rollout.jsonl")
        try Data("{}\n".utf8).write(to: rollout)
        let file = folder.appendingPathComponent("ledger.json")
        let fake = Fake(), ledger = CodexReadLedger(url: file, reader: "test")

        let first = await collect(fake, ledger, saved: [])
        XCTAssertEqual(first.sessions.map(\.nativeID), ["task"])
        let saved = Set(first.sessions.map(\.id))

        // Not committed yet: the database may not have it, so it is read again.
        _ = await collect(fake, ledger, saved: saved)
        XCTAssertEqual(fake.turnReads, 2)
        ledger.commit()

        let unchanged = await collect(fake, ledger, saved: saved)
        XCTAssertEqual(unchanged.sessions, [])
        XCTAssertEqual(fake.turnReads, 2)
        XCTAssertEqual(unchanged.sourceFiles["codex:task"], rollout.path)

        // A restart keeps the record; a different build does not trust it.
        let restarted = await collect(fake, CodexReadLedger(url: file, reader: "test"), saved: saved)
        XCTAssertEqual(restarted.sessions, [])
        let rebuilt = await collect(fake, CodexReadLedger(url: file, reader: "newer"), saved: saved)
        XCTAssertEqual(rebuilt.sessions.count, 1)

        // Not in the database, so there is nothing to keep, so read it.
        let forgotten = await collect(fake, ledger, saved: [])
        XCTAssertEqual(forgotten.sessions.count, 1)
        ledger.commit()

        let handle = try FileHandle(forWritingTo: rollout)
        try handle.seekToEnd(); try handle.write(contentsOf: Data("{}\n".utf8)); try handle.close()
        let appended = await collect(fake, ledger, saved: saved)
        XCTAssertEqual(appended.sessions.count, 1)
        ledger.commit()

        fake.updatedAt = 201
        let described = await collect(fake, ledger, saved: saved)
        XCTAssertEqual(described.sessions.count, 1)
        ledger.commit()

        fake.goal = ["threadId": "task", "objective": "Ship", "status": "active", "createdAt": 100, "updatedAt": 150]
        for _ in 0..<2 {
            let ongoing = await collect(fake, ledger, saved: saved)
            XCTAssertEqual(ongoing.sessions.count, 1, "an open goal is always read")
            ledger.commit()
        }
    }
}
