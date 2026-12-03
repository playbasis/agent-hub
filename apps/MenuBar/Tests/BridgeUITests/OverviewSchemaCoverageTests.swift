import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class OverviewSchemaCoverageTests: XCTestCase {
    func testUnknownWorktreesAreNotCountedAsCurrent() {
        let partial = OverviewSchemaCoverage.counts([true, false, nil, nil])
        XCTAssertEqual(partial.behind, 1)
        XCTAssertEqual(partial.comparable, 2)
        XCTAssertEqual(partial.unknown, 2)
        let unknown = OverviewSchemaCoverage.counts([nil, nil])
        XCTAssertEqual(unknown.comparable, 0)
        XCTAssertEqual(unknown.unknown, 2)
    }
}
