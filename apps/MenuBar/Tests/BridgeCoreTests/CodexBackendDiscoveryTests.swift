import Foundation
import XCTest
@testable import BridgeCore

final class CodexBackendDiscoveryTests: XCTestCase {
    func testBackendFallbackDoesNotPublishCustomProviderNames() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let result = await CodexActivityCollector(configuration: AgentConfiguration()).collect(now: now, knownSessions: []) { method, params in
            let id = params?["threadId"] as? String ?? ""
            switch method {
            case "account/usage/read": return [:]
            case "thread/list":
                return ["data": [
                    ["id": "listed", "modelProvider": "azure"],
                    ["id": "custom", "modelProvider": "internal-provider-identifier"],
                    ["id": "conflict", "modelProvider": "azure"],
                ]]
            case "thread/read":
                var thread: [String: Any] = ["id": id, "createdAt": 100, "updatedAt": 200]
                if id == "conflict" { thread["modelProvider"] = "openai" }
                return ["thread": thread]
            case "thread/goal/get": return ["goal": NSNull()]
            case "thread/turns/list": return ["data": []]
            default: return ["data": []]
            }
        }
        XCTAssertEqual(result.sessions.first { $0.nativeID == "listed" }?.codexBackend, .azure)
        XCTAssertEqual(result.sessions.first { $0.nativeID == "custom" }?.codexBackend, .other)
        XCTAssertEqual(result.sessions.first { $0.nativeID == "conflict" }?.codexBackend, .other)
        let encoded = try JSONEncoder().encode(result.sessions)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("internal-provider-identifier"))
    }
}
