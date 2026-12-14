import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class OverviewProviderScaleTests: XCTestCase {
    func testStepOnlyProviderDoesNotNeedTokenSeries() {
        XCTAssertEqual(OverviewProviderScale.domain(["Antigravity"]), ["Antigravity"])
        XCTAssertEqual(OverviewProviderScale.domain(["Antigravity", "Codex", "Claude", "Antigravity"]),
                       ["Claude", "Codex", "Antigravity"])
        XCTAssertEqual(OverviewProviderScale.domain(["Codex", "Claude"]), ["Claude", "Codex"])
        XCTAssertTrue(OverviewProviderScale.domain([]).isEmpty)
    }

    func testAllMarksHaveExactlyOneStyleIncludingFutureSeries() {
        let plotted = ["Unattributed", "Zulu", "Grok", "Antigravity", "Alpha", "Zulu", "Claude"]
        let domain = OverviewProviderScale.domain(plotted)
        XCTAssertEqual(domain, ["Claude", "Antigravity", "Grok", "Alpha", "Zulu", "Unattributed"])
        XCTAssertEqual(domain, OverviewProviderScale.domain(plotted.reversed()))
        XCTAssertEqual(Set(domain), Set(plotted))
        XCTAssertEqual(domain.count, Set(plotted).count)
    }
}
