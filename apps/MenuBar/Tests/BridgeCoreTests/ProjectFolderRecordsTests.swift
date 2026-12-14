@testable import BridgeCore
import Foundation
import XCTest

/// What feeds the project list: the folder summary over the whole saved history,
/// and the repository Codex says a thread started in.
final class ProjectFolderRecordsTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_788_000_000)
    private let health = ActivitySourceHealth(id: "codex", status: "ready", checkedAt: Date(timeIntervalSince1970: 1_788_000_000),
                                              lastSuccessAt: Date(timeIntervalSince1970: 1_788_000_000), message: "Fixture")

    private func session(_ id: String, folder: String?, provider: AgentName = .codex, origin: String? = nil, age: Double = 0) -> ActivitySession {
        var value = ActivitySession(id: "\(provider.rawValue):\(id)", provider: provider, nativeID: id, title: "Task \(id)", projectPath: folder,
                                    createdAt: base.addingTimeInterval(age), updatedAt: base.addingTimeInterval(age + 10), observedAt: base.addingTimeInterval(age + 10),
                                    runtimeState: "notLoaded", historyComplete: false, source: "fixture")
        value.repositoryOrigin = origin
        return value
    }

    private func database() throws -> ActivityDatabase {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-folders-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try ActivityDatabase(url: directory.appendingPathComponent("activity.sqlite"))
    }

    func testFolderCountsCoverTheWholeHistoryNotJustTheRecentWindow() throws {
        let database = try database()
        // 300 sessions in an old folder, then 3 recent ones elsewhere: the page window (250 newest) cannot see the old folder.
        var sessions = (0 ..< 300).map { session("old\($0)", folder: "/Users/me/old-project", age: Double($0)) }
        sessions += (0 ..< 3).map { session("new\($0)", folder: "/Users/me/new-project", age: 10_000 + Double($0)) }
        try database.merge([ActivityCollection(sessions: sessions, health: health)], now: base)
        let overview = try database.overview()
        XCTAssertFalse(overview.sessions.contains { $0.projectPath == "/Users/me/old-project" && $0.id == "codex:old0" }, "The window is bounded")
        let folders = try XCTUnwrap(overview.projectFolders)
        XCTAssertEqual(folders.first { $0.path == "/Users/me/old-project" }?.sessions, 300)
        XCTAssertEqual(folders.first { $0.path == "/Users/me/new-project" }?.sessions, 3)
        XCTAssertEqual(folders.first { $0.path == "/Users/me/new-project" }?.lastUpdatedAt, base.addingTimeInterval(10_012), "Latest activity, in the units it was written")
    }

    func testOnlyRepositoryIdentitySurvivesRemoteNormalization() {
        XCTAssertEqual(RepositoryOrigin.normalize("https://user:demo@example.org/unit/project.git?access=not-for-storage#part"), "example.org/unit/project")
        XCTAssertEqual(RepositoryOrigin.normalize("git@example.org:unit/project.git"), "example.org/unit/project")
        XCTAssertNil(RepositoryOrigin.normalize("file:///fixture/unit/project.git"))
        XCTAssertNil(RepositoryOrigin.normalize("https://user@another@example.org/unit/project"))
        XCTAssertNil(RepositoryOrigin.normalize("https://example.org/unit/../project"))
        XCTAssertNil(RepositoryOrigin.normalize("https://example.org/unit/project%3Fsecret"))
    }

    func testProvidersOriginsAndMissingFoldersAreCountedSeparately() throws {
        let database = try database()
        try database.merge([ActivityCollection(sessions: [
            session("a", folder: "/Users/me/app", origin: "github.com/o/app"), session("b", folder: "/Users/me/app", origin: "github.com/o/app"),
            session("c", folder: "/Users/me/app", origin: "github.com/o/fork"), session("d", folder: "/Users/me/app"),
            session("e", folder: "/Users/me/app", provider: .claude), session("f", folder: nil), session("g", folder: ""),
        ], health: health)], now: base)
        let folders = try XCTUnwrap(try database.overview().projectFolders)
        let app = try XCTUnwrap(folders.first { $0.path == "/Users/me/app" })
        XCTAssertEqual(app.sessions, 5)
        XCTAssertEqual(app.providers, ["codex": 4, "claude": 1])
        XCTAssertEqual(app.origins, ["github.com/o/app": 2, "github.com/o/fork": 1], "A session with no recorded repository adds to none")
        XCTAssertEqual(folders.first { $0.path == nil }?.sessions, 2, "Empty and missing folders are one unattributed record")
        XCTAssertEqual(folders.map(\.sessions).reduce(0, +), 7, "Every saved session is in exactly one record")
    }

    func testARecordedRepositorySurvivesAPassThatDidNotCarryIt() throws {
        let database = try database()
        try database.merge([ActivityCollection(sessions: [session("a", folder: "/Users/me/app", origin: "github.com/o/app")], health: health)], now: base)
        var later = session("a", folder: "/Users/me/app", origin: nil)
        later.observedAt = base.addingTimeInterval(500); later.updatedAt = base.addingTimeInterval(400)
        try database.merge([ActivityCollection(sessions: [later], health: health)], now: base)
        XCTAssertEqual(try database.overview().sessions.first?.repositoryOrigin, "github.com/o/app")
        var corrected = later
        corrected.repositoryOrigin = "github.com/o/renamed"; corrected.observedAt = base.addingTimeInterval(900)
        try database.merge([ActivityCollection(sessions: [corrected], health: health)], now: base)
        XCTAssertEqual(try database.overview().sessions.first?.repositoryOrigin, "github.com/o/renamed", "A newer reading still wins")
    }

    func testSavedSnapshotsFromBeforeTheseFieldsStillDecode() throws {
        let old = #"{"schemaVersion":"activity/1","generatedAt":"2026-12-01T00:00:00Z","sessions":[],"sources":[],"repositories":[]}"#
        let overview = try BridgeJSON.decoder.decode(ActivityOverview.self, from: Data(old.utf8))
        XCTAssertNil(overview.projectFolders)
        let round = try BridgeJSON.decoder.decode(ActivityOverview.self, from: try BridgeJSON.compactEncoder.encode(
            ActivityOverview(generatedAt: base, projectFolders: [ProjectFolderRecord(path: "/a", sessions: 2, lastUpdatedAt: base, providers: ["codex": 2], origins: ["h/o/r": 1])])))
        XCTAssertEqual(round.projectFolders?.first?.origins, ["h/o/r": 1])
    }

    // MARK: Codex

    private func thread(_ extra: [String: Any] = [:]) -> [String: Any] {
        var object: [String: Any] = ["id": "t1", "createdAt": 1_800_000_000, "updatedAt": 1_800_000_100, "cwd": "/Users/me/app", "status": ["type": "notLoaded"]]
        object.merge(extra) { _, new in new }
        return object
    }

    func testCodexThreadsKeepOnlyTheNormalisedRepositoryAndNeverTheCredential() throws {
        let withToken = thread(["gitInfo": ["originUrl": "https://user:fixture-userinfo@GitHub.com/o/app.git", "sha": "abc", "branch": "main"]])
        let parsed = try XCTUnwrap(CodexActivityParser.session(withToken, turns: [], goal: nil, telemetry: CodexActivityTranscript(), historyComplete: false, now: base))
        XCTAssertEqual(parsed.repositoryOrigin, "github.com/o/app")
        let encoded = String(decoding: try JSONEncoder().encode(parsed), as: UTF8.self)
        XCTAssertFalse(encoded.contains("fixture-userinfo"))
        XCTAssertFalse(encoded.contains("user:"))
        for extra in [[:], ["gitInfo": NSNull()], ["gitInfo": ["originUrl": NSNull()]], ["gitInfo": ["originUrl": "/Users/me/local-only"]], ["gitInfo": "garbage"]] as [[String: Any]] {
            XCTAssertNil(CodexActivityParser.session(thread(extra), turns: [], goal: nil, telemetry: CodexActivityTranscript(), historyComplete: false, now: base)?.repositoryOrigin)
        }
    }
}
