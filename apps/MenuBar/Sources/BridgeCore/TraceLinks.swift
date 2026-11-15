import Foundation

/// A connection between two lanes of one job: an agent passed work to another.
/// Drawn only when the provider recorded the receiving agent's ID (Codex does
/// for hand-offs and sub-agent starts). A call that merely looks related, such
/// as a Claude Task call with no recorded link, never produces one.
public struct TraceLink: Equatable, Identifiable, Sendable {
    public var id: String
    public var fromLane: Int
    public var toLane: Int
    public var fromX: Double
    public var toX: Double
    public var kind: LiveMoment.Kind
}

public enum TraceLinks {
    public static let maximumLinks = 12
    /// A receiving lane's first mark this soon before the hand-off still counts
    /// as where it began, allowing for the two files' clocks.
    static let slack: TimeInterval = 5

    public static func links(lanes: [(sessionID: String, marks: [TraceMark])]) -> [TraceLink] {
        var result: [TraceLink] = []
        for (from, lane) in lanes.enumerated() {
            for mark in lane.marks where [.handoff, .helperJoined].contains(mark.moment.kind) {
                for target in mark.moment.relatedSessionIDs {
                    guard let to = lanes.firstIndex(where: { $0.sessionID == target }), to != from else { continue }
                    let start = mark.moment.startedAt.addingTimeInterval(-slack)
                    let landing = lanes[to].marks.first { $0.moment.startedAt >= start }
                    let fromX = mark.x + mark.width / 2
                    result.append(TraceLink(id: "\(lane.sessionID)>\(target)@\(mark.id)", fromLane: from, toLane: to, fromX: fromX,
                                            toX: landing.map { $0.x + min($0.width, 4) / 2 } ?? fromX, kind: mark.moment.kind))
                }
            }
        }
        return Array(result.prefix(maximumLinks))
    }
}
