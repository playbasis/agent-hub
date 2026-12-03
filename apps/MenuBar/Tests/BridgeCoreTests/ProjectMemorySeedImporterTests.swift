import XCTest
import CryptoKit
import Darwin
@testable import BridgeCore

final class ProjectMemorySeedImporterTests: XCTestCase {
    private typealias Importer = ProjectMemorySeedImporter
    private func directory() throws -> URL {
        let canonical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let dir = URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    private func fixture(source: URL, sourceData: Data) -> [String: Any] {
        let evidence = ["digest": sha(sourceData), "locator": source.path, "kind": "receipt"]
        let assumptions: [[String: Any]] = (0..<12).map { i in
            ["id": "assumption-\(i)", "project": "synthetic", "key": "key-\(i)", "version": 1,
             "valueType": "proposal", "value": "curated proposal", "scope": "local", "owner": "reviewer",
             "evidenceRequirement": "receipt", "evidenceDigest": sha(sourceData), "sourceLocator": source.path,
             "recheckCondition": "new receipt", "validFrom": "2026-11-21", "validUntil": NSNull(), "redactedSearchText": "search acceptance"]
        }
        return ["schema": "project-memory-seed/1", "batchID": "synthetic-seed", "evidence": [evidence], "assumptions": assumptions,
                "dependencies": [["project": "synthetic", "decisionKey": "demo", "assumptionKey": "key-0"]]]
    }
    private func request(_ manifest: URL, _ data: Data, _ dir: URL, apply: Bool) throws -> Importer.Request {
        try Importer.Request(arguments: ["import", "--manifest", manifest.path, "--manifest-sha256", sha(data), "--store-dir", dir.path] + (apply ? ["--apply"] : []))
    }
    private func manifestData(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }

    func testDryRunAndAtomicApplyAndIdempotentRetry() throws {
        let dir = try directory(), source = dir.appendingPathComponent("source.json"), manifest = dir.appendingPathComponent("manifest.json")
        let sourceData = Data("synthetic source; never indexed".utf8)
        try writePrivate(sourceData, to: source)
        let data = try manifestData(fixture(source: source, sourceData: sourceData)); try writePrivate(data, to: manifest)
        let brief = dir.appendingPathComponent("frozen-brief.txt"), frozen = Data("unchanged historical brief".utf8)
        try writePrivate(frozen, to: brief)
        let db = dir.appendingPathComponent("project-memory.sqlite")
        let dry = try Importer.execute(request(manifest, data, dir, apply: false))
        XCTAssertEqual(dry.status, "validated"); XCTAssertEqual(dry.assumptions, 12)
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
        var now = Date(timeIntervalSince1970: 200)
        let apply = try request(manifest, data, dir, apply: true)
        let first = try Importer.execute(apply, storeFactory: { try ProjectMemoryStore(url: $0, clock: { now }) })
        XCTAssertEqual(first.learnedAt, now)
        now = Date(timeIntervalSince1970: 300)
        let second = try Importer.execute(apply, storeFactory: { try ProjectMemoryStore(url: $0, clock: { now }) })
        XCTAssertEqual(second.learnedAt, Date(timeIntervalSince1970: 200))
        let store = try ProjectMemoryStore(url: db)
        XCTAssertTrue(try store.lookup(project: "synthetic", key: "key-0", validAt: "2026-11-21", knownAt: Date(timeIntervalSince1970: 199)).isEmpty)
        XCTAssertEqual(try store.lookup(project: "synthetic", key: "key-0", validAt: "2026-11-21", knownAt: now).count, 1)
        XCTAssertEqual(try store.dependencies(project: "synthetic", decisionKey: "demo", knownAt: now).known, ["key-0"])
        if store.searchAvailable { XCTAssertTrue(try store.search("synthetic source", project: "synthetic").isEmpty) }
        XCTAssertEqual(try Data(contentsOf: brief), frozen)
        XCTAssertEqual(try Data(contentsOf: source), sourceData)
    }

    func testChangedMissingUnknownDateExtraFieldAndSecretFailBeforeStoreOpen() throws {
        let dir = try directory(), source = dir.appendingPathComponent("source.json"), manifest = dir.appendingPathComponent("manifest.json")
        let sourceData = Data("synthetic evidence".utf8); try writePrivate(sourceData, to: source)
        let original = fixture(source: source, sourceData: sourceData)
        var invalids: [[String: Any]] = []
        var extra = original; extra["rawSourceText"] = "not allowed"; invalids.append(extra)
        var noDate = original; var rows = noDate["assumptions"] as! [[String: Any]]; rows[0]["validFrom"] = NSNull(); noDate["assumptions"] = rows; invalids.append(noDate)
        var secret = original; rows = secret["assumptions"] as! [[String: Any]]; rows[0]["value"] = "api_key=synthetic-secret"; secret["assumptions"] = rows; invalids.append(secret)
        for object in invalids {
            let data = try manifestData(object); try writePrivate(data, to: manifest)
            XCTAssertThrowsError(try Importer.execute(request(manifest, data, dir, apply: true)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("project-memory.sqlite").path))
        }
        let data = try manifestData(original); try writePrivate(data, to: manifest)
        try writePrivate(Data("changed source".utf8), to: source)
        XCTAssertThrowsError(try Importer.execute(request(manifest, data, dir, apply: true))) { XCTAssertEqual($0 as? Importer.Failure, .sourceChanged) }
        try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try Importer.execute(request(manifest, data, dir, apply: true))) { XCTAssertEqual($0 as? Importer.Failure, .sourceMissing) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("project-memory.sqlite").path))
    }

    func testManifestPermissionsSymlinkAndStrictArguments() throws {
        let dir = try directory(), source = dir.appendingPathComponent("source.json"), manifest = dir.appendingPathComponent("manifest.json")
        let sourceData = Data("synthetic evidence".utf8); try writePrivate(sourceData, to: source)
        let data = try manifestData(fixture(source: source, sourceData: sourceData)); try writePrivate(data, to: manifest)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: manifest.path)
        XCTAssertThrowsError(try Importer.execute(request(manifest, data, dir, apply: false))) { XCTAssertEqual($0 as? Importer.Failure, .manifestUnavailable) }
        let alias = dir.appendingPathComponent("alias.json")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: manifest)
        XCTAssertThrowsError(try Importer.execute(request(alias, data, dir, apply: false)))
        XCTAssertThrowsError(try Importer.Request(arguments: ["import", "--manifest", "one", "--manifest", "two"]))
        XCTAssertThrowsError(try Importer.Request(arguments: ["import", "--unexpected", "x"]))
    }

    func testDuplicateKeysIncludingEscapedEquivalentAreRejected() throws {
        let dir = try directory(), source = dir.appendingPathComponent("source.json"), manifest = dir.appendingPathComponent("manifest.json")
        let sourceData = Data("synthetic evidence".utf8); try writePrivate(sourceData, to: source)
        let original = String(decoding: try manifestData(fixture(source: source, sourceData: sourceData)), as: UTF8.self)
        let rootOpen = try XCTUnwrap(original.firstIndex(of: "{"))
        let assumptionOpen = try XCTUnwrap(original.range(of: "\"assumptions\":[{"))
        var rootDuplicate = original
        rootDuplicate.insert(contentsOf: "\"schema\":\"project-memory-seed/1\",", at: original.index(after: rootOpen))
        var nestedDuplicate = original
        nestedDuplicate.insert(contentsOf: "\"id\":\"other\",", at: assumptionOpen.upperBound)
        var escapedDuplicate = original
        escapedDuplicate.insert(contentsOf: "\"\\u0069d\":\"other\",", at: assumptionOpen.upperBound)
        let duplicates = [rootDuplicate, nestedDuplicate, escapedDuplicate]
        for duplicate in duplicates {
            let data = Data(duplicate.utf8)
            XCTAssertNoThrow(try JSONSerialization.jsonObject(with: data), "Fixture must be syntactically valid JSON")
            try writePrivate(data, to: manifest)
            XCTAssertThrowsError(try Importer.execute(request(manifest, data, dir, apply: false))) { XCTAssertEqual($0 as? Importer.Failure, .invalidManifest) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("project-memory.sqlite").path))
        }
    }

    func testApprovedPublicSourceDoesNotRequirePrivateMode() throws {
        let dir = try directory(), source = dir.appendingPathComponent("source.json"), manifest = dir.appendingPathComponent("manifest.json")
        let sourceData = Data("synthetic evidence".utf8); try writePrivate(sourceData, to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        let data = try manifestData(fixture(source: source, sourceData: sourceData)); try writePrivate(data, to: manifest)
        XCTAssertEqual(try Importer.execute(request(manifest, data, dir, apply: false)).status, "validated")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("project-memory.sqlite").path))
    }
}
