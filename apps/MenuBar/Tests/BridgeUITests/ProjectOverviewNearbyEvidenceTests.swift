import Foundation
import XCTest
import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

/// A session's first/last timestamp is not continuous proof of agent work.
final class ProjectOverviewNearbyEvidenceTests: XCTestCase {
    private let zone = TimeZone(secondsFromGMT: 0)!
    private let firstDay = Date(timeIntervalSince1970: 1_800_000_000)
    private let path = "/synthetic/nearby-project"

    private func session(turns: [ActivityTurn]) -> ActivitySession {
        ActivitySession(id: "codex:one", provider: .codex, nativeID: "one", title: "fixture",
                        projectPath: path, createdAt: firstDay, updatedAt: firstDay.addingTimeInterval(3 * 86_400),
                        observedAt: firstDay.addingTimeInterval(4 * 86_400), turns: turns,
                        historyComplete: true, source: "fixture")
    }

    private func turn(_ id: String, at date: Date) -> ActivityTurn {
        ActivityTurn(id: id, startedAt: date, completedAt: date.addingTimeInterval(20), status: "completed")
    }

    func testUndatedGapsBetweenSessionCreationAndUpdateAreNotActiveDays() {
        let activity = firstDay.addingTimeInterval(2 * 86_400)
        let value = NearbyWork.build(sessions: [session(turns: [turn("one", at: activity)])], paths: [path], zone: zone,
                                     range: firstDay.addingTimeInterval(-86_400)...firstDay.addingTimeInterval(4 * 86_400))
        XCTAssertEqual(value.total, 1, "Only a date with a recorded interval is observed; the session may have been idle on other days")
        XCTAssertEqual(value.around(activity, zone: zone), 1)
    }

    func testDuplicateObservationDoesNotDoubleTheSameSessionDay() {
        let activity = firstDay.addingTimeInterval(2 * 86_400)
        let observed = session(turns: [turn("one", at: activity)])
        let value = NearbyWork.build(sessions: [observed, observed], paths: [path], zone: zone,
                                     range: activity.addingTimeInterval(-10)...activity.addingTimeInterval(60))
        XCTAssertEqual(value.around(activity, zone: zone), 1, "Repeated observations of one native session are not separate sessions")
    }

    func testSameSessionDatesWithCorrectedTurnsChangeNearbyEvidence() {
        let first = firstDay.addingTimeInterval(86_400)
        let later = firstDay.addingTimeInterval(3 * 86_400)
        let before = session(turns: [turn("one", at: first)])
        let corrected = session(turns: [turn("one", at: later)])
        let range = firstDay.addingTimeInterval(-86_400)...firstDay.addingTimeInterval(5 * 86_400)
        let a = NearbyWork.build(sessions: [before], paths: [path], zone: zone, range: range)
        let b = NearbyWork.build(sessions: [corrected], paths: [path], zone: zone, range: range)
        XCTAssertNotEqual(a, b, "A new activity revision may correct turns without changing the session timestamps")
    }

    func testNearbyCountUnionsDistinctSessionsAcrossThreeDays() {
        let event = firstDay.addingTimeInterval(2 * 86_400)
        var one = session(turns: [turn("a", at: event.addingTimeInterval(-86_400)),
                                  turn("b", at: event)])
        var two = session(turns: [turn("c", at: event.addingTimeInterval(86_400))])
        one.id = "codex:one"; one.nativeID = "one"
        two.id = "codex:two"; two.nativeID = "two"
        let range = firstDay.addingTimeInterval(-86_400)...firstDay.addingTimeInterval(5 * 86_400)
        let result = NearbyWork.build(sessions: [one, two], paths: [path], zone: zone, range: range)
        XCTAssertEqual(result.around(event, zone: zone), 2, "One session observed twice still counts once")
        XCTAssertEqual(result.total, 2, "Summing sessions by day must not inflate the distinct total")
    }
}
