import Foundation
import XCTest
@testable import BridgeCore

final class ProjectCostContextTests: XCTestCase {
    func testOnlyWellFormedCitedAmountsAreEligible() throws {
        let source = #"{"title":"Campaign","scope":"A selected cohort","period":"Nov 21–24","amount":"881.35","currency":"USD","basis":"api-equivalent-estimate","caveat":"Not a charge","observedAt":"2026-11-24","source":{"path":"/synthetic/evidence.md"}}"#
        let decoded = try JSONDecoder().decode(ProjectCostContext.self, from: Data(source.utf8))
        XCTAssertTrue(decoded.isWellFormed)
        XCTAssertEqual(decoded.basis.label, "Estimated API equivalent")
        var invalid = decoded
        for amount in ["-1", "1e3", "NaN", "1.00001", ""] {
            invalid.amount = amount
            XCTAssertFalse(invalid.isWellFormed, amount)
        }
        invalid = decoded; invalid.currency = "usd"
        XCTAssertFalse(invalid.isWellFormed)
        invalid = decoded; invalid.source.path = "relative"
        XCTAssertFalse(invalid.isWellFormed)
    }
}
