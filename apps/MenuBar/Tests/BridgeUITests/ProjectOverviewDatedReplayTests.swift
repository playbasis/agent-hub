import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectOverviewDatedReplayTests: XCTestCase {
    private typealias Replay = ProjectOverviewDatedReplay
    private let releaseSource = "/fixtures/retained.json"
    private let cutoff = "2026-11-28T18:00:00+07:00"
    private let mockDigest = String(repeating: "a", count: 64)

    private func load(mutate: (inout [String: String]) -> Void = { _ in },
                      matches: (Replay.Pin) -> Bool = { _ in true },
                      activity: String = #"{ "sessions": [], "sources": [], "repositories": [] }"#) throws -> Replay.Mode {
        let input = Replay.Input(schema: "project-overview-dated-replay/1", cutoff: cutoff,
            profile: .init(path: "/fixtures/profiles/p.json", sha256: mockDigest),
            activity: .init(path: "/fixtures/activity.json", sha256: mockDigest),
            sources: [.init(path: releaseSource, sha256: mockDigest)], register: nil)
        let bytes = try JSONEncoder().encode(input)
        var env = ["BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                   "BRIDGE_PROJECT_DATED_REPLAY": "/fixtures/replay.json",
                   "BRIDGE_PROJECT_DATED_REPLAY_SHA256": TraceCrypto.digest(bytes),
                   "BRIDGE_PROJECT_PROFILES": "/fixtures/profiles",
                   "BRIDGE_REFRESH_FIXTURE": "/fixtures/activity.json"]
        mutate(&env)
        return Replay.load(env, read: { path in
            switch path {
            case "/fixtures/replay.json": return bytes
            case "/fixtures/activity.json": return Data(activity.utf8)
            default: return nil
            }
        }, matches: matches)
    }

    func testReplayFlagCannotAffectLiveModeAndRejectsUnpinnedInputs() throws {
        guard case .live = try load(mutate: { $0.removeValue(forKey: "BRIDGE_UI_PREVIEW") }) else {
            return XCTFail("Live process must ignore dated replay input.")
        }
        let invalid = [
            try load(mutate: { $0["BRIDGE_PROJECT_DATED_REPLAY_SHA256"] = self.mockDigest }),
            try load(mutate: { $0["BRIDGE_PROJECT_PROFILES"] = "/fixtures/other" }),
            try load(matches: { $0.path != self.releaseSource }),
            try load(activity: #"{"sessions":[{"id":"late"}],"repositories":[],"sources":[]}"#)
        ]
        for mode in invalid {
            guard case .invalid = mode else { return XCTFail("Unsafe input was not refused") }
        }
    }

    func testCopyMarksReplayAndLeavesLiveOutputAlone() {
        let zone = TimeZone(secondsFromGMT: 7 * 3600)!
        let at = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(Replay.overviewText("record", asOf: nil, zone: zone), "record")
        XCTAssertEqual(Replay.overviewText("record", asOf: at, zone: zone),
                       "Dated replay · 1970-01-01T07:00:00+07:00 · not live\n\nrecord")
    }

    func testReplaySourceReviewAdmitsOnlyTheActualPinnedRead() throws {
        let mode = try load()
        let zone = TimeZone(secondsFromGMT: 0)!
        func row(_ path: String, digest: String, day: Int) -> ProjectSourceObservation.Review {
            .init(name: "Example", path: path, state: .unchanged,
                  observed: .day(year: 2026, month: 11, day: day), digest: digest, differences: [], message: "")
        }
        XCTAssertTrue(ProjectSourceReviewSection.admits(row(releaseSource, digest: mockDigest, day: 27), mode: mode, zone: zone))
        XCTAssertFalse(ProjectSourceReviewSection.admits(row(releaseSource, digest: String(repeating: "b", count: 64), day: 27),
                                                       mode: mode, zone: zone))
        XCTAssertFalse(ProjectSourceReviewSection.admits(row("/fixtures/other.json", digest: mockDigest, day: 27), mode: mode, zone: zone))
        XCTAssertFalse(ProjectSourceReviewSection.admits(row(releaseSource, digest: mockDigest, day: 29), mode: mode, zone: zone))
    }

    func testOnlyAnExplicitDatedOverviewSnapshotRetainsAnOffscreenPage() {
        var env = ["BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                   "BRIDGE_PROJECT_DATED_REPLAY": "/fixtures/manifest.json",
                   "BRIDGE_REPORTS_SECTION": "Project Overview", "BRIDGE_REPORTS_SNAPSHOT": "/fixtures/overview.png"]
        XCTAssertTrue(Replay.keepsSnapshotMounted(env))
        env.removeValue(forKey: "BRIDGE_REPORTS_SNAPSHOT")
        XCTAssertFalse(Replay.keepsSnapshotMounted(env), "Interactive dated preview should not override native visibility")
        env["BRIDGE_REPORTS_SNAPSHOT"] = "/fixtures/overview.png"
        env["BRIDGE_REPORTS_SECTION"] = "Overview"
        XCTAssertFalse(Replay.keepsSnapshotMounted(env), "Other pages must not override native visibility")
        env["BRIDGE_REPORTS_SECTION"] = "Project Overview"
        env.removeValue(forKey: "BRIDGE_UI_PREVIEW")
        XCTAssertFalse(Replay.keepsSnapshotMounted(env), "Live Hub should not override native visibility")
    }

    func testFrozenCutoffRejectsLaterObservationsAndUnadmittedPathsButAllowsFuturePlanDueDate() throws {
        guard case .fixture(let checkpoint) = try load() else { return XCTFail("Expected a verified fixture") }
        XCTAssertEqual(checkpoint.cutoff, ISO8601DateFormatter().date(from: "2026-11-28T11:00:00Z"))
        let source = ProjectProfile.Source(path: releaseSource)
        let released = ProjectProfile.Release(service: "Reviewer", revision: "12345678", environment: "production",
            observedAt: "2026-11-28T10:59:59Z", summary: "Saved observation", migration: nil, basis: .deployReceipt, source: source)
        var profile = ProjectProfile(schema: ProjectProfile.schemaName, project: "/fixtures/project", name: "Replay",
            timeZone: "Asia/Bangkok", migrations: nil, production: [released],
            milestones: [.init(title: "A plan known at cutoff", due: "2026-12-01", owner: nil, promises: "Local only",
                              notPromised: "Production", missingProof: nil, source: source)])
        XCTAssertTrue(checkpoint.accepts(profile))
        profile.production[0].observedAt = "2026-11-28T11:00:01Z"
        XCTAssertFalse(checkpoint.accepts(profile))
        profile.production = [released]; profile.production[0].source.path = "/fixtures/later.json"
        XCTAssertFalse(checkpoint.accepts(profile))
        profile.production = [released]
        profile.memoryRegisterPath = "/fixtures/live.sqlite"
        XCTAssertFalse(checkpoint.accepts(profile))
    }

    func testLocalDatedProductionAndPartnerPackets() throws {
        guard let root = ProcessInfo.processInfo.environment["BRIDGE_DATED_REPLAY_FIXTURE_DIR"],
              root.hasPrefix("/") else { throw XCTSkip("Synthetic replay fixtures not supplied.") }
        func read(_ key: String) throws -> (Replay.Checkpoint, ProjectProfile, ProjectOverview) {
            let manifest = root + "/" + key + "-input.json"
            let pin = TraceCrypto.digest(try Data(contentsOf: URL(fileURLWithPath: manifest)))
            let env = ["BRIDGE_UI_PREVIEW": "1", "BRIDGE_GOAL_REPLAY_PREVIEW": "1",
                       "BRIDGE_PROJECT_DATED_REPLAY": manifest, "BRIDGE_PROJECT_DATED_REPLAY_SHA256": pin,
                       "BRIDGE_PROJECT_PROFILES": root + "/" + key, "BRIDGE_REFRESH_FIXTURE": root + "/empty-activity.json"]
            guard case let .fixture(checkpoint) = Replay.load(env) else {
                XCTFail("Replay input did not verify for \(key)")
                throw CocoaError(.fileReadCorruptFile)
            }
            let profile = try XCTUnwrap(checkpoint.verifiedProfile())
            return (checkpoint, profile, ProjectOverview.build(profile: profile, readings: [], now: checkpoint.cutoff))
        }
        let productionEarly = try read("prod-before")
        let productionLater = try read("prod-after")
        XCTAssertTrue(productionEarly.2.production.isEmpty)
        XCTAssertEqual(productionLater.2.production.first?.release.revision.prefix(8), "cafe2048")
        XCTAssertTrue(productionLater.2.production.first?.release.summary.contains("move was deferred") == true)
        let partnerEarly = try read("partner-before")
        let partnerLater = try read("partner-after")
        XCTAssertNil(PartnerImportDisplay.read(partnerEarly.1, asOf: partnerEarly.0.cutoff))
        let feed = try XCTUnwrap(PartnerImportDisplay.read(partnerLater.1, asOf: partnerLater.0.cutoff))
        XCTAssertEqual(feed.sourceReportedTargetCount, 5)
        XCTAssertNil(feed.reportedAccepted)
    }
}
