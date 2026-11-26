import Foundation
import XCTest
@testable import BridgeCore

final class GeminiInteractionsTests: XCTestCase {
    func testTheOldOpenAICompatibleEndpointMapsToInteractionsOnTheExactGoogleHostOnly() {
        XCTAssertEqual(GeminiInteractions.endpoint(forConfigured: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/interactions")
        XCTAssertEqual(GeminiInteractions.endpoint(forConfigured: MetaConfiguration.geminiEndpoint)?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/interactions")
        XCTAssertNil(GeminiInteractions.endpoint(forConfigured: "http://generativelanguage.googleapis.com/v1beta/interactions"))
        XCTAssertNil(GeminiInteractions.endpoint(forConfigured: "https://generativelanguage.googleapis.com.example.net/v1beta"))
        XCTAssertNil(GeminiInteractions.endpoint(forConfigured: "https://example.com/v1beta/interactions"))
    }

    func testOnlyTheExactGoogleHostIsTreatedAsGemini() {
        var meta = MetaConfiguration()
        meta.provider = .openAICompatible
        meta.endpoint = "https://evil.test/generativelanguage.googleapis.com/v1beta/interactions"
        XCTAssertEqual(meta.coordinatorIdentifier, "openai_compatible", "A URL that only contains Google's host name is not Gemini")
        meta.endpoint = "https://generativelanguage.googleapis.com.evil.test/v1beta"
        XCTAssertEqual(meta.coordinatorIdentifier, "openai_compatible")
        meta.endpoint = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        XCTAssertEqual(meta.coordinatorIdentifier, "gemini", "An older Gemini config keeps working")
        meta.endpoint = MetaConfiguration.geminiEndpoint
        XCTAssertEqual(meta.coordinatorIdentifier, "gemini")
    }

    func testTheRequestFollowsTheOfficialCLI() throws {
        let request = GeminiInteractions.Request(model: "models/gemini-3.6-flash", input: "hello", systemInstruction: "be brief", maxOutputTokens: 64, temperature: 0, json: true, schema: ["type": "object"])
        let url = try XCTUnwrap(GeminiInteractions.endpoint(forConfigured: MetaConfiguration.geminiEndpoint))
        let urlRequest = try GeminiInteractions.urlRequest(request, endpoint: url, key: "test-key", timeout: 10)
        XCTAssertEqual(urlRequest.httpMethod, "POST")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "x-goog-api-key"), "test-key")
        XCTAssertNil(urlRequest.value(forHTTPHeaderField: "Authorization"), "The key goes in x-goog-api-key, not a bearer header")
        XCTAssertFalse(urlRequest.url!.absoluteString.contains("test-key"), "The key never goes in the URL")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: urlRequest.httpBody!) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "gemini-3.6-flash")
        XCTAssertEqual(body["input"] as? String, "hello")
        XCTAssertEqual(body["system_instruction"] as? String, "be brief")
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual(body["store"] as? Bool, false, "No server-side copy of the interaction is kept")
        XCTAssertEqual((body["generation_config"] as? [String: Any])?["max_output_tokens"] as? Int, 64)
        let format = try XCTUnwrap(body["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "text")
        XCTAssertEqual(format["mime_type"] as? String, "application/json")
        XCTAssertNotNil(format["schema"])
        XCTAssertNil(body["messages"], "No OpenAI-compatible fields")
    }

    func testACompletedInteractionReadsTextFromModelOutputStepsAndUsage() throws {
        let json = """
        {"id":"int-1","model":"gemini-3.6-flash","status":"completed",
         "steps":[{"type":"thought","summary":[]},
                  {"type":"model_output","content":[{"type":"text","text":"{\\"a\\":"},{"type":"text","text":"1}"}]}],
         "usage":{"total_input_tokens":12,"total_output_tokens":5,"total_cached_tokens":2,"total_thought_tokens":3,"total_tokens":20}}
        """
        let reply = try GeminiInteractions.parse(data: Data(json.utf8), statusCode: 200)
        XCTAssertEqual(reply.text, "{\"a\":1}")
        XCTAssertEqual(reply.id, "int-1")
        XCTAssertEqual(reply.usage.input, 12)
        XCTAssertEqual(reply.usage.output, 5)
        XCTAssertEqual(reply.usage.cachedInput, 2)
        XCTAssertEqual(reply.usage.reasoning, 3)
        XCTAssertEqual(reply.usage.total, 20)
        XCTAssertEqual(reply.usage.provenance, .providerReported)
    }

    func testOutputTextIsPreferredAndMissingUsageStaysUnknown() throws {
        let reply = try GeminiInteractions.parse(data: Data(#"{"status":"completed","output_text":"ok"}"#.utf8), statusCode: 200)
        XCTAssertEqual(reply.text, "ok")
        XCTAssertNil(reply.usage.total)
        XCTAssertEqual(reply.usage.provenance, .unavailable)
    }

    func testTheCatalogLeadsWithTheCurrentFlashAndNamesReadNaturally() {
        XCTAssertEqual(MetaConfiguration.geminiModel, "gemini-3.8-flash")
        XCTAssertEqual(RoomSettings().geminiModel, MetaConfiguration.geminiModel, "One default, not two")
        XCTAssertEqual(GeminiModelCatalog.recommended.first, GeminiModelCatalog.defaultFlash)
        XCTAssertTrue(GeminiModelCatalog.recommended.contains("gemini-4-hydrogen"))
        XCTAssertEqual(Set(GeminiModelCatalog.recommended).count, GeminiModelCatalog.recommended.count)
        XCTAssertEqual(ModelNaming.display("gemini-4-hydrogen"), "Gemini 4 Hydrogen")
        XCTAssertEqual(ModelNaming.display("gemini-3.8-flash"), "Gemini 3.8 Flash")
    }

    func testIncompleteEmptyAndErrorResponsesThrowWithTheProviderReason() {
        XCTAssertThrowsError(try GeminiInteractions.parse(data: Data(#"{"status":"budget_exceeded","steps":[]}"#.utf8), statusCode: 200)) { error in
            XCTAssertTrue(error.localizedDescription.contains("budget_exceeded"))
        }
        XCTAssertThrowsError(try GeminiInteractions.parse(data: Data(#"{"status":"completed","steps":[],"errors":[{"message":"blocked"}]}"#.utf8), statusCode: 200)) { error in
            XCTAssertTrue(error.localizedDescription.contains("blocked"))
        }
        XCTAssertThrowsError(try GeminiInteractions.parse(data: Data(#"{"error":{"code":400,"status":"INVALID_ARGUMENT","message":"API key not valid"}}"#.utf8), statusCode: 400)) { error in
            XCTAssertTrue(error.localizedDescription.contains("HTTP 400"))
            XCTAssertTrue(error.localizedDescription.contains("INVALID_ARGUMENT"))
        }
        // The shape the Interactions API really returned on 2026-11-26.
        XCTAssertThrowsError(try GeminiInteractions.parse(data: Data(#"{"error":{"message":"gemini-3.8-flash is currently experiencing high demand","code":"service_unavailable"}}"#.utf8), statusCode: 503)) { error in
            XCTAssertTrue(error.localizedDescription.contains("(HTTP 503): service_unavailable: gemini-3.8-flash is currently experiencing high demand"))
        }
    }

    /// Spends two tiny requests on the operator's own configured Gemini key. Runs only
    /// when BRIDGE_LIVE_GEMINI=1; the key is resolved the way the app resolves it and is
    /// never printed.
    func testLiveInteractionsWhenExplicitlyEnabled() async throws {
        guard ProcessInfo.processInfo.environment["BRIDGE_LIVE_GEMINI"] == "1" else { throw XCTSkip("Set BRIDGE_LIVE_GEMINI=1 to call Gemini") }
        var configuration = try ConfigurationStore.load()
        if let model = ProcessInfo.processInfo.environment["BRIDGE_LIVE_GEMINI_MODEL"], !model.isEmpty { configuration.meta.model = model }
        let endpoint = try XCTUnwrap(GeminiInteractions.endpoint(forConfigured: configuration.meta.endpoint), "Gemini is not the configured coordinator")
        let key = try XCTUnwrap(CoordinatorSecretStore.resolve(environmentVariable: configuration.meta.apiKeyEnvironmentVariable, endpoint: configuration.meta.endpoint), "No Gemini key is configured")
        let plain = try await GeminiInteractions.send(.init(model: configuration.meta.model, input: #"Return exactly {"ok":true}"#, temperature: 0, json: true), endpoint: endpoint, key: key, timeout: 60)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(plain.text.utf8)) as? [String: Any])
        let schema: [String: Any] = ["type": "object", "additionalProperties": false, "properties": ["mode": ["type": "string", "enum": ["discuss", "review"]], "tasks": ["type": "array", "items": ["type": "string"]]], "required": ["mode", "tasks"]]
        let typed = try await GeminiInteractions.send(.init(model: configuration.meta.model, input: "Pick mode discuss with no tasks.", maxOutputTokens: 512, json: true, schema: schema), endpoint: endpoint, key: key, timeout: 60)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(typed.text.utf8)) as? [String: Any])
        XCTAssertNotNil(object["mode"] as? String)
        print("live gemini: model=\(typed.model ?? "?") total_tokens=\(typed.usage.total.map(String.init) ?? "unknown")")
    }
}

final class GeminiModelCatalogLiveTests: XCTestCase {
    /// Lists the models the operator's key can see (a non-generating GET, as the official
    /// CLI's `models list` does). Runs only when BRIDGE_LIVE_GEMINI=1; the key is never printed.
    func testLiveModelListWhenExplicitlyEnabled() async throws {
        guard ProcessInfo.processInfo.environment["BRIDGE_LIVE_GEMINI"] == "1" else { throw XCTSkip("Set BRIDGE_LIVE_GEMINI=1 to call Gemini") }
        let configuration = try ConfigurationStore.load()
        let key = try XCTUnwrap(CoordinatorSecretStore.resolve(environmentVariable: configuration.meta.apiKeyEnvironmentVariable, endpoint: configuration.meta.endpoint))
        var token: String?
        var rows: [String] = []
        repeat {
            var components = URLComponents(string: "https://\(GeminiInteractions.host)/\(GeminiInteractions.apiVersion)/models")!
            components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")] + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            var request = URLRequest(url: components.url!); request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            for model in (object["models"] as? [[String: Any]]) ?? [] {
                let methods = (model["supportedGenerationMethods"] as? [String]) ?? []
                rows.append("\(model["name"] as? String ?? "?")\t\(model["displayName"] as? String ?? "")\tin=\(model["inputTokenLimit"] ?? "?")\tout=\(model["outputTokenLimit"] ?? "?")\t\(methods.joined(separator: ","))")
            }
            token = object["nextPageToken"] as? String
        } while token?.isEmpty == false
        print("GEMINI-MODELS-BEGIN\n" + rows.joined(separator: "\n") + "\nGEMINI-MODELS-END")
        XCTAssertFalse(rows.isEmpty)
    }
}
