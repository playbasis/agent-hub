import Darwin
import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryAssumptionReadbackTests: XCTestCase {
    private typealias Readback = ProjectMemoryAssumptionReadback
    private let known = ISO8601.date("2026-11-28T10:30:00+07:00")!
    private let cutoff = ISO8601.date("2026-11-29T00:05:00+07:00")!
    private let approved = "search local"

    private func directory() throws -> URL {
        let path = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(path) }
        let directory = URL(fileURLWithPath: String(cString: path), isDirectory: true).appendingPathComponent("readback-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func setup(_ path: URL) throws -> (ProjectProfile, ProjectMemoryStore.Evidence) {
        let reference = path.appendingPathComponent("review.txt")
        let bytes = Data("Recorded synthetic source".utf8)
        try bytes.write(to: reference)
        let source = ProjectMemoryStore.Evidence(digest: TraceCrypto.digest(bytes), locator: reference.path, kind: "release note")
        let memory = ProjectProfile.MemoryDecision(kind: "searchDemo", title: "Search demo", outcome: "Not tested",
            owner: "Operator", environment: "local", observedAt: "2026-11-28", deadline: "2026-12-01",
            nextProof: "Run exact check", source: nil, sourceDigest: nil, decisionKey: "search", allowedMemoryScopes: [approved])
        let profile = ProjectProfile(schema: ProjectProfile.schemaName, project: path.path, name: "Fixture", timeZone: "Asia/Bangkok",
            migrations: nil, production: [], memoryDecisions: [memory], memoryProjectID: "example",
            memoryRegisterPath: path.appendingPathComponent("register.sqlite").path)
        return (profile, source)
    }

    private func record(_ key: String, _ value: String, version: Int = 1, scope: String? = nil, in source: ProjectMemoryStore.Evidence,
                        from: String = "2026-11-21", until: String? = nil) -> ProjectMemoryStore.Assumption {
        .init(id: "\(key).\(version)", project: "example", key: key, version: version, valueType: "text", value: value,
              scope: scope ?? approved, owner: "Operator", evidenceRequirement: "receipt", evidenceDigest: source.digest,
              sourceLocator: source.locator, recheckCondition: "Artifact changes", validFrom: from, validUntil: until,
              learnedAt: known, redactedSearchText: "release")
    }

    private func seed(_ values: [ProjectMemoryStore.Assumption], source: ProjectMemoryStore.Evidence, profile: ProjectProfile) throws {
        let path = try XCTUnwrap(profile.memoryRegisterPath)
        let store = try ProjectMemoryStore(url: URL(fileURLWithPath: path), clock: { self.known })
        _ = try store.seed(.init(id: "readback", evidence: [source], assumptions: values,
            dependencies: Set(values.map(\.key)).sorted().map { .init(project: "example", decisionKey: "search", assumptionKey: $0) })) { _ in true }
    }

    func testReadbackSeparatesApplicableHistoricalAndPlannedAndHonorsKnownAt() throws {
        let (profile, source) = try setup(directory())
        try seed([
            record("search.current", "Known now", in: source),
            record("search.old", "Old plan", in: source, until: "2026-11-25"),
            record("search.future", "Future rule", in: source, from: "2026-12-01"),
        ], source: source, profile: profile)

        let report = try XCTUnwrap(Readback.inspect(profile, decisionKey: "search", knownAt: cutoff))
        XCTAssertEqual(report.knownAt, cutoff)
        XCTAssertEqual(report.current.day, "2026-11-29", "The day after Bangkok midnight is distinct from UTC.")
        XCTAssertEqual(report.current.rows.map(\.basis), [.recorded, .historical])
        XCTAssertEqual(report.current.rows.map(\.learned), [known, known])
        XCTAssertEqual(report.current.rows.last?.effective, "2026-11-21 to 2026-11-25 (exclusive)")
        XCTAssertEqual(report.current.rows.first?.recheck, "Artifact changes")
        XCTAssertFalse(report.current.rows.contains { $0.key == "search.future" })
        XCTAssertEqual(report.planned?.day, "2026-12-01")
        XCTAssertTrue(report.planned?.rows.contains { $0.key == "search.future" } == true)
        let early = try XCTUnwrap(Readback.inspect(profile, decisionKey: "search", knownAt: known.addingTimeInterval(-1)))
        XCTAssertEqual(early.current.state, .noScopedRecords)
        XCTAssertTrue(early.planned?.rows.isEmpty == true)
    }

    func testScopeFilterPrecedesKeysValuesAndConflictsInAppAndExport() throws {
        let (profile, source) = try setup(directory())
        try seed([
            record("editorial.private", "Hidden value", scope: "editorial only", in: source),
            record("search.mixed", "Safe local claim", in: source),
            record("search.mixed", "Hidden competing claim", version: 2, scope: "editorial only", in: source),
            record("search.conflict", "Approved claim one", in: source),
            record("search.conflict", "Approved claim two", version: 2, in: source),
        ], source: source, profile: profile)
        let report = try XCTUnwrap(Readback.inspect(profile, decisionKey: "search", knownAt: cutoff))
        XCTAssertTrue(report.current.incompleteCoverage)
        XCTAssertEqual(report.current.rows.map(\.key), ["search.conflict", "search.conflict", "search.mixed"])
        XCTAssertEqual(report.current.rows.map(\.basis), [.conflicting, .conflicting, .recorded])
        let exported = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: profile, index: 0, now: cutoff)).text
        XCTAssertFalse(exported.contains("editorial.private"))
        XCTAssertFalse(exported.contains("Hidden"))
        XCTAssertFalse(exported.contains("search.mixed: conflicting"))
        XCTAssertTrue(exported.contains("search.conflict: conflicting"))
        var noScopes = profile
        noScopes.memoryDecisions?[0].allowedMemoryScopes = []
        XCTAssertNil(Readback.inspect(noScopes, decisionKey: "search", knownAt: cutoff))
        noScopes = profile; noScopes.memoryDecisions?.append(try XCTUnwrap(profile.memoryDecisions?.first))
        XCTAssertNil(Readback.inspect(noScopes, decisionKey: "search", knownAt: cutoff))
    }

    func testCitationCannotRevealChangedSourceOrStaleDate() throws {
        let (profile, source) = try setup(directory())
        try seed([record("search.current", "Known", in: source)], source: source, profile: profile)
        let report = try XCTUnwrap(Readback.inspect(profile, decisionKey: "search", knownAt: cutoff))
        let link = try XCTUnwrap(report.current.rows.first?.citation)
        XCTAssertEqual(Readback.revealPath(link, for: "search", profile: profile, displayed: report, now: cutoff), source.locator)
        XCTAssertNil(Readback.revealPath(link, for: "search", profile: profile, displayed: report, now: cutoff.addingTimeInterval(86_400)))
        try Data("New bytes".utf8).write(to: URL(fileURLWithPath: source.locator))
        XCTAssertNil(Readback.revealPath(link, for: "search", profile: profile, displayed: report, now: cutoff))
        XCTAssertNil(Readback.inspect(profile, decisionKey: "search", knownAt: cutoff)?.current.rows.first?.citation)
    }
}
