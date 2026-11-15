import XCTest
@testable import BridgeCore

/// Invented plans only. A plan is what the agent says it will do; it must be
/// carried faithfully from both providers, and never presented as measured.
final class DeclaredPlanTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: Double) -> Date { base.addingTimeInterval(s) }

    // MARK: Model

    func testFirstListDeclaresTheRouteAndLaterListsRecordHowItChanged() {
        var plan = DeclaredPlan(source: .codex)
        plan.replace(with: [("Read the code", .active), ("Write tests", .pending), ("Fix the bug", .pending)], at: at(0))
        XCTAssertEqual(plan.total, 3)
        XCTAssertEqual(plan.done, 0)
        XCTAssertEqual(plan.currentPosition, 1)
        XCTAssertEqual(plan.revisions.map(\.kind), [.declared])

        plan.replace(with: [("Read the code", .done), ("Write tests", .active), ("Fix the bug", .pending)], at: at(60))
        XCTAssertEqual(plan.done, 1)
        XCTAssertEqual(plan.currentPosition, 2)
        XCTAssertEqual(plan.revisions.last?.kind, .stepDone)
        XCTAssertEqual(plan.steps[2].changedAt, at(0), "A step that did not change keeps its time")

        plan.replace(with: [("Read the code", .done), ("Write tests", .done), ("Fix the bug", .active), ("Update docs", .pending), ("Ship", .pending)], at: at(300))
        XCTAssertEqual(plan.revisions.map(\.kind), [.declared, .stepDone, .stepsAdded, .stepDone])
        XCTAssertEqual(plan.revisions[2].count, 2)
        XCTAssertEqual(plan.revisions[2].total, 5)

        plan.replace(with: [("Read the code", .done), ("Write tests", .done), ("Fix the bug", .active)], at: at(400))
        XCTAssertEqual(plan.revisions.last?.kind, .stepsRemoved)
        XCTAssertEqual(plan.revisions.last?.count, 2)
        XCTAssertEqual(plan.updatedAt, at(400))
        XCTAssertEqual(plan.declaredAt, at(0))
    }

    func testIdenticalListsAddNothing() {
        var plan = DeclaredPlan(source: .codex)
        let list: [(title: String, status: DeclaredPlan.Status)] = [("a", .active), ("b", .pending)]
        plan.replace(with: list, at: at(0))
        plan.replace(with: list, at: at(10))
        XCTAssertEqual(plan.revisions.count, 1, "Rewriting the same plan is not a re-route")
        XCTAssertEqual(plan.updatedAt, at(10))
    }

    func testClaudeTasksAreAddedBoundAndUpdatedByTheirID() {
        var plan = DeclaredPlan(source: .claude)
        plan.apply(.create(at: at(0), key: "new:a", title: "Find the cause"))
        plan.apply(.create(at: at(1), key: "new:b", title: "Add a test"))
        plan.apply(.bind(key: "new:a", taskID: "1"))
        plan.apply(.bind(key: "new:b", taskID: "2"))
        plan.apply(.status(at: at(20), taskID: "1", status: .active, removed: false))
        plan.apply(.status(at: at(90), taskID: "1", status: .done, removed: false))
        XCTAssertEqual(plan.steps.map(\.status), [.done, .pending])
        XCTAssertEqual(plan.steps[0].changedAt, at(90))
        XCTAssertEqual(plan.revisions.map(\.kind), [.declared, .stepsAdded, .stepStarted, .stepDone])
        plan.apply(.status(at: at(100), taskID: "2", status: nil, removed: true))
        XCTAssertEqual(plan.total, 1)
        XCTAssertTrue(plan.isComplete)
        plan.apply(.status(at: at(110), taskID: "1", status: .done, removed: false))
        XCTAssertEqual(plan.revisions.count, 5, "Repeating a status is not a change")
    }

    func testAnUpdateForAnUnseenTaskIsKeptAsAPartialStep() {
        var plan = DeclaredPlan(source: .claude)
        plan.apply(.status(at: at(0), taskID: "7", status: .done, removed: false))
        XCTAssertEqual(plan.total, 1)
        XCTAssertFalse(plan.steps[0].titleKnown)
        XCTAssertTrue(plan.isPartial, "The count is a lower bound: the creation was not in the followed history")
        plan.apply(.status(at: at(1), taskID: "8", status: nil, removed: true))
        XCTAssertEqual(plan.total, 1, "Removing something never seen changes nothing")
    }

    func testStatusWordsAndTextAreNormalised() {
        XCTAssertEqual(DeclaredPlan.status("in_progress"), .active)
        XCTAssertEqual(DeclaredPlan.status("Completed"), .done)
        XCTAssertEqual(DeclaredPlan.status("pending"), .pending)
        XCTAssertNil(DeclaredPlan.status("deleted"))
        XCTAssertNil(DeclaredPlan.status(nil))
        let long = String(repeating: "x", count: 500)
        XCTAssertLessThanOrEqual(DeclaredPlan.clean(long).count, 121, "120 characters plus the redactor's ellipsis")
        // Built at run time so no key-shaped literal sits in the source.
        let fakeKey = "s" + "k-" + String(repeating: "q", count: 24)
        XCTAssertFalse(DeclaredPlan.clean("deploy with api_key=\(fakeKey)").contains("qqqqqqqq"))
        XCTAssertEqual(DeclaredPlan.clean("  two\nlines  "), "two lines")
    }

    func testRevisionsAndStepsAreBounded() {
        var plan = DeclaredPlan(source: .claude)
        for index in 0..<(DeclaredPlan.maximumSteps + 50) { plan.add(id: "t\(index)", title: "task \(index)", at: at(Double(index))) }
        XCTAssertEqual(plan.total, DeclaredPlan.maximumSteps)
        XCTAssertLessThanOrEqual(plan.revisions.count, DeclaredPlan.maximumRevisions)
    }

    // MARK: Codex records

    private func line(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    private func iso(_ s: Double) -> String {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: at(s))
    }

    func testCodexUpdatePlanBecomesATickAndAPlanUpdate() throws {
        let args = try String(decoding: JSONSerialization.data(withJSONObject: ["explanation": "PRIVATE_WHY",
            "plan": [["step": "Read the code", "status": "completed"], ["step": "Write tests", "status": "in_progress"], ["step": "Fix it", "status": "pending"]]]), as: UTF8.self)
        let record = line(["type": "response_item", "timestamp": iso(5), "payload": ["type": "function_call", "name": "update_plan", "call_id": "c9", "arguments": args]])
        let parsed = CodexMomentParser(sessionID: "codex:s").parse(line: record)
        XCTAssertEqual(parsed.moments.first?.kind, .plan)
        XCTAssertEqual(parsed.moments.first?.id, "codex:plan:c9")
        guard case .replace(let date, let steps)? = parsed.planUpdates.first else { return XCTFail("expected a replace") }
        XCTAssertEqual(date, at(5))
        XCTAssertEqual(steps.map(\.status), [.done, .active, .pending])
        XCTAssertFalse(String(describing: parsed.moments).contains("Read the code"), "Step text stays out of moments")
        XCTAssertFalse(String(describing: parsed).contains("PRIVATE_WHY"))
    }

    func testCodexMalformedPlanCallsAreIgnored() {
        let parser = CodexMomentParser(sessionID: "codex:s")
        for arguments in ["not json", "{\"plan\": []}", "{\"plan\": [{\"step\": 3}]}"] {
            let record = line(["type": "response_item", "timestamp": iso(0), "payload": ["type": "function_call", "name": "update_plan", "arguments": arguments]])
            XCTAssertEqual(parser.parse(line: record), LiveMomentParse(), arguments)
        }
    }

    func testCodexGoalRecordIsCarriedAsReported() throws {
        let record = line(["type": "event_msg", "timestamp": iso(30), "payload": ["type": "thread_goal_updated", "threadId": "t",
            "goal": ["threadId": "t", "objective": "PRIVATE_OBJECTIVE", "status": "Active", "tokensUsed": 120_000, "timeUsedSeconds": 900, "createdAt": 1, "updatedAt": 2]]])
        let goal = try XCTUnwrap(CodexMomentParser(sessionID: "codex:s").parse(line: record).goal)
        XCTAssertEqual(goal.status, "active")
        XCTAssertEqual(goal.tokensUsed, 120_000)
        XCTAssertEqual(goal.timeUsedSeconds, 900)
        XCTAssertFalse(String(describing: goal).contains("PRIVATE_OBJECTIVE"))
    }

    // MARK: Claude records

    private func use(_ id: String, _ name: String, _ input: [String: Any], at s: Double) -> Data {
        line(["type": "assistant", "uuid": "a-\(id)", "requestId": "r1", "timestamp": iso(s),
              "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
    }

    func testClaudeTaskToolsBuildAPlanThroughTheCreationResult() throws {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        var plan = DeclaredPlan(source: .claude)
        func feed(_ data: Data) -> LiveMomentParse {
            let parsed = parser.parse(line: data)
            parsed.planUpdates.forEach { plan.apply($0) }
            return parsed
        }
        let created = feed(use("tu1", "TaskCreate", ["subject": "Find the cause", "description": "PRIVATE_DETAIL", "activeForm": "Finding"], at: 0))
        XCTAssertEqual(created.moments.filter { $0.kind == .plan }.count, 1)
        XCTAssertTrue(parser.openCalls.isEmpty, "A plan tool is a declaration, not an open call")
        _ = feed(use("tu2", "TaskCreate", ["subject": "Add a test"], at: 1))
        _ = feed(line(["type": "user", "uuid": "u1", "timestamp": iso(2), "toolUseResult": ["task": ["id": "1", "subject": "Find the cause"]],
                       "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "tu1", "content": "ok"]]]]))
        _ = feed(line(["type": "user", "uuid": "u2", "timestamp": iso(3), "toolUseResult": ["task": ["id": "2"]],
                       "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "tu2", "content": "ok"]]]]))
        _ = feed(use("tu3", "TaskUpdate", ["taskId": "1", "status": "in_progress"], at: 10))
        _ = feed(use("tu4", "TaskUpdate", ["taskId": "1", "status": "completed"], at: 70))
        _ = feed(use("tu5", "TaskUpdate", ["taskId": 2, "status": "deleted"], at: 80))
        XCTAssertEqual(plan.total, 1)
        XCTAssertEqual(plan.steps.first?.id, "1")
        XCTAssertEqual(plan.steps.first?.status, .done)
        XCTAssertTrue(plan.isComplete)
        XCTAssertFalse(String(describing: created.moments).contains("PRIVATE_DETAIL"))
    }

    func testClaudeDesktopPlanItemsReplaceTheList() {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        let parsed = parser.parse(line: use("p1", "mcp__ccd_turn__update_plan",
            ["items": [["content": "Survey", "status": "completed"], ["content": "Build", "status": "in_progress"]], "scope": "turn"], at: 0))
        guard case .replace(_, let steps)? = parsed.planUpdates.first else { return XCTFail("expected a replace") }
        XCTAssertEqual(steps.map(\.status), [.done, .active])
        let exit = parser.parse(line: use("p2", "ExitPlanMode", ["plan": "PRIVATE_MARKDOWN"], at: 5))
        XCTAssertEqual(exit.moments.first { $0.kind == .plan }?.toolName, "ExitPlanMode")
        XCTAssertTrue(exit.planUpdates.isEmpty, "An approved plan is free text, not steps")
    }

    func testClaudeUpdatesWithNoStatusAreIgnored() {
        var parser = ClaudeMomentParser(sessionID: "claude:s")
        let parsed = parser.parse(line: use("t1", "TaskUpdate", ["taskId": "1", "description": "reworded"], at: 0))
        guard case .status(_, _, let status, let removed)? = parsed.planUpdates.first else { return XCTFail("expected a status") }
        XCTAssertNil(status)
        XCTAssertFalse(removed)
        var plan = DeclaredPlan(source: .claude)
        plan.apply(parsed.planUpdates[0])
        XCTAssertEqual(plan.total, 0, "A reworded task with no state change creates nothing")
    }
}
