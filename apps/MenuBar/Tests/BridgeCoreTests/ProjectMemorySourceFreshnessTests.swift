import XCTest
import CryptoKit
import Darwin
@testable import BridgeCore

final class ProjectMemorySourceFreshnessTests: XCTestCase {
    private typealias Freshness = ProjectMemorySourceFreshness
    private func directory() throws -> URL {
        let canonical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(canonical) }
        let result = URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: result) }
        return result
    }
    func testMatchChangedMissingUnreadableAndStableRecordedDate() throws {
        let dir = try directory(), file = dir.appendingPathComponent("source.json")
        let original = Data("synthetic source".utf8); try original.write(to: file)
        let digest = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        let source = Freshness.Source(decisionKey: "demo", label: "Decision reference", path: file.path, expectedDigest: digest, recordedAt: "2026-11-21")
        let first = Freshness.inspect(source, checkedAt: Date(timeIntervalSince1970: 100))
        let refresh = Freshness.inspect(source, checkedAt: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(first.state, .matchingBytes); XCTAssertEqual(refresh.state, .matchingBytes)
        XCTAssertEqual(first.recordedAt, refresh.recordedAt); XCTAssertNotEqual(first.checkedAt, refresh.checkedAt)
        XCTAssertEqual(try Data(contentsOf: file), original)
        try Data("changed source".utf8).write(to: file)
        XCTAssertEqual(Freshness.inspect(source).state, .changed)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(Freshness.inspect(source).state, .missing)
        let target = dir.appendingPathComponent("target.json"); try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertEqual(Freshness.inspect(source).state, .unreadable)
    }
    func testOversizedAndUnapprovedInputsAreUnreadable() throws {
        let dir = try directory(), file = dir.appendingPathComponent("source")
        try Data(repeating: 0, count: 4_194_305).write(to: file)
        let source = Freshness.Source(decisionKey: "demo", label: "Decision reference", path: file.path, expectedDigest: String(repeating: "a", count: 64))
        XCTAssertEqual(Freshness.inspect(source).state, .unreadable)
        let bad = Freshness.Source(decisionKey: "demo", label: "Decision reference", path: "relative", expectedDigest: String(repeating: "a", count: 64))
        XCTAssertEqual(Freshness.inspect(bad).state, .unreadable)
    }

    func testEachSourceRetainsItsOwnCheckStart() throws {
        let dir = try directory(), one = dir.appendingPathComponent("one"), two = dir.appendingPathComponent("two")
        let bytes = Data("synthetic".utf8); try bytes.write(to: one); try bytes.write(to: two)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let first = Freshness.inspect(.init(decisionKey: "demo", label: "one", path: one.path, expectedDigest: digest, recordedAt: "2020-01-01"), checkedAt: Date(timeIntervalSince1970: 100))
        let second = Freshness.inspect(.init(decisionKey: "demo", label: "two", path: two.path, expectedDigest: digest, recordedAt: "2020-01-02"), checkedAt: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(first.checkedAt, Date(timeIntervalSince1970: 100)); XCTAssertEqual(second.checkedAt, Date(timeIntervalSince1970: 200))
        XCTAssertEqual(first.recordedAt, "2020-01-01"); XCTAssertEqual(second.recordedAt, "2020-01-02")
    }
}
