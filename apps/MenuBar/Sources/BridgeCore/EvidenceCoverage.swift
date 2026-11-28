import Foundation

/// What a figure's evidence actually covers, said before the figure. A number
/// built from part of the work, or from a look that has gone stale, must not
/// read as a verdict on all of it: "100% tool success" was eight tool results
/// from one turn of 108, and "0 commits in 7 days" came from a scan 20 days old.
public enum EvidenceCoverage {
    /// A scan older than this can't speak for a period that ends now.
    public static let deliveryFreshness: TimeInterval = 24 * 3_600

    public enum Delivery: Equatable, Sendable {
        case notScanned
        case outOfDate(since: Date)
        case current(scannedAt: Date)
    }

    public static func delivery(scanAt: Date?, now: Date) -> Delivery {
        guard let scanAt else { return .notScanned }
        return now.timeIntervalSince(scanAt) > deliveryFreshness ? .outOfDate(since: scanAt) : .current(scannedAt: scanAt)
    }

    /// The line for a project with no commits in the scan.
    public static func noCommitsHeadline(scanAt: Date?, now: Date, period: String) -> String {
        switch delivery(scanAt: scanAt, now: now) {
        case .notScanned: return "Delivery not scanned yet"
        case .outOfDate: return "Delivery evidence out of date"
        case .current: return "No commits found in \(period)"
        }
    }

    public struct ToolHeadline: Equatable, Sendable {
        public var headline: String
        public var detail: String
    }

    /// What tool results say, and what they don't. Never a percentage: a tool
    /// finishing is not the task succeeding, and a share of a few opened turns
    /// says nothing about the goal.
    public static func tools(success: Int, failed: Int, unknown: Int, interrupted: Int, inspectedTurns: Int, totalTurns: Int) -> ToolHeadline {
        guard inspectedTurns > 0 || success > 0 || failed > 0 || unknown > 0 || interrupted > 0 else {
            return ToolHeadline(headline: "No tool results opened", detail: "Open a turn to read what its tools reported")
        }
        let scope = totalTurns > 0 ? "from \(inspectedTurns.formatted()) of \(totalTurns.formatted()) turns" : "from the turns opened"
        let unresolved = unknown + interrupted
        if success == 0 && failed == 0 {
            if unresolved > 0 {
                return ToolHeadline(headline: "No finished tool results recorded", detail: "\(unresolved.formatted()) without a result · \(scope)")
            }
            return ToolHeadline(headline: "No tools recorded in opened turns", detail: "Goal outcome not assessed · \(scope)")
        }
        var parts = success > 0 ? ["\(success.formatted()) \(success == 1 ? "tool" : "tools") completed"] : []
        if failed > 0 { parts.append("\(failed.formatted()) failed") }
        var detail = "Goal outcome not assessed · \(scope)"
        if unresolved > 0 { detail += " · \(unresolved.formatted()) without a result" }
        return ToolHeadline(headline: parts.joined(separator: " · "), detail: detail)
    }

    /// "8 tools completed", for one turn's row. No rate.
    public static func turnTools(success: Int, failed: Int, partial: Bool) -> String {
        var text = "\(success) \(success == 1 ? "tool" : "tools") completed"
        if failed > 0 { text += " · \(failed) failed" }
        return text + (partial ? " · partial" : "")
    }
}
