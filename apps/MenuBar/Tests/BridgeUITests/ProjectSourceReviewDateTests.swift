import XCTest
import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectSourceReviewDateTests: XCTestCase {
    func testReceiptDateUsesProjectZoneAndGregorianYear() {
        let value = Date(timeIntervalSince1970: 1_795_453_469)
        let bangkok = TimeZone(identifier: "Asia/Bangkok")!
        XCTAssertEqual(ProjectSourceReviewSection.displayDate(.timestamp(value), zone: bangkok), "24 Nov 2026, 00:04")
    }

    func testDateOnlyDoesNotShiftOrAcquireATimeInAnyProjectZone() {
        let day = ProjectSourceObservation.ObservedDate.day(year: 2026, month: 11, day: 26)
        for identifier in ["Asia/Bangkok", "Pacific/Kiritimati", "America/Los_Angeles"] {
            XCTAssertEqual(ProjectSourceReviewSection.displayDate(day, zone: TimeZone(identifier: identifier)!), "26 Nov 2026")
        }
    }
}
