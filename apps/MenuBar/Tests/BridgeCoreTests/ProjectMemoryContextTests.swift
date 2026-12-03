import XCTest
@testable import BridgeCore

final class ProjectMemoryContextTests: XCTestCase {
    func testDecisionPacketContainsOnlyDeclaredDependenciesAndItsOwnIssues() {
        let decision = ProjectMemoryContext.Decision(id: "search", title: "Search demo", scope: "Local only · not production",
            status: "Unconfirmed", owner: "Builder", deadline: "2026-12-01", nextCheck: "Check phone width",
            dependencyKeys: ["search.acceptance"])
        let search = ProjectMemoryContext.Assumption(key: "search.acceptance", value: "Phone-width proof missing", scope: "Local",
            effective: "2026-11-26", learned: "2026-11-28", sourcePath: "/example/plan.md")
        let budget = ProjectMemoryContext.Assumption(key: "pilot.editorial.direct_cost_cap", value: "$18.75", scope: "Proposal",
            effective: "2026-12-07", learned: "2026-11-28", sourcePath: "/example/budget.md")
        let output = ProjectMemoryContext.render(decision: decision, assumptions: [search, budget], issues: [
            .init(decisionID: "search", description: "Phone not verified", nextCheck: "Run phone check"),
            .init(decisionID: "editorial", description: "Separate editorial budget", nextCheck: "Review budget")
        ])
        XCTAssertTrue(output.contains("Local only · not production"))
        XCTAssertTrue(output.contains("effective 2026-11-26; learned 2026-11-28"))
        XCTAssertTrue(output.contains("/example/plan.md"))
        XCTAssertTrue(output.contains("Phone not verified"))
        XCTAssertFalse(output.contains("$18.75"))
        XCTAssertFalse(output.contains("editorial"))
        XCTAssertFalse(output.contains("/example/budget.md"))
    }

    func testPacketRedactsCredentialPatternsAndOmitsUnsafePaths() {
        let decision = ProjectMemoryContext.Decision(id: "one", title: "Review", scope: "Local", status: "Unconfirmed",
            owner: "Operator", nextCheck: "api_key=abc123", dependencyKeys: ["a", "b", "missing"])
        let output = ProjectMemoryContext.render(decision: decision, assumptions: [
            .init(key: "a", value: "Bearer abc.def", scope: "Local", effective: "unknown", learned: "today", sourcePath: "/example/.env.local"),
            .init(key: "b", value: "OK", scope: "Local", effective: "unknown", learned: "today", sourcePath: "/example/../secret")
        ], issues: [])
        XCTAssertFalse(output.contains("abc123"))
        XCTAssertFalse(output.contains("abc.def"))
        XCTAssertFalse(output.contains(".env.local"))
        XCTAssertFalse(output.contains("../secret"))
        XCTAssertTrue(output.contains("[REDACTED]"))
        XCTAssertTrue(output.contains("Dependencies not supplied: missing"))
    }

    func testCanonicalPrivateVarReferenceIsNotRewritten() {
        let decision = ProjectMemoryContext.Decision(id: "demo", title: "Demo", scope: "Local", status: "Unconfirmed",
            owner: "Builder", nextCheck: "Review", dependencyKeys: ["demo"])
        let output = ProjectMemoryContext.render(decision: decision, assumptions: [
            .init(key: "demo", value: "Pending", scope: "Local", effective: "2026-11-26", learned: "2026-11-28",
                  sourcePath: "/private/var/example/receipt.json")
        ], issues: [])
        XCTAssertTrue(output.contains("Evidence: /private/var/example/receipt.json"))
    }
}
