import Darwin
import Foundation
import XCTest
@testable import BridgeCore

final class ProjectMemoryAcceptanceTests: XCTestCase {
    private typealias Gate = ProjectMemoryAcceptance
    private typealias Decision = ProjectMemoryDecision
    private enum Fixture {
        static let project = "example-project"
        static let key = "verify-search"
        static let day = "2026-11-29"
        static let zone = "Asia/Bangkok"
        static let artifact = String(repeating: "a", count: 64)
        static let deployment = String(repeating: "b", count: 64)
        static let opened = "2026-11-29T09:00:00+07:00"
        static let observed = "2026-11-29T10:00:00+07:00"
        static let approved = "2026-11-29T11:00:00+07:00"
        static let after = "2026-11-29T12:00:00+07:00"
    }
    private struct Setup {
        let directory: URL
        let contract: Decision.Contract
        let pinned: Gate.Pin
        var profile: ProjectProfile

        mutating func approvals(_ items: [Gate.ReceiptApproval], manifests: Gate.ManifestPair? = nil) {
            profile.decisionAcceptance = [.init(projectID: Fixture.project, decisionKey: Fixture.key, contract: pinned,
                knownAt: Fixture.opened, receipts: items, manifests: manifests)]
        }
        func inspect(_ cutoff: String = Fixture.after) throws -> Gate.Report {
            Gate.inspect(profile: profile, decisionKey: Fixture.key, asOf: try XCTUnwrap(ISO8601.date(cutoff)))
        }
        func receipt(_ criterion: String, name: String? = nil, outcome: Decision.Outcome = .pass,
                     observed: String = Fixture.observed, knownAt: String = Fixture.approved,
                     artifact: String? = nil, environment: String? = nil, key: String = Fixture.key,
                     role: Decision.Authority? = nil, kind: Decision.EvidenceKind = .acceptance) throws -> Gate.ReceiptApproval {
            let basename = name ?? criterion
            let allowed: Decision.Authority = contract.kind == .searchPromotion ? .releaseOwner :
                (contract.kind == .partnerImport ? .partnerImporter : .builder)
            let authorityRecord = try ProjectMemoryAcceptanceTests.write(Data("Separate reviewed record: \(basename)".utf8), basename + "-authority.txt", in: directory)
            let value = Decision.Receipt(identity: .init(artifact: artifact ?? contract.artifact,
                environment: environment ?? contract.environment, criterion: criterion), outcome: outcome, kind: kind,
                authority: role ?? allowed, provenance: .init(locator: "raw", observedAt: Fixture.day, effectivePeriod: Fixture.day),
                manifestID: contract.manifestID)
            let file = Gate.ReceiptFile(schema: "project-decision-receipt/1", projectID: Fixture.project, decisionKey: key,
                contractSHA256: pinned.sha256, authorityRecordSHA256: authorityRecord.sha256, observedAt: observed, receipt: value)
            return .init(readback: try ProjectMemoryAcceptanceTests.write(JSONEncoder().encode(file), basename + ".json", in: directory),
                         authorityRecord: authorityRecord, role: allowed, knownAt: knownAt)
        }
    }

    private static func write(_ data: Data, _ name: String, in directory: URL) throws -> Gate.Pin {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return .init(path: url.path, sha256: TraceCrypto.digest(data))
    }
    private func fixture(_ body: (URL) throws -> Void) throws {
        // Foundation's URL canonicalizer leaves macOS /var aliases intact;
        // the receipt reader deliberately refuses symlinked parent directories.
        let physical = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
        defer { free(physical) }
        let directory = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("acceptance-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }
    private func setup(_ directory: URL, kind: Decision.Kind = .searchDemo, manifest: String? = nil,
                       requirements: [String]? = nil, artifact: String = Fixture.artifact) throws -> Setup {
        let environment = kind == .searchPromotion || kind == .partnerImport ? "production" : "local"
        let decision = ProjectProfile.MemoryDecision(kind: kind == .partnerImport ? "partnerImport" : kind.rawValue, title: "Search", outcome: "Not tested",
            owner: "Example owner", environment: environment, observedAt: Fixture.day, deadline: Fixture.day,
            nextProof: "Read exact evidence", source: nil, sourceDigest: nil, decisionKey: Fixture.key)
        let contract = Decision.Contract(kind: kind, owner: decision.owner, deadline: decision.deadline, artifact: artifact,
            environment: environment, requirements: requirements ?? (kind == .searchPromotion ? Decision.promotionCriteria : Decision.searchDemoCriteria),
            effectivePeriod: Fixture.day, reopenWhen: ["Target changes"], manifestID: manifest)
        let file = Gate.ContractFile(schema: "project-decision-contract/1", projectID: Fixture.project,
            decisionKey: Fixture.key, contract: contract)
        let pinned = try Self.write(JSONEncoder().encode(file), "contract.json", in: directory)
        let profile = ProjectProfile(schema: ProjectProfile.schemaName, project: directory.path, name: "Example",
            timeZone: Fixture.zone, migrations: nil, production: [], memoryDecisions: [decision], memoryProjectID: Fixture.project)
        return Setup(directory: directory, contract: contract, pinned: pinned, profile: profile)
    }

    func testExactBundleCanBeReadyAndCannotRemainReadyAfterOneAuthorityRecordChanges() throws {
        try fixture { directory in
            var data = try setup(directory)
            let receipts = try data.contract.requirements.map { try data.receipt($0) }
            data.approvals(receipts)
            XCTAssertTrue(Gate.valid(data.profile.decisionAcceptance ?? [], in: data.profile))
            let proof = try data.inspect()
            XCTAssertEqual(proof.state, .evaluated)
            XCTAssertEqual(proof.status, .ready)
            XCTAssertEqual(proof.artifact, Fixture.artifact)
            XCTAssertEqual(proof.effectiveDay, Fixture.day)
            XCTAssertEqual(proof.evidence.count, Decision.searchDemoCriteria.count)
            let citation = try XCTUnwrap(proof.evidence.first)
            let now = try XCTUnwrap(ISO8601.date(Fixture.after))
            XCTAssertTrue(Gate.mayReveal(citation, in: data.profile, decisionKey: Fixture.key, asOf: now))
            try Data("Changed authority".utf8).write(to: URL(fileURLWithPath: receipts[0].authorityRecord.path))
            XCTAssertEqual(try data.inspect().state, .unverifiedInput)
            XCTAssertEqual(try data.inspect().status, .unconfirmed)
            XCTAssertFalse(Gate.mayReveal(citation, in: data.profile, decisionKey: Fixture.key, asOf: now))
        }
    }

    func testOnlyKnownSameDayReceiptsCountAndMissingIsNotFailure() throws {
        try fixture { directory in
            var data = try setup(directory)
            let receipts = try data.contract.requirements.map { criterion in
                try data.receipt(criterion, knownAt: criterion == "phone" ? "2026-11-29T16:00:00+07:00" : Fixture.approved)
            }
            data.approvals(receipts)
            XCTAssertEqual(try data.inspect("2026-11-29T08:59:59+07:00").state, .notKnownYet)
            let pending = try data.inspect()
            XCTAssertEqual(pending.status, .unconfirmed)
            XCTAssertEqual(pending.missingCount, 1)
            XCTAssertEqual(pending.failedCount, 0)
            XCTAssertFalse(pending.evidence.contains { $0.criterion == "phone" })
            XCTAssertEqual(try data.inspect("2026-11-29T16:00:00+07:00").status, .ready)
            XCTAssertEqual(try data.inspect("2026-11-30T00:00:00+07:00").state, .outsideEffectiveDay)
            XCTAssertEqual(try data.inspect("2026-11-30T00:00:00+07:00").status, .unconfirmed)
        }
    }

    func testWrongTargetRoleOrTimestampCannotCreatePassOrFailure() throws {
        try fixture { directory in
            var data = try setup(directory)
            let wrongs = [
                try data.receipt("phone", name: "other-artifact", outcome: .fail, artifact: Fixture.deployment),
                try data.receipt("phone", name: "other-env", outcome: .fail, environment: "production"),
                try data.receipt("phone", name: "wrong-decision", outcome: .fail, key: "other"),
                try data.receipt("phone", name: "wrong-role", outcome: .fail, role: .releaseOwner),
                try data.receipt("phone", name: "feed-get", outcome: .fail, kind: .feedReadback),
                try data.receipt("phone", name: "early", outcome: .fail, observed: "2026-11-28T12:00:00+07:00"),
                try data.receipt("phone", name: "from-future", outcome: .fail, observed: "2026-11-29T11:00:01+07:00"),
                try data.receipt("unknown", name: "wrong-criterion", outcome: .fail),
            ]
            for wrong in wrongs {
                data.approvals([wrong])
                let result = try data.inspect()
                XCTAssertEqual(result.state, .invalid)
                XCTAssertEqual(result.status, .unconfirmed)
                XCTAssertTrue(result.evidence.isEmpty)
            }
            data.approvals([wrongs[0], wrongs[0]])
            XCTAssertFalse(Gate.valid(data.profile.decisionAcceptance ?? [], in: data.profile))
        }
    }

    func testFailureAndConflictingExactEvidenceAreDistinct() throws {
        try fixture { directory in
            var data = try setup(directory)
            let pass = try data.receipt("phone", name: "phone-pass")
            let fail = try data.receipt("phone", name: "phone-fail", outcome: .fail)
            data.approvals([fail])
            XCTAssertEqual(try data.inspect().status, .failed)
            XCTAssertEqual(try data.inspect().failedCount, 1)
            data.approvals([pass, fail])
            XCTAssertEqual(try data.inspect().status, .unresolved)
            XCTAssertEqual(try data.inspect().conflictingCount, 1)
            XCTAssertEqual(try data.inspect().evidence.count, 2)
        }
    }

    func testPromotionRequiresCompleteMatchingManifestsForExactArtifacts() throws {
        try fixture { directory in
            func manifest(_ name: String, artifact: String, environment: String, entries: [String: String], complete: Bool = true) throws -> Gate.Pin {
                let file = Gate.ManifestFile(schema: "project-migration-manifest/1", artifactSHA256: artifact,
                    environment: environment, complete: complete, entries: entries)
                return try Self.write(JSONEncoder().encode(file), name + ".json", in: directory)
            }
            let entries = ["migration-001": Fixture.artifact]
            let branch = try manifest("branch", artifact: Fixture.artifact, environment: "branch", entries: entries)
            let prod = try manifest("production", artifact: Fixture.deployment, environment: "production", entries: entries)
            let different = try manifest("different", artifact: Fixture.deployment, environment: "production", entries: ["migration-001": Fixture.deployment])
            let incomplete = try manifest("incomplete", artifact: Fixture.deployment, environment: "production", entries: entries, complete: false)
            var data = try setup(directory, kind: .searchPromotion, manifest: branch.sha256)
            let receipts = try data.contract.requirements.map { try data.receipt($0) }
            data.approvals(receipts)
            XCTAssertEqual(try data.inspect().state, .targetUnavailable)
            data.approvals(receipts, manifests: .init(branch: branch, production: prod, deployedArtifactSHA256: Fixture.artifact))
            XCTAssertEqual(try data.inspect().state, .targetUnavailable)
            data.approvals(receipts, manifests: .init(branch: branch, production: incomplete, deployedArtifactSHA256: Fixture.deployment))
            XCTAssertEqual(try data.inspect().state, .targetUnavailable)
            data.approvals(receipts, manifests: .init(branch: branch, production: different, deployedArtifactSHA256: Fixture.deployment))
            XCTAssertTrue(try data.inspect().prerequisiteMismatch)
            XCTAssertEqual(try data.inspect().status, .unconfirmed)
            data.approvals(receipts, manifests: .init(branch: branch, production: prod, deployedArtifactSHA256: Fixture.deployment))
            XCTAssertEqual(try data.inspect().status, .ready)
        }
    }

    func testPartnerFeedNamesTargetsButDoesNotProveImport() throws {
        try fixture { directory in
            let ids = (1...5).map { String(format: "00000000-0000-4000-8000-%012d", $0) }
            let fingerprints = ids.map { TraceCrypto.digest($0) }
            let rows: [[String: Any]] = ids.enumerated().map { index, id in
                ["sync_id": id, "revision": 1, "current_revision": 1, "record_fingerprint": fingerprints[index]]
            }
            let page: [String: Any] = ["status": 200, "matchingSyncIds": ids]
            let feed: [String: Any] = ["status": "synthetic-feed", "consumerImportAckVerified": false,
                "hostedReview": ["data": "live"], "publishedVerifiedRevisions": rows,
                "partnerWireReceipt": ["observedAtUtc": "2026-11-29T02:30:00Z", "methods": ["GET"],
                    "exactPublishedRevisions": 5, "pending": page, "catalog": page]]
            let source = try Self.write(JSONSerialization.data(withJSONObject: feed), "feed.json", in: directory)
            let consumer = "example-importer"
            let revisions = ids.enumerated().map { index, id in "\(id):1:\(fingerprints[index])" }
            let digest = Gate.feedArtifact(consumer: consumer, digest: source.sha256, revisions: revisions)
            var data = try setup(directory, kind: .partnerImport, requirements: revisions, artifact: digest)
            data.profile.partnerImportEvidence = .init(
                feed: .init(path: source.path, sourceDigest: source.sha256,
                            freshnessBinding: .init(projectID: Fixture.project, decisionKey: Fixture.key)),
                expectedFeedStatus: "synthetic-feed", consumer: consumer, environment: "production")
            data.approvals([])
            XCTAssertEqual(try data.inspect().state, .evaluated)
            XCTAssertEqual(try data.inspect().missingCount, 5)
            XCTAssertEqual(try data.inspect().status, .unconfirmed)
            let acks = try revisions.enumerated().map { index, revision in
                try data.receipt(revision, name: "auth-\(index)", kind: .importerAcknowledgement)
            }
            data.approvals(Array(acks.prefix(4)))
            XCTAssertEqual(try data.inspect().missingCount, 1)
            XCTAssertEqual(try data.inspect().status, .unconfirmed)
            let early = try data.receipt(revisions[4], name: "before-feed", observed: Fixture.opened, kind: .importerAcknowledgement)
            data.approvals(Array(acks.prefix(4)) + [early])
            XCTAssertEqual(try data.inspect().state, .invalid)
            data.approvals(acks)
            XCTAssertEqual(try data.inspect().status, .ready)
            data.profile.partnerImportEvidence?.consumer = "another-consumer"
            XCTAssertEqual(try data.inspect().state, .targetUnavailable)
            XCTAssertEqual(try data.inspect().status, .unconfirmed)
        }
    }
}
