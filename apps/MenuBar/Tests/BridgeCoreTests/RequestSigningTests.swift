import Foundation
import XCTest
@testable import BridgeCore

/// The client never sends its token, and what it does send works once.
final class RequestSigningTests: XCTestCase {
    private let token = "fixture-token-fixture-token-fixture-token"

    private func request(_ header: String, method: String = "POST", target: String = "/sessions/stop?a=1", body: String = "{}") -> HTTPRequest {
        HTTPRequest(method: method, target: target, headers: ["authorization": header], body: Data(body.utf8))
    }

    func testASignatureWorksOnceForTheRequestItNamesAndNotForLong() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func sign(_ time: Date = now) -> String {
            RequestSigning.authorization(token: token, method: "POST", target: "/sessions/stop?a=1", body: Data("{}".utf8), now: time)
        }
        let verifier = RequestSigning.Verifier()
        let header = sign()
        XCTAssertFalse(header.contains(token))
        XCTAssertFalse(verifier.accepts(header, token: token, request: request(header, target: "/rooms/configure"), now: now))
        XCTAssertFalse(verifier.accepts(header, token: token, request: request(header, method: "GET"), now: now))
        XCTAssertFalse(verifier.accepts(header, token: token, request: request(header, body: "{\"x\":1}"), now: now))
        XCTAssertFalse(verifier.accepts(header, token: "another-token", request: request(header), now: now))
        XCTAssertTrue(verifier.accepts(header, token: token, request: request(header), now: now))
        XCTAssertFalse(verifier.accepts(header, token: token, request: request(header), now: now), "replayed")
        let old = sign(now.addingTimeInterval(-61))
        XCTAssertFalse(verifier.accepts(old, token: token, request: request(old), now: now))
        for junk in ["Bridge-HMAC ", "Bridge-HMAC a.b.c", "Bridge-HMAC 1800000000..", "Bearer x"] {
            XCTAssertFalse(verifier.accepts(junk, token: token, request: request(junk), now: now), junk)
        }
    }

    func testTheHookTokenOpensOnlyHookEvents() async throws {
        let configuration = try BridgeConfiguration.makeDefault()
        let router = BridgeRouter(configuration: configuration, orchestrator: Orchestrator(configuration: configuration, configurationSaver: { _ in }))
        let hook = "Bearer " + RequestSigning.hookToken(configuration.server.bearerToken)
        func status(_ method: String, _ target: String) async -> Int {
            await router.handle(HTTPRequest(method: method, target: target, headers: ["authorization": hook], body: Data("{}".utf8))).status
        }
        let elsewhere = await status("GET", "/status")
        XCTAssertEqual(elsewhere, 401)
        let configure = await status("POST", "/rooms/configure")
        XCTAssertEqual(configure, 401)
        let event = await status("POST", "/hooks/claude/Stop")
        XCTAssertNotEqual(event, 401)
    }

    func testAClientRequestIsAcceptedOverHTTPAndNeverCarriesTheToken() async throws {
        var configuration = try BridgeConfiguration.makeDefault()
        configuration.server.port = Int.random(in: 49_200 ... 60_000)
        let router = BridgeRouter(configuration: configuration, orchestrator: Orchestrator(configuration: configuration, configurationSaver: { _ in }))
        let secret = configuration.server.bearerToken
        let server = LocalHTTPServer(configuration: configuration.server) { request in
            if request.headers["authorization"]?.contains(secret) == true { return .error(status: 500, message: "token sent") }
            return await router.handle(request)
        }
        try await server.start()
        defer { server.stop() }
        let client = BridgeAPIClient(configuration: configuration)
        _ = try await client.status()
        _ = try await client.traceSummary()
        var query = try client.makeRequest(path: "/activity/models?provider=codex")
        query.timeoutInterval = 10
        let (_, response) = try await URLSession.shared.data(for: query)
        XCTAssertNotEqual((response as? HTTPURLResponse)?.statusCode, 401, "a query string is signed as it is sent")
    }
}
