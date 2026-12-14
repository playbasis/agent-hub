import SwiftUI
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class HistoryAuditPresentationTests: XCTestCase {
    @MainActor
    func testAuditSummaryFitsLightAndDarkLayouts() throws {
        for provider in NativeHistoryAudit.Provider.allCases {
            var audit = NativeHistoryAudit(provider: provider, asOf: Date(), schema: "native-history-audit/1")
            audit.sessions = 2_500
            audit.rows = 123_456
            audit.tools = 1_234_567
            audit.tokens = 12_345_678_901
            audit.indexChecked = true
            for width in [CGFloat(340), CGFloat(686)] {
                let content = HistoryRecoverySheet.auditContent(provider, audit: audit, scanning: false)
                    .frame(width: width).environment(\.colorScheme, width < 400 ? .light : .dark)
                let renderer = ImageRenderer(content: content)
                renderer.proposedSize = .init(width: width, height: nil)
                let image = try XCTUnwrap(renderer.nsImage)
                XCTAssertEqual(image.size.width, width, accuracy: 1)
                XCTAssertGreaterThan(image.size.height, 175)
                XCTAssertLessThan(image.size.height, width < 400 ? 610 : 400)
            }
        }
    }
}
