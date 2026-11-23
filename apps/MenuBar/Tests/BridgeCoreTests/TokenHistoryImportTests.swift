import XCTest
@testable import BridgeCore

final class TokenHistoryImportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_014_400)

    private func data(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    private func valid(_ mutate: (inout [String: Any]) -> Void = { _ in }) -> Data {
        var root: [String: Any] = ["schema": TokenHistoryImport.schema, "source": "Billing export",
                                   "series": [["id": "azure-openai", "label": "Azure OpenAI", "days": ["2026-01-03": 120, "2026-01-04": 0]]]]
        mutate(&root)
        return data(root)
    }
    private func failure(_ bytes: Data) -> TokenHistoryImport.Failure? {
        do { _ = try TokenHistoryImport.validated(bytes, now: now); return nil } catch { return error as? TokenHistoryImport.Failure }
    }

    func testAValidFileIsAcceptedAndZeroDaysAreDropped() throws {
        let value = try TokenHistoryImport.validated(valid(), now: now)
        XCTAssertEqual(value.source, "Billing export")
        XCTAssertEqual(value.series.map(\.id), ["azure-openai"])
        XCTAssertEqual(value.series[0].days, ["2026-01-03": 120], "A zero day carries no information and is not stored")
        XCTAssertEqual(value.totalTokens, 120)
    }

    func testAnythingUnexpectedIsRefusedWithAReasonNeverRepaired() {
        XCTAssertEqual(failure(Data("not json".utf8)), .notJSON)
        XCTAssertEqual(failure(valid { $0["schema"] = "token-history-import/2" }), .wrongSchema)
        XCTAssertEqual(failure(valid { $0["series"] = [] as [Any] }), .noSeries)
        XCTAssertEqual(failure(valid { $0["series"] = [["id": "a", "label": "A", "days": ["2026-01-03": 0]]] }), .noSeries, "Nothing but zeros is nothing")
        XCTAssertEqual(failure(Data(count: TokenHistoryImport.maximumBytes + 1)), .tooLarge)
        func series(_ id: String, label: String = "Label", days: [String: Any] = ["2026-01-03": 1]) -> Data {
            valid { $0["series"] = [["id": id, "label": label, "days": days]] }
        }
        XCTAssertEqual(failure(series("Has Caps")), .badSeriesID("Has Caps"))
        XCTAssertEqual(failure(series("../etc")), .badSeriesID("../etc"))
        XCTAssertEqual(failure(series(String(repeating: "a", count: 33))), .badSeriesID(String(repeating: "a", count: 33)))
        XCTAssertEqual(failure(series("ok", label: "  \u{7} ")), .badLabel("ok"))
        XCTAssertEqual(failure(series("ok", days: ["2026-13-01": 1])), .badDate("2026-13-01"))
        XCTAssertEqual(failure(series("ok", days: ["2026-02-30": 1])), .badDate("2026-02-30"))
        XCTAssertEqual(failure(series("ok", days: ["26-01-03": 1])), .badDate("26-01-03"))
        XCTAssertEqual(failure(series("ok", days: ["2099-01-03": 1])), .badDate("2099-01-03"), "Far in the future is a typo")
        XCTAssertEqual(failure(series("ok", days: ["2026-01-03": -5])), .badTokens("2026-01-03"))
        XCTAssertEqual(failure(series("ok", days: ["2026-01-03": 1.5])), .badTokens("2026-01-03"))
        XCTAssertEqual(failure(series("ok", days: ["2026-01-03": "100"])), .badTokens("2026-01-03"))
        XCTAssertEqual(failure(series("ok", days: ["2026-01-03": true])), .badTokens("2026-01-03"), "A boolean is not a count")
        XCTAssertEqual(failure(series("ok", days: ["2026-01-03": TokenHistoryImport.maximumDailyTokens + 1])), .badTokens("2026-01-03"))
        let twice = valid { $0["series"] = [["id": "a", "label": "A", "days": ["2026-01-03": 1]], ["id": "a", "label": "B", "days": ["2026-01-04": 1]]] }
        XCTAssertEqual(failure(twice), .duplicateSeries("a"))
        let many = valid { $0["series"] = (0 ..< 9).map { ["id": "s\($0)", "label": "S", "days": ["2026-01-03": 1]] } }
        XCTAssertEqual(failure(many), .tooManySeries)
    }

    func testLabelsAreCleanedToPlainBoundedText() throws {
        let long = String(repeating: "x", count: 200)
        let value = try TokenHistoryImport.validated(valid {
            $0["source"] = "Line one\nLine two\u{0}\u{7}"
            $0["series"] = [["id": "a", "label": "  Azure\tOpenAI  ", "days": ["2026-01-03": 1]], ["id": "b", "label": long, "days": ["2026-01-04": 1]]]
        }, now: now)
        XCTAssertEqual(value.source, "Line oneLine two")
        XCTAssertEqual(value.series[0].label, "AzureOpenAI")
        XCTAssertEqual(value.series[1].label.count, 40)
    }

    func testTheStoreKeepsACopyAndRemovingItRestoresTheAppOnlyView() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("th-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("export.json")
        try valid().write(to: source)
        let stored = directory.appendingPathComponent("app").appendingPathComponent("token-history-import.json")
        let store = TokenHistoryImportStore(url: stored)
        XCTAssertNil(store.current())

        let imported = try store.importFile(at: source, now: now)
        XCTAssertEqual(imported.importedAt, now)
        XCTAssertEqual(store.current()?.totalTokens, 120)
        let attributes = try FileManager.default.attributesOfItem(atPath: stored.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        // Survives a restart, and the original can go away.
        try FileManager.default.removeItem(at: source)
        XCTAssertEqual(TokenHistoryImportStore(url: stored).current()?.series.first?.label, "Azure OpenAI")

        try store.remove()
        XCTAssertNil(store.current())
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.path))
    }

    func testARefusedFileChangesNothing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("th-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let good = directory.appendingPathComponent("good.json"), bad = directory.appendingPathComponent("bad.json")
        try valid().write(to: good); try Data("{}".utf8).write(to: bad)
        let store = TokenHistoryImportStore(url: directory.appendingPathComponent("kept.json"))
        let linked = directory.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: good)
        XCTAssertThrowsError(try store.importFile(at: linked, now: now))
        XCTAssertNil(TokenHistoryImportStore(url: linked).current())
        try store.importFile(at: good, now: now)
        XCTAssertThrowsError(try store.importFile(at: bad, now: now)) { XCTAssertEqual($0 as? TokenHistoryImport.Failure, .wrongSchema) }
        XCTAssertEqual(store.current()?.totalTokens, 120, "The earlier import is untouched by a refused one")
        XCTAssertThrowsError(try store.importFile(at: directory, now: now), "A folder is not an import")
        XCTAssertThrowsError(try TokenHistoryImportStore(url: directory).remove())
        XCTAssertTrue(FileManager.default.fileExists(atPath: good.path), "Removing an import must never recursively delete a directory")
    }
}

final class TokenHistoryImportExampleTests: XCTestCase {
    /// The example the documentation points to must stay a valid import.
    func testTheDocumentedExampleFileIsAccepted() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { url.deleteLastPathComponent() }
        let example = url.appendingPathComponent("tests/fixtures/token-history-import/example.json")
        let value = try TokenHistoryImport.validated(Data(contentsOf: example), now: Date(timeIntervalSince1970: 1_800_014_400))
        XCTAssertEqual(value.series.map(\.id), ["azure-openai", "claude"])
        XCTAssertEqual(value.totalTokens, 41_200_000 + 38_900_000 + 52_750_000 + 12_300_000 + 9_800_000)
    }
}
