import Foundation
import XCTest
@testable import BridgeCore

final class GeminiTeamSettingsTests: XCTestCase {
    private func isolated() throws -> (URL, GeminiTeamSettings) {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return (directory, GeminiTeamSettings(directory: directory))
    }

    func testExplicitModelAndDedicatedCredentialDoNotChangeCoordinator() throws {
        let (dir, service) = try isolated()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = dir.appendingPathComponent("coordinator-credentials.json")
        try CoordinatorSecretStore.save("test-unrelated", account: "XAI_API_KEY", to: other)
        XCTAssertFalse(service.hasSavedKey)
        XCTAssertNil(service.model)
        try service.selectModel("models/gemini-4-neon")
        try service.saveKey("test-gemini")
        XCTAssertEqual(service.model, "gemini-4-neon")
        XCTAssertTrue(service.hasSavedKey)
        XCTAssertNil(service.key(forTeamAccount: false, legacy: .init()), "An earlier room cannot take the new credential implicitly.")
        XCTAssertNotNil(service.key(forTeamAccount: true, legacy: .init()))
        try service.forgetKey()
        XCTAssertFalse(service.hasSavedKey)
        XCTAssertNil(service.key(forTeamAccount: true, legacy: .init()), "A removed key must not fall back to the global coordinator.")
        XCTAssertEqual(try CoordinatorSecretStore.load(account: "XAI_API_KEY", from: other), "test-unrelated")
        XCTAssertThrowsError(try service.selectModel("https://example.invalid"))
        XCTAssertEqual(service.model, "gemini-4-neon")
        try service.selectModel(nil)
        XCTAssertNil(service.model)
    }

    func testCatalogPaginatesKeepsPreviousOnFailureAndInvalidatesAfterKeyChange() async throws {
        let (dir, service) = try isolated()
        defer { try? FileManager.default.removeItem(at: dir) }
        try service.saveKey("test-first")
        var calls = 0
        let value = try await service.refreshCatalog { request in
            XCTAssertEqual(request.url?.host, GeminiInteractions.host)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-first")
            XCTAssertFalse(request.url?.absoluteString.contains("test-first") ?? true)
            calls += 1
            if calls == 1 {
                return Data(#"{"models":[{"name":"models/gemini-4-neon","supportedGenerationMethods":["generateContent"]}],"nextPageToken":"a+b/c"}"#.utf8)
            }
            XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems?.last?.value, "a+b/c")
            return Data(#"{"models":[{"name":"models/gemini-4-hydrogen"},{"name":"models/ignored/relative"}]}"#.utf8)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(value.models.map(\.id), ["gemini-4-hydrogen", "gemini-4-neon"])
        XCTAssertEqual(service.catalog?.models, value.models)
        XCTAssertFalse(String(decoding: try Data(contentsOf: dir.appendingPathComponent("gemini-models-cache.json")), as: UTF8.self).contains("test-first"))
        do { _ = try await service.refreshCatalog { _ in throw GeminiInteractions.httpError(503) }; XCTFail("Expected HTTP error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("HTTP 503")) }
        XCTAssertEqual(service.catalog?.models, value.models)
        try service.saveKey("test-second")
        XCTAssertNil(service.catalog, "A different key must not inherit a cached account-specific model list.")
    }

    func testChangingKeyDuringRefreshRejectsReturnedModels() async throws {
        let (dir, service) = try isolated()
        defer { try? FileManager.default.removeItem(at: dir) }
        try service.saveKey("fictional-one")
        do {
            _ = try await service.refreshCatalog { _ in
                try service.saveKey("fictional-two")
                return Data(#"{"models":[{"name":"models/fictional"}]}"#.utf8)
            }
            XCTFail("Response for a replaced key must not be published")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed")) }
        XCTAssertNil(service.catalog)
        XCTAssertNil(service.model)
    }

    func testCatalogRejectsLoopingPagesWithoutPublishing() async throws {
        let (dir, service) = try isolated()
        defer { try? FileManager.default.removeItem(at: dir) }
        try service.saveKey("test-key")
        do {
            _ = try await service.refreshCatalog { _ in Data(#"{"models":[],"nextPageToken":"loop"}"#.utf8) }
            XCTFail("Expected pagination rejection")
        } catch { XCTAssertTrue(error.localizedDescription.contains("pagination")) }
        XCTAssertNil(service.catalog)
    }
}
