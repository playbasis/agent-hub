import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ActivitySnapshotMemoryTests: XCTestCase {
    func testFutureSummaryRecoversAndNewerValidSummaryIsPreserved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SummaryRecovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("snapshot.json")
        let sidecar = directory.appendingPathComponent("snapshot.summary.json")
        let cache = ActivitySnapshotCache(url: url, minimumWriteInterval: 0)
        let now = Date()
        let future = ActivityStartupSummary(generatedAt: now.addingTimeInterval(3_600), projects: [])
        try BridgeJSON.compactEncoder.encode(future).write(to: sidecar)
        let invalid = await cache.loadSummary(now: now)
        XCTAssertNil(invalid)
        cache.save(ActivityOverview(generatedAt: now), force: true, now: now)
        cache.flush()
        let recovered = await cache.loadSummary(now: now)
        XCTAssertEqual(recovered?.generatedAt.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 0.001)

        let newer = ActivityStartupSummary(generatedAt: now.addingTimeInterval(30), projects: [])
        try BridgeJSON.compactEncoder.encode(newer).write(to: sidecar)
        cache.save(ActivityOverview(generatedAt: now), force: true, now: now)
        cache.flush()
        let retained = await cache.loadSummary(now: now)
        XCTAssertEqual(retained?.generatedAt.timeIntervalSince1970 ?? 0, newer.generatedAt.timeIntervalSince1970, accuracy: 0.001)
    }

    func testPartialProjectSummaryIsPrivateAndIndependentOfDetail() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StartupSummary-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("snapshot.json")
        let cache = ActivitySnapshotCache(url: url, minimumWriteInterval: 0)
        let now = Date()
        let older = ActivitySession(id: "1", provider: .codex, nativeID: "1", title: "Earlier", projectPath: "/tmp/example", createdAt: now, updatedAt: now.addingTimeInterval(-10), source: "test")
        let newer = ActivitySession(id: "2", provider: .codex, nativeID: "2", title: "Latest", projectPath: "/tmp/example", createdAt: now, updatedAt: now, source: "test")
        cache.save(ActivityOverview(generatedAt: now, sessions: [older, newer]), force: true, now: now)
        cache.flush()
        let summary = await cache.loadSummary(now: now)
        XCTAssertEqual(summary?.projects.count, 1)
        XCTAssertEqual(summary?.projects.first?.latestTitle, "Latest")
        let sidecar = directory.appendingPathComponent("snapshot.summary.json")
        let bytes = try Data(contentsOf: sidecar)
        let text = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        XCTAssertFalse(text.contains("turns"))
        XCTAssertFalse(text.contains("nativeID"))
        let mode = try FileManager.default.attributesOfItem(atPath: sidecar.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let detail = await cache.load(now: now)
        XCTAssertEqual(detail?.sessions.count, 2)
    }

    func testLegacyDetailCanGenerateSummary() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StartupMigration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ActivitySnapshotCache(url: directory.appendingPathComponent("snapshot.json"))
        let now = Date()
        let absent = await cache.loadSummary(now: now)
        XCTAssertNil(absent)
        cache.migrateSummary(from: ActivityOverview(generatedAt: now))
        cache.flush()
        let migrated = await cache.loadSummary(now: now)
        XCTAssertEqual(migrated?.generatedAt.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 0.001)
    }

    @MainActor
    func testProjectsRequestActivatesFullActivityWhileFixturesWithoutCacheRemainEager() {
        let queue = DispatchQueue(label: "startup-lazy-policy")
        queue.suspend()
        defer { queue.resume() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LazyPolicy-\(UUID().uuidString)/snapshot.json")
        let controller = ActivityReportsController(presentsWindows: false)
        let model = BridgeViewModel(automaticallyConnect: false, workspaceController: controller,
                                    activitySnapshot: ActivitySnapshotCache(url: url, writeQueue: queue))
        XCTAssertFalse(model.shouldCollectProjectActivity)
        model.requestSavedActivityDetail()
        XCTAssertTrue(model.shouldCollectProjectActivity)
        let fixture = BridgeViewModel(automaticallyConnect: false, workspaceController: controller)
        XCTAssertTrue(fixture.shouldCollectProjectActivity)
    }
    func testReportMemoHasABoundAndReleasesClosedWindowData() {
        let cache = ReportScopeCache()
        for index in 0..<1_000 {
            let value: String = cache.value("quota-\(index)") { String(repeating: "a", count: 128) }
            XCTAssertEqual(value.count, 128)
            XCTAssertLessThanOrEqual(cache.derivedValueCount, ReportScopeCache.maximumDerivedValues)
        }
        cache.reset()
        XCTAssertEqual(cache.derivedValueCount, 0)
    }

    func testSlowWriterRetainsOnlyLatestWaitingSnapshotAndHonorsForcedSave() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnapshotMemory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = DispatchQueue(label: "snapshot-memory-fixture")
        let at = Date()
        let cache = ActivitySnapshotCache(url: directory.appendingPathComponent("snapshot.json"), minimumWriteInterval: 3_600, writeQueue: queue)
        cache.save(ActivityOverview(generatedAt: at), now: at)
        cache.flush()
        queue.suspend()
        for index in 1...500 {
            cache.save(ActivityOverview(generatedAt: at.addingTimeInterval(Double(index) / 10)),
                       force: index == 1, now: at.addingTimeInterval(60))
            XCTAssertEqual(cache.pendingSnapshotCount, 1)
        }
        // An older forced generation must not replace the newer queued one.
        cache.save(ActivityOverview(generatedAt: at), force: true, now: at.addingTimeInterval(60))
        queue.resume()
        cache.flush()
        let loaded = await cache.load(now: at.addingTimeInterval(60))
        XCTAssertEqual(loaded?.generatedAt.timeIntervalSince1970 ?? 0, at.addingTimeInterval(50).timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(cache.pendingSnapshotCount, 0)
    }

    func testEqualGenerationPendingCorrectionReplacesPreviousValue() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnapshotCorrection-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = DispatchQueue(label: "snapshot-correction-fixture")
        let at = Date()
        let cache = ActivitySnapshotCache(url: directory.appendingPathComponent("snapshot.json"), writeQueue: queue)
        queue.suspend()
        cache.save(ActivityOverview(generatedAt: at, pinnedSessionID: "first"), force: true, now: at)
        cache.save(ActivityOverview(generatedAt: at, pinnedSessionID: "corrected"), now: at)
        queue.resume()
        cache.flush()
        let loaded = await cache.load(now: at)
        XCTAssertEqual(loaded?.pinnedSessionID, "corrected")
    }

    @MainActor
    func testIdenticalRuntimePollDoesNotRebuildReportsOrRetainAnotherSnapshot() {
        let model = BridgeViewModel(automaticallyConnect: false, activitySnapshot: nil)
        let overview = ActivityOverview(generatedAt: Date())
        model.restoreSavedActivity(overview)
        let revision = model.activityRevision
        XCTAssertTrue(model.isShowingSavedActivity)
        for _ in 0..<100 { XCTAssertTrue(model.acceptRuntimeActivity(overview)) }
        XCTAssertFalse(model.isShowingSavedActivity)
        XCTAssertEqual(model.activityRevision, revision)
    }
}
