import Foundation

/// Where the parts of a route sit on a strip of a given width. Pure: the same
/// plan and width always give the same drawing, so nothing shuffles on refresh.
///
/// The route is the agent's own declared plan. Positions are spaced evenly by
/// step because steps have no recorded length; the strip says where the agent
/// says it is, not how far along the work is.
public struct RouteGeometry: Equatable, Sendable {
    public struct Reroute: Equatable, Identifiable, Sendable {
        public var id: Int
        public var x: Double
        public var kind: DeclaredPlan.RevisionKind
        public var count: Int
        public var at: Date
    }

    /// Where each step's completion sits, left to right. `points[0]` is the
    /// start; `points[i]` is where step `i` is done, and the last is the
    /// destination.
    public var points: [Double]
    public var statuses: [DeclaredPlan.Status]
    public var done: Int
    /// Where the work currently stands: the last completed step.
    public var headX: Double
    /// 1-based index of the step in progress.
    public var activeIndex: Int?
    public var reroutes: [Reroute]
    /// Too many steps to draw one node each; the view draws a continuous route.
    public var isDense: Bool

    public var destinationX: Double { points.last ?? headX }
    public var startX: Double { points.first ?? headX }
}

public enum RouteLayout {
    /// Fewest points between nodes before they are drawn as ticks instead.
    public static let minimumNodeSpacing = 18.0
    public static let maximumReroutes = 6

    public static func geometry(plan: DeclaredPlan?, width: Double, inset: Double = 12) -> RouteGeometry? {
        guard let plan, plan.total > 0, width.isFinite, width > inset * 2 + 24 else { return nil }
        let n = plan.total
        let span = width - inset * 2
        let points = (0...n).map { inset + span * Double($0) / Double(n) }
        let done = plan.done
        let activeIndex = plan.steps.firstIndex { $0.status == .active }.map { $0 + 1 }
        let spacing = span / Double(n)
        let reroutes: [RouteGeometry.Reroute] = plan.revisions
            .filter { $0.kind == .stepsAdded || $0.kind == .stepsRemoved }
            .suffix(maximumReroutes)
            .map { RouteGeometry.Reroute(id: $0.id, x: points[min(max($0.done, 0), n)], kind: $0.kind, count: $0.count, at: $0.at) }
        return RouteGeometry(points: points, statuses: plan.steps.map(\.status), done: done, headX: points[min(done, n)],
                             activeIndex: activeIndex, reroutes: reroutes, isDense: spacing < minimumNodeSpacing)
    }

    /// Half the height of the arrival cone, in points: wider when the range of
    /// possible arrival is wide compared with the time it is measured from.
    /// Always between `minimum` and `maximum`, so it reads as a shape and
    /// never as a number.
    public static func coneHalfHeight(range: ArrivalRange?, now: Date, minimum: Double = 2, maximum: Double = 9) -> Double {
        guard let range else { return 0 }
        let away = max(60, range.midpoint().timeIntervalSince(now))
        let spread = max(0, range.high.timeIntervalSince(range.low))
        let ratio = min(1, spread / (away * 2))
        return minimum + (maximum - minimum) * ratio
    }
}
