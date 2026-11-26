import XCTest
@testable import BridgeCore

final class GeminiKeyTests: XCTestCase {
    private let google = MetaConfiguration.geminiEndpoint
    private let variable = "CCB_TEST_UNSET_META_KEY"

    override func setUp() { unsetenv("GEMINI_API_KEY"); unsetenv(variable) }
    override func tearDown() { unsetenv("GEMINI_API_KEY"); unsetenv(variable) }

    func testGoogleTheOfficialVariableIsAcceptedForGoogleEndpointsOnly() {
        setenv("GEMINI_API_KEY", "official-key", 1)
        XCTAssertEqual(CoordinatorSecretStore.resolve(environmentVariable: variable, endpoint: google), "official-key")
        XCTAssertNil(CoordinatorSecretStore.resolve(environmentVariable: variable, endpoint: "https://api.example.com/v1/chat/completions"),
                     "A Gemini key must never be offered to another provider")
        XCTAssertNil(CoordinatorSecretStore.resolve(environmentVariable: variable, endpoint: "http://127.0.0.1:11434"))
        XCTAssertNil(CoordinatorSecretStore.resolve(environmentVariable: variable, endpoint: "https://generativelanguage.googleapis.com.evil.example/v1"),
                     "Only the exact host counts")
    }

    func testTheConfiguredVariableStillWinsOverTheOfficialOne() {
        setenv("GEMINI_API_KEY", "official-key", 1)
        setenv(variable, "configured-key", 1)
        XCTAssertEqual(CoordinatorSecretStore.resolve(environmentVariable: variable, endpoint: google), "configured-key")
    }

    func testWithNeitherSetThereIsNoKey() {
        XCTAssertNil(CoordinatorSecretStore.resolve(environmentVariable: variable, endpoint: google))
    }
}
