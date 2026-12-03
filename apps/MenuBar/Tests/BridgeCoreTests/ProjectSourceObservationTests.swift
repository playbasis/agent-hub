import Foundation
import XCTest
@testable import BridgeCore

final class ProjectSourceObservationTests: XCTestCase {
    func testSelectedFieldsKeepTheSourceDateAndDoNotIncludeOtherContents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("receipt.json")
        try Data(#"{"observed":"2026-11-24T00:04:29+07:00","count":5,"ack":null,"private":"do not export"}"#.utf8).write(to: file)
        let result = try ProjectSourceObservation.read(path: file.path, dateField: "observed", fields: ["count", "ack"])
        XCTAssertEqual(result.values, ["count": "5", "ack": "unknown"])
        XCTAssertEqual(result.observed, .timestamp(try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-23T17:04:29Z"))))
        XCTAssertEqual(result.sourceDigest.count, 64)
        XCTAssertNil(result.values["private"])
        XCTAssertThrowsError(try ProjectSourceObservation.read(path: file.path, dateField: "missing", fields: ["count"]))
        XCTAssertThrowsError(try ProjectSourceObservation.read(path: file.path, dateField: "observed", fields: ["missing"]))
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try ProjectSourceObservation.read(path: link.path, dateField: "observed", fields: ["count"]))
    }

    func testComparisonNeverAppliesChangedFieldsAndUnavailableIsNotAConflict() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("receipt.json")
        try Data(#"{"observed":"2026-11-24T00:04:29+07:00","ack":false,"revision":"abc"}"#.utf8).write(to: file)
        let observer = ProjectProfile.SourceObserver(name: "Feed", path: file.path, dateField: "observed", fields: [
            .init(key: "ack", label: "Acknowledged", expected: "false"),
            .init(key: "revision", label: "Revision", expected: "abc")
        ])
        let matched = ProjectSourceObservation.review(observer)
        XCTAssertEqual(matched.state, .unchanged)
        XCTAssertNotNil(matched.observed)
        try Data(#"{"observed":"2026-11-25T00:04:29+07:00","ack":true,"revision":"abc"}"#.utf8).write(to: file)
        let changed = ProjectSourceObservation.review(observer)
        XCTAssertEqual(changed.state, .changed)
        XCTAssertEqual(changed.differences.first?.expected, "false")
        XCTAssertEqual(changed.differences.first?.observed, "true")
        XCTAssertNotEqual(matched.digest, changed.digest)
        XCTAssertEqual(observer.fields[0].expected, "false", "Refresh cannot rewrite the curated reference")
        try Data(#"{"observed":"2026-11-25T00:04:29+07:00","revision":"abc"}"#.utf8).write(to: file)
        let missing = ProjectSourceObservation.review(observer)
        XCTAssertEqual(missing.state, .unavailable)
        XCTAssertNil(missing.observed)
        XCTAssertTrue(missing.differences.isEmpty)
    }

    func testDateOnlyIsCalendarDayNotAnInventedInstantAndInvalidDatesAreRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("receipt.json")
        try Data(#"{"observed":"2026-11-26","status":"passed"}"#.utf8).write(to: file)
        let day = try ProjectSourceObservation.read(path: file.path, dateField: "observed", fields: ["status"])
        XCTAssertEqual(day.observed, .day(year: 2026, month: 11, day: 26))

        for value in ["2026-02-29", "2026-13-01", "0000-01-01", "2026-11-26T12:30:00"] {
            let data = try JSONSerialization.data(withJSONObject: ["observed": value, "status": "passed"])
            try data.write(to: file)
            XCTAssertThrowsError(try ProjectSourceObservation.read(path: file.path, dateField: "observed", fields: ["status"]), value)
        }
        try Data(#"{"observed":"2024-02-29","status":"passed"}"#.utf8).write(to: file)
        XCTAssertEqual(try ProjectSourceObservation.read(path: file.path, dateField: "observed", fields: ["status"]).observed,
                       .day(year: 2024, month: 2, day: 29))
    }
}
