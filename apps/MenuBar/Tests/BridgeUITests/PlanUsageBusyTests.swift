import BridgeCore
@testable import ClaudeCodexBridgeMenuBar
import XCTest

/// Reading plan limits can take most of a minute. Stop must still go out.
@MainActor final class PlanUsageBusyTests: XCTestCase {
    private actor Paths {
        private(set) var seen: [String] = []
        func add(_ path: String) { seen.append(path) }
    }

    func testStopIsSentWhilePlanUsageIsBeingRead() async throws {
        var configuration = try BridgeConfiguration.makeDefault()
        configuration.server.port = Int.random(in: 49_200 ... 60_000)
        let paths = Paths()
        let server = LocalHTTPServer(configuration: configuration.server) { request in
            await paths.add(request.path)
            if request.path == "/usage/refresh" { try? await Task.sleep(for: .seconds(3)) }
            return .error(status: 503, message: "stub")
        }
        try await server.start()
        defer { server.stop() }
        let model = BridgeViewModel(automaticallyConnect: false)
        model.bindReadyRuntimeClient(BridgeAPIClient(configuration: configuration))

        model.refreshPlanUsage()
        XCTAssertTrue(model.isRefreshingPlanUsage)
        XCTAssertFalse(model.isBusy)
        model.stopSession()
        let limit = Date().addingTimeInterval(2)
        while await !paths.seen.contains("/sessions/stop"), Date() < limit { try await Task.sleep(for: .milliseconds(20)) }
        let seen = await paths.seen
        XCTAssertTrue(seen.contains("/sessions/stop"), "\(seen)")
    }
}
