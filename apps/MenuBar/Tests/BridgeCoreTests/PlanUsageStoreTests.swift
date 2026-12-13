import XCTest
@testable import BridgeCore

final class PlanUsageStoreTests: XCTestCase {
    /// On a Mac that has saved plan usage this would otherwise come back with it, and the orchestrator tests would
    /// route the first turn by someone's real plan.
    func testATestRunNeitherReadsNorWritesThePlanUsageOfWhoeverRunsIt() throws {
        // A failed assertion alone would continue into the very cache write
        // this test is meant to prevent.
        guard PlanUsageStore.underTest, TestIsolation.isRunning,
              BridgePaths.planUsageCache.path.hasPrefix(TestIsolation.scratchRoot.path + "/") else {
            return XCTFail("Refusing to touch a cache outside the test runner's scratch folder")
        }
        XCTAssertTrue(PlanUsageStore.load().isEmpty)
        let before = try? Data(contentsOf: BridgePaths.planUsageCache)
        try PlanUsageStore.save(["claude": QuotaEstimate(agent: .claude, remainingRatio: 0.1)])
        XCTAssertEqual(try? Data(contentsOf: BridgePaths.planUsageCache), before, "the saved file is left alone")
    }
}
