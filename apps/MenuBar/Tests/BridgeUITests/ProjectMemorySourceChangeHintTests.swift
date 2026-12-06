import Foundation
import XCTest
@testable import ClaudeCodexBridgeMenuBar

final class ProjectMemorySourceChangeHintTests: XCTestCase {
    func testFileChangesAndBoundedNestedExpiry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("source-hint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.json")
        let missing = ProjectMemorySourceChangeHint.fingerprint(paths: [source.path])
        try Data("first".utf8).write(to: source)
        let first = ProjectMemorySourceChangeHint.fingerprint(paths: [source.path])
        XCTAssertTrue(ProjectMemorySourceChangeHint.shouldRefresh(previous: missing, current: first, elapsed: 0))
        XCTAssertFalse(ProjectMemorySourceChangeHint.shouldRefresh(previous: first, current: first, elapsed: 299))
        XCTAssertTrue(ProjectMemorySourceChangeHint.shouldRefresh(previous: first, current: first, elapsed: 300), "Unobservable nested inputs must expire")
        try Data("different length".utf8).write(to: source)
        let changed = ProjectMemorySourceChangeHint.fingerprint(paths: [source.path])
        XCTAssertTrue(ProjectMemorySourceChangeHint.shouldRefresh(previous: first, current: changed, elapsed: 0))
        try FileManager.default.removeItem(at: source)
        XCTAssertTrue(ProjectMemorySourceChangeHint.shouldRefresh(previous: changed, current: ProjectMemorySourceChangeHint.fingerprint(paths: [source.path]), elapsed: 0))
    }
}
