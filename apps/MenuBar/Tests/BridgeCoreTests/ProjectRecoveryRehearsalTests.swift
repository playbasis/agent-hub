import Darwin
import Foundation
import XCTest
@testable import BridgeCore

final class ProjectRecoveryRehearsalTests: XCTestCase {
    private let cutoff = ISO8601DateFormatter().date(from: "2026-11-27T00:00:00Z")!

    private func location() throws -> URL {
        let raw = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(raw) }
        let directory = URL(fileURLWithPath: String(cString: raw), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("retained.json")
    }
    private func sample() -> [String: Any] {
        let contract = String(repeating: "a", count: 64)
        let read = String(repeating: "b", count: 40), write = String(repeating: "c", count: 40)
        let readImage = "sha256:" + String(repeating: "d", count: 64), writeImage = "sha256:" + String(repeating: "e", count: 64)
        func probe(_ release: String) -> [String: Any] {
            ["portsPublished": false, "containerImageConfigId": release == read ? readImage : writeImage,
             "health": ["dataset": "practice", "status": "ok", "schemaContractSha256": contract,
                                                  "releaseSha": release], "witness": ["private-example": "not exported"]]
        }
        return [
            "scope": ProjectRecoveryRehearsal.scope, "status": "passed", "cleanupVerified": true,
            "startedAt": "2026-11-26T05:23:14.462573+00:00", "finishedAt": "2026-11-26T05:23:56.315306+00:00",
            "steps": ProjectRecoveryRehearsal.knownSteps.sorted(), "schemaContract": contract,
            "syntheticBackup": ["bytes": 1024, "sha256": String(repeating: "d", count: 64)],
            "restoreProtectedBefore": Dictionary(uniqueKeysWithValues: ProjectRecoveryRehearsal.protectedKeys.map {
                ($0, ["count": 0, "sha256": contract] as [String: Any])
            }),
            "images": [read: readImage, write: writeImage], "read": probe(read), "write": probe(write)
        ]
    }
    private func observer(_ url: URL, pin: String? = nil) -> ProjectProfile.SourceObserver {
        .init(name: "User-supplied label", path: url.path, dateField: "finishedAt", fields: [
            .init(key: "scope", label: "Scope", expected: ProjectRecoveryRehearsal.scope),
            .init(key: "cleanupVerified", label: "Cleanup", expected: "true"),
            .init(key: "status", label: "Status", expected: "passed")
        ], sourceDigest: pin)
    }

    func testHistoricalReceiptUsesTheSameObservedTimestampAndOptionalPin() throws {
        let url = try location()
        let data = try JSONSerialization.data(withJSONObject: sample(), options: .sortedKeys)
        try data.write(to: url)
        let row = ProjectSourceObservation.review(observer(url), asOf: cutoff)
        XCTAssertEqual(row.state, .unchanged)
        XCTAssertNil(row.configuredPinMatched)
        guard case let .reported(result) = row.recovery else { return XCTFail("Expected the local rehearsal readback") }
        XCTAssertEqual(row.observed, .timestamp(result.observedAt))
        XCTAssertEqual(result.recordedSteps, 6)
        XCTAssertEqual(result.protectedWitnesses, 5)
        XCTAssertTrue(result.cleanupReported)
        let pinned = observer(url, pin: TraceCrypto.digest(data))
        XCTAssertEqual(ProjectSourceObservation.review(pinned, asOf: cutoff).configuredPinMatched, true)
        var changed = data
        changed.append(10) // Same decoded fields, different pinned source bytes.
        try changed.write(to: url)
        let revised = ProjectSourceObservation.review(pinned, asOf: cutoff)
        XCTAssertEqual(revised.state, .changed)
        XCTAssertEqual(revised.configuredPinMatched, false)
        XCTAssertEqual(revised.recovery, .unavailable)
    }

    func testWrongEnvironmentIncompleteWitnessAndStringBooleansDoNotQualify() throws {
        let url = try location()
        var cleanup = sample(); cleanup["cleanupVerified"] = "true"
        var step = sample(); step["steps"] = ["restored", "passed"]
        var wrong = sample()
        var read = try XCTUnwrap(wrong["read"] as? [String: Any])
        var health = try XCTUnwrap(read["health"] as? [String: Any])
        health["dataset"] = "production"; read["health"] = health; wrong["read"] = read
        var noWitness = sample()
        var validRead = try XCTUnwrap(noWitness["read"] as? [String: Any])
        validRead.removeValue(forKey: "witness"); noWitness["read"] = validRead
        var badProtected = sample(); badProtected["restoreProtectedBefore"] = Dictionary(
            uniqueKeysWithValues: ProjectRecoveryRehearsal.protectedKeys.map { ($0, NSNull()) })
        for value in [cleanup, step, wrong, noWitness, badProtected] {
            try JSONSerialization.data(withJSONObject: value).write(to: url)
            let review = ProjectSourceObservation.review(observer(url), asOf: cutoff)
            XCTAssertEqual(review.state, .unchanged, "The selected top-level fields alone do not establish the nested result.")
            XCTAssertEqual(review.recovery, .unavailable)
        }
        try JSONSerialization.data(withJSONObject: sample()).write(to: url)
        var reduced = observer(url)
        reduced.fields.removeAll { $0.key == "scope" }
        XCTAssertNil(ProjectSourceObservation.review(reduced, asOf: cutoff).recovery)
        XCTAssertEqual(ProjectSourceObservation.review(observer(url), asOf: cutoff.addingTimeInterval(-172_800)).recovery, .unavailable)
    }

    func testDuplicateKeyAndSymlinkedParentFailClosed() throws {
        let url = try location()
        let bytes = try JSONSerialization.data(withJSONObject: sample(), options: .sortedKeys)
        var malformed = Data(#"{"cleanup\u0056erified":false,"#.utf8)
        malformed.append(contentsOf: bytes.dropFirst())
        try malformed.write(to: url)
        XCTAssertEqual(ProjectSourceObservation.review(observer(url), asOf: cutoff).recovery, .unavailable)
        try bytes.write(to: url)
        let dir = try location().deletingLastPathComponent()
        let symlink = dir.appendingPathComponent("other")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: url.deletingLastPathComponent())
        let disguise = symlink.appendingPathComponent(url.lastPathComponent)
        let report = ProjectSourceObservation.review(observer(disguise), asOf: cutoff)
        XCTAssertEqual(report.state, .unavailable)
        XCTAssertEqual(report.recovery, .unavailable)
    }
}
