import Foundation
import XCTest
@testable import BridgeCore

final class ProjectHandoverTests: XCTestCase {
    func testResumptionSurvivesReloadAndKeepsSourceChecksIndependent() throws {
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let authorityURL = root.appendingPathComponent("authority.json")
        let runbookURL = root.appendingPathComponent("runbook.md")
        let authorityData = Data("{\"decision\":\"fictional\"}".utf8)
        let runbookData = Data("Fictional manual runbook".utf8)
        try authorityData.write(to: authorityURL); try runbookData.write(to: runbookURL)
        var p = profile()
        p.project = root.path
        p.handover?.documentPath = root.appendingPathComponent("handover.md").path
        p.handover?.resumption = .init(issuer: "Élodie ตัวอย่าง", scope: "Example maintenance",
            effectiveAt: "2026-12-01T00:00:00Z", expiresAt: "2026-12-31T00:00:00Z", disposition: .recorded,
            authoritySource: .init(path: authorityURL.path, sha256: TraceCrypto.digest(authorityData), section: "Decision"),
            runbook: .init(path: runbookURL.path, sha256: TraceCrypto.digest(runbookData), section: "Recovery"))
        try p.validate()
        let restored = try JSONDecoder().decode(ProjectProfile.self, from: JSONEncoder().encode(p))
        try restored.validate()
        var record = try XCTUnwrap(restored.handover?.resumption)
        XCTAssertEqual(record.status(at: ISO8601DateFormatter().date(from: "2026-12-15T00:00:00Z")!), .withinRecordedWindow)
        XCTAssertEqual(record.status(at: ISO8601DateFormatter().date(from: "2026-11-30T00:00:00Z")!), .notYetEffective)
        XCTAssertEqual(record.status(at: ISO8601DateFormatter().date(from: "2026-12-31T00:00:00Z")!), .expired)
        XCTAssertEqual(record.sourceStatus(record.authoritySource, project: root.path), .verified)
        XCTAssertEqual(record.sourceStatus(record.runbook, project: root.path), .verified)
        let badJSON = Data("{not json".utf8)
        try badJSON.write(to: authorityURL)
        var invalidJSONRecord = record
        invalidJSONRecord.authoritySource.sha256 = TraceCrypto.digest(badJSON)
        XCTAssertEqual(invalidJSONRecord.sourceStatus(invalidJSONRecord.authoritySource, project: root.path), .unavailable)
        try authorityData.write(to: authorityURL)
        let summary = try XCTUnwrap(record.continuitySummary(at: ISO8601DateFormatter().date(from: "2026-12-15T00:00:00Z")!, project: root.path, authority: .verified, runbook: .changed))
        XCTAssertTrue(summary.contains("Élodie ตัวอย่าง"))
        XCTAssertTrue(summary.contains("Source changed"))
        XCTAssertTrue(summary.contains("authority.json"))
        XCTAssertTrue(summary.contains("runbook.md"))
        XCTAssertTrue(summary.contains("Recorded disposition: recorded"))
        XCTAssertFalse(summary.contains(root.path))
        XCTAssertFalse(summary.contains("Fictional manual runbook"))
        XCTAssertFalse(summary.contains("ssh "))
        var wrong = record.runbook
        wrong.sha256 = String(repeating: "0", count: 64)
        XCTAssertEqual(record.sourceStatus(wrong, project: root.path), .unavailable)
        XCTAssertEqual(record.sourceStatus(record.runbook, project: root.appendingPathComponent("other").path), .unavailable)
        try Data("Changed".utf8).write(to: runbookURL)
        XCTAssertEqual(record.sourceStatus(record.runbook, project: root.path), .changed)
        XCTAssertEqual(record.sourceStatus(record.authoritySource, project: root.path), .verified)
        try FileManager.default.removeItem(at: authorityURL)
        try runbookData.write(to: runbookURL)
        XCTAssertEqual(record.sourceStatus(record.authoritySource, project: root.path), .missing)
        XCTAssertEqual(record.sourceStatus(record.runbook, project: root.path), .verified)
        record.disposition = .revoked
        XCTAssertEqual(record.status(at: Date()), .revoked)
        XCTAssertTrue(try XCTUnwrap(record.continuitySummary(at: Date(), project: root.path, authority: .missing, runbook: .verified)).contains("Recorded disposition: revoked"))
        record.disposition = .superseded
        XCTAssertEqual(record.status(at: Date()), .superseded)
        p.handover?.resumption?.runbook.path = root.deletingLastPathComponent().appendingPathComponent("outside.md").path
        XCTAssertThrowsError(try p.validate())
        p.handover?.resumption?.runbook.path = authorityURL.path
        XCTAssertThrowsError(try p.validate(), "JSON is allowed only for the authority source")
        p.handover?.resumption?.runbook.path = runbookURL.path
        p.handover?.resumption?.scope = "ssh example"
        XCTAssertThrowsError(try p.validate())
        p.handover?.resumption?.scope = "Example maintenance"
        p.handover?.resumption?.expiresAt = "2026-12-01T00:00:00Z"
        XCTAssertThrowsError(try p.validate())
        p.handover?.resumption = nil
        try JSONDecoder().decode(ProjectProfile.self, from: JSONEncoder().encode(p)).validate()
    }

    private let path = "/example/project/docs/handover.md"
    private let proofPath = "/example/evidence/replay.json"
    private let now = ISO8601DateFormatter().date(from: "2026-12-05T18:00:00Z")!

    private func profile() -> ProjectProfile {
        let source = ProjectProfile.Source(path: path)
        var profile = ProjectProfile(
            schema: ProjectProfile.schemaName, project: "/example/project", name: "Example",
            timeZone: "Asia/Bangkok", migrations: nil, production: [
                .init(service: "Reader", revision: "f7082a17", environment: "production",
                      observedAt: "2026-12-01", summary: "Dated proof only",
                      migration: nil, basis: .deployReceipt, source: .init(path: proofPath))
            ], facts: [
                .init(title: "Local replay", detail: nil, status: .verified, basis: .localCheck,
                      environment: "Practice", observedAt: "2026-12-02", source: .init(path: proofPath))
            ], worktrees: [], milestones: [
                .init(title: "Handover review", due: "2026-12-05", owner: "Receiving lead",
                      promises: "Review the open gates", notPromised: nil, missingProof: nil, source: source),
                .init(title: "Unrelated milestone", due: "2026-12-05", owner: nil,
                      promises: "Unrelated", notPromised: nil, missingProof: nil, source: .init(path: proofPath)),
                .init(title: "Later check", due: "2026-12-06", owner: nil,
                      promises: "Check the next date", notPromised: nil, missingProof: nil, source: source)
            ], risks: [])
        profile.handover = ProjectHandover(
            recordedAt: "2026-12-04", targetDate: "2026-12-05", summary: "Handover only after the restore drill.",
            documentPath: path, documentSHA256: String(repeating: "a", count: 64),
            evidence: [.init(scope: .local, factTitle: "Local replay", sourcePath: proofPath)],
            openGates: [.init(title: "Recovery", owner: "Receiving lead", nextProof: "Restore and read back the exact revision.")]
        )
        return profile
    }

    func testOptInReusesFactsAndExactDocumentMilestonesAndDoesNotChangeRelease() throws {
        let p = profile()
        try p.validate()
        let decoded = try JSONDecoder().decode(ProjectProfile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(decoded.handover, p.handover)
        let signed = ProjectOverview.build(profile: decoded, readings: [], now: now, fileState: { _ in .present(modified: nil) })
        let handover = try XCTUnwrap(signed.handover)
        XCTAssertTrue(handover.targetDatePassed, "Already December 6 in the project zone")
        XCTAssertEqual(handover.proofs.map(\.state), [.recorded])
        XCTAssertEqual(handover.targets.map(\.milestone.title), ["Handover review", "Later check"])
        XCTAssertEqual(handover.targets.map(\.dueText), ["Target passed · not confirmed", "Target today"])
        XCTAssertEqual(signed.watchlist.first(where: { $0.milestone.title == "Unrelated milestone" })?.dueText, "1 day overdue")
        XCTAssertTrue(signed.text.contains("Operating handover (conditional plan, not a release date)"))

        var legacy = p
        legacy.handover = nil
        let old = ProjectOverview.build(profile: try JSONDecoder().decode(ProjectProfile.self, from: JSONEncoder().encode(legacy)),
                                        readings: [], now: now, fileState: { _ in .present(modified: nil) })
        XCTAssertNil(old.handover)
        XCTAssertEqual(old.production, signed.production)
        XCTAssertEqual(old.facts, signed.facts)
        XCTAssertEqual(old.watchlist.map(\.milestone), signed.watchlist.map(\.milestone))
    }

    func testProofFailsClosedWithoutExactUniqueAndCurrentRecordedFact() throws {
        var p = profile()
        let source = proofPath
        func proof(_ state: ProjectOverview.SourceState) throws -> ProjectOverview.Handover.Proof.State {
            let report = ProjectOverview.build(profile: p, readings: [], now: now) { path in
                path == source ? state : .missing
            }
            XCTAssertEqual(report.handover?.documentState, .missing)
            return try XCTUnwrap(report.handover?.proofs.first?.state)
        }
        XCTAssertEqual(try proof(.missing), .missing)
        XCTAssertEqual(try proof(.present(modified: now)), .changed)
        p.facts?[0].status = .held
        XCTAssertEqual(try proof(.present(modified: nil)), .unconfirmed)
        p.facts?[0].status = .verified
        p.facts?[0].basis = .plan
        XCTAssertEqual(try proof(.present(modified: nil)), .unconfirmed)
        let fact = try XCTUnwrap(p.facts?.first)
        p.facts?.append(fact)
        XCTAssertEqual(try proof(.present(modified: nil)), .unlinked)
        p.facts = []
        XCTAssertEqual(try proof(.present(modified: nil)), .unlinked)
    }

    func testHandoverRejectsInvalidDatesUnboundedListsAndOutOfProjectDocument() {
        var p = profile()
        p.handover?.targetDate = "2026-13-05"
        XCTAssertThrowsError(try p.validate())
        p = profile()
        p.handover?.documentPath = "/example/project-other/docs/handover.md"
        XCTAssertThrowsError(try p.validate())
        p = profile()
        p.handover?.documentPath = "/example/project/../outside.md"
        XCTAssertThrowsError(try p.validate())
        p = profile()
        p.handover?.openGates = (0..<9).map { .init(title: "Gate \($0)", owner: "Owner", nextProof: "Test it.") }
        XCTAssertThrowsError(try p.validate())
    }

    func testDocumentIsExactLocalTextAndRejectsChangedMissingAndSymlinkedBytes() throws {
        // Foundation can preserve macOS's /var alias even after resolving
        // symlinks. This fixture needs the physical path for openat(O_NOFOLLOW).
        let physicalTemp = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physicalTemp) }
        let root = URL(fileURLWithPath: String(cString: physicalTemp), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("handover.md")
        let data = Data("# Example\nOne verified local rehearsal.".utf8)
        try data.write(to: path)
        var plan = try XCTUnwrap(profile().handover)
        plan.documentPath = path.path
        plan.documentSHA256 = TraceCrypto.digest(data)
        XCTAssertEqual(plan.readDocument(project: root.path), String(decoding: data, as: UTF8.self))
        XCTAssertNil(plan.readDocument(project: root.appendingPathComponent("another").path))
        try Data("Changed".utf8).write(to: path)
        XCTAssertNil(plan.readDocument(project: root.path))
        try FileManager.default.removeItem(at: path)
        XCTAssertNil(plan.readDocument(project: root.path))
        let copy = root.appendingPathComponent("copy.md")
        try data.write(to: copy)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: copy)
        XCTAssertNil(plan.readDocument(project: root.path), "A matching hash is not permission to follow a symlink")
    }
}
