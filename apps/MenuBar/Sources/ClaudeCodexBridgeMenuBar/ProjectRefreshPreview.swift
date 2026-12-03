import BridgeCore
import Foundation

/// Opt-in, in-memory replay for exercising project overview refresh behavior.
/// It cannot connect to a runtime or write the user's activity snapshot: the
/// app enables it only in the existing isolated goal-replay preview mode.
enum ProjectRefreshPreview {
    struct Configuration: Equatable {
        let fixturePath: String
        let cycles: Int
        let initialDelay: Double
        let interval: Double

        static func read(_ environment: [String: String]) -> Self? {
            guard environment["BRIDGE_UI_PREVIEW"] == "1",
                  environment["BRIDGE_GOAL_REPLAY_PREVIEW"] == "1",
                  environment["BRIDGE_PROJECT_REFRESH_TEST"] == "1",
                  let fixturePath = environment["BRIDGE_REFRESH_FIXTURE"], fixturePath.hasPrefix("/"),
                  !fixturePath.contains("\0"), fixturePath.utf8.count <= 4096,
                  let profilePath = environment["BRIDGE_PROJECT_PROFILES"], profilePath.hasPrefix("/"),
                  !profilePath.contains("\0"), profilePath.utf8.count <= 4096,
                  let cycles = Int(environment["BRIDGE_PROJECT_REFRESH_CYCLES"] ?? "6"), (2...20).contains(cycles),
                  let delay = Double(environment["BRIDGE_PROJECT_REFRESH_DELAY"] ?? "20"), delay.isFinite, (5...120).contains(delay),
                  let interval = Double(environment["BRIDGE_PROJECT_REFRESH_INTERVAL"] ?? "4"), interval.isFinite, (1...60).contains(interval)
            else { return nil }
            return Self(fixturePath: fixturePath, cycles: cycles, initialDelay: delay, interval: interval)
        }
    }

    static var enabled: Bool { Configuration.read(ProcessInfo.processInfo.environment) != nil }

    static func trace(_ text: String) {
        guard enabled else { return }
        FileHandle.standardError.write(Data("[project-refresh-preview] \(text)\n".utf8))
    }

    /// Advance only the synthetic collection timestamp, never provider data.
    static func next(_ fixture: ActivityOverview, after previous: Date) -> ActivityOverview {
        var result = fixture
        result.generatedAt = max(previous, fixture.generatedAt).addingTimeInterval(0.001)
        return result
    }

    @MainActor
    static func run(model: BridgeViewModel, fixture: ActivityOverview, configuration: Configuration) async {
        do {
            try await Task.sleep(for: .seconds(configuration.initialDelay))
            for cycle in 1...configuration.cycles {
                try Task.checkCancellation()
                let value = next(fixture, after: model.activityOverview.generatedAt)
                let accepted = model.acceptRuntimeActivity(value)
                trace("cycle=\(cycle) revision=\(model.activityRevision) accepted=\(accepted)")
                guard accepted else { return }
                if cycle < configuration.cycles { try await Task.sleep(for: .seconds(configuration.interval)) }
            }
            trace("finished")
        } catch { trace("cancelled") }
    }
}
