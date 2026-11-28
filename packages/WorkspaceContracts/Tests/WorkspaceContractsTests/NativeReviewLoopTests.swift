import Foundation
import XCTest
import WorkspaceContracts

final class NativeReviewLoopTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100)
    private let worktree = UUID()
    private func target(_ digest: String) -> NativeReviewLoop.Target {
        .init(worktreeID: worktree, head: "fixture-base", contentDigest: digest)
    }
    private func loop() -> NativeReviewLoop {
        .init(target: target("baseline"), deadline: now.addingTimeInterval(60))
    }

    func testResumeProjectSwitchPilotProducesFourLinkedSyntheticReceipts() throws {
        var run = loop()
        var sameTree = target("baseline")
        var prior: NativeReviewLoop.Receipt?
        for phase in NativeReviewLoop.Phase.allCases {
            let ticket = try XCTUnwrap(run.admit(now: now, observed: sameTree, authentication: .nativeSubscription))
            XCTAssertEqual(ticket.phase, phase)
            XCTAssertEqual(ticket.previousReceiptID, prior?.id)
            XCTAssertEqual(ticket.resumeSessionID, phase == .revise ? "fixture-codex" : phase == .recheck ? "fixture-claude" : nil)
            XCTAssertNil(run.admit(now: now, observed: sameTree, authentication: .nativeSubscription), "One admitted turn at a time")
            if phase == .build { sameTree = target("first-patch") }
            if phase == .revise { sameTree = target("revised-patch") }
            let check = NativeReviewLoop.Check(criterionID: "resume-project-switch/v1",
                                              evidenceID: "fixture-\(phase.rawValue)", target: sameTree,
                                              result: phase == .recheck ? .passed : .unknown)
            prior = try run.record(ticket: ticket, now: now, observed: sameTree,
                                   nativeSessionID: "fixture-\(phase.provider.rawValue)",
                                   nativeTurnID: "fixture-\(phase.rawValue)", authentication: .nativeSubscription,
                                   checks: [check])
            XCTAssertNil(prior?.stopped)
            XCTAssertNil(prior?.reportedTokens)
        }
        XCTAssertTrue(run.exchangeFinished)
        XCTAssertNil(run.nextPhase)
        let data = try JSONEncoder().encode(run.receipts)
        XCTAssertEqual(try JSONDecoder().decode([NativeReviewLoop.Receipt].self, from: data), run.receipts)
        XCTAssertEqual(run.receipts.last?.checks.first?.target, target("revised-patch"))
    }

    func testNoLaunchOnUnknownAuthenticationDriftOrDeadline() {
        var unknown = loop()
        XCTAssertNil(unknown.admit(now: now, observed: target("baseline"), authentication: .unknown))
        XCTAssertEqual(unknown.stopped, .authentication)
        var changed = loop()
        XCTAssertNil(changed.admit(now: now, observed: target("changed-before-run"), authentication: .nativeSubscription))
        XCTAssertEqual(changed.stopped, .workspaceChanged)
        var expired = loop()
        XCTAssertNil(expired.admit(now: expired.deadline, observed: target("baseline"), authentication: .nativeSubscription))
        XCTAssertEqual(expired.stopped, .deadline)
    }

    func testReviewCannotChangeTreeAndQuotaDoesNotSilentlyRetry() throws {
        var run = loop()
        let build = try XCTUnwrap(run.admit(now: now, observed: target("baseline"), authentication: .nativeSubscription))
        try run.record(ticket: build, now: now, observed: target("patch"), nativeSessionID: "fixture-codex",
                       authentication: .nativeSubscription)
        let review = try XCTUnwrap(run.admit(now: now, observed: target("patch"), authentication: .nativeSubscription))
        XCTAssertThrowsError(try run.record(ticket: build, now: now, observed: target("patch"),
                                            nativeSessionID: "fixture-codex", authentication: .nativeSubscription)) {
            XCTAssertEqual($0 as? NativeReviewLoop.Rejection, .wrongTicket)
        }
        let receipt = try run.record(ticket: review, now: now, observed: target("reviewer-write"),
                                     nativeSessionID: "fixture-claude", authentication: .nativeSubscription)
        XCTAssertEqual(receipt.stopped, .workspaceChanged)
        XCTAssertNil(run.nextPhase)
        var exhausted = loop()
        let ticket = try XCTUnwrap(exhausted.admit(now: now, observed: target("baseline"), authentication: .nativeSubscription))
        try exhausted.record(ticket: ticket, now: now, observed: target("baseline"), nativeSessionID: nil,
                             authentication: .nativeSubscription, failure: .quota)
        XCTAssertEqual(exhausted.stopped, .quota)
        XCTAssertNil(exhausted.nextPhase)
    }

    func testStaleCheckAndResumeOfAnotherThreadDoNotAdvance() throws {
        var run = loop()
        let build = try XCTUnwrap(run.admit(now: now, observed: target("baseline"), authentication: .nativeSubscription))
        let stale = NativeReviewLoop.Check(criterionID: "race", evidenceID: "old-check", target: target("baseline"), result: .passed)
        XCTAssertThrowsError(try run.record(ticket: build, now: now, observed: target("patch"),
                                            nativeSessionID: "fixture-codex", authentication: .nativeSubscription, checks: [stale])) {
            XCTAssertEqual($0 as? NativeReviewLoop.Rejection, .unboundCheck)
        }
        XCTAssertEqual(run.pending, build)
        XCTAssertTrue(run.receipts.isEmpty)
        try run.record(ticket: build, now: now, observed: target("patch"), nativeSessionID: "fixture-codex",
                       authentication: .nativeSubscription)
        let review = try XCTUnwrap(run.admit(now: now, observed: target("patch"), authentication: .nativeSubscription))
        try run.record(ticket: review, now: now, observed: target("patch"), nativeSessionID: "fixture-claude",
                       authentication: .nativeSubscription)
        let revise = try XCTUnwrap(run.admit(now: now, observed: target("patch"), authentication: .nativeSubscription))
        XCTAssertEqual(revise.resumeSessionID, "fixture-codex")
        try run.record(ticket: revise, now: now, observed: target("patch"), nativeSessionID: "unrelated-thread",
                       authentication: .nativeSubscription)
        XCTAssertEqual(run.stopped, .sessionMismatch)
    }

    func testReplayedNativeTurnCannotCompleteAResumedPhase() throws {
        var run = loop()
        let tree = target("baseline")
        let build = try XCTUnwrap(run.admit(now: now, observed: tree, authentication: .nativeSubscription))
        try run.record(ticket: build, now: now, observed: tree, nativeSessionID: "codex", nativeTurnID: "t1",
                       authentication: .nativeSubscription)
        let review = try XCTUnwrap(run.admit(now: now, observed: tree, authentication: .nativeSubscription))
        try run.record(ticket: review, now: now, observed: tree, nativeSessionID: "claude", nativeTurnID: "t1",
                       authentication: .nativeSubscription)
        let revise = try XCTUnwrap(run.admit(now: now, observed: tree, authentication: .nativeSubscription))
        let replay = try run.record(ticket: revise, now: now, observed: tree, nativeSessionID: "codex", nativeTurnID: "t1",
                                     authentication: .nativeSubscription, reportedTokens: 123)
        XCTAssertEqual(replay.stopped, .duplicateNativeTurn)
        XCTAssertNil(replay.reportedTokens, "A replay does not add the original turn's usage again")
        XCTAssertFalse(run.exchangeFinished)
        XCTAssertNil(run.nextPhase)
    }
}
