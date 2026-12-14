import Darwin
import Foundation

/// Optional Gemini API settings for Team Chat. Never writes the global
/// coordinator, native provider accounts or existing room selections.
public struct GeminiTeamSettings: Sendable {
    private let directory: URL
    private let secretAccount = "GEMINI_TEAM_API_KEY"
    private var keyURL: URL { directory.appendingPathComponent("gemini-team-credentials.json") }
    private var modelURL: URL { directory.appendingPathComponent("gemini-team-model.json") }
    private var cacheURL: URL { directory.appendingPathComponent("gemini-models-cache.json") }

    public init(directory: URL = BridgePaths.applicationSupport) { self.directory = directory }

    public struct Model: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let operations: [String]
    }
    public struct Catalog: Codable, Equatable, Sendable {
        public let checkedAt: Date
        public let models: [Model]
        fileprivate let version: Int
        fileprivate let keyGeneration: String

        public func isStale(at now: Date = .now) -> Bool {
            checkedAt > now || now.timeIntervalSince(checkedAt) >= 86_400
        }
    }

    /// Never infer API model availability from an Antigravity effort suffix.
    public static func modelID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.hasPrefix("models/") ? String(trimmed.dropFirst(7)) : trimmed
        guard value.range(of: #"\A[a-z0-9][a-z0-9._-]{0,127}\z"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    private func bytes(_ url: URL, limit: Int) -> Data? {
        // Foundation may normalize /private/var to the /var symlink. Resolve
        // the parent explicitly; the descriptor-based reader still refuses
        // a linked leaf.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { return nil }
        defer { free(parent) }
        return ProjectMemoryReviewedChanges.stableBytes(path: String(cString: parent) + "/" + url.lastPathComponent, limit: limit)
    }
    public var model: String? {
        bytes(modelURL, limit: 512).flatMap { try? JSONDecoder().decode(String.self, from: $0) }.flatMap(Self.modelID)
    }
    public var hasSavedKey: Bool { (try? loadKey()) != nil }

    /// Explicit one-shot opt-in from a caller. It sends only a fixed prompt,
    /// has no tools and never retries. API listing is not a prerequisite.
    public func probe(model: String) async throws -> String? {
        guard let id = Self.modelID(model), let key = try loadKey(),
              let endpoint = GeminiInteractions.endpoint(forConfigured: MetaConfiguration.geminiEndpoint) else {
            throw BridgeError.configuration("Choose a model and add a dedicated Gemini API key in Accounts.")
        }
        let reply = try await GeminiInteractions.send(.init(model: id, input: "Reply with OK.", maxOutputTokens: 32),
                                                      endpoint: endpoint, key: key, timeout: 15)
        return reply.model.flatMap(Self.modelID)
    }

    public var suggestions: [String] {
        var seen = Set<String>()
        return (GeminiModelCatalog.recommended + (catalog?.models.map(\.id) ?? [])).filter { seen.insert($0).inserted }
    }

    public func selectModel(_ value: String?) throws {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if FileManager.default.fileExists(atPath: modelURL.path) { try FileManager.default.removeItem(at: modelURL) }
            return
        }
        guard let id = Self.modelID(value) else { throw BridgeError.configuration("Enter a Gemini API model ID, not an endpoint or a display name.") }
        try write(JSONEncoder().encode(id), to: modelURL)
    }

    public func saveKey(_ key: String) throws {
        try validateCredentialTarget()
        guard key.utf8.count <= 1024, !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw BridgeError.configuration("Enter a single Gemini API key.")
        }
        try CoordinatorSecretStore.save(key, account: secretAccount, to: keyURL)
    }
    public func forgetKey() throws {
        try validateCredentialTarget()
        try CoordinatorSecretStore.remove(account: secretAccount, from: keyURL)
    }

    private func validateCredentialTarget() throws {
        var file = stat()
        if lstat(keyURL.path, &file) != 0, errno == ENOENT { return }
        guard keyGeneration() != nil else {
            throw BridgeError.configuration("Gemini's private credential file cannot be safely opened.")
        }
    }

    private func keyGeneration() -> String? {
        var file = stat()
        guard lstat(keyURL.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              file.st_uid == geteuid(), file.st_mode & 0o077 == 0, (1...4096).contains(file.st_size) else { return nil }
        // An atomic replacement changes the inode or ctime. This is filesystem
        // metadata, not a key or a key hash.
        return "\(file.st_dev):\(file.st_ino):\(file.st_ctimespec.tv_sec):\(file.st_ctimespec.tv_nsec)"
    }
    private func loadKey() throws -> String? {
        guard let generation = keyGeneration() else { return nil }
        let key = try CoordinatorSecretStore.load(account: secretAccount, from: keyURL)
        return keyGeneration() == generation ? key : nil
    }

    /// Legacy Gemini rooms keep their existing API route. The new settings
    /// never modify or delete those credentials. No other coordinator is read.
    static func legacyModel(_ meta: MetaConfiguration) -> String? {
        guard meta.coordinatorIdentifier == "gemini" else { return nil }
        return Self.modelID(meta.model)
    }
    func key(forTeamAccount useTeamKey: Bool, legacy meta: MetaConfiguration) -> String? {
        if useTeamKey { return try? loadKey() }
        guard Self.legacyModel(meta) != nil, ["CCB_META_API_KEY", "GEMINI_API_KEY"].contains(meta.apiKeyEnvironmentVariable) else { return nil }
        return CoordinatorSecretStore.resolve(environmentVariable: meta.apiKeyEnvironmentVariable, endpoint: meta.endpoint)
    }

    public var catalog: Catalog? {
        guard let generation = keyGeneration(), let data = bytes(cacheURL, limit: 768 * 1024),
              let cache = try? BridgeJSON.decoder.decode(Catalog.self, from: data),
              cache.version == 1, cache.keyGeneration == generation,
              cache.models.allSatisfy({ Self.modelID($0.id) == $0.id }),
              keyGeneration() == generation else { return nil }
        return cache
    }

    private struct ModelPage: Decodable {
        struct Entry: Decodable {
            let name: String
            let supportedGenerationMethods: [String]?
        }
        let models: [Entry]
        let nextPageToken: String?
    }

    /// Metadata only. Explicitly invoked by CLI or a button; never by rendering
    /// a page, startup, a failed generation, or Antigravity collection.
    public func refreshCatalog() async throws -> Catalog {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return try await refreshCatalog { request in
            let (bytes, response) = try await session.bytes(for: request, delegate: GeminiInteractions.noRedirects)
            guard let response = response as? HTTPURLResponse else { throw BridgeError.network("No HTTP response from Gemini.") }
            guard response.statusCode == 200 else {
                throw GeminiInteractions.httpError(response.statusCode)
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 512 * 1024 else { throw BridgeError.network("Gemini model catalog page is too large.") }
                data.append(byte)
            }
            return data
        }
    }

    func refreshCatalog(load: (URLRequest) async throws -> Data) async throws -> Catalog {
        guard let generation = keyGeneration(), let key = try loadKey() else {
            throw BridgeError.configuration("Add a dedicated Gemini API key in Accounts before refreshing models.")
        }
        var token: String?
        var seenTokens = Set<String>()
        var models: [String: Set<String>] = [:]
        for _ in 0..<5 {
            try Task.checkCancellation()
            var url = URLComponents()
            url.scheme = "https"; url.host = GeminiInteractions.host
            url.path = "/\(GeminiInteractions.apiVersion)/models"
            url.queryItems = [URLQueryItem(name: "pageSize", value: "100")]
            if let token { url.queryItems?.append(.init(name: "pageToken", value: token)) }
            guard let endpoint = url.url else { throw BridgeError.configuration("Invalid model catalog URL.") }
            var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let data = try await load(request)
            guard data.count <= 512 * 1024 else { throw BridgeError.network("Gemini model catalog page is too large.") }
            let page = try JSONDecoder().decode(ModelPage.self, from: data)
            guard page.models.count <= 100 else { throw BridgeError.network("Gemini returned too many models in a page.") }
            for entry in page.models {
                guard entry.name.hasPrefix("models/"), let id = Self.modelID(entry.name), "models/\(id)" == entry.name else { continue }
                let supported = (entry.supportedGenerationMethods ?? []).filter {
                    $0.range(of: #"\A[A-Za-z][A-Za-z0-9]{0,63}\z"#, options: .regularExpression) != nil
                }
                models[id, default: []].formUnion(supported.prefix(20))
            }
            guard let next = page.nextPageToken, !next.isEmpty else {
                let value = Catalog(checkedAt: .now,
                                    models: models.keys.sorted().map { .init(id: $0, operations: Array(models[$0] ?? []).sorted()) },
                                    version: 1, keyGeneration: generation)
                let encoded = try BridgeJSON.encoder.encode(value)
                guard keyGeneration() == generation else { throw BridgeError.configuration("The Gemini key changed. Refresh again.") }
                try write(encoded, to: cacheURL)
                return value
            }
            guard next.utf8.count <= 2048, seenTokens.insert(next).inserted else { throw BridgeError.network("Invalid Gemini catalog pagination.") }
            token = next
        }
        throw BridgeError.network("Gemini catalog exceeded the page limit; the previous catalog was kept.")
    }

    private func write(_ bytes: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try bytes.write(to: url, options: .atomic)
    }
}
