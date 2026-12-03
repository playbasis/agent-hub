import XCTest
import Darwin
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryContextPreviewTests: XCTestCase {
    private func privateDirectory() throws -> URL {
        let raw = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(raw) }
        let dir = URL(fileURLWithPath: String(cString: raw), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func profile(register: String) throws -> ProjectProfile {
        let value: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic",
            "name": "Synthetic", "production": [], "timeZone": "UTC", "memoryProjectID": "synthetic",
            "memoryRegisterPath": register, "memoryDecisions": [["kind": "searchDemo", "decisionKey": "review",
                "title": "Review demo", "outcome": "Not proven", "owner": "Operator", "environment": "local",
                "allowedMemoryScopes": ["local reviewer Search and approved-catalog preview only"],
                "observedAt": "2026-11-28", "nextProof": "Check the result"]]]
        return try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testMissingRegisterStillProducesUnconfirmedDecisionOnlyPacketWithoutCreatingFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = dir.appendingPathComponent("absent.sqlite")
        let p = try profile(register: db.path)
        let text = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0)?.text)
        XCTAssertTrue(text.contains("Status: Unconfirmed"))
        XCTAssertTrue(text.contains("register is unavailable"))
        XCTAssertTrue(text.contains("No reference is configured"))
        XCTAssertFalse(text.contains(db.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    func testMissingOrDuplicateIdentityNeverGuessesScope() throws {
        var p = try profile(register: "/synthetic/store.sqlite")
        p.memoryProjectID = nil
        var text = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0)?.text)
        XCTAssertTrue(text.contains("unique explicit project ID and decision key are required"))
        p.memoryProjectID = "synthetic"
        let first = try XCTUnwrap(p.memoryDecisions?.first)
        p.memoryDecisions?.append(first)
        text = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0)?.text)
        XCTAssertTrue(text.contains("Decision: not configured"))
    }

    func testPacketShowsConflictsAndMissingScopeWithoutPrivatePaths() throws {
        let raw = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(raw) }
        let dir = URL(fileURLWithPath: String(cString: raw)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("memory.sqlite")
        let digest = String(repeating: "a", count: 64)
        let evidence = ProjectMemoryStore.Evidence(digest: digest, locator: "/synthetic/docs/receipt.md", kind: "deploy receipt")
        func assumption(_ id: String, _ key: String, _ version: Int, _ scope: String, _ value: String) -> ProjectMemoryStore.Assumption {
            .init(id: id, project: "synthetic", key: key, version: version, valueType: "text", value: value,
                scope: scope, owner: "operator", evidenceRequirement: "receipt", evidenceDigest: digest,
                sourceLocator: evidence.locator, recheckCondition: "review", validFrom: "2020-01-01",
                learnedAt: Date(timeIntervalSince1970: 0), redactedSearchText: "release")
        }
        let store = try ProjectMemoryStore(url: url)
        let batch = ProjectMemoryStore.SeedBatch(id: "synthetic", evidence: [evidence], assumptions: [
            assumption("one", "release.state", 1, "local reviewer Search and approved-catalog preview only", "check /Users/synthetic/file token=abc123"),
            assumption("two", "release.state", 2, "local reviewer Search and approved-catalog preview only", "another value"),
            assumption("three", "editorial.private", 1, "editorial", "unrelated editorial secret")], dependencies: [
                .init(project: "synthetic", decisionKey: "review", assumptionKey: "release.state"),
                .init(project: "synthetic", decisionKey: "review", assumptionKey: "editorial.private")])
        _ = try store.seed(batch) { _ in true }
        let p = try profile(register: url.path)
        let packet = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0, now: Date().addingTimeInterval(10)))
        XCTAssertTrue(packet.text.contains("conflicting applicable versions"))
        XCTAssertTrue(packet.text.contains("outside the approved decision scopes"))
        XCTAssertTrue(packet.text.contains("Dependencies not supplied"))
        XCTAssertTrue(packet.text.contains("deploy receipt"))
        XCTAssertTrue(packet.text.contains("no shareable verified link"))
        XCTAssertTrue(packet.citations.isEmpty)
        XCTAssertFalse(packet.text.contains("unrelated editorial secret"))
        XCTAssertFalse(packet.text.contains("/Users/synthetic"))
        XCTAssertFalse(packet.text.contains("abc123"))
        var noScopes = p
        noScopes.memoryDecisions?[0].allowedMemoryScopes = nil
        let unscoped = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: noScopes, index: 0, now: Date().addingTimeInterval(10)))
        XCTAssertTrue(unscoped.text.contains("No approved memory scopes are configured"))
        XCTAssertFalse(unscoped.text.contains("another value"))
    }

    func testHistoricalReferencesAreProjectRelativeAndSecretPathsAreOmitted() {
        let root = "/Users/synthetic/project"
        XCTAssertEqual(ProjectMemoryContextPreview.safeRelativeSource(root + "/docs/receipt.md", project: root), "docs/receipt.md")
        for path in [root + "/.env", root + "/docs/credentials.json", root + "/docs/key.pem",
                     root + "/../other/receipt", root + "/docs/line\nbreak", "/Users/synthetic/other/receipt", root + "-other/receipt"] {
            XCTAssertNil(ProjectMemoryContextPreview.safeRelativeSource(path, project: root), path)
        }
    }

    func testFutureDeadlineSeparatesCurrentHistoricalAndPlannedAssumptions() throws {
        let raw = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(raw) }
        let dir = URL(fileURLWithPath: String(cString: raw)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("memory.sqlite")
        let digest = String(repeating: "a", count: 64)
        let evidence = ProjectMemoryStore.Evidence(digest: digest, locator: "/synthetic/docs/receipt.md", kind: "reference")
        let now = Date().addingTimeInterval(10)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian); formatter.timeZone = TimeZone(secondsFromGMT: 0)!
        formatter.dateFormat = "yyyy-MM-dd"
        let target = formatter.string(from: now.addingTimeInterval(2 * 86_400))
        func assumption(_ id: String, _ key: String, _ value: String, _ from: String, _ until: String? = nil) -> ProjectMemoryStore.Assumption {
            .init(id: id, project: "synthetic", key: key, version: 1, valueType: "text", value: value,
                scope: "local reviewer Search and approved-catalog preview only", owner: "operator", evidenceRequirement: "receipt",
                evidenceDigest: digest, sourceLocator: evidence.locator, recheckCondition: "review", validFrom: from,
                validUntil: until, learnedAt: Date(timeIntervalSince1970: 0), redactedSearchText: "search")
        }
        let store = try ProjectMemoryStore(url: url)
        let batch = ProjectMemoryStore.SeedBatch(id: "planned", evidence: [evidence], assumptions: [
            assumption("future", "search.future", "planned acceptance criteria", target),
            assumption("historic", "search.old", "prior approach", "2020-01-01", "2021-01-01")],
            dependencies: [.init(project: "synthetic", decisionKey: "review", assumptionKey: "search.future"),
                           .init(project: "synthetic", decisionKey: "review", assumptionKey: "search.old")])
        _ = try store.seed(batch) { _ in true }
        var p = try profile(register: url.path)
        p.memoryDecisions?[0].deadline = target
        let text = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0, now: now)?.text)
        let sections = text.components(separatedBy: "Planned-date context")
        XCTAssertEqual(sections.count, 2)
        XCTAssertFalse(sections[0].contains("planned acceptance criteria"), "Future values must not appear as current")
        XCTAssertTrue(sections[0].contains("historical only"))
        XCTAssertFalse(sections[0].contains("prior approach"), "Expired values must not enter the current context.")
        XCTAssertTrue(sections[1].contains("valid on \(target)"))
        XCTAssertTrue(sections[1].contains("planned acceptance criteria"))
        XCTAssertTrue(sections[1].contains("not observed future outcomes"))
        XCTAssertTrue(sections[1].contains("known as of"))
    }

    func testReviewedPacketCitesOnlyOpenSelectedFindingsAndRevokesChangedLinks() throws {
        typealias Changes = ProjectMemoryReviewedChanges
        typealias E = ProjectMemoryChangeEvaluator
        let dir = try privateDirectory(), outside = try privateDirectory()
        let now = try XCTUnwrap(ISO8601.date("2026-11-28T10:10:00Z"))
        let period = E.Period(from: "2026-11-28", until: "2026-11-29")
        func source(_ id: String, filename: String, role: E.Authority, dir: URL) throws -> Changes.Approval {
            let file = dir.appendingPathComponent(filename), bytes = Data("approved synthetic \(id)".utf8)
            try bytes.write(to: file)
            return .init(evidenceID: id, path: file.path, sha256: TraceCrypto.digest(bytes), role: role, label: id)
        }
        func scope(_ decision: String, _ key: String) -> E.Scope {
            .init(project: "synthetic", decision: decision, key: key, component: "reviewer", environment: "local",
                  target: .artifactSHA256(TraceCrypto.digest("exact-artifact")))
        }
        let a = try source("a", filename: "resolved-a.json", role: .receipt, dir: dir)
        let b = try source("b", filename: "resolved-b.json", role: .receipt, dir: dir)
        let owner = try source("resolution", filename: "resolved-owner.json", role: .owner, dir: dir)
        let proof = try source("missing-phone", filename: "phone scope.json", role: .owner, dir: dir)
        let privateSource = try source("outside", filename: "off-project.json", role: .owner, dir: outside)
        let unrelated = try source("editorial", filename: "unrelated.json", role: .owner, dir: dir)
        let claims = [a, b].map { input in
            E.Claim(evidenceID: input.evidenceID, sourceDigest: input.sha256, scope: scope("review", "prior-conflict"),
                    kind: .observation, value: input.evidenceID, authority: .receipt, period: period, learnedAt: now)
        }
        let old = try XCTUnwrap(E.evaluate(claims: claims, validAt: "2026-11-28", knownAt: now).first)
        let resolve = E.Resolution(evidenceID: owner.evidenceID, sourceDigest: owner.sha256, project: "synthetic",
            decision: "review", kind: old.kind, targetEvidenceIDs: old.evidenceIDs, targetFingerprint: old.fingerprint,
            authority: .owner, period: period, learnedAt: now.addingTimeInterval(1))
        func requirement(_ input: Changes.Approval, key: String, decision: String, next: String) -> E.ProofRequirement {
            .init(evidenceID: input.evidenceID, sourceDigest: input.sha256, scope: scope(decision, key),
                  authority: .owner, period: period, learnedAt: now, nextCheck: next)
        }
        func bundle(_ decision: String, claims: [E.Claim], requirements: [E.ProofRequirement], resolutions: [E.Resolution],
                    approvals: [Changes.Approval]) throws -> Changes.Reference {
            let file = dir.appendingPathComponent("\(decision)-context.json")
            let bytes = try BridgeJSON.encoder.encode(Changes.Bundle(schema: Changes.schema, projectID: "synthetic",
                decisionKey: decision, claims: claims, supersessions: [], comparisons: [], proofRequirements: requirements, resolutions: resolutions))
            try bytes.write(to: file)
            return .init(projectID: "synthetic", decisionKey: decision, path: file.path,
                         sha256: TraceCrypto.digest(bytes), sources: approvals)
        }
        var p = try profile(register: dir.appendingPathComponent("unused.sqlite").path)
        p.project = dir.path
        p.memoryRegisterPath = nil // Bundle resolutions are explicitly used in this test.
        var other = try XCTUnwrap(p.memoryDecisions?.first)
        other.decisionKey = "editorial"
        p.memoryDecisions?.append(other)
        p.reviewedDecisionChanges = [
            try bundle("review", claims: claims, requirements: [
                requirement(proof, key: "phone", decision: "review", next: "Run the exact-build phone viewport check."),
                requirement(privateSource, key: "other-local", decision: "review", next: "Check the remaining local requirement; smb://internal-host.example/share is not a citation.")
            ], resolutions: [resolve], approvals: [a, b, owner, proof, privateSource]),
            try bundle("editorial", claims: [], requirements: [
                requirement(unrelated, key: "budget", decision: "editorial", next: "Unrelated editorial cost cap")
            ], resolutions: [], approvals: [unrelated])
        ]
        let after = now.addingTimeInterval(2)
        let packet = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0, now: after))
        XCTAssertTrue(packet.text.contains("Missing proof (unconfirmed, not failed)"))
        XCTAssertTrue(packet.text.contains("Run the exact-build phone viewport check"))
        XCTAssertTrue(packet.text.contains("[E1](phone%20scope.json)"))
        XCTAssertTrue(packet.text.contains("No shareable verified input links"))
        XCTAssertFalse(packet.text.contains("Incompatible evidence"))
        XCTAssertFalse(packet.text.contains("Unrelated editorial cost cap"))
        for hidden in ["resolved-a", "resolved-b", "resolved-owner", "off-project", dir.path, outside.path, proof.sha256] {
            XCTAssertFalse(packet.text.contains(hidden), hidden)
        }
        XCTAssertFalse(packet.text.contains("internal-host.example"))
        let earlier = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0, now: now))
        XCTAssertTrue(earlier.text.contains("Incompatible evidence"))
        XCTAssertFalse(packet.sameReviewedContent(as: earlier))
        var unavailableLedger = p
        unavailableLedger.memoryRegisterPath = dir.appendingPathComponent("unreadable-register.sqlite").path
        let unresolved = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: unavailableLedger, index: 0, now: after))
        XCTAssertTrue(unresolved.text.contains("resolution history were incomplete"))
        XCTAssertTrue(unresolved.text.contains("Incompatible evidence"))
        XCTAssertFalse(packet.sameReviewedContent(as: unresolved))
        let unchanged = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0, now: after.addingTimeInterval(1)))
        XCTAssertTrue(packet.sameReviewedContent(as: unchanged))
        let citation = try XCTUnwrap(packet.citations.first)
        XCTAssertEqual(ProjectMemoryContextPreview.revealPath(citation, in: packet, profile: p), proof.path)
        try Data("Changed".utf8).write(to: URL(fileURLWithPath: proof.path))
        XCTAssertNil(ProjectMemoryContextPreview.revealPath(citation, in: packet, profile: p))
        let changed = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0, now: after))
        XCTAssertTrue(changed.text.contains("reviewed findings were unavailable"))
        XCTAssertTrue(changed.citations.isEmpty)
        XCTAssertFalse(packet.sameReviewedContent(as: changed))
    }

    func testOnlyTheMatchingPrimaryApprovalCanEmitAProjectRelativeLink() throws {
        let dir = try privateDirectory(), outside = try privateDirectory()
        let bytes = Data((1...8).map { "Synthetic reference line \($0)" }.joined(separator: "\n").utf8)
        let real = dir.appendingPathComponent("primary note.md"), link = dir.appendingPathComponent("unapproved-link.md")
        let target = outside.appendingPathComponent("private-note.md")
        try bytes.write(to: real); try bytes.write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        var p = try profile(register: dir.appendingPathComponent("unused.sqlite").path)
        p.project = dir.path
        p.memoryRegisterPath = nil
        p.memoryDecisions?[0].source = .init(path: real.path, line: 8, label: "Saved local receipt")
        p.memoryDecisions?[0].sourceDigest = TraceCrypto.digest(bytes)
        p.memoryDecisions?[0].freshnessBinding = .init(projectID: "synthetic", decisionKey: "review")
        let primary = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0))
        let chosen = try XCTUnwrap(primary.citations.first)
        XCTAssertTrue(primary.text.contains("[E1](primary%20note.md#L8)"))
        XCTAssertFalse(primary.text.contains(dir.path))
        p.memoryDecisions?[0].source = .init(path: link.path)
        let rejected = try XCTUnwrap(ProjectMemoryContextPreview.make(profile: p, index: 0))
        XCTAssertTrue(rejected.citations.isEmpty)
        XCTAssertNil(ProjectMemoryContextPreview.revealPath(chosen, in: rejected, profile: p))
        p.project = outside.path
        XCTAssertNil(ProjectMemoryContextPreview.revealPath(chosen, in: primary, profile: p))
    }
}
