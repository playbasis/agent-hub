@testable import BridgeCore
import Foundation
import XCTest

/// GPT-6.3, the installed Codex's own model list and its feature flags. Nothing here starts a Codex session
/// or reads this Mac's Codex data: the lists are fixtures and the executables are scripts written to a temp folder.
final class CodexInstallationTests: XCTestCase {
    // MARK: - GPT-6.3 and the generation rule

    func testGPT63AstraIsAPresetWithAnExactCreditRateAndAReadableName() throws {
        XCTAssertEqual(CodexModelPresets.astra63, "gpt-6.3-astra")
        XCTAssertEqual(CodexModelPresets.recommended.first, CodexModelPresets.astra63)
        XCTAssertEqual(Set(CodexModelPresets.recommended).count, CodexModelPresets.recommended.count)
        let rate = try XCTUnwrap(CodexCreditEstimates.catalog.rates.first { $0.model == CodexModelPresets.astra63 })
        XCTAssertEqual([rate.freshInput, rate.cachedInput, rate.output], ["200", "10", "1000"])
        XCTAssertNil(rate.promotionAtLeastThrough)
        XCTAssertEqual(ModelNaming.display("gpt-6.3-astra"), "GPT-6.3 Astra")
    }

    func testGenerationIsReadFromTheIDAndOnlyForGPTModels() {
        let cases: [(String, Double?)] = [
            ("gpt-6.3-astra", 6.3), ("gpt-6-luna", 6), ("gpt-6.1-terra", 6.1), ("GPT-6.2-SOL", 6.2), (" gpt-7-orion ", 7),
            ("gpt-5.6-sol", 5.6), ("gpt-4o", nil), ("gpt-oss-120b", nil), ("claude-opus-5-5", nil), ("gpt", nil), ("", nil),
            ("gpt-inf", nil), ("gpt-6e3", nil), ("gpt-6.-test", nil), ("gpt-6.3.1", nil),
        ]
        for (model, expected) in cases { XCTAssertEqual(CodexModelPresets.generation(of: model), expected, model) }
    }

    func testGPT6AndLaterNeedTheDesktopClientAndEarlierModelsDoNot() {
        for model in ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-astra", "gpt-6-luna", "gpt-7-orion", "gpt-6.4-astra"] {
            XCTAssertTrue(CodexModelPresets.needsDesktopClient(model), model)
        }
        for model in ["gpt-5.6-sol", "gpt-5.6-luna", "gpt-4o", "o3", "claude-opus-5-5", "custom-model", ""] {
            XCTAssertFalse(CodexModelPresets.needsDesktopClient(model), model)
        }
    }

    func testAGPT63TurnLaunchesWithTheDesktopClientUnlessAnExplicitPathIsSet() throws {
        let directory = try makeDirectory()
        let desktop = directory.appendingPathComponent("desktop-codex")
        let explicit = directory.appendingPathComponent("my-codex")
        try writeExecutable("#!/bin/sh\nexit 0\n", to: desktop)
        try writeExecutable("#!/bin/sh\nexit 0\n", to: explicit)

        XCTAssertEqual(try CodexRunner.launchExecutable(model: "gpt-6.3-astra", command: "codex", desktopCandidates: [desktop]), desktop.path)
        XCTAssertEqual(try CodexRunner.launchExecutable(model: "gpt-9-future", command: "codex", desktopCandidates: [desktop]), desktop.path,
                       "a model released after this build is routed by its generation, not by a list")
        XCTAssertEqual(try CodexRunner.launchExecutable(model: "gpt-5.6-sol", command: "codex", desktopCandidates: [desktop]), "codex")
        XCTAssertEqual(try CodexRunner.launchExecutable(model: "gpt-6.3-astra", command: explicit.path, desktopCandidates: [desktop]), explicit.path,
                       "an explicit executable always wins")
    }

    func testTheCreditRateSnapshotIsTheOneVerifiedOn13December() {
        let catalog = CodexCreditEstimates.catalog
        XCTAssertEqual(catalog.id, "openai-codex-credit-token-rates/2026-12-13")
        XCTAssertEqual(catalog.rateAsOf, "2026-12-13")
        let sol56 = catalog.rates.first { $0.model == "gpt-5.6-sol" }
        XCTAssertEqual([sol56?.freshInput, sol56?.cachedInput, sol56?.output], ["125", "12.5", "750"], "the launch promotion ended")
        XCTAssertNil(sol56?.promotionAtLeastThrough)
        XCTAssertEqual(Set(catalog.rates.map(\.model)).count, catalog.rates.count)
    }

    // MARK: - The installed Codex's model list

    private let cacheFixture = """
    {"fetched_at":"2026-12-13T00:00:00Z","models":[
      {"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list","context_window":500000,"priority":2,"base_instructions":"ignored"},
      {"slug":"gpt-6.3-astra","display_name":"GPT-6.3-Astra","visibility":"list","context_window":272000,"priority":1},
      {"slug":"gpt-reserve","display_name":"GPT-Reserve","visibility":"hide","context_window":272000,"priority":4},
      {"slug":"gpt-7-orion","visibility":"list"},
      {"display_name":"No slug","visibility":"list","priority":0},
      {"slug":"   ","priority":0}
    ]}
    """

    func testTheModelListKeepsCodexsOrderHiddenModelsAndMissingFields() throws {
        let models = CodexModelCatalog.parse(Data(cacheFixture.utf8))
        XCTAssertEqual(models.map(\.slug), ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-reserve", "gpt-7-orion"],
                       "entries without a slug are skipped and a model without a priority comes last")
        XCTAssertEqual(models.map(\.isListed), [true, true, false, true])
        XCTAssertEqual(models.first?.contextWindow, 272_000)
        XCTAssertEqual(models.last?.displayName, "GPT-7 Orion", "a missing display name falls back to the Hub's own")
        XCTAssertNil(models.last?.contextWindow)
        XCTAssertEqual(models.map(\.hasCreditRate), [true, true, false, false],
                       "a model with no exact rate is unpriced, never given a neighbour's")
        XCTAssertEqual(CodexModelCatalog.parse(Data("not json".utf8)), [])
        XCTAssertEqual(CodexModelCatalog.parse(Data("{\"models\":5}".utf8)), [])
    }

    func testSuggestionsListWhatCodexOffersFirstThenPresetsWithoutRepeatsOrHiddenModels() {
        let models = CodexModelCatalog.parse(Data(cacheFixture.utf8))
        let suggestions = CodexModelCatalog.suggestions(models: models, extra: ["custom-x", "gpt-6.2-sol"])
        XCTAssertEqual(Array(suggestions.prefix(3)), ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-7-orion"])
        XCTAssertFalse(suggestions.contains("gpt-reserve"))
        XCTAssertEqual(Set(suggestions).count, suggestions.count)
        XCTAssertTrue(suggestions.contains("custom-x"))
        for preset in CodexModelPresets.recommended { XCTAssertTrue(suggestions.contains(preset), preset) }
        XCTAssertEqual(CodexModelCatalog.suggestions(models: [], extra: []), CodexModelPresets.recommended,
                       "with no Codex list the picker still offers the Hub's presets")
    }

    func testTheModelListIsReadFromTheCacheInTheGivenHomeAndFollowsItsChanges() throws {
        let home = try makeDirectory()
        XCTAssertEqual(CodexModelCatalog.load(home: home), [], "no cache yet")
        let url = CodexModelCatalog.cacheURL(home: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(cacheFixture.utf8).write(to: url)
        XCTAssertEqual(CodexModelCatalog.load(home: home).first?.slug, "gpt-6.3-astra")
        try Data(#"{"models":[{"slug":"gpt-6.4-astra","visibility":"list","priority":1}]}"#.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        XCTAssertEqual(CodexModelCatalog.load(home: home).map(\.slug), ["gpt-6.4-astra"])
    }

    // MARK: - Feature flags

    func testCatalogDoesNotFollowLinksOrLoadOversizedFiles() throws {
        let home = try makeDirectory()
        let url = CodexModelCatalog.cacheURL(home: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let outside = home.appendingPathComponent("unapproved-list.json")
        try Data(cacheFixture.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        XCTAssertTrue(CodexModelCatalog.load(home: home).isEmpty)
        try FileManager.default.removeItem(at: url)
        var data = Data(cacheFixture.utf8)
        data.append(Data(repeating: 32, count: 4_194_304))
        try data.write(to: url)
        XCTAssertTrue(CodexModelCatalog.load(home: home).isEmpty)
    }

    private let featuresFixture = """
    apps                                 stable             true
    code_mode                            under development  false
    fast_mode                            stable             false
    goals                                stable             true
    brand_new_thing                      under development  true
    worktrees                            removed            true
    a line that is not a flag row
    """

    func testFeatureRowsAreReadWithTwoWordStagesAndOtherLinesIgnored() {
        let flags = CodexFeatureFlags.parse(featuresFixture)
        XCTAssertEqual(flags.map(\.name), ["apps", "code_mode", "fast_mode", "goals", "brand_new_thing", "worktrees"])
        XCTAssertEqual(flags.first { $0.name == "code_mode" }?.stage, "under development")
        XCTAssertEqual(flags.first { $0.name == "code_mode" }?.enabled, false)
        XCTAssertEqual(flags.first { $0.name == "worktrees" }?.enabled, true)
        XCTAssertEqual(CodexFeatureFlags.parse(""), [])
    }

    func testAFlagTheHubHasNotReviewedIsReportedAndAKnownOneIsNot() {
        let fresh = CodexFeatureFlags.unreviewed(in: CodexFeatureFlags.parse(featuresFixture))
        XCTAssertEqual(fresh.map(\.name), ["brand_new_thing"])
    }

    func testEveryWatchedFlagIsOneCodexReallyHadWhenItWasReviewed() {
        let reviewed = CodexFeatureFlags.watched.map(\.name)
        XCTAssertEqual(Set(reviewed).count, reviewed.count)
        let flags = reviewed.map { "\($0)  stable  true" }.joined(separator: "\n")
        XCTAssertEqual(CodexFeatureFlags.unreviewed(in: CodexFeatureFlags.parse(flags)), [],
                       "a watched name that is not in the reviewed list is a typo or a flag Codex removed")
        for item in CodexFeatureFlags.watched { XCTAssertFalse(item.note.isEmpty, item.name) }
    }

    // MARK: - The report

    func testTheReportNamesTheClientTheUnpricedModelsAndTheNewFlags() async throws {
        let directory = try makeDirectory()
        let codex = directory.appendingPathComponent("codex-fixture")
        try writeExecutable(
            """
            #!/bin/sh
            case "$1" in
              --version) echo "codex-cli 9.9.9" ;;
              features) cat <<'ROWS'
            fast_mode                            stable             true
            brand_new_thing                      under development  true
            ROWS
              ;;
            esac
            """, to: codex)
        let home = try makeDirectory()
        let url = CodexModelCatalog.cacheURL(home: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(cacheFixture.utf8).write(to: url)
        var configuration = AgentConfiguration()
        configuration.codexCommand = codex.path

        let installation = await CodexInstallation.inspect(configuration: configuration, home: home)
        XCTAssertNil(installation.problem)
        XCTAssertEqual(installation.version, "codex-cli 9.9.9")
        let text = installation.text()
        XCTAssertTrue(text.contains("Codex codex-cli 9.9.9 at \(codex.path)"), text)
        XCTAssertTrue(text.contains("gpt-6.3-astra  GPT-6.3-Astra  272,000 tokens  credit rate known"), text)
        XCTAssertTrue(text.contains("Listed models with no credit rate: gpt-7-orion."), text)
        XCTAssertTrue(text.contains("gpt-reserve") && text.contains("(hidden)"), text)
        XCTAssertTrue(text.contains("New since the Hub's review of \(CodexFeatureFlags.reviewedVersion)"), text)
        XCTAssertTrue(text.contains("brand_new_thing  under development  on"), text)
        XCTAssertTrue(text.contains("fast_mode  on "), text)
        XCTAssertTrue(text.contains("goals  n/a"), "a watched flag this Codex does not have is shown as not available")
    }

    func testAnExecutableThatCannotBeFoundIsReportedNotHidden() async {
        var configuration = AgentConfiguration()
        configuration.codexCommand = "/nonexistent/bridge-test/codex"
        let installation = await CodexInstallation.inspect(configuration: configuration, home: FileManager.default.temporaryDirectory)
        XCTAssertNotNil(installation.problem)
        XCTAssertTrue(installation.text().hasPrefix("Codex could not be inspected"))
    }

    // MARK: - Helpers

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-codex-installation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func writeExecutable(_ script: String, to url: URL) throws {
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
