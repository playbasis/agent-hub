import Foundation
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class ProjectDatedDocumentTests: XCTestCase {
    private typealias Replay = ProjectOverviewDatedReplay

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let actual = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(actual) }
        let root = URL(fileURLWithPath: String(cString: actual), isDirectory: true)
            .appendingPathComponent("dated-document-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func write(_ data: Data, _ name: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func pin(_ url: URL, _ bytes: Data) -> Replay.Pin {
        .init(path: url.path, sha256: TraceCrypto.digest(bytes))
    }

    private func checkpoint(sources: [Replay.Pin], profile: Replay.Pin? = nil,
                            activity: Replay.Pin? = nil, register: Replay.Pin? = nil) -> Replay.Checkpoint {
        let dummy = Replay.Pin(path: "/unused/fixture", sha256: String(repeating: "0", count: 64))
        return .init(cutoff: Date(timeIntervalSince1970: 0), manifest: .init(
            schema: "project-overview-dated-replay/1", cutoff: "1970-01-01T00:00:00Z",
            profile: profile ?? dummy, activity: activity ?? dummy, sources: sources, register: register))
    }

    func testReadsExactAdmittedBytesAndOriginalDigest() throws {
        try withDirectory { root in
            let text = "Original\ttext\r\nThai: สวัสดี\n"
            let bytes = Data(text.utf8)
            let url = try write(bytes, "evidence.txt", in: root)
            let document = try XCTUnwrap(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [pin(url, bytes)])))
            XCTAssertEqual(document.text, text)
            XCTAssertEqual(Data(document.text.utf8), bytes)
            XCTAssertEqual(document.digest, TraceCrypto.digest(bytes))
            XCTAssertEqual(document.name, "evidence.txt")
        }
    }

    @MainActor func testCitedLineUsesUTF16AndCRLF() throws {
        let text = "เริ่ม 🧭\r\nตรวจอีกครั้ง\nend"
        let range = try XCTUnwrap(DatedDocumentReader.selection(for: 2, in: text))
        XCTAssertEqual((text as NSString).substring(with: range), "ตรวจอีกครั้ง\n")
        XCTAssertNil(DatedDocumentReader.selection(for: 4, in: text))
        XCTAssertNil(DatedDocumentReader.selection(for: 0, in: text))
    }

    func testRefusesUnadmittedCopyWrongPinAndMissingFile() throws {
        try withDirectory { root in
            let bytes = Data("same bytes".utf8)
            let original = try write(bytes, "original.txt", in: root)
            let copy = try write(bytes, "copy.txt", in: root)
            let valid = checkpoint(sources: [pin(original, bytes)])
            XCTAssertNil(ProjectDatedDocument.read(path: copy.path, checkpoint: valid))
            XCTAssertNil(ProjectDatedDocument.read(path: root.appendingPathComponent("missing.txt").path, checkpoint: valid))
            let wrong = Replay.Pin(path: original.path, sha256: String(repeating: "a", count: 64))
            XCTAssertNil(ProjectDatedDocument.read(path: original.path, checkpoint: checkpoint(sources: [wrong])))
        }
    }

    func testRefusesReplacementAfterCheckpoint() throws {
        try withDirectory { root in
            let original = Data("first".utf8)
            let url = try write(original, "source.txt", in: root)
            let frozen = checkpoint(sources: [pin(url, original)])
            try Data("later".utf8).write(to: url, options: .atomic)
            XCTAssertNil(ProjectDatedDocument.read(path: url.path, checkpoint: frozen))
        }
    }

    func testRefusesSymlinksAndParentAliases() throws {
        try withDirectory { root in
            let bytes = Data("content".utf8)
            let original = try write(bytes, "source.txt", in: root)
            let link = root.appendingPathComponent("link.txt")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
            XCTAssertNil(ProjectDatedDocument.read(path: link.path, checkpoint: checkpoint(sources: [pin(link, bytes)])))
            let dir = root.appendingPathComponent("dir", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            let alias = dir.path + "/../source.txt"
            let aliasPin = Replay.Pin(path: alias, sha256: TraceCrypto.digest(bytes))
            XCTAssertNil(ProjectDatedDocument.read(path: alias, checkpoint: checkpoint(sources: [aliasPin])))
            let parentLink = root.appendingPathComponent("linked-dir")
            try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: root)
            let linkedPath = parentLink.appendingPathComponent("source.txt").path
            let linkedPin = Replay.Pin(path: linkedPath, sha256: TraceCrypto.digest(bytes))
            XCTAssertNil(ProjectDatedDocument.read(path: linkedPath, checkpoint: checkpoint(sources: [linkedPin])))
        }
    }

    func testRejectsBinaryControlCharactersAndOversizeButAcceptsLimit() throws {
        try withDirectory { root in
            for (name, bytes) in [("invalid-utf8", Data([0xff, 0xfe])),
                                  ("nul", Data([0x61, 0x00, 0x62])),
                                  ("escape", Data([0x1b, 0x5b, 0x6d])),
                                  ("oversize", Data(repeating: 0x61, count: 4 * 1024 * 1024 + 1))] {
                let url = try write(bytes, name, in: root)
                XCTAssertNil(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [pin(url, bytes)])), name)
            }
            let limit = Data(repeating: 0x61, count: 4 * 1024 * 1024)
            let url = try write(limit, "limit.txt", in: root)
            let document = try XCTUnwrap(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [pin(url, limit)])))
            XCTAssertEqual(document.digest, TraceCrypto.digest(limit))
            XCTAssertEqual(document.text.utf8.count, limit.count)
        }
    }

    func testRefusesDuplicatePinsAndNonSourcePins() throws {
        try withDirectory { root in
            let bytes = Data("content".utf8)
            let url = try write(bytes, "source.txt", in: root)
            let source = pin(url, bytes)
            XCTAssertNil(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [source, source])))
            XCTAssertNil(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [], profile: source)))
            XCTAssertNil(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [], activity: source)))
            XCTAssertNil(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [], register: source)))
            XCTAssertNil(ProjectDatedDocument.read(path: url.path, checkpoint: checkpoint(sources: [source], profile: source)))
        }
    }
}
