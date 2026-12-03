import XCTest
@testable import BridgeCore

final class OverviewSnapshotTests: XCTestCase {
    private func item(_ id: String, _ description: String, state: String = "present") -> OverviewSnapshot.Item {
        .init(id: id, category: "Fact", title: id, description: description,
              source: "/synthetic/evidence", observedAt: Date(timeIntervalSince1970: 100), sourceState: state)
    }
    private func snapshot(_ time: TimeInterval, _ items: [OverviewSnapshot.Item]) -> OverviewSnapshot {
        .init(cutoff: Date(timeIntervalSince1970: time), timeZone: "Asia/Bangkok", items: items)
    }
    func testComparisonPreservesAbsentAndChangedSourceStates() {
        let earlier = snapshot(200, [item("risk", "open"), item("release", "A")])
        let later = snapshot(300, [item("risk", "open", state: "missing"), item("new", "observed")])
        let changes = later.changes(from: earlier)
        XCTAssertEqual(changes.map(\.kind), [.changed, .added, .absent])
        XCTAssertEqual(changes.first?.previous?.sourceState, "present")
        XCTAssertEqual(changes.first?.item.sourceState, "missing")
        XCTAssertTrue(earlier.changes(from: later).isEmpty, "Never compare backward as a later observation")
    }
    func testProjectSnapshotsAreFrozenAndJournalScopesThem() throws {
        let journal = BriefJournal(url: nil)
        let original = snapshot(200, [item("risk", "open")])
        try journal.save(project: "/synthetic/a", name: "A", markdown: original.markdown, at: original.cutoff, overviewSnapshot: original)
        try journal.save(project: "/synthetic/b", name: "B", markdown: "other", at: Date(timeIntervalSince1970: 300))
        var current = original
        current.items[0].description = "changed later"
        let entries = journal.entries(project: "/synthetic/a", canonical: { $0 })
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].overviewSnapshot?.items[0].description, "open")
        XCTAssertEqual(entries[0].overviewSnapshot?.timeZone, "Asia/Bangkok")
        XCTAssertEqual(current.changes(from: original).first?.kind, .changed)
    }
    func testLegacyEntryWithoutSnapshotDecodes() throws {
        let text = #"{"id":"a","project":"/a","name":"A","savedAt":0,"headline":"x","markdown":"x"}"#
        let entry = try JSONDecoder().decode(BriefJournal.Entry.self, from: Data(text.utf8))
        XCTAssertNil(entry.overviewSnapshot)
    }
}
