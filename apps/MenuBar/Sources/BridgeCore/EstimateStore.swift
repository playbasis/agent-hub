import Foundation

/// The forecasts the Hub has shown, kept on this Mac so a reader can see how
/// the ranges have held up. A small JSON file beside the other local caches;
/// it holds times, counts and opaque session IDs only, is never exported, and
/// is not part of any public contract. Losing it loses only the track record.
public final class EstimateStore: @unchecked Sendable {
    /// Previews keep forecasts in memory unless BRIDGE_ESTIMATE_RECORD names a scratch file.
    public static let shared: EstimateStore = {
        let environment = ProcessInfo.processInfo.environment
        if environment["BRIDGE_UI_PREVIEW"] == "1" {
            return EstimateStore(url: environment["BRIDGE_ESTIMATE_RECORD"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil })
        }
        return EstimateStore(url: BridgePaths.applicationSupport.appendingPathComponent("estimate-record.json"))
    }()

    private struct Stored: Codable {
        var version = 1
        var forecasts: [EstimateForecast]
    }

    private let url: URL?
    private let lock = NSLock()
    private var forecasts: [EstimateForecast] = []
    private var loaded = false
    private var writeScheduled = false
    private let queue = DispatchQueue(label: "agent-hub.estimate-record", qos: .utility)

    /// `url` nil keeps the record in memory (tests, previews).
    public init(url: URL?) { self.url = url }

    /// Looks at the followed lanes and returns the record afterwards.
    /// - Parameters:
    ///   - projectPath: a lane's project, for choosing which history applies.
    @discardableResult
    public func observe(lanes: [LiveTailLane], projectPath: (String) -> String?, history: TurnHistory, now: Date = Date()) -> [EstimateForecast] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        let before = forecasts
        for lane in lanes {
            let samples = history.samples(provider: lane.provider, project: projectPath(lane.sessionID))
            forecasts = EstimateLedger.update(forecasts, lane: lane, startedAt: RouteStatus.openTurnStart(moments: lane.moments),
                                              samples: samples, now: now)
        }
        if forecasts != before { scheduleWrite() }
        return forecasts
    }

    public func all() -> [EstimateForecast] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return forecasts
    }

    // MARK: Storage

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let url, let data = try? Data(contentsOf: url), data.count <= 8 * 1_024 * 1_024,
              let value = try? BridgeJSON.decoder.decode(Stored.self, from: data), value.version == 1 else { return }
        forecasts = Array(value.forecasts.suffix(EstimateLedger.maximumForecasts))
    }

    private func scheduleWrite() {
        guard url != nil, !writeScheduled else { return }
        writeScheduled = true
        queue.asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock()
            let snapshot = Stored(forecasts: forecasts)
            writeScheduled = false
            lock.unlock()
            persist(snapshot)
        }
    }

    private func persist(_ value: Stored) {
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try BridgeJSON.compactEncoder.encode(value)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { /* The record is optional; the next change retries. */ }
    }
}
