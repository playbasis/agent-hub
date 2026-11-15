import XCTest
@testable import BridgeCore

final class TelemetryCoverageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func lane(_ provider: AgentName, _ moments: [LiveMoment] = [], plan: DeclaredPlan? = nil, goal: DeclaredGoal? = nil) -> LiveTailLane {
        LiveTailLane(sessionID: "\(provider.rawValue):s", provider: provider, status: .watching, moments: moments, plan: plan, goal: goal,
                     lastWrittenAt: now, lastCheckedAt: now, evicted: 0, skippedStretches: 0)
    }

    private func moment(_ kind: LiveMoment.Kind, _ outcome: LiveMoment.Outcome = .succeeded, provider: AgentName = .claude) -> LiveMoment {
        LiveMoment(id: UUID().uuidString, provider: provider, sessionID: "\(provider.rawValue):s", kind: kind, category: "tests", startedAt: now,
                   endedAt: outcome == .open ? nil : now.addingTimeInterval(1), outcome: outcome)
    }

    func testEveryProviderAndSignalHasAnEntryWithANote() {
        for provider in [AgentName.claude, .codex] {
            for signal in TelemetryCoverage.Signal.allCases {
                let entry = TelemetryCoverage.entry(signal, provider: provider)
                XCTAssertFalse(entry.note.isEmpty, "\(provider) \(signal)")
            }
        }
    }

    func testTheTwoProvidersDifferWhereTheirRecordsDo() {
        XCTAssertEqual(TelemetryCoverage.entry(.inFlight, provider: .claude).support, .partial)
        XCTAssertEqual(TelemetryCoverage.entry(.inFlight, provider: .codex).support, .notRecorded)
        XCTAssertEqual(TelemetryCoverage.entry(.goal, provider: .codex).support, .recorded)
        XCTAssertEqual(TelemetryCoverage.entry(.goal, provider: .claude).support, .notRecorded)
        XCTAssertEqual(TelemetryCoverage.entry(.handoffs, provider: .codex).support, .recorded)
        XCTAssertEqual(TelemetryCoverage.entry(.handoffs, provider: .claude).support, .partial)
        XCTAssertEqual(TelemetryCoverage.entry(.questions, provider: .codex).support, .unverified, "Unverified, not asserted absent")
        XCTAssertEqual(TelemetryCoverage.entry(.plan, provider: .claude).support, .recorded)
        XCTAssertEqual(TelemetryCoverage.entry(.plan, provider: .codex).support, .recorded)
    }

    func testSeenIsWhatAppearedAndNotRecordedIsNeverShownAsMissing() {
        var plan = DeclaredPlan(source: .codex)
        plan.replace(with: [("a", .active)], at: now)
        let codex = TelemetryCoverage.states(for: lane(.codex, [moment(.tool, provider: .codex)], plan: plan,
                                                      goal: DeclaredGoal(status: "active", tokensUsed: 1, timeUsedSeconds: 1, at: now)))
        func seen(_ states: [TelemetryCoverage.SignalState], _ signal: TelemetryCoverage.Signal) -> TelemetryCoverage.Seen { states.first { $0.signal == signal }!.seen }
        XCTAssertEqual(seen(codex, .plan), .seen)
        XCTAssertEqual(seen(codex, .goal), .seen)
        XCTAssertEqual(seen(codex, .timing), .seen)
        XCTAssertEqual(seen(codex, .inFlight), .notRecorded, "Codex doesn't write in-flight actions, so it is not shown as merely unseen")
        XCTAssertEqual(seen(codex, .handoffs), .notSeen)

        let claude = TelemetryCoverage.states(for: lane(.claude, [moment(.tool, .open), moment(.question, .open), moment(.handoff, .denied)]))
        XCTAssertEqual(seen(claude, .inFlight), .seen)
        XCTAssertEqual(seen(claude, .questions), .seen)
        XCTAssertEqual(seen(claude, .goal), .notRecorded)
        XCTAssertEqual(seen(claude, .plan), .notSeen)
        XCTAssertEqual(claude.count, TelemetryCoverage.Signal.allCases.count)
    }

    func testAnEmptyLaneSeesNothingYetRecordsNothingFalsely() {
        let states = TelemetryCoverage.states(for: lane(.claude))
        XCTAssertTrue(states.allSatisfy { $0.seen != .seen })
        XCTAssertFalse(TelemetryCoverage.explanation.isEmpty)
        XCTAssertTrue(TelemetryCoverage.explanation.contains("Goal: Claude Code no, Codex yes"))
    }
}
