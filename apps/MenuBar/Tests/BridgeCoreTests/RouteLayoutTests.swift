import XCTest
@testable import BridgeCore

final class RouteLayoutTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(_ statuses: [DeclaredPlan.Status]) -> DeclaredPlan {
        var plan = DeclaredPlan(source: .codex)
        plan.replace(with: statuses.enumerated().map { ("step \($0.offset)", $0.element) }, at: t0)
        return plan
    }

    func testStepsAreSpacedEvenlyFromStartToDestination() throws {
        let geometry = try XCTUnwrap(RouteLayout.geometry(plan: plan([.done, .active, .pending, .pending]), width: 424, inset: 12))
        XCTAssertEqual(geometry.points, [12, 112, 212, 312, 412])
        XCTAssertEqual(geometry.startX, 12)
        XCTAssertEqual(geometry.destinationX, 412)
        XCTAssertEqual(geometry.done, 1)
        XCTAssertEqual(geometry.headX, 112, "The head sits at the last completed step, not part-way to the next")
        XCTAssertEqual(geometry.activeIndex, 2)
        XCTAssertFalse(geometry.isDense)
    }

    func testNothingDoneStartsAtTheStart() throws {
        let geometry = try XCTUnwrap(RouteLayout.geometry(plan: plan([.active, .pending]), width: 224))
        XCTAssertEqual(geometry.headX, geometry.startX)
        XCTAssertEqual(geometry.activeIndex, 1)
    }

    func testLongPlansBecomeContinuousRatherThanCrowded() throws {
        let long = Array(repeating: DeclaredPlan.Status.pending, count: 40)
        XCTAssertTrue(try XCTUnwrap(RouteLayout.geometry(plan: plan(long), width: 400)).isDense)
        XCTAssertFalse(try XCTUnwrap(RouteLayout.geometry(plan: plan(Array(long.prefix(10))), width: 400)).isDense)
    }

    func testReroutesSitWhereTheWorkStoodWhenThePlanChanged() throws {
        var p = plan([.done, .done, .active, .pending])
        p.replace(with: [("step 0", .done), ("step 1", .done), ("step 2", .active), ("step 3", .pending), ("new a", .pending), ("new b", .pending)], at: t0.addingTimeInterval(60))
        let geometry = try XCTUnwrap(RouteLayout.geometry(plan: p, width: 612, inset: 12))
        let added = try XCTUnwrap(geometry.reroutes.first)
        XCTAssertEqual(added.kind, .stepsAdded)
        XCTAssertEqual(added.count, 2)
        XCTAssertEqual(added.x, geometry.points[2], "Two steps were done when it grew")
        XCTAssertEqual(geometry.points.count, 7)
    }

    func testOnlyTheLatestReroutesAreKept() throws {
        var p = plan([.pending])
        for index in 0..<10 { p.add(id: "n\(index)", title: "n\(index)", at: t0.addingTimeInterval(Double(index + 1))) }
        XCTAssertLessThanOrEqual(try XCTUnwrap(RouteLayout.geometry(plan: p, width: 800)).reroutes.count, RouteLayout.maximumReroutes)
    }

    func testNoPlanOrNoRoomGivesNoRoute() {
        XCTAssertNil(RouteLayout.geometry(plan: nil, width: 400))
        XCTAssertNil(RouteLayout.geometry(plan: DeclaredPlan(source: .claude), width: 400))
        XCTAssertNil(RouteLayout.geometry(plan: plan([.pending]), width: 20))
        XCTAssertNil(RouteLayout.geometry(plan: plan([.pending]), width: .nan))
    }

    func testTheConeIsWiderWhenTheRangeIsWiderAndAlwaysSmall() {
        func range(_ low: Double, _ high: Double) -> ArrivalRange { ArrivalRange(basis: .planPace, low: t0.addingTimeInterval(low), high: t0.addingTimeInterval(high), samples: 3, explanation: "") }
        XCTAssertEqual(RouteLayout.coneHalfHeight(range: nil, now: t0), 0)
        let narrow = RouteLayout.coneHalfHeight(range: range(600, 660), now: t0)
        let wide = RouteLayout.coneHalfHeight(range: range(300, 1_500), now: t0)
        XCTAssertLessThan(narrow, wide)
        XCTAssertGreaterThanOrEqual(narrow, 2)
        XCTAssertLessThanOrEqual(wide, 9)
    }
}
