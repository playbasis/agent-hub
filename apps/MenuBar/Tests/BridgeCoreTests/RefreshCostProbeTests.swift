import Darwin
import Foundation
import XCTest
@testable import BridgeCore

/// Opt-in: what a refresh costs against this Mac's own history. Reads the
/// providers' files like the app does and writes only to a temporary database.
/// `BRIDGE_REFRESH_COST=3 swift test --filter RefreshCostProbeTests`
final class RefreshCostProbeTests: XCTestCase {
    func testRefreshCost() async throws {
        guard let count = ProcessInfo.processInfo.environment["BRIDGE_REFRESH_COST"].flatMap(Int.init) else {
            throw XCTSkip("Set BRIDGE_REFRESH_COST to the number of refreshes to time.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("refresh-cost-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let service = ActivityReportingService(databaseURL: folder.appendingPathComponent("activity.sqlite"))
        func cpu() -> Double {
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
            return seconds(usage.ru_utime) + seconds(usage.ru_stime)
        }
        for index in 1...count {
            let started = Date(), before = cpu()
            let overview = try await service.refresh(configuration: AgentConfiguration(), force: true)
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            print("REFRESH \(index): wall \(String(format: "%.1f", Date().timeIntervalSince(started)))s cpu \(String(format: "%.1f", cpu() - before))s peak \(usage.ru_maxrss / 1_048_576) MB sessions \(overview.sessions.count) codex \(overview.sessions.filter { $0.provider == .codex }.count) turns \(overview.sessions.reduce(0) { $0 + $1.turns.count })")
        }
    }
}
