import Darwin
import Foundation
import XCTest
@testable import BridgeCore

final class ProjectMemoryDocumentInspectionTests: XCTestCase {
    private typealias D = ProjectMemoryDocumentInspection
    private func document(_ text: String, filename: String = "review.md") throws -> (URL, String) {
        let raw = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(raw) }
        let dir = URL(fileURLWithPath: String(cString: raw), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(filename), data = Data(text.utf8)
        try data.write(to: url)
        return (url, TraceCrypto.digest(data))
    }
    private func profile() -> ProjectProfile {
        var profile = ProjectProfile(schema: ProjectProfile.schemaName, project: "/synthetic", name: "Synthetic", production: [])
        profile.memoryProjectID = "synthetic"
        profile.memoryDecisions = [
            .init(kind: "searchDemo", title: "Search demo", outcome: "Unconfirmed", owner: "Operator",
                  environment: "local", observedAt: "2026-11-28", nextProof: "Check", decisionKey: "demo"),
            .init(kind: "searchPromotion", title: "Search promotion", outcome: "Unconfirmed", owner: "Operator",
                  environment: "production", observedAt: "2026-11-28", nextProof: "Check", decisionKey: "promotion")
        ]
        return profile
    }
    private func source(_ url: URL, _ digest: String, lines: ClosedRange<Int>, id: String = "notes",
                        decision: String = "demo", role: D.ReportedSpeaker? = nil) -> D.Approval {
        .init(id: id, decisionKey: decision, path: url.path, sha256: digest, firstLine: lines.lowerBound, lastLine: lines.upperBound,
              reportedSpeaker: role)
    }

    func testExistingReferenceAuthorizesExactlyOneLineOnly() throws {
        let (url, hash) = try document("# Review notes\nProposed: local demo filter\nApproved: unrelated third line")
        var p = profile()
        p.memoryDecisions?[0].source = .init(path: url.path, line: 2)
        p.memoryDecisions?[0].sourceDigest = hash
        p.memoryDecisions?[0].freshnessBinding = .init(projectID: "synthetic", decisionKey: "demo")
        let approval = try XCTUnwrap(D.approvals(for: "demo", profile: p).first)
        let reading = D.inspect(profile: p, decisionKey: "demo", approvalID: approval.id)
        XCTAssertEqual(reading.state, .allRead)
        XCTAssertEqual(reading.firstInspectedLine, 2)
        XCTAssertEqual(reading.lastInspectedLine, 2)
        XCTAssertEqual(reading.mentions.map(\.hint), [.proposal])
        XCTAssertEqual(reading.mentions.map(\.line), [2])
        XCTAssertNil(reading.mentions.first?.reportedSpeaker)
        let export = String(decoding: try JSONEncoder().encode(reading), as: UTF8.self)
        XCTAssertFalse(export.contains("unrelated third line"))
        XCTAssertFalse(export.contains("local demo filter"))
        XCTAssertFalse(export.contains(url.path))
        XCTAssertEqual(D.inspect(profile: p, decisionKey: "promotion", approvalID: approval.id).state, .unauthorized)
    }

    func testMarkdownSkipsFrontMatterFencesSecretsAndComments() throws {
        let lines = [
            "---", "Approved: yaml secret", "---",
            "> Operator said approved.", "Approved (lazy continuation).", "",
            "~~~sh", "Approved: shell body", "~~~",
            "    Approved: indented code",
            "Observed password=synthetic-secret", "Approved: -----BEGIN \("PRIVATE KEY")-----", "Approved: enclosed key", "-----END PRIVATE KEY-----",
            "Observed <!-- first --> <!-- second", "Approved: comment body", "-->",
            "Observed café successfully.", "Decided to check local acceptance."
        ]
        let text = "\u{feff}" + lines.joined(separator: "\r\n") // Includes BOM, CRLF and no trailing LF.
        let (url, hash) = try document(text)
        var p = profile()
        p.documentApprovals = [source(url, hash, lines: 1...19, role: .reviewer)]
        let reading = D.inspect(profile: p, decisionKey: "demo", approvalID: "notes")
        XCTAssertEqual(reading.state, .allRead)
        XCTAssertEqual(reading.mentions.map(\.line), [4, 5, 18, 19])
        XCTAssertEqual(reading.mentions.map(\.hint), [.quotation, .quotation, .observation, .decisionLanguage])
        XCTAssertTrue(reading.mentions.allSatisfy { $0.reportedSpeaker == .reviewer })
        XCTAssertEqual(reading.mentions.last?.byteOffset, Data(("\u{feff}" + lines.dropLast().joined(separator: "\r\n") + "\r\n").utf8).count)
        let encoded = String(decoding: try JSONEncoder().encode(reading), as: UTF8.self)
        XCTAssertFalse(encoded.contains("synthetic-secret"))
        XCTAssertFalse(encoded.contains("enclosed key"))
        XCTAssertFalse(encoded.contains("comment body"))
    }

    func testPagesAdvanceAcrossEmptyAndProtectedLinesWithoutDuplication() throws {
        var lines = Array(repeating: "plain line", count: 31)
        lines[0] = "```"
        lines[24] = "Approved inside the fence"
        lines[25] = "```"
        lines[26] = "Observed after the fence."
        lines[30] = "Approved late."
        let (url, hash) = try document(lines.joined(separator: "\n") + "\n")
        var p = profile()
        p.documentApprovals = [source(url, hash, lines: 1...31), source(url, hash, lines: 25...25, id: "only-25")]
        let first = D.inspect(profile: p, decisionKey: "demo", approvalID: "notes")
        XCTAssertEqual(first.state, .moreToRead)
        XCTAssertEqual(first.lastInspectedLine, 24)
        XCTAssertTrue(first.mentions.isEmpty)
        let cursor = try XCTUnwrap(first.cursor)
        let last = D.inspect(profile: p, decisionKey: "demo", approvalID: "notes", after: cursor)
        XCTAssertEqual(last.state, .allRead)
        XCTAssertEqual(last.firstInspectedLine, 25)
        XCTAssertEqual(last.mentions.map(\.line), [27, 31])
        XCTAssertNil(last.cursor)
        XCTAssertEqual(last, D.inspect(profile: p, decisionKey: "demo", approvalID: "notes", after: cursor))
        XCTAssertTrue(D.inspect(profile: p, decisionKey: "demo", approvalID: "only-25").mentions.isEmpty)
        XCTAssertEqual(D.inspect(profile: p, decisionKey: "demo", approvalID: "only-25", after: cursor).state, .unauthorized)
        // Change bytes in a line already processed, not the returned lines.
        lines[1] = "changed earlier line"
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        XCTAssertEqual(D.inspect(profile: p, decisionKey: "demo", approvalID: "notes", after: cursor).state, .unavailable)
        XCTAssertNil(D.revealPath(profile: p, decisionKey: "demo", approval: try XCTUnwrap(p.documentApprovals?.first)))
    }

    func testWrongBindingsMissingRangesAndSymlinksFailClosed() throws {
        let (url, hash) = try document("Observed one line.")
        var p = profile()
        p.documentApprovals = [source(url, hash, lines: 2...4)]
        XCTAssertEqual(D.inspect(profile: p, decisionKey: "demo", approvalID: "notes").state, .outsideDocument)
        let link = url.deletingLastPathComponent().appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        p.documentApprovals = [source(link, hash, lines: 1...1)]
        XCTAssertEqual(D.inspect(profile: p, decisionKey: "demo", approvalID: "notes").state, .unavailable)
        p.documentApprovals = [source(url, hash, lines: 1...1), source(url, String(repeating: "c", count: 64), lines: 1...1, id: "conflict")]
        XCTAssertThrowsError(try p.validate())
        XCTAssertEqual(D.inspect(profile: p, decisionKey: "demo", approvalID: "notes").state, .unauthorized)
        p.documentApprovals = []
        p.memoryDecisions?[0].source = .init(path: url.path, line: 1)
        p.memoryDecisions?[0].sourceDigest = hash
        p.memoryDecisions?[0].freshnessBinding = .init(projectID: "synthetic", decisionKey: "promotion")
        XCTAssertTrue(D.approvals(for: "demo", profile: p).isEmpty)
        XCTAssertEqual(D.inspect(profile: p, decisionKey: "demo", approvalID: "decision-reference:demo").state, .unauthorized)
    }

    func testInlineSyntaxAndNestedFencesDoNotCreateDecisionHints() throws {
        let lines = [
            "Status: `approved`", "See https://example.test/approved", "[ref]: https://example.test/approved",
            "[approved](https://example.test/work)", "<script>approved</script>", "<pre>",
            "Approved inside raw HTML", "</pre>", "- ```sh", "  approved inside nested fence", "  ```",
            "## Decision: check the local result.", "Observed one case using [this source](https://example.test/r1)."
        ]
        let (url, hash) = try document(lines.joined(separator: "\n"))
        var p = profile()
        p.documentApprovals = [source(url, hash, lines: 1...13)]
        let reading = D.inspect(profile: p, decisionKey: "demo", approvalID: "notes")
        XCTAssertEqual(reading.state, .allRead)
        XCTAssertEqual(reading.mentions.map(\.line), [12, 13])
        XCTAssertEqual(reading.mentions.map(\.hint), [.decisionLanguage, .observation])
    }

    func testOversizedEarlierTextDoesNotChangeTheApprovedRange() throws {
        let (url, hash) = try document(String(repeating: "x", count: 8_300) + "\nObserved the selected line.")
        var p = profile()
        p.documentApprovals = [source(url, hash, lines: 2...2)]
        let reading = D.inspect(profile: p, decisionKey: "demo", approvalID: "notes")
        XCTAssertEqual(reading.firstInspectedLine, 2)
        XCTAssertEqual(reading.mentions.map(\.line), [2])
    }
}
