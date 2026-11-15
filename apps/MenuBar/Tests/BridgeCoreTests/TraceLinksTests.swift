import XCTest
@testable import BridgeCore

final class TraceLinksTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func moment(_ id: String, session: String, at offset: Double, kind: LiveMoment.Kind, related: [String] = []) -> LiveMoment {
        LiveMoment(id: id, provider: .codex, sessionID: session, kind: kind, category: "coordination", startedAt: now.addingTimeInterval(offset),
                   endedAt: now.addingTimeInterval(offset + 1), outcome: .succeeded, relatedSessionIDs: related)
    }

    private func marks(_ moments: [LiveMoment]) -> [TraceMark] { TraceLayout.marks(moments: moments, now: now, window: .tenMinutes, width: 600) }

    func testARecordedHandOffLinksTheTwoLanesAtTheReceiversFirstMark() throws {
        let lead = marks([moment("h", session: "codex:lead", at: -300, kind: .handoff, related: ["codex:kid"])])
        let kid = marks([moment("k1", session: "codex:kid", at: -295, kind: .tool), moment("k2", session: "codex:kid", at: -200, kind: .tool)])
        let links = TraceLinks.links(lanes: [("codex:lead", lead), ("codex:kid", kid)])
        let link = try XCTUnwrap(links.first)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(link.fromLane, 0)
        XCTAssertEqual(link.toLane, 1)
        XCTAssertEqual(link.toX, kid[0].x + min(kid[0].width, 4) / 2, accuracy: 0.001, "The arc lands where the helper's first record is")
        XCTAssertGreaterThan(link.toX, link.fromX - 10)
    }

    func testNoRecordedLinkMeansNoArc() {
        let lead = marks([moment("t", session: "claude:lead", at: -100, kind: .handoff)])
        let kid = marks([moment("k", session: "claude:kid", at: -90, kind: .tool)])
        XCTAssertTrue(TraceLinks.links(lanes: [("claude:lead", lead), ("claude:kid", kid)]).isEmpty, "A Task call with no recorded receiver is not connected to anything")
    }

    func testLinksToAgentsNotInTheJobSelfLinksAndOrdinaryCallsAreIgnored() {
        let lead = marks([
            moment("a", session: "codex:lead", at: -100, kind: .handoff, related: ["codex:elsewhere"]),
            moment("b", session: "codex:lead", at: -90, kind: .handoff, related: ["codex:lead"]),
            moment("c", session: "codex:lead", at: -80, kind: .tool, related: ["codex:kid"]),
        ])
        XCTAssertTrue(TraceLinks.links(lanes: [("codex:lead", lead), ("codex:kid", [])]).isEmpty)
    }

    func testAReceiverWithNothingInViewStillGetsTheArcAtTheSameTime() throws {
        let lead = marks([moment("h", session: "codex:lead", at: -100, kind: .helperJoined, related: ["codex:kid"])])
        let link = try XCTUnwrap(TraceLinks.links(lanes: [("codex:lead", lead), ("codex:kid", [])]).first)
        XCTAssertEqual(link.toX, link.fromX)
    }

    func testLinksAreBounded() {
        let ids = (0..<40).map { "codex:kid\($0)" }
        let lead = marks((0..<40).map { moment("h\($0)", session: "codex:lead", at: -Double($0 + 1) * 10, kind: .handoff, related: [ids[$0]]) })
        let lanes = [("codex:lead", lead)] + ids.map { ($0, [TraceMark]()) }
        XCTAssertLessThanOrEqual(TraceLinks.links(lanes: lanes).count, TraceLinks.maximumLinks)
    }
}
