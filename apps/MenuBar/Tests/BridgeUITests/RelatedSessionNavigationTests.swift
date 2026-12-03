import Foundation
import XCTest
@testable import BridgeCore
import SwiftUI
@testable import ClaudeCodexBridgeMenuBar

final class RelatedSessionNavigationTests: XCTestCase {
    func testFrozenSessionListContextBecomesStaleOnRefreshOrScopeChange() {
        let profile = ProjectProfile(schema: "project-profile/1", project: "/synthetic",
                                     name: "Synthetic", production: [])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let original = WorkstreamNavigationContext(profile: profile, snapshotAt: now,
            snapshotRevision: 1, from: nil, to: now)
        let same = WorkstreamNavigationContext(profile: profile, snapshotAt: now,
            snapshotRevision: 1, from: nil, to: now)
        let refreshed = WorkstreamNavigationContext(profile: profile, snapshotAt: now,
            snapshotRevision: 2, from: nil, to: now)
        let differentWindow = WorkstreamNavigationContext(profile: profile, snapshotAt: now,
            snapshotRevision: 1, from: now.addingTimeInterval(-3600), to: now)
        XCTAssertEqual(original, same)
        XCTAssertNotEqual(original, refreshed)
        XCTAssertNotEqual(original, differentWindow)
    }

    func testNavigationReturnsToMainActorAfterOffThreadEvidenceRead() async {
        let reachedMain = await Task.detached {
            await RelatedSessionNavigation.ifMatched(.matched) { Thread.isMainThread }
        }.value
        XCTAssertEqual(reachedMain, true)
    }

    func testChangedOrUnavailableEvidenceCannotNavigate() async {
        for status in [ProjectWorkstreamAccounting.AliasEvidence.changed, .unavailable, .unverified] {
            let navigated = await Task.detached {
                await RelatedSessionNavigation.ifMatched(status) { true }
            }.value
            XCTAssertNil(navigated)
        }
    }

    @MainActor
    func testBothOverviewCallbacksAreMainActorIsolated() {
        let profile = ProjectProfile(schema: "project-profile/1", project: "/synthetic",
                                     name: "Synthetic", production: [])
        let now = Date()
        let context = WorkstreamNavigationContext(profile: profile, snapshotAt: now,
            snapshotRevision: 1, from: nil, to: now)
        let section = ProjectWorkstreamSection(profile: profile, sessions: [], snapshotAt: Date(),
            from: nil, to: Date(), openSession: { _, _ in XCTAssertTrue(Thread.isMainThread) },
            frozenAccounting: .constant(nil), relatedExpanded: .constant(false),
            preparation: WorkstreamPreparation(), windowSelection: "thisWeek")
        let overview = ProjectOverviewView(project: .constant("/synthetic"),
            presentation: .constant(ProjectOverviewPresentation()), scrollMemory: ProjectOverviewScrollMemory(),
            workstreamPreparation: WorkstreamPreparation(),
            openSession: { _, _ in XCTAssertTrue(Thread.isMainThread) })
        let sectionCallback: @MainActor (String, WorkstreamNavigationContext) -> Void = section.openSession
        let overviewCallback: @MainActor (String, WorkstreamNavigationContext) -> Void = overview.openSession
        sectionCallback("fixture", context)
        overviewCallback("fixture", context)
    }

    @MainActor
    func testCancelledDelayedEvidenceCannotNavigateAfterReplacement() async {
        let gate = RelatedEvidenceGate()
        let oldRead = SuspendedEvidence()
        let newRead = SuspendedEvidence()
        let delivered = expectation(description: "current evidence delivered")
        var deliveries: [String] = []

        gate.begin(check: { await oldRead.read() }) { _ in deliveries.append("old") }
        await oldRead.waitUntilStarted()
        gate.cancel() // The user changes project, then returns to the original project.
        gate.begin(check: { await newRead.read() }) { _ in
            deliveries.append("new")
            delivered.fulfill()
        }
        await newRead.waitUntilStarted()
        await oldRead.finish()
        await newRead.finish()
        await fulfillment(of: [delivered], timeout: 2)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(deliveries, ["new"], "A cancelled non-cooperative reader must not navigate")
    }
}

private actor SuspendedEvidence {
    private var reader: CheckedContinuation<ProjectWorkstreamAccounting.AliasEvidence, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func read() async -> ProjectWorkstreamAccounting.AliasEvidence {
        await withCheckedContinuation { continuation in
            reader = continuation
            started?.resume()
            started = nil
        }
    }

    func waitUntilStarted() async {
        guard reader == nil else { return }
        await withCheckedContinuation { started = $0 }
    }

    func finish() {
        reader?.resume(returning: .matched)
        reader = nil
    }
}
