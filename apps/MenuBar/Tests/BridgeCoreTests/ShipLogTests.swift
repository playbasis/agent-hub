import Foundation
import WorkspaceContracts
import XCTest
@testable import BridgeCore

/// The ship's log is a public contract: schemas/ship-log-entry-v1.schema.json
/// is normative, docs/SHIP-LOG.md lists what the schema can't say, and this
/// reader and scripts/check-ship-log.py must agree on tests/fixtures/ship-log/v1.
final class ShipLogTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let fixtures = root.appendingPathComponent("tests/fixtures/ship-log/v1")
    private static let schemas = root.appendingPathComponent("schemas")
    private static let schemaFile = "ship-log-entry-v1.schema.json"

    private func expected() throws -> ContractJSONValue {
        try ContractJSONValue.parse(Data(contentsOf: Self.fixtures.appendingPathComponent("expected.json")))
    }

    private func files(_ relative: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: Self.fixtures.appendingPathComponent(relative), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func number(_ count: Int) -> ContractJSONValue { .number(String(count)) }
    private static func optional(_ text: String?) -> ContractJSONValue { text.map(ContractJSONValue.string) ?? .null }

    /// What each valid fixture is expected to read as, field by field.
    private func projection(_ parsed: ShipLogEntry.Parsed) -> ContractJSONValue {
        let entry = parsed.entry
        var fields: [String: ContractJSONValue] = [
            "id": .string(entry.id), "type": .string(entry.kind.rawValue), "agent": .string(entry.author.agent), "at": .string(entry.at),
            "summaryScalars": Self.number(entry.summary.unicodeScalars.count),
            "warnings": .array(parsed.warnings.map { .object(["code": .string($0.code), "detail": .string($0.detail)]) }),
        ]
        if let watch = entry.watch {
            fields["done"] = Self.number(watch.done.count); fields["verified"] = Self.number(watch.verified.count)
            fields["half_done"] = Self.number(watch.halfDone.count); fields["next"] = Self.number(watch.next.count)
            fields["unsure"] = Self.number(watch.unsure.count); fields["learned"] = Self.number(watch.learned.count)
            fields["state"] = watch.state.map { state in
                .object(["revision": Self.optional(state.revision), "branch": Self.optional(state.branch),
                         "uncommitted": state.uncommitted.map(Self.number) ?? .null])
            } ?? .null
        }
        if let decision = entry.decision {
            fields["status"] = .string(decision.status.rawValue); fields["decidedBy"] = Self.optional(decision.decidedBy?.rawValue)
            fields["choice"] = .string(decision.choice); fields["reversible"] = .bool(decision.reversible)
            fields["options"] = Self.number(decision.options.count)
            fields["resolves"] = Self.optional(decision.resolves); fields["supersedes"] = Self.optional(decision.supersedes)
        }
        return .object(fields)
    }

    func testValidAndToleratedFixturesReadAsExpected() throws {
        let expected = try expected()
        for group in ["valid", "tolerated"] {
            let urls = try files("entries/\(group)")
            XCTAssertEqual(Set(urls.map(\.lastPathComponent)), Set(expected[group]?.objectValue?.keys.map { $0 } ?? []), "\(group) fixtures and expected.json list the same files")
            for url in urls {
                let parsed = try ShipLogEntry.parse(Data(contentsOf: url), fileName: url.lastPathComponent)
                XCTAssertEqual(projection(parsed), expected[group]?[url.lastPathComponent], "\(group)/\(url.lastPathComponent)")
            }
        }
    }

    func testInvalidFixturesAreRefusedWithTheExpectedCode() throws {
        let codes = try XCTUnwrap(expected()["invalid"]?.objectValue)
        let folder = Self.fixtures.appendingPathComponent("entries/invalid")
        let cases = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
        XCTAssertEqual(cases, codes.keys.sorted(), "every invalid case has an expected code")
        for name in cases {
            let url = try XCTUnwrap(try files("entries/invalid/\(name)").first, name)
            let data = try Data(contentsOf: url)
            XCTAssertThrowsError(try ShipLogEntry.parse(data, fileName: url.lastPathComponent), name) { error in
                XCTAssertEqual((error as? ShipLogProblem)?.code, codes[name]?.stringValue, "\(name): \(error)")
            }
            XCTAssertThrowsError(try ShipLogEntry.parse(data, fileName: url.lastPathComponent, strict: true), "\(name), strict")
        }
    }

    /// The reader is stricter than the schema only where the schema can't say it.
    func testSchemaAndReaderAgree() throws {
        var check = JSONSchemaCheck(directory: Self.schemas)
        let codes = try XCTUnwrap(expected()["invalid"]?.objectValue)
        for url in try files("entries/valid") {
            XCTAssertEqual(try check.validate(Data(contentsOf: url), against: Self.schemaFile), [], url.lastPathComponent)
        }
        for url in try files("entries/tolerated") {
            let failures = try check.validate(Data(contentsOf: url), against: Self.schemaFile)
            XCTAssertFalse(failures.isEmpty, "The schema describes what writers produce, so \(url.lastPathComponent)'s extra properties fail it")
            XCTAssertThrowsError(try ShipLogEntry.parse(Data(contentsOf: url), strict: true), "A strict reader refuses the same file")
        }
        for (name, code) in codes {
            guard let url = try files("entries/invalid/\(name)").first, let document = try? ContractJSONValue.parse(Data(contentsOf: url)) else { continue }
            let failures = try check.validate(document, against: Self.schemaFile)
            switch code.stringValue {
            case "schema": XCTAssertFalse(failures.isEmpty, "\(name) breaks the schema")
            case "not-json": break // not a document the schema can be asked about
            case "time-invalid": break // format is an annotation to most validators
            default: XCTAssertEqual(failures, [], "\(name) only breaks a rule the schema can't express")
            }
        }
    }

    func testAnUnknownPropertyWarnsButKeepsTheEntryAndStrictRefusesIt() throws {
        let url = try XCTUnwrap(try files("entries/tolerated").first)
        let data = try Data(contentsOf: url)
        let parsed = try ShipLogEntry.parse(data, fileName: url.lastPathComponent)
        XCTAssertEqual(parsed.warnings.map(\.detail), ["$.author.tool_version", "$.confidence", "$.verified[0].exit_code"])
        XCTAssertThrowsError(try ShipLogEntry.parse(data, fileName: url.lastPathComponent, strict: true)) { XCTAssertEqual(($0 as? ShipLogProblem)?.code, "schema") }
    }

    func testOversizeFilesAreRefusedWithoutParsing() throws {
        let padding = String(repeating: "x", count: ShipLogEntry.maximumFileBytes)
        XCTAssertThrowsError(try ShipLogEntry.parse(Data("{\"x-padding\": \"\(padding)\"}".utf8))) { XCTAssertEqual(($0 as? ShipLogProblem)?.code, "too-large") }
    }

    func testDeeplyNestedExtensionsAreNotJSONForEveryReader() throws {
        let deep = String(repeating: "[", count: 70) + String(repeating: "]", count: 70)
        let text = try String(contentsOf: Self.fixtures.appendingPathComponent("entries/valid/20261203T100000Z-codex.json"))
            .replacingOccurrences(of: "\"summary\"", with: "\"x-deep\": \(deep),\n  \"summary\"")
        XCTAssertThrowsError(try ShipLogEntry.parse(Data(text.utf8))) { XCTAssertEqual(($0 as? ShipLogProblem)?.code, "not-json") }
    }

    // MARK: Reading a project

    private func crew() -> [ShipLogWorktree] {
        ["main", "feature-a", "feature-b", "feature-c"].map { ShipLogWorktree(label: $0, path: Self.fixtures.appendingPathComponent("trees/crew/\($0)").path) }
    }

    func testReadingAProjectJoinsWorktreesAsExpected() throws {
        let tree = try XCTUnwrap(expected()["trees"]?["crew"])
        let report = try ContractJSONValue.parse(JSONEncoder().encode(ShipLogReader.read(crew()).report))
        XCTAssertEqual(report, tree)
    }

    func testReadingNeverWritesToTheWorktrees() throws {
        func snapshot() throws -> [String: Date] {
            var result: [String: Date] = [:]
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: Self.fixtures.appendingPathComponent("trees/crew"), includingPropertiesForKeys: [.contentModificationDateKey]))
            for case let url as URL in enumerator { result[url.path] = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            return result
        }
        let before = try snapshot()
        _ = ShipLogReader.read(crew())
        XCTAssertEqual(try snapshot(), before)
    }

    func testTheTextSaysWhoIsWaitingOnWhomAndWhatCouldNotBeRead() throws {
        let text = ShipLogReader.read(crew()).text
        XCTAssertTrue(text.contains("Ship's log: 11 entries from 4 worktrees"), text)
        XCTAssertTrue(text.contains("claude-code · 2026-12-04 09:00 UTC · feature-b"), text)
        XCTAssertTrue(text.contains("Waiting on you (1)"), text)
        XCTAssertTrue(text.contains("Ship the reader behind a flag?"), text)
        XCTAssertTrue(text.contains("Needs a look: an agent decided alone and it can't be undone"), text)
        XCTAssertTrue(text.contains("broken.json in feature-b"), text)
        XCTAssertTrue(text.contains("[conflict]"), text)
        XCTAssertFalse(text.contains("Waiting on you (2)"), "A proposal the captain ruled on is closed")
    }

    func testAnEmptyReadingPointsToSetup() {
        let text = ShipLogReader.read([ShipLogWorktree(label: "none", path: NSTemporaryDirectory() + "no-such-worktree-\(UUID().uuidString)")]).text
        XCTAssertTrue(text.contains("Nothing has been logged yet"), text)
    }

    // MARK: Hostile folders

    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shiplog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".agent-hub/log"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testSymbolicLinksAreSkippedNotFollowed() throws {
        let worktree = try scratch(), log = worktree.appendingPathComponent(".agent-hub/log")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).json")
        try Data(contentsOf: Self.fixtures.appendingPathComponent("entries/valid/20261203T100000Z-codex.json")).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: log.appendingPathComponent("20261203T100000Z-codex.json"), withDestinationURL: outside)
        var reading = ShipLogReader.read([ShipLogWorktree(label: "w", path: worktree.path)])
        XCTAssertTrue(reading.entries.isEmpty)
        XCTAssertEqual(reading.findings.map(\.code), ["skipped-symlink"])

        try FileManager.default.removeItem(at: log)
        try FileManager.default.createSymbolicLink(at: log, withDestinationURL: outside.deletingLastPathComponent())
        reading = ShipLogReader.read([ShipLogWorktree(label: "w", path: worktree.path)])
        XCTAssertTrue(reading.entries.isEmpty)
        XCTAssertEqual(reading.findings.map(\.file), [".agent-hub/log"], "A linked log folder isn't read either")
    }

    func testAnOversizeFileIsReportedNotRead() throws {
        let worktree = try scratch()
        try Data(count: ShipLogEntry.maximumFileBytes + 1).write(to: worktree.appendingPathComponent(".agent-hub/log/20261203T100000Z-codex.json"))
        let reading = ShipLogReader.read([ShipLogWorktree(label: "w", path: worktree.path)])
        XCTAssertEqual(reading.findings.map(\.code), ["too-large"])
    }

    func testOnlyTheNewestFilesAreReadPastTheCap() throws {
        let worktree = try scratch()
        let source = try Data(contentsOf: Self.fixtures.appendingPathComponent("entries/valid/20261203T100000Z-codex.json"))
        let text = String(decoding: source, as: UTF8.self)
        for hour in ["08", "09", "10"] {
            let id = "20261203T\(hour)0000Z-codex"
            let entry = text.replacingOccurrences(of: "20261203T100000Z-codex", with: id).replacingOccurrences(of: "2026-12-03T10:00:00Z", with: "2026-12-03T\(hour):00:00Z")
            try Data(entry.utf8).write(to: worktree.appendingPathComponent(".agent-hub/log/\(id).json"))
        }
        let reading = ShipLogReader.read([ShipLogWorktree(label: "w", path: worktree.path)], maximumFiles: 2)
        XCTAssertEqual(reading.entries.map(\.entry.id), ["20261203T090000Z-codex", "20261203T100000Z-codex"])
        XCTAssertEqual(reading.findings, [ShipLogFinding(code: "too-many-files", worktree: "w", detail: "1")])
    }

    // MARK: What agents are taught

    func testTheDocsCarryTheSnippetAndReadmeVerbatimAndTheExamplesAreRealEntries() throws {
        let docs = try String(contentsOf: Self.root.appendingPathComponent("docs/SHIP-LOG.md"))
        XCTAssertTrue(docs.contains(ShipLogGuide.instructionSnippet), "docs/SHIP-LOG.md must carry the instruction snippet verbatim")
        XCTAssertTrue(docs.contains(ShipLogGuide.directoryReadme), "docs/SHIP-LOG.md must carry the directory README verbatim")
        let blocks = ShipLogGuide.directoryReadme.components(separatedBy: "```json\n").dropFirst().map { String($0.prefix(upTo: $0.range(of: "\n```")!.lowerBound)) }
        XCTAssertEqual(blocks.count, 2, "one example of each kind")
        for block in blocks {
            let entry = try ShipLogEntry.parse(Data(block.utf8), strict: true).entry
            XCTAssertNoThrow(try ShipLogEntry.parse(Data(block.utf8), fileName: entry.id + ".json", strict: true))
        }
        XCTAssertEqual(try blocks.map { try ShipLogEntry.parse(Data($0.utf8)).entry.kind }, [.endOfWatch, .decision])
        XCTAssertFalse(ShipLogGuide.instructionSnippet.contains("/Users/"), "The snippet names no machine or project")
    }

    // MARK: The command

    private func body(_ text: String, in folder: URL) throws -> String {
        let file = folder.appendingPathComponent("body-\(UUID().uuidString).json")
        try Data(text.utf8).write(to: file)
        return file.path
    }

    func testInitWritesTheReadmeOnceAndNeverThroughALink() throws {
        let worktree = try scratch()
        try FileManager.default.removeItem(at: worktree.appendingPathComponent(".agent-hub"))
        try ShipLogCommand.run(["init", "--worktree", worktree.path])
        let readme = worktree.appendingPathComponent(".agent-hub/log/README.md")
        XCTAssertEqual(try String(contentsOf: readme), ShipLogGuide.directoryReadme + "\n")
        try Data("mine".utf8).write(to: readme)
        try ShipLogCommand.run(["init", "--worktree", worktree.path])
        XCTAssertEqual(try String(contentsOf: readme), "mine", "An existing README is left alone")

        let linked = try scratch()
        try FileManager.default.removeItem(at: linked.appendingPathComponent(".agent-hub"))
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent(".agent-hub"), withDestinationURL: worktree)
        XCTAssertThrowsError(try ShipLogCommand.run(["init", "--worktree", linked.path]), "Nothing is written through a link")
    }

    func testAddFillsInIdentityValidatesAndNeverOverwrites() throws {
        let worktree = try scratch(), log = worktree.appendingPathComponent(".agent-hub/log")
        // A fixed time makes the collision deterministic; without one, `add` stamps the current second.
        let entry = try body(#"{"at":"2026-12-08T14:30:05Z","summary":"Wired the command.","done":[],"verified":[],"half_done":[],"next":["Run make check"],"unsure":[]}"#, in: worktree)
        let args = ["add", "--agent", "codex", "--type", "end-of-watch", "--worktree", worktree.path, "--file", entry]
        try ShipLogCommand.run(args)
        try ShipLogCommand.run(args)
        let names = try FileManager.default.contentsOfDirectory(atPath: log.path).sorted()
        XCTAssertEqual(names, ["20261208T143005Z-codex-2.json", "20261208T143005Z-codex.json"], "A second entry in the same second takes -2")
        for name in names {
            let parsed = try ShipLogEntry.parse(Data(contentsOf: log.appendingPathComponent(name)), fileName: name, strict: true).entry
            XCTAssertEqual(parsed.author.agent, "codex")
            XCTAssertEqual(parsed.kind, .endOfWatch)
        }

        // An explicit id is never replaced, and a body that breaks the format writes nothing.
        let fixed = try body(#"{"id":"20261208T150000Z-codex","at":"2026-12-08T15:00:00Z","summary":"Fixed id.","done":[],"verified":[],"half_done":[],"next":[],"unsure":[]}"#, in: worktree)
        let fixedArgs = ["add", "--agent", "codex", "--type", "end-of-watch", "--worktree", worktree.path, "--file", fixed]
        try ShipLogCommand.run(fixedArgs)
        XCTAssertThrowsError(try ShipLogCommand.run(fixedArgs), "entries are never overwritten")
        let broken = try body(#"{"summary":"No status.","choice":"A"}"#, in: worktree)
        XCTAssertThrowsError(try ShipLogCommand.run(["add", "--agent", "codex", "--type", "decision", "--worktree", worktree.path, "--file", broken]))
        XCTAssertThrowsError(try ShipLogCommand.run(["add", "--agent", "claude-code", "--type", "end-of-watch", "--worktree", worktree.path,
                                                     "--file", try body(#"{"summary":"x","author":{"agent":"codex"}}"#, in: worktree)]), "--agent must agree with the author")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: log.path).count, 3)
    }

    func testCheckAcceptsEveryValidFixtureAndRefusesTheInvalidOnes() throws {
        XCTAssertNoThrow(try ShipLogCommand.run(["check", Self.fixtures.appendingPathComponent("entries/valid").path]))
        XCTAssertThrowsError(try ShipLogCommand.run(["check", Self.fixtures.appendingPathComponent("entries/tolerated").path]), "check is strict")
        XCTAssertThrowsError(try ShipLogCommand.run(["check", Self.fixtures.appendingPathComponent("entries/invalid/choice-not-an-option").path]))
        XCTAssertThrowsError(try ShipLogCommand.run(["check", Self.fixtures.appendingPathComponent("no-such-file.json").path]))
        XCTAssertThrowsError(try ShipLogCommand.run(["check"]))
    }
}
