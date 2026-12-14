import XCTest
import Foundation
import SQLite3
@testable import BridgeCore

final class HistoryRecoveryTests: XCTestCase {

    func testFailedInsertRollsBackBackupAndAllAdditions() async throws {
        try writeLog(event(0,"USER_INPUT")+event(1)+event(2,"USER_INPUT")+event(3))
        let plan = try await service.scan()
        XCTAssertEqual(plan.additions.turns, 2)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path,&handle),SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, """
            CREATE TRIGGER stop_second BEFORE INSERT ON activity_turns
            WHEN (SELECT count(*) FROM activity_turns) > 0 BEGIN SELECT RAISE(ABORT,'simulated disk failure'); END;
            """,nil,nil,nil),SQLITE_OK)
        do { _ = try await service.apply(planID:plan.id,confirmed:true); XCTFail() } catch {}
        XCTAssertTrue(try db.recoveryRecords().sessions[0].turns.isEmpty)
        let receipts = try await service.receipts()
        XCTAssertTrue(receipts.isEmpty)
    }

    func testUnrelatedNewActivitySurvivesUndo() async throws {
        try writeLog(event(0,"USER_INPUT")+event(1))
        let plan = try await service.scan()
        let receipt = try await service.apply(planID:plan.id,confirmed:true)
        let session = ActivitySession(id: "codex:other",provider:.codex,nativeID:"other",title:"New task",createdAt:base,updatedAt:base,
            turns:[.init(id:"other-turn",startedAt:base)],source:"fixture")
        try db.merge([.init(sessions:[session],health:.init(id:"codex",status:"ready",message:""))],now:Date())
        _ = try await service.undo(receiptID:receipt.id,confirmed:true)
        XCTAssertEqual(try db.overview().sessions.first(where:{$0.id==session.id})?.turns.count,1)
        do { _ = try await service.apply(planID:plan.id,confirmed:true); XCTFail() } catch {}
    }
    private let id = "00000000-0000-4000-8000-000000000123"
    private let base = Date(timeIntervalSince1970: 1_705_000_000)
    private var root: URL!
    private var logs: URL!
    private var url: URL!
    private var db: ActivityDatabase!
    private var service: HistoryRecoveryService!

    override func setUpWithError() throws {
        let path = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(path) }
        root = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(UUID().uuidString)
        logs = root.appendingPathComponent("brain/\(id)/.system_generated/logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("conversations"), withIntermediateDirectories: true)
        var native: OpaquePointer?
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("conversation_summaries.db").path, &native), SQLITE_OK)
        defer { sqlite3_close(native) }
        XCTAssertEqual(sqlite3_exec(native, """
            CREATE TABLE conversation_summaries(conversation_id TEXT,title TEXT,step_count INTEGER,
                last_modified_time TEXT,workspace_uris TEXT,parent_conversation_id TEXT,last_user_input_time TEXT);
            INSERT INTO conversation_summaries VALUES ('\(id)','Demo',20,'2024-01-02T12:00:00Z','','',NULL);
            """, nil,nil,nil),SQLITE_OK)
        url = root.appendingPathComponent("activity.sqlite")
        db = try ActivityDatabase(url: url)
        service = HistoryRecoveryService(database:url,root:root)
        let index = AntigravityActivityCollector.readIndex(root.appendingPathComponent("conversation_summaries.db"), now: base)
        XCTAssertEqual(index.sessions.count, 1, index.health.message)
        try db.merge([index],now:base)
    }

    override func tearDownWithError() throws {
        db = nil
        try FileManager.default.removeItem(at: root)
    }

    func event(_ n: Int, _ type: String = "PLANNER_RESPONSE", at: Int? = nil, extra: String = "") -> String {
        let who = type == "USER_INPUT" ? "USER_EXPLICIT" : type == "ERROR_MESSAGE" ? "SYSTEM" : "MODEL"
        let second = String(format:"%02d",at ?? n)
        return """
        {"step_index":\(n),"type":"\(type)","status":"DONE","source":"\(who)","created_at":"2024-01-01T00:00:\(second)Z","content":"SENSITIVE-FIXTURE"\(extra)}
        """ + "\n"
    }

    private func writeLog(_ lines: String, to file: String = "overview.txt") throws {
        try Data(lines.utf8).write(to: logs.appendingPathComponent(file), options:.atomic)
    }

    func testPreviewApplyReapplyRefreshAndUndo() async throws {
        try writeLog(event(0,"USER_INPUT")+event(1,extra:#","tool_calls":[{"name":"run_command"}]"#))
        let plan = try await service.scan()
        XCTAssertEqual(plan.eligible.count,1)
        XCTAssertEqual(plan.additions.responses,1)
        XCTAssertEqual(plan.additions.requests,1)
        XCTAssertEqual(plan.additions.output,0)
        XCTAssertFalse(String(decoding:try BridgeJSON.encoder.encode(plan),as:UTF8.self).contains("SENSITIVE-FIXTURE"))
        let persisted = try await HistoryRecoveryService(database:url,root:root).preview(planID:plan.id)
        XCTAssertEqual(persisted.items,plan.items)
        do { _ = try await service.apply(planID:plan.id,confirmed:false); XCTFail() } catch {}
        XCTAssertEqual(try db.recoveryRecords().sessions.first?.turns.count,0)
        let receipt = try await service.apply(planID:plan.id,confirmed:true)
        let replay = try await service.apply(planID:plan.id,confirmed:true)
        XCTAssertEqual(receipt.id,replay.id)
        let refresh = await AntigravityActivityCollector(indexURL:root.appendingPathComponent("conversation_summaries.db")).collect()
        try db.merge([refresh], now: Date())
        let second = try await service.scan()
        XCTAssertTrue(second.eligible.isEmpty)
        XCTAssertEqual(try db.recoveryRecords().sessions.first?.turns.count,1)
        do { _ = try await service.undo(receiptID:receipt.id,confirmed:false); XCTFail() } catch {}
        let undo = try await service.undo(receiptID:receipt.id,confirmed:true)
        XCTAssertEqual(undo.undoOf, receipt.id)
        XCTAssertEqual(try db.recoveryRecords().sessions.first?.turns.count,0)
        let all = try await service.receipts()
        XCTAssertEqual(all.count,2)
    }

    func testChangedSourceOrLedgerCannotCommitStalePlan() async throws {
        try writeLog(event(0,"USER_INPUT")+event(1))
        let plan = try await service.scan()
        try writeLog(event(0,"USER_INPUT")+event(1)+event(2))
        do { _ = try await service.apply(planID:plan.id,confirmed:true); XCTFail() } catch {}
        let fresh = try await service.scan()
        var row = try XCTUnwrap(db.recoveryRecords().sessions.first)
        row.title = "Changed"
        row.observedAt = Date()
        try db.merge([.init(sessions:[row],health:.init(id:"antigravity",status:"ready",message:""))],now:Date())
        do { _ = try await service.apply(planID:fresh.id,confirmed:true); XCTFail() } catch {}
        let receipts = try await service.receipts()
        XCTAssertTrue(receipts.isEmpty)
        XCTAssertEqual(try db.recoveryRecords().sessions.first?.turns.count,0)
    }

    func testIncompleteMismatchedAndSymlinkedSourcesAreHeld() async throws {
        for lines in [String(event(1).dropLast()), event(1)+event(1), event(1)+event(0,"USER_INPUT"),
                      event(1,extra:#","conversation_id":"wrong""#), String(repeating:"x",count:262145)+"\n"] {
            try writeLog(lines)
            let scan = try await service.scan()
            XCTAssertEqual(scan.items.first?.status,.conflict)
        }
        let alias=logs.appendingPathComponent("transcript.jsonl")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:logs.appendingPathComponent("overview.txt"))
        let scan = try await service.scan()
        XCTAssertEqual(scan.items.first?.status,.conflict)
    }

    func testErrorOnlyResetDoesNotInventExecution() async throws {
        try writeLog(event(0,"USER_INPUT")+event(1,"ERROR_MESSAGE") +
                     event(0,"USER_INPUT",at:5)+event(1,"ERROR_MESSAGE",at:6),to:"transcript.jsonl")
        let scan = try await service.scan()
        XCTAssertEqual(scan.eligible.first?.proposed.level,.errorHistory)
        XCTAssertEqual(scan.additions.errors,2)
        XCTAssertEqual(scan.additions.responses,0)
        XCTAssertEqual(scan.additions.output,0)
    }

    func testValidatedPrefixSurvivesTailGrowthAndUndoRefusesLaterWork() async throws {
        let tail=event(6,"USER_INPUT")+event(7)
        try writeLog(tail,to:"transcript.jsonl")
        let collector = AntigravityActivityCollector(indexURL:root.appendingPathComponent("conversation_summaries.db"))
        try db.merge([await collector.collect()],now:Date())
        try writeLog(event(0,"USER_INPUT")+event(1))
        let plan = try await service.scan()
        XCTAssertEqual(plan.additions.responses,1)
        let receipt = try await service.apply(planID:plan.id,confirmed:true)
        try writeLog(tail+event(8),to:"transcript.jsonl")
        try db.merge([await collector.collect()],now:Date())
        let saved=try XCTUnwrap(db.recoveryRecords().sessions.first)
        XCTAssertEqual(saved.turns.flatMap { $0.modelSteps ?? [] }.count,3)
        do { _ = try await service.undo(receiptID:receipt.id,confirmed:true); XCTFail() } catch {}
        XCTAssertEqual(try db.recoveryRecords().sessions.first,saved)
    }
}
