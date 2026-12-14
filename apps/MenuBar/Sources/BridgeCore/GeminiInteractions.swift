import Foundation

/// Gemini generation through Google's Interactions API, the method the official
/// `gemini-api` CLI uses: `POST https://generativelanguage.googleapis.com/v1beta/interactions`
/// with the key in an `x-goog-api-key` header (never in the URL), `stream: false`,
/// and `store: false` so Google keeps no server-side copy of the interaction.
/// The model check stays `GET /v1beta/models/{model}`, which the CLI also uses.
public enum GeminiInteractions {
    public static let host = "generativelanguage.googleapis.com"
    public static let apiVersion = "v1beta"

    public struct Request {
        public var model: String
        public var input: String
        public var systemInstruction: String?
        public var maxOutputTokens: Int?
        public var temperature: Double?
        /// Ask for JSON text. A schema is optional; without one the reply is any JSON object.
        public var json: Bool
        public var schema: [String: Any]?

        public init(model: String, input: String, systemInstruction: String? = nil, maxOutputTokens: Int? = nil, temperature: Double? = nil, json: Bool = false, schema: [String: Any]? = nil) {
            self.model = model; self.input = input; self.systemInstruction = systemInstruction
            self.maxOutputTokens = maxOutputTokens; self.temperature = temperature; self.json = json; self.schema = schema
        }
    }

    public struct Reply: Equatable {
        public var text: String
        public var id: String?
        public var model: String?
        public var usage: TokenUsage
    }

    /// The Interactions URL for a configured Gemini endpoint. Only the exact Google
    /// host over HTTPS qualifies; any configured path (for example an older
    /// OpenAI-compatible one) is replaced.
    public static func endpoint(forConfigured configured: String) -> URL? {
        guard let url = URL(string: configured), url.scheme == "https", url.host == host,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        var components = URLComponents()
        components.scheme = "https"; components.host = host
        components.path = "/\(apiVersion)/interactions"
        return components.url
    }

    public static func body(_ request: Request) -> [String: Any] {
        var body: [String: Any] = ["model": request.model.replacingOccurrences(of: "models/", with: ""), "input": request.input, "stream": false, "store": false]
        if let system = request.systemInstruction, !system.isEmpty { body["system_instruction"] = system }
        var generation: [String: Any] = [:]
        if let limit = request.maxOutputTokens { generation["max_output_tokens"] = limit }
        if let temperature = request.temperature { generation["temperature"] = temperature }
        if !generation.isEmpty { body["generation_config"] = generation }
        if request.json {
            var format: [String: Any] = ["type": "text", "mime_type": "application/json"]
            if let schema = request.schema { format["schema"] = schema }
            body["response_format"] = format
        }
        return body
    }

    public static func urlRequest(_ request: Request, endpoint: URL, key: String, timeout: TimeInterval) throws -> URLRequest {
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body(request))
        return urlRequest
    }

    /// Reads a non-streaming interaction. Like the official CLI, an interaction that
    /// did not complete, or completed with no text, is an error rather than an empty reply.
    public static func parse(data: Data, statusCode: Int) throws -> Reply {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200 ..< 300).contains(statusCode) else {
            throw httpError(statusCode)
        }
        guard let object else { throw BridgeError.network("Gemini returned a response that is not JSON.") }
        let status = object["status"] as? String
        if let status, status != "completed" {
            throw BridgeError.network("The Gemini interaction did not complete (status: \(status))" + (firstError(object).map { ": " + $0 } ?? ""))
        }
        var text = (object["output_text"] as? String) ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = ((object["steps"] as? [[String: Any]]) ?? [])
                .filter { $0["type"] as? String == "model_output" }
                .flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeError.network("Gemini returned no text" + (firstError(object).map { ": " + $0 } ?? (status.map { " (status: \($0))" } ?? "")))
        }
        let usage = object["usage"] as? [String: Any]
        func count(_ key: String) -> Int? { (usage?[key] as? NSNumber)?.intValue }
        let total = count("total_tokens")
        return Reply(
            text: text,
            id: object["id"] as? String,
            model: object["model"] as? String,
            usage: TokenUsage(input: count("total_input_tokens"), output: count("total_output_tokens"), cachedInput: count("total_cached_tokens"), reasoning: count("total_thought_tokens"), total: total, provenance: total == nil ? .unavailable : .providerReported)
        )
    }

    static func httpError(_ status: Int) -> BridgeError {
        let guidance: String
        switch status {
        case 401, 403: guidance = "Check API key and model access."
        case 429: guidance = "Request limit reached. Check the API quota separately."
        case 503: guidance = "The service or requested model is temporarily unavailable. This does not establish quota exhaustion."
        case 300..<400: guidance = "Redirect refused."
        default: guidance = "No provider response was accepted."
        }
        return .network("Gemini request failed (HTTP \(status)): \(guidance)")
    }

    public static func send(_ request: Request, endpoint: URL, key: String, timeout: TimeInterval, session: URLSession = .shared) async throws -> Reply {
        guard self.endpoint(forConfigured: endpoint.absoluteString) == endpoint else {
            throw BridgeError.configuration("Gemini generation requires the trusted Google Interactions endpoint.")
        }
        let (data, response) = try await session.data(for: try urlRequest(request, endpoint: endpoint, key: key, timeout: timeout), delegate: noRedirects)
        guard let http = response as? HTTPURLResponse else { throw BridgeError.network("Gemini returned no HTTP response.") }
        return try parse(data: data, statusCode: http.statusCode)
    }

    /// A redirect is never followed, so the key header can't be carried to another host.
    public static let noRedirects = NoRedirects()
    public final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                               newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func firstError(_ object: [String: Any]) -> String? {
        let errors = (object["errors"] as? [[String: Any]]) ?? []
        return errors.compactMap { $0["message"] as? String }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { String($0.prefix(320)) }
    }
}
