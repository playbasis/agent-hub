import Darwin
import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryPromotionBaselineTests: XCTestCase {
    private typealias Baseline = ProjectMemoryPromotionBaseline
    private let learned = ISO8601.date("2026-11-26T20:00:00+07:00")!
    private let later = ISO8601.date("2026-11-29T05:00:00+07:00")!
    private let key = "promotion"

    private func fixture(scope: String = "saved promotion baseline", evidenceKind: String = "maintenance-baseline",
                         conflict: Bool = false) throws -> (ProjectProfile, URL) {
        let raw = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(raw) }
        let dir = URL(fileURLWithPath: String(cString: raw)).appendingPathComponent("promotion-baseline-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("schema-baseline.md")
        let bytes = Data("Synthetic retained baseline".utf8)
        try bytes.write(to: source)
        let evidence = ProjectMemoryStore.Evidence(digest: TraceCrypto.digest(bytes), locator: source.path, kind: evidenceKind)
        let register = dir.appendingPathComponent("register.sqlite")
        func record(id: String, version: Int, statement: String) -> ProjectMemoryStore.Assumption {
            .init(id: id, project: "example", key: "production.schema.manifest", version: version,
                  valueType: "text", value: statement, scope: scope, owner: "Operator", evidenceRequirement: "retain baseline",
                  evidenceDigest: evidence.digest, sourceLocator: evidence.locator, recheckCondition: "Compare exact manifests again",
                  validFrom: "2026-11-26", validUntil: "2026-11-27", learnedAt: learned, redactedSearchText: "release")
        }
        var statements = [record(id: "first", version: 1, statement: "Local 0098; production 0099 /Users/example/baseline")]
        if conflict { statements.append(record(id: "second", version: 2, statement: "Local 0100; production 0099")) }
        let store = try ProjectMemoryStore(url: register, clock: { self.learned })
        _ = try store.seed(.init(id: "example", evidence: [evidence], assumptions: statements, dependencies: [
            .init(project: "example", decisionKey: key, assumptionKey: "production.schema.manifest"),
            .init(project: "example", decisionKey: "demo", assumptionKey: "production.schema.manifest")
        ])) { _ in true }
        let promotion = ProjectProfile.MemoryDecision(kind: "searchPromotion", title: "Promote", outcome: "Not proven",
            owner: "Operator", environment: "Proposed production promotion", observedAt: "2026-11-26", deadline: nil,
            nextProof: "Check exact manifest", source: nil, sourceDigest: nil, decisionKey: key,
            allowedMemoryScopes: ["saved promotion baseline"])
        var demo = promotion
        demo.kind = "searchDemo"; demo.environment = "local"; demo.decisionKey = "demo"
        return (.init(schema: ProjectProfile.schemaName, project: dir.path, name: "Example", timeZone: "Asia/Bangkok",
                      migrations: nil, production: [], memoryDecisions: [promotion, demo], memoryProjectID: "example",
                      memoryRegisterPath: register.path), source)
    }

    func testExactHistoricalComparisonDoesNotAppearBeforeItWasLearnedOrForDemo() throws {
        let (profile, source) = try fixture()
        XCTAssertEqual(Baseline.read(profile: profile, decisionKey: key, knownAt: learned.addingTimeInterval(-1)), .notRecorded)
        XCTAssertEqual(Baseline.read(profile: profile, decisionKey: "demo", knownAt: later), .notRecorded)
        guard case .observed(let atLearned) = Baseline.read(profile: profile, decisionKey: key, knownAt: learned),
              case .observed(let historical) = Baseline.read(profile: profile, decisionKey: key, knownAt: later) else {
            return XCTFail("Expected the approved saved baseline")
        }
        XCTAssertFalse(atLearned.historical)
        XCTAssertTrue(historical.historical)
        XCTAssertEqual(historical.effectiveDay, "2026-11-26")
        XCTAssertEqual(historical.learnedAt, learned)
        XCTAssertTrue(historical.comparison.contains("Local 0098; production 0099"))
        XCTAssertFalse(historical.comparison.contains("/Users/"))
        XCTAssertEqual(Baseline.revealPath(historical, profile: profile, decisionKey: key, knownAt: later), source.path)
        XCTAssertNil(Baseline.revealPath(historical, profile: profile, decisionKey: "demo", knownAt: later))
        try Data("Changed bytes".utf8).write(to: source)
        XCTAssertNil(Baseline.revealPath(historical, profile: profile, decisionKey: key, knownAt: later))
        XCTAssertEqual(Baseline.read(profile: profile, decisionKey: key, knownAt: later), .unverifiedSource)
    }

    func testHiddenAmbiguousAndWrongSourceRecordsNeverBecomeAComparison() throws {
        let (hidden, _) = try fixture(scope: "local only")
        XCTAssertEqual(Baseline.read(profile: hidden, decisionKey: key, knownAt: later), .notRecorded)
        let (wrongType, _) = try fixture(evidenceKind: "chat-quote")
        XCTAssertEqual(Baseline.read(profile: wrongType, decisionKey: key, knownAt: later), .unverifiedSource)
        let (conflicting, _) = try fixture(conflict: true)
        XCTAssertEqual(Baseline.read(profile: conflicting, decisionKey: key, knownAt: learned), .ambiguous)
        XCTAssertEqual(Baseline.read(profile: conflicting, decisionKey: key, knownAt: later), .ambiguous)
        var (duplicate, _) = try fixture()
        var second = try XCTUnwrap(duplicate.memoryDecisions?.first); second.decisionKey = "other-production"
        duplicate.memoryDecisions?.append(second)
        XCTAssertEqual(Baseline.read(profile: duplicate, decisionKey: key, knownAt: later), .notRecorded)
    }
}
