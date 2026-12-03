import XCTest
import SwiftUI
import AppKit
import Combine
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

private actor HostedReadbackGate {
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    let oldStarted: XCTestExpectation
    let newStarted: XCTestExpectation
    init(oldStarted: XCTestExpectation, newStarted: XCTestExpectation) { self.oldStarted = oldStarted; self.newStarted = newStarted }
    private func register(_ revision: UInt64, _ continuation: CheckedContinuation<Void, Never>) {
        waiters[revision] = continuation
        if revision == 1 { oldStarted.fulfill() } else { newStarted.fulfill() }
    }
    func wait(_ revision: UInt64) async {
        await withCheckedContinuation { register(revision, $0) }
    }
    func release(_ revision: UInt64) { waiters.removeValue(forKey: revision)?.resume() }
    func releaseAll() { let all = waiters.values; waiters.removeAll(); for waiter in all { waiter.resume() } }
}

@MainActor private final class HostedReadbackModel: ObservableObject {
    @Published var key: ProjectMemoryReadbackKey
    @Published var published: [UInt64] = []
    let coordinator = ProjectMemoryReadbackCoordinator()
    let gate: HostedReadbackGate
    let newPublished: XCTestExpectation
    let oldFinished: XCTestExpectation
    let startGate: HostedReadbackGate?
    let lifetime = UUID()
    init(key: ProjectMemoryReadbackKey, gate: HostedReadbackGate, newPublished: XCTestExpectation, oldFinished: XCTestExpectation, startGate: HostedReadbackGate? = nil) {
        self.key = key; self.gate = gate; self.newPublished = newPublished; self.oldFinished = oldFinished; self.startGate = startGate
    }
    func run(_ captured: ProjectMemoryReadbackKey) async {
        let revision = captured.activityRevision, gate = self.gate
        defer { if revision == 1 { oldFinished.fulfill() } }
        if revision == 1, let startGate { await startGate.wait(1) }
        await coordinator.run(key: captured, lifetime: lifetime, currentLifetime: { self.lifetime }, parentIsCurrent: { [weak self] expected in self?.key == expected }, jobs: [{
            await gate.wait(revision)
            return .verified([])
        }]) { [weak self] _ in
            guard let self else { return }
            self.published.append(revision)
            if revision == 2 { self.newPublished.fulfill() }
        }
    }
}

@MainActor private struct HostedLateStartHarness: View {
    @ObservedObject var model: HostedReadbackModel
    var body: some View {
        let key = model.key
        Text("Synthetic delayed start")
            .task(id: key) { _ = Task { @MainActor in await model.run(key) } }
    }
}

@MainActor private struct HostedReadbackHarness: View {
    @ObservedObject var model: HostedReadbackModel
    var body: some View {
        let key = model.key
        Text("Synthetic readback")
            .task(id: key) { await model.run(key) }
    }
}

final class ProjectMemoryReadbackLifecycleHostTests: XCTestCase {
    @MainActor
    func testHostedNewRevisionPublishesBeforeLateOldRevision() async throws {
        let json: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic", "name": "Synthetic", "production": []]
        let profile = try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: json))
        let old = ProjectMemoryReadbackKey(profile: profile, activityRevision: 1, overviewRevision: Date(timeIntervalSince1970: 10))
        let new = ProjectMemoryReadbackKey(profile: profile, activityRevision: 2, overviewRevision: Date(timeIntervalSince1970: 20))
        let oldStarted = expectation(description: "old read started"), newStarted = expectation(description: "new read started")
        let newPublished = expectation(description: "new read published"), oldFinished = expectation(description: "old read finished")
        let gate = HostedReadbackGate(oldStarted: oldStarted, newStarted: newStarted)
        let model = HostedReadbackModel(key: old, gate: gate, newPublished: newPublished, oldFinished: oldFinished)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        // Swift retains this window; AppKit must not independently release it
        // on close or XCTest's autorelease-pool drain may over-release it.
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HostedReadbackHarness(model: model))
        window.orderFront(nil)
        defer { window.close() }
        await fulfillment(of: [oldStarted], timeout: 5)
        model.key = new
        await fulfillment(of: [newStarted], timeout: 5)
        await gate.release(2)
        await fulfillment(of: [newPublished], timeout: 5)
        await gate.release(1)
        await fulfillment(of: [oldFinished], timeout: 5)
        XCTAssertEqual(model.published, [2])
        await gate.releaseAll()
    }

    @MainActor
    func testHostedOldStartCannotInvalidateAlreadyStartedNewKey() async throws {
        let json: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic", "name": "Synthetic", "production": []]
        let profile = try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: json))
        let old = ProjectMemoryReadbackKey(profile: profile, activityRevision: 1, overviewRevision: Date(timeIntervalSince1970: 10))
        let new = ProjectMemoryReadbackKey(profile: profile, activityRevision: 2, overviewRevision: Date(timeIntervalSince1970: 20))
        let oldStartDelayed = expectation(description: "old start delayed"), unused = XCTestExpectation(description: "unused")
        let unusedOld = XCTestExpectation(description: "unused old read"), newStarted = expectation(description: "new read started")
        let newPublished = expectation(description: "new published"), oldFinished = expectation(description: "old rejected")
        let startGate = HostedReadbackGate(oldStarted: oldStartDelayed, newStarted: unused)
        let readGate = HostedReadbackGate(oldStarted: unusedOld, newStarted: newStarted)
        let model = HostedReadbackModel(key: old, gate: readGate, newPublished: newPublished, oldFinished: oldFinished, startGate: startGate)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HostedLateStartHarness(model: model)); window.orderFront(nil)
        defer { window.close() }
        await fulfillment(of: [oldStartDelayed], timeout: 5)
        model.key = new
        await fulfillment(of: [newStarted], timeout: 5)
        // The old unstructured task has not been cancelled; it starts after
        // the new coordinator epoch but must not replace that epoch.
        await startGate.release(1)
        await fulfillment(of: [oldFinished], timeout: 5)
        await readGate.release(2)
        await fulfillment(of: [newPublished], timeout: 5)
        XCTAssertEqual(model.published, [2])
        await startGate.releaseAll(); await readGate.releaseAll()
    }
}
