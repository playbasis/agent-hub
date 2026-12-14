import Foundation

/// Keep lifetime accounting off the UI and the collection actor. Serialize
/// rebuilds across windows; only the small chart result survives a read.
public actor SavedTokenHistory {
    public static let shared = SavedTokenHistory()
    private var recoveryCount: Int?
    private var cached: (history: TokenHistory, imported: TokenHistoryImport?, zone: TimeZone, checked: ContinuousClock.Instant)?

    public func load(asOf snapshot: Date, imported: TokenHistoryImport?, timeZone: TimeZone = .current,
                     force: Bool = false) throws -> TokenHistory? {
        let url = BridgePaths.applicationSupport.appendingPathComponent("activity.sqlite")
        let count = try ActivityDatabase(readOnly: url).recoveryCount()
        // An ordinary activity poll must not cause a lifetime recomputation
        // every minute. An explicit recount or import invalidates immediately.
        if !force, count == recoveryCount, let cached, cached.imported == imported, cached.zone == timeZone,
           cached.history.generatedAt >= snapshot || cached.checked.duration(to: .now) < .seconds(300) {
            return cached.history
        }
        try Task.checkCancellation()
        let history = try Self.read(at: url, imported: imported, timeZone: timeZone)
        recoveryCount = count
        if let history { cached = (history, imported, timeZone, .now) }
        else { cached = nil }
        return history
    }

    /// Used by local checks as well as the chart; a failed read must never
    /// quietly fall back to a smaller set of recent sessions.
    public static func read(at url: URL, imported: TokenHistoryImport?, timeZone: TimeZone = .current) throws -> TokenHistory? {
        let snapshot = try ActivityDatabase.savedTokenOverview(at: url)
        try Task.checkCancellation()
        return TokenHistory.build(overview: snapshot, now: snapshot.generatedAt, timeZone: timeZone, imported: imported)
    }
}
