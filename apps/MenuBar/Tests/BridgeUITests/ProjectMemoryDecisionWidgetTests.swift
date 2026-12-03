import XCTest
import CryptoKit
import Darwin
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemoryDecisionWidgetTests: XCTestCase {
    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    typealias M = ProjectMemoryWidgetModel
    private func temporaryDirectory() throws -> URL {
        let canonical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        return URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString)
    }
    private func row(_ kind: M.Deliverable, status: M.Status = .unconfirmed) -> M.Row {
        .init(deliverable: kind, outcome: "A bounded outcome", status: status, owner: "Builder", deadline: "2026-12-01", acceptedEvidence: nil, nextProof: "Phone-width check")
    }
    private func profile(path: String, digest: String, line: Int? = nil) throws -> ProjectProfile {
        var source: [String: Any] = ["path": path]
        if let line { source["line"] = line }
        let object: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic", "name": "Synthetic", "production": [],
            "timeZone": "Asia/Bangkok", "memoryProjectID": "synthetic", "memoryDecisions": [["kind": "searchDemo", "decisionKey": "demo", "freshnessBinding": ["projectID": "synthetic", "decisionKey": "demo"], "title": "Demo", "outcome": "Planned", "owner": "Owner", "environment": "local", "observedAt": "2026-11-28", "nextProof": "Review", "source": source, "sourceDigest": digest, "status": "ready"]]]
        return try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testProfileClaimsNeverBecomeReadyAndNeverIncludeSourceContents() throws {
        let p = try profile(path: "/synthetic/receipt", digest: String(repeating: "a", count: 64))
        let model = M.from(profile: p)
        XCTAssertEqual(model.rows.first?.status, .unconfirmed)
        XCTAssertNil(model.rows.first?.acceptedEvidence)
        XCTAssertEqual(model.rows.first?.configuredEvidence?.scope, "local")
        XCTAssertEqual(model.rows.first?.configuredEvidence?.date, "recorded 2026-11-28 · Asia/Bangkok")
        XCTAssertFalse(model.rows.first?.configuredEvidence?.sourceAvailable ?? true)
    }

    func testKeyboardEvidenceBindsOnlyToHighestRankedUniqueDeliverable() {
        var demo = row(.searchDemo)
        demo.contextIndex = 0
        demo.disclosureKey = "demo"
        var next = M.Recheck(id: "demo-check", decision: "Demo", action: "Check", decisionRank: 2, due: nil, evidence: nil)
        next.contextIndex = 0
        next.disclosureKey = "demo"
        let other = M.Recheck(id: "other", decision: "Import", action: "Check", decisionRank: 1, due: nil, evidence: nil)
        XCTAssertEqual(M(rows: [demo], rechecks: [next], timeZoneID: "UTC").keyboardEvidenceRecheckID, next.id)
        XCTAssertNil(M(rows: [demo], rechecks: [next, other], timeZoneID: "UTC").keyboardEvidenceRecheckID)
        XCTAssertNil(M(rows: [demo, demo], rechecks: [next], timeZoneID: "UTC").keyboardEvidenceRecheckID)
        next.contextIndex = 4
        XCTAssertNil(M(rows: [demo], rechecks: [next], timeZoneID: "UTC").keyboardEvidenceRecheckID)
    }

    func testConfiguredSourceDistinguishesCheckingUnavailableAndAvailable() throws {
        let path = "/synthetic/receipt"
        let p = try profile(path: path, digest: String(repeating: "a", count: 64))
        let checking = try XCTUnwrap(M.from(profile: p, checking: true).rows.first?.configuredEvidence)
        XCTAssertEqual(checking.sourceStatus, .checking)
        XCTAssertEqual(checking.sourceMessage, "Checking source…")
        let missing = try XCTUnwrap(M.from(profile: p).rows.first?.configuredEvidence)
        XCTAssertEqual(missing.sourceStatus, .unavailable)
        XCTAssertTrue(missing.sourceMessage?.contains("unavailable") ?? false)
        let available = try XCTUnwrap(M.from(profile: p, availablePaths: [path]).rows.first?.configuredEvidence)
        XCTAssertEqual(available.sourceStatus, .available)
        XCTAssertNil(available.sourceMessage)
    }

    func testSourceControlsRequireCurrentVerificationAndCurrentMatchingFreshness() throws {
        let dir = try temporaryDirectory(); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("receipt.json"), data = Data("synthetic".utf8); try data.write(to: source)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let p = try profile(path: source.path, digest: digest)
        let old = ProjectMemoryReadbackKey(profile: p, activityRevision: 1, overviewRevision: Date(timeIntervalSince1970: 10))
        let current = ProjectMemoryReadbackKey(profile: p, activityRevision: 2, overviewRevision: Date(timeIntervalSince1970: 20))
        let review = ProjectMemorySourceFreshness.inspect(.init(decisionKey: "demo", label: "Decision reference", path: source.path, expectedDigest: digest))
        let reviews = [0: [review]], paths: Set<String> = [source.path]
        XCTAssertFalse(ProjectMemorySourceReadiness.canUse(path: source.path, key: current, verifiedKey: current, verifiedPaths: [], freshnessKey: current, reviews: reviews))
        XCTAssertFalse(ProjectMemorySourceReadiness.canUse(path: source.path, key: current, verifiedKey: old, verifiedPaths: paths, freshnessKey: current, reviews: reviews))
        XCTAssertFalse(ProjectMemorySourceReadiness.canUse(path: source.path, key: current, verifiedKey: current, verifiedPaths: paths, freshnessKey: old, reviews: reviews))
        XCTAssertTrue(ProjectMemorySourceReadiness.canUse(path: source.path, key: current, verifiedKey: current, verifiedPaths: paths, freshnessKey: current, reviews: reviews))
        let plan = ProjectMemoryFreshnessSelection.plan(p)
        let stale = M.from(profile: p, availablePaths: paths, sourceChecks: reviews, boundPrimaryIndices: plan.primaryIndices, freshnessIsCurrent: false)
        XCTAssertFalse(stale.rows.first?.configuredEvidence?.sourceAvailable ?? true)
        let missingVerification = M.from(profile: p, availablePaths: [], sourceChecks: reviews, boundPrimaryIndices: plan.primaryIndices, freshnessIsCurrent: true)
        XCTAssertFalse(missingVerification.rows.first?.configuredEvidence?.sourceAvailable ?? true)
    }

    func testConfiguredRechecksKeepDemoPromotionAndImportDistinctAndRanked() throws {
        func decision(_ kind: String, _ title: String, _ rank: Int, _ due: String?, source: Bool) -> [String: Any] {
            var value: [String: Any] = ["kind": kind, "title": title, "outcome": "Planned", "owner": "Owner",
                "environment": "staging", "observedAt": "2026-11-28", "nextProof": "Check \(title)", "recheckRank": rank]
            if let due { value["deadline"] = due }
            if source { value["source"] = ["path": "/synthetic/\(kind)"]; value["sourceDigest"] = String(repeating: "a", count: 64) }
            return value
        }
        let object: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic", "name": "Synthetic",
            "production": [], "timeZone": "Asia/Bangkok", "memoryDecisions": [
                decision("searchDemo", "Demo", 2, "2026-12-01", source: true),
                decision("searchPromotion", "Promotion", 1, "2026-12-02", source: false),
                decision("partnerImport", "Import", 1, "2026-12-01", source: false),
                decision("other", "Later", 3, nil, source: false),
                decision("practiceIndependent", "Independent", 4, nil, source: false)]]
        let p = try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: object))
        let model = M.from(profile: p)
        XCTAssertEqual(model.orderedRows.map(\.customTitle), ["Demo", "Independent"])
        XCTAssertTrue(model.orderedRows.allSatisfy { $0.status == .unconfirmed })
        XCTAssertEqual(model.rankedRechecks.map(\.action), ["Check Import", "Check Promotion", "Check Demo"])
        XCTAssertNil(model.rankedRechecks[0].evidence)
        XCTAssertNil(model.rankedRechecks[1].evidence)
        XCTAssertFalse(model.rankedRechecks[2].evidence?.sourceAvailable ?? true)
        XCTAssertTrue(model.rankedRechecks[1].decision.contains("staging"))
    }

    func testFreshnessSelectionStaysDecisionScopedAndDoesNotChangeReadiness() throws {
        let digest = String(repeating: "a", count: 64)
        let absent = try temporaryDirectory()
        func decision(_ kind: String, _ key: String, _ rank: Int) -> [String: Any] {
            ["kind": kind, "decisionKey": key, "freshnessBinding": ["projectID": "synthetic", "decisionKey": key], "title": key, "outcome": "Unconfirmed", "owner": "Owner",
             "environment": "local", "observedAt": "2026-11-21", "nextProof": "Obtain proof", "recheckRank": rank,
             "source": ["path": absent.appendingPathComponent("\(key).json").path], "sourceDigest": digest]
        }
        let object: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic", "name": "Synthetic", "production": [],
            "timeZone": "UTC", "memoryProjectID": "synthetic", "memoryDecisions": [decision("searchDemo", "demo", 1), decision("searchPromotion", "promotion", 2), decision("partnerImport", "import", 3)],
            "searchBrowserHandoff": ["path": absent.appendingPathComponent("browser.json").path, "sourceDigest": digest, "scopeProject": "Synthetic", "scopeEnvironment": "local", "freshnessBinding": ["projectID": "synthetic", "decisionKey": "demo"]],
            "searchAPISmoke": ["path": absent.appendingPathComponent("api.json").path, "sourceDigest": digest, "scopeProject": "Synthetic", "scopeEnvironment": "local", "freshnessBinding": ["projectID": "synthetic", "decisionKey": "demo"]]]
        let profile = try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: object))
        let sources = ProjectMemoryFreshnessSelection.sources(profile)
        XCTAssertEqual(sources[0]?.map(\.label), ["Decision reference", "Search handoff", "Search API smoke"])
        XCTAssertEqual(sources[1]?.map(\.label), ["Decision reference"])
        XCTAssertEqual(sources[2]?.map(\.label), ["Decision reference"])
        let checked = sources.mapValues { $0.map { ProjectMemorySourceFreshness.inspect($0, checkedAt: Date(timeIntervalSince1970: 200)) } }
        let model = M.from(profile: profile, sourceChecks: checked)
        XCTAssertEqual(model.rankedRechecks.map { $0.sourceChecks.count }, [3, 1, 1])
        XCTAssertTrue(model.rankedRechecks.flatMap(\.sourceChecks).allSatisfy { $0.state == .missing })
        XCTAssertEqual(model.rankedRechecks[0].sourceChecks[0].recordedAt, "2026-11-21")
        XCTAssertNil(model.rankedRechecks[0].sourceChecks[1].recordedAt)
        XCTAssertTrue(model.orderedRows.allSatisfy { $0.status == .unconfirmed })
        var wrong = checked
        wrong[1] = checked[0]
        XCTAssertTrue(M.from(profile: profile, sourceChecks: wrong).rankedRechecks[1].sourceChecks.isEmpty)
    }

    func testBindingsFailClosedForMissingWrongProjectWrongDecisionAndDuplicates() throws {
        let dir = try temporaryDirectory(); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.json"), data = Data("synthetic".utf8); try data.write(to: source)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let original = try profile(path: source.path, digest: digest, line: 1)
        XCTAssertTrue(ProjectMemorySourceAccess.mayReveal(source.path, profile: original))
        var missing = original; missing.memoryDecisions?[0].freshnessBinding = nil
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(source.path, profile: missing))
        XCTAssertFalse(ProjectMemoryFreshnessSelection.plan(missing).warnings.isEmpty)
        var wrongProject = original; wrongProject.memoryDecisions?[0].freshnessBinding = .init(projectID: "other", decisionKey: "demo")
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(source.path, profile: wrongProject))
        var wrongDecision = original; wrongDecision.memoryDecisions?[0].freshnessBinding = .init(projectID: "synthetic", decisionKey: "other")
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(source.path, profile: wrongDecision))
        var duplicate = original; duplicate.memoryDecisions?.append(try XCTUnwrap(original.memoryDecisions?.first))
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(source.path, profile: duplicate))
        XCTAssertFalse(ProjectMemoryFreshnessSelection.plan(duplicate).warnings.isEmpty)
        let model = M.from(profile: missing, boundPrimaryIndices: ProjectMemoryFreshnessSelection.plan(missing).primaryIndices)
        XCTAssertEqual(model.rows.first?.status, .unconfirmed)
        XCTAssertEqual(model.rows.first?.outcome, "Planned")
        var auxiliary = original
        auxiliary.searchBrowserHandoff = .init(path: source.path, sourceDigest: digest, scopeProject: "Synthetic", scopeEnvironment: "local", freshnessBinding: .init(projectID: "other", decisionKey: "demo"))
        XCTAssertNil(SearchReadbackDisplay.read(auxiliary).browser)
        XCTAssertNil(ProjectMemoryFreshnessSelection.plan(auxiliary).browserIndex)
        XCTAssertFalse(ProjectMemoryFreshnessSelection.plan(auxiliary).warnings.isEmpty)
        var otherDecision = try XCTUnwrap(original.memoryDecisions?.first)
        otherDecision.kind = "searchPromotion"; otherDecision.decisionKey = "promotion"
        otherDecision.freshnessBinding = .init(projectID: "synthetic", decisionKey: "promotion")
        auxiliary.memoryDecisions?.append(otherDecision)
        auxiliary.searchBrowserHandoff?.freshnessBinding = .init(projectID: "synthetic", decisionKey: "promotion")
        XCTAssertNil(ProjectMemoryFreshnessSelection.plan(auxiliary).browserIndex, "A Search handoff cannot attach to the promotion decision")
        XCTAssertNil(SearchReadbackDisplay.read(auxiliary).browser)
    }

    func testRankedLimitKeepsUnrankedAndOmittedSourceAlertsDiscoverable() throws {
        let absent = try temporaryDirectory(), digest = String(repeating: "a", count: 64)
        let decisions: [[String: Any]] = (0..<5).map { index in
            var value: [String: Any] = ["kind": "decision-\(index)", "decisionKey": "decision-\(index)", "title": "Decision \(index)",
                "outcome": "Unconfirmed", "owner": "Owner", "environment": "local", "observedAt": "2026-11-21", "nextProof": "Obtain proof",
                "source": ["path": absent.appendingPathComponent("\(index).json").path], "sourceDigest": digest,
                "freshnessBinding": ["projectID": "synthetic", "decisionKey": "decision-\(index)"]]
            if index < 4 { value["recheckRank"] = index + 1 }
            return value
        }
        let object: [String: Any] = ["schema": "project-profile/1", "project": "/synthetic", "name": "Synthetic", "production": [],
                                     "timeZone": "UTC", "memoryProjectID": "synthetic", "memoryDecisions": decisions]
        let profile = try JSONDecoder().decode(ProjectProfile.self, from: JSONSerialization.data(withJSONObject: object))
        let checks = ProjectMemoryFreshnessSelection.sources(profile).mapValues { $0.map { ProjectMemorySourceFreshness.inspect($0) } }
        let model = M.from(profile: profile, sourceChecks: checks, boundPrimaryIndices: ProjectMemoryFreshnessSelection.plan(profile).primaryIndices)
        XCTAssertEqual(model.rankedRechecks.count, 3)
        XCTAssertEqual(model.additionalSourceAlerts.count, 2)
        XCTAssertTrue(model.additionalSourceAlerts.contains { $0.isUnranked && $0.decision.contains("Decision 4") })
        XCTAssertTrue(model.additionalSourceAlerts.allSatisfy { $0.sourceChecks.contains { $0.state == .missing } })
    }

    func testRevealRequiresExactApprovedUnchangedRegularNonSymlinkSource() throws {
        let dir = try temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("receipt")
        let bytes = Data("private receipt".utf8)
        try bytes.write(to: url)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let p = try profile(path: url.path, digest: digest)
        XCTAssertTrue(ProjectMemorySourceAccess.mayReveal(url.path, profile: p))
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(dir.appendingPathComponent("other").path, profile: p))
        try Data("changed".utf8).write(to: url)
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(url.path, profile: p))
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(url.path, profile: p))
        let target = dir.appendingPathComponent("target")
        try bytes.write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(url.path, profile: p))
        let linked = try profile(path: url.path, digest: digest, line: 1)
        XCTAssertNil(ProjectMemorySourceAccess.excerpt(url.path, line: 1, profile: linked))
    }

    func testReferenceExcerptRequiresExactBytesAndLineAndRedactsSecrets() throws {
        let dir = try temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("receipt")
        let bytes = Data("one\ntwo\napi_key=supersecret123\nselected\nfive\nsix\nseven\neight\nnine".utf8)
        try bytes.write(to: url)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let p = try profile(path: url.path, digest: digest, line: 4)
        let excerpt = try XCTUnwrap(ProjectMemorySourceAccess.excerpt(url.path, line: 4, profile: p))
        XCTAssertTrue(excerpt.contains("4: selected"))
        XCTAssertTrue(excerpt.contains("[REDACTED]"))
        XCTAssertFalse(excerpt.contains("supersecret123"))
        XCTAssertFalse(excerpt.contains("8: eight"))
        XCTAssertNil(ProjectMemorySourceAccess.excerpt(url.path, line: 3, profile: p))
        try Data("changed".utf8).write(to: url)
        XCTAssertNil(ProjectMemorySourceAccess.excerpt(url.path, line: 4, profile: p))
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(ProjectMemorySourceAccess.excerpt(url.path, line: 4, profile: p))
    }

    func testReferenceExcerptRejectsBinaryAndOutOfRangeConfiguredLine() throws {
        let dir = try temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("receipt")
        let binary = Data([0xff, 0xfe, 0xff])
        try binary.write(to: url)
        let digest = SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined()
        let p = try profile(path: url.path, digest: digest, line: 1)
        XCTAssertNil(ProjectMemorySourceAccess.excerpt(url.path, line: 1, profile: p))
        let short = Data("only one line".utf8)
        try short.write(to: url)
        let shortDigest = SHA256.hash(data: short).map { String(format: "%02x", $0) }.joined()
        let outOfRange = try profile(path: url.path, digest: shortDigest, line: 2)
        XCTAssertNil(ProjectMemorySourceAccess.excerpt(url.path, line: 2, profile: outOfRange))
        let oversized = Data(repeating: 65, count: 4_194_305)
        try oversized.write(to: url)
        let largeDigest = SHA256.hash(data: oversized).map { String(format: "%02x", $0) }.joined()
        let largeProfile = try profile(path: url.path, digest: largeDigest, line: 1)
        XCTAssertNil(ProjectMemorySourceAccess.excerpt(url.path, line: 1, profile: largeProfile))
    }

    func testPracticeReadbackRequiresPinnedDigestAndShowsOnlyHistoricalCounts() throws {
        let dir = try temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("practice.json")
        let bodyDigest = String(repeating: "a", count: 64)
        func run(_ id: String, _ date: String, _ shows: [String]) -> [String: Any] {
            ["operationId": id, "status": "observed", "dueAt": "2026-01-01T00:00:00Z",
             "capture": ["observedAt": date, "bodySha256": bodyDigest],
             "decision": ["operationId": id, "count": shows.count, "decisions": shows.map { ["showId": $0] }],
             "refresh": ["operation_id": id, "status": "succeeded"]]
        }
        func firing(_ id: String, _ date: String) -> [String: Any] {
            ["operationId": id, "status": "observed", "observedAt": date, "bodySha256": bodyDigest]
        }
        let a = "2026-01-02T10:00:00Z", b = "2026-01-02T10:01:00Z"
        let fixture: [String: Any] = ["environment": "synthetic Practice PostgreSQL",
            "runs": [run("a", a, ["show-1", "show-2"]), run("b", b, ["show-2"])],
            "firings": [firing("a", a), firing("b", b)], "candidateIds": ["candidate"], "taskIds": ["task"]]
        let bytes = try JSONSerialization.data(withJSONObject: fixture, options: [.sortedKeys])
        try bytes.write(to: url)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let config = ProjectProfile.PracticeReadback(path: url.path, sourceDigest: digest)
        let reading = PracticeReadbackDisplay.read(config)
        XCTAssertEqual(reading.state, .observed)
        XCTAssertEqual(reading.sweeps, 2)
        XCTAssertEqual(reading.uniqueListings, 2)
        XCTAssertEqual(reading.candidates, 1)
        XCTAssertEqual(reading.tasks, 1)
        XCTAssertNil(reading.holds, "Omitted hold arrays are unknown, not zero")
        XCTAssertEqual(reading.observedAt, ISO8601DateFormatter().date(from: b))
        XCTAssertEqual(ProjectMemoryDecisionWidget.practiceDate(try XCTUnwrap(reading.observedAt), timeZone: "Asia/Bangkok"), "2026-01-02 17:01 · Asia/Bangkok")
        let badDigest = ProjectProfile.PracticeReadback(path: url.path, sourceDigest: String(repeating: "b", count: 64))
        let changed = PracticeReadbackDisplay.read(badDigest)
        XCTAssertEqual(changed.state, .changed)
        XCTAssertNil(changed.sweeps, "Changed data must not be presented as the saved evidence")
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(PracticeReadbackDisplay.read(config).state, .missing)
    }

    func testPracticeCountsUseSingularPluralAndPreserveUnknown() {
        let format = ProjectMemoryDecisionWidget.practiceCount
        XCTAssertEqual(format(0, "candidate", "candidates"), "0 candidates")
        XCTAssertEqual(format(1, "candidate", "candidates"), "1 candidate")
        XCTAssertEqual(format(2, "candidate", "candidates"), "2 candidates")
        XCTAssertEqual(format(nil, "candidate", "candidates"), "Unknown candidates")
        XCTAssertEqual(format(1, "sweep", "sweeps"), "1 sweep")
        XCTAssertEqual(format(1, "unique listing", "unique listings"), "1 unique listing")
        XCTAssertEqual(format(1, "task", "tasks"), "1 task")
        XCTAssertEqual(format(1, "hold", "holds"), "1 hold")
    }

    func testSearchWidgetReadbacksRemainIndependentAndArtifactUnrecorded() throws {
        let dir = try temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let handoffURL = dir.appendingPathComponent("handoff.json"), apiURL = dir.appendingPathComponent("smoke.json")
        let handoff: [String: Any] = ["task": "Local ChatKit read-only partner catalog takeover", "date": "2020-05-07 UTC",
            "verification": ["browser": "AI-disabled isolated local runtime: Harbor search returned two current cards; details opened and Save showed Saved. No live map/geocoder check."]]
        let check: [String: Any] = ["status": 200, "sha256": String(repeating: "a", count: 64), "ms": 15]
        let api: [String: Any] = ["utc": "2020-05-08T10:30:00Z", "method": "GET", "apiVersion": "test-version",
            "openapi": check, "feed": check, "catalogFirstPage": check, "catalogPageShape": ["data": 7]]
        func save(_ object: [String: Any], _ url: URL) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try data.write(to: url)
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let handoffHash = try save(handoff, handoffURL), apiHash = try save(api, apiURL)
        var p = try profile(path: "/synthetic/receipt", digest: String(repeating: "a", count: 64))
        p.memoryDecisions?[0].decisionKey = "demo"
        let binding = ProjectProfile.MemorySourceBinding(projectID: "synthetic", decisionKey: "demo")
        p.searchBrowserHandoff = .init(path: handoffURL.path, sourceDigest: handoffHash, scopeProject: "synthetic", scopeEnvironment: "local", requestedArtifact: "test-head", freshnessBinding: binding)
        p.searchAPISmoke = .init(path: apiURL.path, sourceDigest: apiHash, scopeProject: "synthetic", scopeEnvironment: "unconfirmed", freshnessBinding: binding)
        let initial = SearchReadbackDisplay.read(p)
        XCTAssertEqual(initial.browser?.state, .observed)
        XCTAssertEqual(initial.browser?.observation?.browserJourney, .reportedPass)
        XCTAssertEqual(initial.browser?.observation?.desktop, .unknown)
        XCTAssertEqual(initial.browser?.observation?.phone, .unknown)
        XCTAssertEqual(initial.browser?.observation?.testedArtifact, .unrecorded)
        XCTAssertEqual(initial.api?.state, .observed)
        XCTAssertEqual(initial.api?.observation?.uiAcceptance, .unknown)
        let sources = try XCTUnwrap(ProjectMemoryFreshnessSelection.sources(p)[0])
        let firstChecks = sources.map { ProjectMemorySourceFreshness.inspect($0, checkedAt: Date(timeIntervalSince1970: 100)) }
        let laterChecks = sources.map { ProjectMemorySourceFreshness.inspect($0, checkedAt: Date(timeIntervalSince1970: 200)) }
        XCTAssertEqual(firstChecks[1].recordedAt, "2020-05-07 · UTC")
        XCTAssertEqual(firstChecks[2].recordedAt, "2020-05-08T10:30:00Z")
        XCTAssertEqual(firstChecks[1].dateBasis, .source)
        XCTAssertEqual(firstChecks[2].recordedAt, laterChecks[2].recordedAt)
        XCTAssertNotEqual(firstChecks[2].checkedAt, laterChecks[2].checkedAt)
        try Data("changed".utf8).write(to: apiURL)
        let changed = SearchReadbackDisplay.read(p)
        XCTAssertEqual(changed.api?.state, .changed)
        XCTAssertNil(changed.api?.observation)
        XCTAssertEqual(changed.browser?.state, .observed)
        let changedSources = try XCTUnwrap(ProjectMemoryFreshnessSelection.sources(p)[0])
        let changedCheck = ProjectMemorySourceFreshness.inspect(changedSources[2])
        XCTAssertEqual(changedCheck.state, .changed)
        XCTAssertNil(changedCheck.recordedAt)
    }
    func testIndependentRowsAreOrderedAndDuplicateDoesNotWin() {
        let model = M(rows: [row(.practiceIndependent), row(.searchDemo)], rechecks: [], timeZoneID: "Asia/Bangkok")
        XCTAssertEqual(model.orderedRows.map(\.deliverable), [.searchDemo, .practiceIndependent])
        XCTAssertEqual(model.orderedRows.first?.status, .unconfirmed)
        let duplicate = M(rows: [row(.searchDemo, status: .ready), row(.searchDemo, status: .failed), row(.practiceIndependent)], rechecks: [], timeZoneID: "Asia/Bangkok")
        XCTAssertEqual(duplicate.orderedRows.map(\.deliverable), [.practiceIndependent])
        XCTAssertFalse(duplicate.allowsSearchFallback)
    }

    func testDuplicateSearchKindsSuppressAuxiliaryAndFallback() throws {
        var p = try profile(path: "/synthetic/source.json", digest: String(repeating: "a", count: 64))
        p.searchBrowserHandoff = .init(path: "/synthetic/handoff.json", sourceDigest: String(repeating: "b", count: 64), scopeProject: "display label", scopeEnvironment: "local", freshnessBinding: .init(projectID: "synthetic", decisionKey: "demo"))
        XCTAssertEqual(ProjectMemoryFreshnessSelection.plan(p).browserIndex, 0, "scopeProject is display context, not binding identity")
        var second = try XCTUnwrap(p.memoryDecisions?.first)
        second.decisionKey = "other-demo"
        second.freshnessBinding = .init(projectID: "synthetic", decisionKey: "other-demo")
        p.memoryDecisions?.append(second)
        let plan = ProjectMemoryFreshnessSelection.plan(p)
        XCTAssertNil(plan.browserIndex)
        XCTAssertFalse(plan.warnings.isEmpty)
        XCTAssertNil(SearchReadbackDisplay.read(p).browser)
        let model = M.from(profile: p, boundPrimaryIndices: plan.primaryIndices)
        XCTAssertFalse(model.allowsSearchFallback)
        XCTAssertFalse(model.orderedRows.contains { $0.deliverable == .searchDemo })
    }

    @MainActor
    func testDelayedSourceCompletionIsRejectedAfterProjectSwitch() async throws {
        let first = try profile(path: "/synthetic/source.json", digest: String(repeating: "a", count: 64))
        var second = first; second.project = "/synthetic/other"
        var active: ProjectProfile? = first, selected = first
        var generation = UUID()
        let captured = first, ticket = generation
        let started = expectation(description: "delayed source check started")
        var pending: CheckedContinuation<Void, Never>?
        let delayed = Task { @MainActor in
            await withCheckedContinuation { continuation in pending = continuation; started.fulfill() }
            return ProjectMemorySourceCompletionPolicy.accepts(captured: captured, active: active, verified: first,
                parentIsCurrent: selected == captured, ticket: ticket, currentTicket: generation)
        }
        await fulfillment(of: [started], timeout: 2)
        active = second; selected = second; generation = UUID()
        guard let pending else { delayed.cancel(); return XCTFail("source check did not start") }
        pending.resume()
        let accepted = await delayed.value
        XCTAssertFalse(accepted)
        XCTAssertFalse(ProjectMemorySourceCompletionPolicy.accepts(captured: first, active: nil, verified: first, parentIsCurrent: true, ticket: ticket, currentTicket: ticket))
        XCTAssertFalse(ProjectMemorySourceCompletionPolicy.accepts(captured: first, active: first, verified: first, parentIsCurrent: true, ticket: ticket, currentTicket: UUID()))
    }

    func testRefreshKeepsDatedAlertsVisibleUntilReplacement() throws {
        let p = try profile(path: "/synthetic/source.json", digest: String(repeating: "a", count: 64))
        let missingPath = try temporaryDirectory().appendingPathComponent("source.json").path
        let missing = ProjectMemorySourceFreshness.inspect(.init(decisionKey: "demo", label: "Decision reference", path: missingPath, expectedDigest: String(repeating: "a", count: 64), recordedAt: "2020-01-01"), checkedAt: Date(timeIntervalSince1970: 100))
        let refreshing = ProjectMemoryFreshnessDisplay.resolve(current: p, previous: p, values: [0: [missing]], upToDate: false)
        XCTAssertTrue(refreshing.checking); XCTAssertTrue(refreshing.showingPrevious)
        XCTAssertEqual(refreshing.reviews[0]?.first?.state, .missing)
        XCTAssertEqual(refreshing.reviews[0]?.first?.checkedAt, Date(timeIntervalSince1970: 100))
        var other = p; other.project = "/synthetic/other"
        let switched = ProjectMemoryFreshnessDisplay.resolve(current: other, previous: p, values: [0: [missing]], upToDate: false)
        XCTAssertTrue(switched.checking); XCTAssertFalse(switched.showingPrevious); XCTAssertTrue(switched.reviews.isEmpty)
    }

    func testReadbackChecksRemainIndependentOfFreshnessAndEachOther() throws {
        let p = try profile(path: "/synthetic/source.json", digest: String(repeating: "a", count: 64))
        let old = ProjectMemoryReadbackKey(profile: p, activityRevision: 1, overviewRevision: Date(timeIntervalSince1970: 10))
        let current = ProjectMemoryReadbackKey(profile: p, activityRevision: 2, overviewRevision: Date(timeIntervalSince1970: 20))
        let recorded = Date(timeIntervalSince1970: 50), checked = Date(timeIntervalSince1970: 100)
        let practice = PracticeReadbackDisplay(state: .observed, observedAt: recorded, sweeps: 2)
        let priorPractice = ProjectMemoryReadbackCache(key: old, value: practice, checkedAt: checked)
        let priorSearch = ProjectMemoryReadbackCache(key: old, value: SearchReadbackDisplay(), checkedAt: checked)
        // The separate source-freshness scan has already finished.
        let freshness = ProjectMemoryFreshnessDisplay.resolve(current: p, previous: p, values: [:], upToDate: true)
        XCTAssertFalse(freshness.checking)
        let practiceWaiting = ProjectMemoryReadbackPresentation.resolve(current: current, cache: priorPractice)
        let searchWaiting = ProjectMemoryReadbackPresentation.resolve(current: current, cache: priorSearch)
        XCTAssertTrue(practiceWaiting.checking); XCTAssertTrue(searchWaiting.checking)
        XCTAssertEqual(practiceWaiting.value?.observedAt, recorded)
        XCTAssertEqual(practiceWaiting.checkedAt, checked)
        XCTAssertTrue(ProjectMemoryReadbackCheck(checking: practiceWaiting.checking, checkedAt: practiceWaiting.checkedAt).label?.contains("Previous source check completed") ?? false)
        let newPractice = ProjectMemoryReadbackCache(key: current, value: practice, checkedAt: Date(timeIntervalSince1970: 300))
        XCTAssertFalse(ProjectMemoryReadbackPresentation.resolve(current: current, cache: newPractice).checking)
        XCTAssertTrue(ProjectMemoryReadbackPresentation.resolve(current: current, cache: priorSearch).checking, "Search remains pending after Practice completes")
        let newSearch = ProjectMemoryReadbackCache(key: current, value: SearchReadbackDisplay(), checkedAt: Date(timeIntervalSince1970: 400))
        XCTAssertFalse(ProjectMemoryReadbackPresentation.resolve(current: current, cache: newSearch).checking)
        var other = p; other.project = "/synthetic/other"
        let otherKey = ProjectMemoryReadbackKey(profile: other, activityRevision: 2, overviewRevision: Date(timeIntervalSince1970: 20))
        let switched = ProjectMemoryReadbackPresentation.resolve(current: otherKey, cache: priorPractice)
        XCTAssertTrue(switched.checking); XCTAssertNil(switched.value); XCTAssertNil(switched.checkedAt)
    }

    func testTimedOutReadbackIsExplicitlyIncompleteAndKeepsPreviousDate() {
        let previous = Date(timeIntervalSince1970: 100)
        let label = ProjectMemoryReadbackCheck(checking: true, checkedAt: previous, failure: .timedOut).label ?? ""
        XCTAssertTrue(label.contains("Refresh incomplete"))
        XCTAssertTrue(label.contains("previous scan completed"))
        XCTAssertTrue(label.contains("1970-01-01T00:01:40Z"))
        let noPrevious = ProjectMemoryReadbackCheck(checking: true, checkedAt: nil, failure: .capacity).label ?? ""
        XCTAssertTrue(noPrevious.contains("read capacity is busy"))
        XCTAssertFalse(noPrevious.contains("completed"))
    }

    @MainActor
    func testInvertedReadbackCompletionsUseLiveFullKeyAndSynchronousActivation() async throws {
        let p = try profile(path: "/synthetic/source.json", digest: String(repeating: "a", count: 64))
        let old = ProjectMemoryReadbackKey(profile: p, activityRevision: 1, overviewRevision: Date(timeIntervalSince1970: 10))
        let new = ProjectMemoryReadbackKey(profile: p, activityRevision: 2, overviewRevision: Date(timeIntervalSince1970: 20))
        let coordinator = ProjectMemoryReadbackCoordinator(), lifetime = UUID()
        let oldTicket = coordinator.begin(old)
        // A source task can complete before any separate profile task runs.
        XCTAssertTrue(coordinator.accepts(key: old, ticket: oldTicket, parentIsCurrent: true, taskCancelled: false, lifetime: lifetime, currentLifetime: lifetime))
        let started = expectation(description: "old revision started")
        var pending: CheckedContinuation<Void, Never>?
        let oldCompletion = Task { @MainActor in
            await withCheckedContinuation { continuation in pending = continuation; started.fulfill() }
            return coordinator.accepts(key: old, ticket: oldTicket, parentIsCurrent: true, taskCancelled: false, lifetime: lifetime, currentLifetime: lifetime)
        }
        await fulfillment(of: [started], timeout: 2)
        let newTicket = coordinator.begin(new)
        // New result commits first; old result is then rejected even if the
        // old task was not cancelled and the parent still has the same profile.
        XCTAssertTrue(coordinator.accepts(key: new, ticket: newTicket, parentIsCurrent: true, taskCancelled: false, lifetime: lifetime, currentLifetime: lifetime))
        guard let pending else { oldCompletion.cancel(); return XCTFail("old task did not start") }
        pending.resume()
        let oldAccepted = await oldCompletion.value
        XCTAssertFalse(oldAccepted)
        coordinator.invalidate(); _ = coordinator.begin(new)
        XCTAssertFalse(coordinator.accepts(key: new, ticket: newTicket, parentIsCurrent: true, taskCancelled: false, lifetime: lifetime, currentLifetime: lifetime))
    }

    @MainActor
    func testDelayedReadbackCannotPublishAfterDisappearAndReopenSameProject() async throws {
        let p = try profile(path: "/synthetic/source.json", digest: String(repeating: "a", count: 64))
        let key = ProjectMemoryReadbackKey(profile: p, activityRevision: 1, overviewRevision: Date(timeIntervalSince1970: 10))
        let coordinator = ProjectMemoryReadbackCoordinator()
        var lifetime = UUID()
        let ticket = coordinator.begin(key), capturedLifetime = lifetime, started = expectation(description: "readback started")
        var pending: CheckedContinuation<Void, Never>?
        let delayed = Task { @MainActor in
            await withCheckedContinuation { continuation in pending = continuation; started.fulfill() }
            return coordinator.accepts(key: key, ticket: ticket, parentIsCurrent: true, taskCancelled: false, lifetime: capturedLifetime, currentLifetime: lifetime)
        }
        await fulfillment(of: [started], timeout: 2)
        coordinator.invalidate(); lifetime = UUID() // Disappear invalidates the old lifetime.
        let reopenedTicket = coordinator.begin(key) // Same project reopens before the old read finishes.
        guard let pending else { delayed.cancel(); return XCTFail("readback did not start") }
        pending.resume()
        let accepted = await delayed.value
        XCTAssertFalse(accepted)
        XCTAssertTrue(coordinator.accepts(key: key, ticket: reopenedTicket, parentIsCurrent: true, taskCancelled: false, lifetime: lifetime, currentLifetime: lifetime))
    }

    @MainActor
    func testSearchScanCompletionWaitsForDelayedSecondSource() async {
        let started = expectation(description: "second source started")
        let gate = DispatchSemaphore(value: 0), timestampCaptured = LockedFlag()
        defer { gate.signal() }
        let scan = Task.detached {
            ProjectMemoryReadbackScan.capture({
                started.fulfill()
                return gate.wait(timeout: .now() + 10) == .success
            }, clock: {
                timestampCaptured.set()
                return Date(timeIntervalSince1970: 200)
            })
        }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertFalse(timestampCaptured.get())
        gate.signal()
        let (completed, finishedAt) = await scan.value
        XCTAssertTrue(completed); XCTAssertEqual(finishedAt, Date(timeIntervalSince1970: 200))
        let label = ProjectMemoryReadbackCheck(checking: false, checkedAt: finishedAt, kind: .searchScan).label ?? ""
        XCTAssertTrue(label.contains("Search scan completed")); XCTAssertFalse(label.contains("Source checked"))
    }
    func testRechecksAreRankedThenDatedAndCappedAtThree() {
        func check(_ id: String, _ rank: Int, _ due: TimeInterval?) -> M.Recheck {
            .init(id: id, decision: "Decision \(id)", action: "Check", decisionRank: rank,
                  due: due.map(Date.init(timeIntervalSince1970:)), evidence: nil)
        }
        let model = M(rows: [], rechecks: [check("later", 1, 200), check("low", 2, 1), check("undated", 1, nil), check("first", 1, 100)], timeZoneID: "Asia/Bangkok")
        XCTAssertEqual(model.rankedRechecks.map(\.id), ["first", "later", "undated"])
    }
    func testDueDatesUseInjectedZoneAndGregorianYear() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-30T18:00:00Z"))
        XCTAssertEqual(M.dueLabel(date, timeZoneID: "Asia/Bangkok"), "2026-12-01 · Asia/Bangkok")
        XCTAssertEqual(M.dueLabel(date, timeZoneID: "UTC"), "2026-11-30 · UTC")
        XCTAssertNil(M.dueLabel(date, timeZoneID: "Not/A_Zone"))
    }
    func testOnlyNormalizedAbsoluteLocalPathsReachCallback() {
        XCTAssertEqual(M.safeLocalPath("/tmp/evidence.json"), "/tmp/evidence.json")
        XCTAssertEqual(M.safeLocalPath("/private/tmp/evidence.json"), "/private/tmp/evidence.json")
        for path in ["https://example.com/x", "file:///tmp/x", "relative/x", "/tmp/../secret", "/tmp/./x", "/tmp//x", "/tmp/x\n", "/tmp/\0x"] {
            XCTAssertNil(M.safeLocalPath(path), path)
        }
        XCTAssertNil(M.safeLocalPath(nil))
    }

    func testCanonicalPrivateTempPathAcceptedButVarSymlinkAliasRejected() throws {
        let dir = try temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("receipt")
        let bytes = Data("synthetic".utf8)
        try bytes.write(to: url)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let canonical = try profile(path: url.path, digest: digest, line: 1)
        XCTAssertTrue(ProjectMemorySourceAccess.mayReveal(url.path, profile: canonical))
        XCTAssertNotNil(ProjectMemorySourceAccess.excerpt(url.path, line: 1, profile: canonical))
        if url.path.hasPrefix("/private/var/") {
            let alias = String(url.path.dropFirst("/private".count))
            let linked = try profile(path: alias, digest: digest, line: 1)
            XCTAssertFalse(ProjectMemorySourceAccess.mayReveal(alias, profile: linked))
            XCTAssertNil(ProjectMemorySourceAccess.excerpt(alias, line: 1, profile: linked))
        } else {
            XCTFail("Expected macOS temporary directory to use a canonical /private/var path")
        }
    }
}
