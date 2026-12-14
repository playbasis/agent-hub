import Foundation
import XCTest
@testable import BridgeCore

final class AntigravityQuotaStoreTests: XCTestCase {
    private let observed = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(at: Date? = nil, period: String = "weekly", reset: String? = nil, percent: Int = 0) throws -> AntigravityQuotaObservation {
        try AntigravityQuotaObservation.manual(observedAt: at ?? observed, plan: "Example plan", modelGroup: "Example group",
            remainingPercent: percent, period: period, resetShown: reset, now: observed)
    }

    private func withStorage(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try body(folder)
    }

    func testStaleAndExpiredAreDistinctAndBasedOnCaptureNotReadTime() throws {
        let weekly = try reading()
        XCTAssertEqual(weekly.freshness(at: observed.addingTimeInterval(604_799)), .recorded)
        XCTAssertEqual(weekly.freshness(at: observed.addingTimeInterval(604_800)), .stale)
        let hourly = try reading(period: "5-hour", reset: "4h 15m")
        XCTAssertEqual(hourly.interpretedReset, observed.addingTimeInterval(15_300))
        XCTAssertEqual(hourly.freshness(at: observed.addingTimeInterval(15_299)), .recorded)
        XCTAssertEqual(hourly.freshness(at: observed.addingTimeInterval(15_300)), .expired)
        let absolute = observed.addingTimeInterval(3600)
        let resetAt = ISO8601.withoutFractional.string(from: absolute)
        XCTAssertEqual(try reading(reset: resetAt).freshness(at: absolute), .expired)
        for display in ["tomorrow", "2h 3h", "2h 4d", "1.5h", "-1h", "3 h", "1h ago"] {
            let uncertain = try reading(period: "5-hour", reset: display)
            XCTAssertNil(uncertain.interpretedReset)
            XCTAssertEqual(uncertain.freshness(at: observed.addingTimeInterval(18_000)), .stale)
        }
    }

    func testHistoryAppendKeepsLegacyAtItsOriginalTimeAndRetriesAreIdempotent() throws {
        try withStorage { root in
            let legacy = root.appendingPathComponent("antigravity-quota-observation.json")
            let previous = try reading(at: observed.addingTimeInterval(-36_000), percent: 75)
            let legacyBytes = try BridgeJSON.encoder.encode(previous)
            try legacyBytes.write(to: legacy)
            let store = AntigravityQuotaStore(applicationSupport: root)
            XCTAssertEqual(try store.history(now: observed), [previous])

            let current = try reading(reset: "1h", percent: 12)
            try store.save(current, now: observed)
            try store.save(current, now: observed)
            try store.save(previous, now: observed)
            XCTAssertEqual(try store.history(now: observed), [current, previous])
            XCTAssertEqual(try Data(contentsOf: legacy), legacyBytes, "Never rewrite the operator’s legacy reading")

            let folder = root.appendingPathComponent("AntigravityQuota")
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
            XCTAssertEqual(files.count, 2)
            let fm = FileManager.default
            XCTAssertEqual(try fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
            for file in files {
                XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
                XCTAssertNotNil(try AntigravityQuotaObservation.decode(Data(contentsOf: file), now: observed))
            }
        }
    }

    func testFutureOutOfRangeAndEmptyReadingsCannotBeSaved() throws {
        XCTAssertThrowsError(try reading(at: observed.addingTimeInterval(1)))
        XCTAssertThrowsError(try reading(percent: 101))
        XCTAssertThrowsError(try reading(period: "unknown"))
        XCTAssertThrowsError(try AntigravityQuotaObservation.manual(observedAt: observed, plan: "", modelGroup: "Group",
            remainingPercent: 1, period: "weekly", now: observed))
        try withStorage { root in
            let store = AntigravityQuotaStore(applicationSupport: root)
            XCTAssertThrowsError(try store.save(reading(), now: observed.addingTimeInterval(-1)))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        }
    }

    func testSymlinkFoldersAndTamperedRecordsAreRefused() throws {
        let value = try reading()
        try withStorage { root in
            let external = root.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("AntigravityQuota"), withDestinationURL: external)
            let store = AntigravityQuotaStore(applicationSupport: root)
            XCTAssertThrowsError(try store.save(value, now: observed))
            XCTAssertThrowsError(try store.history(now: observed))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: external.path), [])
        }
        try withStorage { root in
            let store = AntigravityQuotaStore(applicationSupport: root)
            try store.save(value, now: observed)
            let folder = root.appendingPathComponent("AntigravityQuota")
            let record = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" })
            try BridgeJSON.compactEncoder.encode(reading(percent: 2)).write(to: record)
            XCTAssertThrowsError(try store.history(now: observed))
        }
    }
}
