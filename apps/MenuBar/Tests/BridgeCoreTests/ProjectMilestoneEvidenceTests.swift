import Darwin
import Foundation
import XCTest
@testable import BridgeCore

final class ProjectMilestoneEvidenceTests: XCTestCase {
    private typealias Links = ProjectMilestoneEvidence
    private let due = "2026-12-01"
    private let title = "Local Search demo"
    private let nativeSession = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    private let turn = "codex:turn:exact-turn"
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func directory() throws -> URL {
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        let dir = URL(fileURLWithPath: String(cString: physical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func pin(_ data: Data, to path: URL) throws -> Links.Pin {
        try data.write(to: path)
        return .init(path: path.path, sha256: TraceCrypto.digest(data))
    }
    private func page(itemID: String = "native-result", callID: String = "native-call",
                      kind: String = "functionCallOutput", output: String = "Synthetic evidence output") -> WorkEvidenceBatch {
        WorkEvidenceParser.codex(["data": [["turnId":"exact-turn", "item": [
            "id": itemID, "callId": callID, "type": kind, "output": output
        ]]]], includeText: false, expectedTurnID: "exact-turn")
    }
    private func fixture(relatedOnly: Bool = false, project: String = "pilot") throws -> (ProjectProfile, Links.Reference, Links.Pin) {
        let dir = try directory()
        let source = try pin(Data("Synthetic milestone".utf8), to: dir.appendingPathComponent("milestone.txt"))
        let artifact = try pin(Data("Synthetic acceptance receipt".utf8), to: dir.appendingPathComponent("result.json"))
        let digest = try XCTUnwrap(page().items.first?.digest)
        let link = Links.Manifest(schema: Links.schema, id: "search-demo-link", projectID: project, milestoneTitle: title,
            milestoneDue: due, milestoneSourceSHA256: source.sha256, provider: .codex, nativeSessionID: nativeSession,
            toolResult: relatedOnly ? nil : .init(turnID: turn, nativeItemID: "native-result", callID: "native-call",
                                                  payloadSHA256: digest, output: artifact, outputKind: .acceptanceReceipt))
        let manifest = try pin(JSONEncoder().encode(link), to: dir.appendingPathComponent("link.json"))
        let reference = Links.Reference(id: link.id, projectID: "pilot", milestoneTitle: title, milestoneDue: due, milestoneSource: source, manifest: manifest)
        var profile = ProjectProfile(schema: ProjectProfile.schemaName, project: "/pilot", name: "Pilot", production: [])
        profile.memoryProjectID = "pilot"
        profile.milestones = [.init(title: title, due: due, promises: "Local evidence only", source: .init(path: source.path))]
        profile.milestoneEvidenceLinks = [reference]
        return (profile, reference, artifact)
    }
    private func session(id: String? = nil, provider: AgentName = .codex, turnID: String? = nil) -> ActivitySession {
        .init(id: id ?? "codex:" + nativeSession, provider: provider, nativeID: nativeSession, title: "Synthetic work",
              createdAt: now, updatedAt: now, turns: [.init(id: turnID ?? turn)], source: "synthetic")
    }

    func testExactResultAndUnchangedReceiptAreNeededToReveal() throws {
        let (profile, reference, artifact) = try fixture(), saved = [session()]
        XCTAssertNoThrow(try profile.validate())
        guard case let .recordedTurn(target) = Links.assess(reference, profile: profile, sessions: saved) else {
            return XCTFail("Expected an exact saved turn")
        }
        XCTAssertEqual(Links.match(target, in: page()), .matched)
        XCTAssertTrue(Links.mayReveal(target, profile: profile, sessions: saved, batch: page()))
        XCTAssertEqual(Links.match(target, in: page(itemID: "native-result-suffix")), .notInPage)
        XCTAssertEqual(Links.match(target, in: page(callID: "other-call")), .differentResult)
        XCTAssertEqual(Links.match(target, in: page(kind: "commandExecution")), .differentResult)
        XCTAssertEqual(Links.match(target, in: page(output: "Different payload")), .differentResult)
        let original = page()
        let duplicate = WorkEvidenceBatch(items: original.items + original.items, isPartial: true,
                                          message: "", adapterVersion: original.adapterVersion)
        XCTAssertEqual(Links.match(target, in: duplicate), .ambiguous)
        try Data("Changed receipt".utf8).write(to: URL(fileURLWithPath: artifact.path))
        XCTAssertFalse(Links.mayReveal(target, profile: profile, sessions: saved, batch: page()))
    }

    func testAliasAndSimilarTurnAreNotProofAndRelatedStopsAtSession() throws {
        let (profile, reference, _) = try fixture()
        XCTAssertEqual(Links.assess(reference, profile: profile, sessions: [session(id: "codex:" + nativeSession + "-x")]), .notInSavedSnapshot)
        XCTAssertEqual(Links.assess(reference, profile: profile, sessions: [session(turnID: turn + "-x")]), .turnNotInSavedSnapshot)
        XCTAssertEqual(Links.assess(reference, profile: profile, sessions: [session(), session(id: "codex:some-other")]), .ambiguous)
        XCTAssertEqual(Links.assess(reference, profile: profile, sessions: [session(provider: .claude)]), .ambiguous)
        let (related, source, _) = try fixture(relatedOnly: true)
        XCTAssertEqual(Links.assess(source, profile: related, sessions: [session()]), .relatedSession("codex:" + nativeSession))
    }

    func testManifestCannotBindAnotherProjectAndChangingMilestoneBlocksTheLink() throws {
        let (bad, wrong, _) = try fixture(project: "other")
        XCTAssertEqual(Links.assess(wrong, profile: bad, sessions: [session()]), .unavailable)
        let (profile, reference, _) = try fixture()
        try Data("Different milestone".utf8).write(to: URL(fileURLWithPath: reference.milestoneSource.path))
        XCTAssertEqual(Links.assess(reference, profile: profile, sessions: [session()]), .unavailable)
    }
}
