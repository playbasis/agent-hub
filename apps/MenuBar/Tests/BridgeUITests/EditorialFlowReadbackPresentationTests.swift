import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class EditorialFlowReadbackPresentationTests: XCTestCase {
    func testUnknownRemainsUnknownEvenWhenCohortSizeIsKnown() {
        XCTAssertEqual(EditorialFlowSection.number(count: nil, denominator: nil), "Not measured")
        XCTAssertEqual(EditorialFlowSection.number(count: nil, denominator: 97), "Not measured · cohort 97")
        XCTAssertEqual(EditorialFlowSection.number(count: 0, denominator: 97), "0 of 97")
    }

    func testScopeNotesDoNotConflateTheCohorts() {
        XCTAssertTrue(EditorialFlowSection.scopeNote(.laterIntake)?.contains("weekly total spans a different window") == true)
        XCTAssertTrue(EditorialFlowSection.scopeNote(.localAudit)?.contains("is not proof that none exists") == true)
        XCTAssertTrue(EditorialFlowSection.scopeNote(.partnerFeed)?.contains("Feed visibility is not import") == true)
    }

    func testSavedFeedCountIsNotPromotedWhenReadbackIsMissingOrUnknown() {
        let saved = ProjectProfile.EditorialCohort.Measure(label: "Exact partner imports acknowledged", count: 5)
        let retained = ProjectEditorialReadback.Measure(label: saved.label, count: nil, denominator: nil)
        XCTAssertEqual(EditorialFlowSection.headlineNumber(saved, observed: nil, environment: "Production feeds"), "Not verified")
        XCTAssertEqual(EditorialFlowSection.headlineNumber(saved, observed: retained, environment: "Production feeds"), "Not measured")
    }
}
