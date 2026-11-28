import XCTest
@testable import BridgeCore

final class BriefJournalTests: XCTestCase {
    private func tempURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brief-journal-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("brief-journal.jsonl")
    }

    private let brief = """
    # Project brief: kart

    _Generated 2026-11-27T10:00:00Z from this Mac's saved agent records._

    ## What became true: since Nov 20: 1 newly verified, 1 standard changed
    - Collision test: passed after its limit changed from 8 to 16

    ## Next useful check
    - Run npm run test:physics
    """

    func testABriefIsKeptExactlyAsSavedAndReadsBackFromDisk() throws {
        let url = try tempURL()
        let journal = BriefJournal(url: url)
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        try journal.save(project: "/w/kart", name: "kart", markdown: brief, at: day)
        try journal.save(project: "/w/acme", name: "acme", markdown: "# Project brief: acme\n\n- Nothing moved", at: day.addingTimeInterval(60))

        let reread = BriefJournal(url: url)
        XCTAssertEqual(reread.entries().map(\.name), ["acme", "kart"], "Newest first")
        let kart = try XCTUnwrap(reread.entries(project: "/w/kart").first)
        XCTAssertEqual(kart.markdown, brief.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(kart.savedAt, day)
        XCTAssertEqual(kart.headline, "Since Nov 20: 1 newly verified, 1 standard changed")
        XCTAssertEqual(reread.entries(project: "/w/acme").first?.headline, "Nothing moved")
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600, "Owner-only, like the ledger")
    }

    func testABriefSavedBeforeARegroupingStaysWithItsProject() throws {
        let journal = BriefJournal(url: nil)
        try journal.save(project: "/w/app-worktree", name: "app", markdown: "# Project brief: app\n\n- saved before grouping")
        let grouped = journal.entries(project: "/w/app", canonical: { $0 == "/w/app-worktree" ? "/w/app" : $0 })
        XCTAssertEqual(grouped.map(\.headline), ["saved before grouping"])
        XCTAssertTrue(journal.entries(project: "/w/other", canonical: { $0 }).isEmpty)
    }

    func testAnEmptyBriefIsRefusedAndAnUnreadableFileStopsSaving() throws {
        let journal = BriefJournal(url: nil)
        XCTAssertThrowsError(try journal.save(project: "/p", name: "p", markdown: "  \n ")) { XCTAssertEqual($0 as? BriefJournal.Failure, .empty) }

        let url = try tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: BriefJournal.maximumBytes + 1).write(to: url)
        let oversized = BriefJournal(url: url)
        XCTAssertNotNil(oversized.readProblem)
        XCTAssertThrowsError(try oversized.save(project: "/p", name: "p", markdown: brief)) { XCTAssertEqual($0 as? BriefJournal.Failure, .unreadable) }
    }

    func testAVeryLongBriefIsCappedNotRejected() throws {
        let journal = BriefJournal(url: nil)
        let saved = try journal.save(project: "/p", name: "p", markdown: String(repeating: "x", count: BriefJournal.maximumBriefBytes * 2))
        XCTAssertLessThanOrEqual(saved.markdown.utf8.count, BriefJournal.maximumBriefBytes)
        XCTAssertTrue(saved.markdown.hasSuffix("_Cut to fit the journal; copy the brief from the page for the full text._"))
        let thai = try journal.save(project: "/p", name: "p", markdown: String(repeating: "ร่มโพธิ์", count: 20_000))
        XCTAssertLessThanOrEqual(thai.markdown.utf8.count, BriefJournal.maximumBriefBytes, "The cap is bytes, not characters")
    }

    func testAWriteCutShortDoesNotSwallowTheNextBrief() throws {
        let url = try tempURL()
        let journal = BriefJournal(url: url)
        try journal.save(project: "/p", name: "p", markdown: "# Project brief: p\n\n- first")
        // Simulate a write that stopped partway: a fragment with no line ending.
        let handle = try FileHandle(forWritingTo: url); try handle.seekToEnd(); try handle.write(contentsOf: Data("{\"id\":\"half".utf8)); try handle.close()
        try BriefJournal(url: url).save(project: "/p", name: "p", markdown: "# Project brief: p\n\n- second")
        XCTAssertEqual(BriefJournal(url: url).entries().map(\.headline), ["second", "first"])
    }
}
