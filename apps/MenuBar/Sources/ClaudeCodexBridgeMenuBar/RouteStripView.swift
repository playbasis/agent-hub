import BridgeCore
import SwiftUI

/// The route an agent says it is on: its own plan as waypoints, a glowing head
/// at the last step it marked done, a cone ahead whose width is the uncertainty
/// of the arrival range, and a diamond wherever the plan was re-routed.
///
/// Waypoints are spaced evenly by step because steps have no recorded length.
/// The strip shows where the agent says it is, not how far along the work is.
/// Evidence is drawn three ways: a filled dot for something observed in a
/// record, a ring for something the agent declared, a dashed ring for arithmetic.
struct RouteStripView: View {
    var lane: LiveTailLane
    /// The provider's goal as the snapshot knows it (budget and usage).
    var goal: ActivityGoal?
    var showStepNames: Bool
    /// How long this history's finished turns took; used when there is no plan to pace from.
    var history: TurnHistory = .empty
    var projectPath: String?
    var inspectLatest: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liveContentVisible) private var visible
    @State private var width: CGFloat = 0
    @State private var hoveredStep: Int?
    @State private var shownDone: Int?
    @State private var sweepStartedAt: Date?

    private static let height = 30.0
    private static let sweepDuration = 0.8

    private var tint: Color { BridgeTheme.color(forParticipant: lane.provider.rawValue) }

    var body: some View {
        Group {
            if sweepStartedAt != nil, visible, !reduceMotion {
                TimelineView(.animation) { context in content(at: context.date) }
            } else {
                TimelineView(.periodic(from: .now, by: 10)) { context in content(at: context.date) }
            }
        }
        .background(GeometryReader { proxy in
            Color.clear.onAppear { width = proxy.size.width }.onChange(of: proxy.size.width) { width = $0 }
        })
        .onChange(of: lane.plan?.done) { newValue in
            guard let newValue else { return }
            if reduceMotion || !visible { shownDone = newValue; return }
            if shownDone == nil { shownDone = newValue; return }
            sweepStartedAt = Date()
            Task {
                try? await Task.sleep(for: .seconds(Self.sweepDuration + 0.1))
                shownDone = newValue; sweepStartedAt = nil
            }
        }
    }

    // MARK: Content

    @ViewBuilder private func content(at date: Date) -> some View {
        let now = date
        let plan = lane.plan
        let geometry = RouteLayout.geometry(plan: plan, width: Double(width))
        let pace = RouteEstimate.planPace(plan)
        let budget = RouteEstimate.budget(used: lane.goal?.tokensUsed ?? goal?.tokensUsed, budget: goal?.tokenBudget,
                                          samples: lane.goalSamples, now: now)
        let openSince = RouteStatus.openTurnStart(moments: lane.moments)
        let samples = history.samples(provider: lane.provider, project: projectPath)
        let usual = pace == nil ? openSince.flatMap { RouteEstimate.fromHistory(startedAt: $0, now: now, samples: samples) } : nil
        let status = RouteStatus.status(lane: lane, now: now, startedAt: openSince, historySamples: samples)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                EvidenceGlyph(evidence: status.evidence, tint: statusTint(status.kind)).frame(width: 12, height: 12)
                Text(status.headline).font(BridgeFont.secondaryMedium).foregroundStyle(statusTint(status.kind))
                if let detail = status.detail {
                    Text(detail).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(1)
                }
                Spacer(minLength: 8)
                etaLabel(pace: pace, usual: usual, plan: plan, now: now)
            }
            .help(helpText(status: status))
            if let geometry {
                Canvas { context, size in
                    Self.draw(context, size: size, geometry: geometry, tint: tint, pace: pace, now: now,
                              headX: animatedHeadX(geometry, at: date), hovered: hoveredStep)
                }
                .frame(height: Self.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hoveredStep = Self.nearestStep(geometry, x: point.x)
                    case .ended: hoveredStep = nil
                    }
                }
                .onTapGesture { inspectLatest() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText(plan: plan, status: status, pace: pace))
                captionRow(plan: plan, geometry: geometry, budget: budget)
            }
        }
    }

    private func captionRow(plan: DeclaredPlan?, geometry: RouteGeometry, budget: ArrivalRange?) -> some View {
        HStack(spacing: 10) {
            Text(captionText(plan: plan, geometry: geometry)).font(BridgeFont.caption)
                .foregroundStyle(hoveredStep == nil ? BridgeTheme.textTertiary : BridgeTheme.textPrimary).lineLimit(1)
            Spacer(minLength: 6)
            if let goal, let tokenBudget = goal.tokenBudget, tokenBudget > 0, let used = lane.goal?.tokensUsed ?? goal.tokensUsed {
                BudgetGauge(used: used, budget: tokenBudget, projection: budget)
            }
        }
    }

    private func captionText(plan: DeclaredPlan?, geometry: RouteGeometry) -> String {
        guard let plan else { return "" }
        if let hovered = hoveredStep, hovered >= 1, hovered <= plan.steps.count {
            let step = plan.steps[hovered - 1]
            let state = step.status == .done ? "marked done" : step.status == .active ? "in progress" : "not started"
            let name = showStepNames && step.titleKnown && !step.title.isEmpty ? " · \(step.title)" : ""
            return "Step \(hovered) of \(plan.total) · \(state)\(name)"
        }
        var parts = ["\(plan.done) of \(plan.total)\(plan.isPartial ? "+" : "") steps done"]
        if let last = plan.revisions.last(where: { $0.kind == .stepsAdded || $0.kind == .stepsRemoved }) {
            parts.append("re-routed \(LiveReading.duration(Date().timeIntervalSince(last.at))) ago (\(last.kind == .stepsAdded ? "+" : "−")\(last.count))")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func etaLabel(pace: ArrivalRange?, usual: ArrivalRange?, plan: DeclaredPlan?, now: Date) -> some View {
        if pace == nil, let usual {
            HStack(spacing: 4) {
                Text("Usually done").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                Text("\(usual.low.formatted(date: .omitted, time: .shortened))–\(usual.high.formatted(date: .omitted, time: .shortened))")
                    .font(BridgeFont.captionMedium.monospacedDigit()).foregroundStyle(BridgeTheme.textPrimary)
            }
            .help(usual.explanation + " \(history.scope(provider: lane.provider, project: projectPath)). Past turns, not a prediction for this one.")
        } else if let pace {
            if pace.isOverdue(at: now) {
                Label("Past its pace estimate by \(LiveReading.duration(now.timeIntervalSince(pace.high)))", systemImage: "clock.badge.exclamationmark")
                    .labelStyle(CompactLabelStyle()).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                    .help(pace.explanation)
            } else {
                HStack(spacing: 4) {
                    Text("ETA").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                    Text("\(pace.low.formatted(date: .omitted, time: .shortened))–\(pace.high.formatted(date: .omitted, time: .shortened))")
                        .font(BridgeFont.captionMedium.monospacedDigit()).foregroundStyle(BridgeTheme.textPrimary)
                }
                .help(pace.explanation + ". An estimate from the agent's own pace, not a promise.")
            }
        } else if let plan, plan.total > 0, !plan.isComplete {
            Text("ETA after \(max(0, RouteEstimate.minimumFinishedSteps - plan.done)) more finished \(RouteEstimate.minimumFinishedSteps - plan.done == 1 ? "step" : "steps")")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                .help("An arrival range needs at least \(RouteEstimate.minimumFinishedSteps) finished steps with recorded times.")
        }
    }

    private func statusTint(_ kind: RouteStatus.Kind) -> Color {
        switch kind {
        case .underway: return BridgeTheme.textPrimary
        case .complete: return BridgeTheme.success
        case .waitingForYou, .callOpen: return BridgeTheme.brand
        case .repeatingFailures: return BridgeTheme.danger
        case .longerThanUsual, .quiet: return BridgeTheme.warning
        case .notFollowed: return BridgeTheme.textTertiary
        }
    }

    private func helpText(status: RouteStatus) -> String {
        switch status.evidence {
        case .observed: return "Observed: read from the provider's own session records."
        case .declared: return "Declared: what the agent says in its own plan or goal. It decides when a step is done."
        case .estimated: return "Estimated: arithmetic on recorded history, shown as a range."
        }
    }

    private func accessibilityText(plan: DeclaredPlan?, status: RouteStatus, pace: ArrivalRange?) -> String {
        var text = status.headline
        if let plan { text += ". \(plan.done) of \(plan.total) planned steps marked done by the agent" }
        if let pace { text += ". Estimated arrival \(pace.low.formatted(date: .omitted, time: .shortened)) to \(pace.high.formatted(date: .omitted, time: .shortened))" }
        return text
    }

    // MARK: Animation and hit testing

    /// Where the head is drawn: the last finished step, sliding from the
    /// previous one for under a second after a step finishes.
    private func animatedHeadX(_ geometry: RouteGeometry, at date: Date) -> Double {
        guard let started = sweepStartedAt, let from = shownDone, !reduceMotion, from < geometry.points.count else { return geometry.headX }
        let progress = min(1, max(0, date.timeIntervalSince(started) / Self.sweepDuration))
        let eased = 1 - pow(1 - progress, 3)
        return geometry.points[from] + (geometry.headX - geometry.points[from]) * eased
    }

    static func nearestStep(_ geometry: RouteGeometry, x: Double) -> Int? {
        var best: (index: Int, distance: Double)?
        for index in 1..<geometry.points.count {
            let distance = abs(geometry.points[index] - x)
            if distance <= max(8, (geometry.points[1] - geometry.points[0]) / 2), best == nil || distance < best!.distance { best = (index, distance) }
        }
        return best?.index
    }

    // MARK: Drawing

    private static func draw(_ context: GraphicsContext, size: CGSize, geometry g: RouteGeometry, tint: Color,
                             pace: ArrivalRange?, now: Date, headX: Double, hovered: Int?) {
        let y = size.height / 2 + 2
        let ink = BridgeTheme.textTertiary
        let n = g.statuses.count

        // Ahead of the head: an arrival cone when a range exists, else a dashed road.
        let half = RouteLayout.coneHalfHeight(range: pace, now: now)
        if half > 0, headX < g.destinationX {
            var cone = Path()
            cone.move(to: CGPoint(x: headX, y: y))
            cone.addLine(to: CGPoint(x: g.destinationX, y: y - half))
            cone.addLine(to: CGPoint(x: g.destinationX, y: y + half))
            cone.closeSubpath()
            context.fill(cone, with: .linearGradient(Gradient(colors: [tint.opacity(0.30), tint.opacity(0.05)]),
                                                     startPoint: CGPoint(x: headX, y: y), endPoint: CGPoint(x: g.destinationX, y: y)))
        }
        var ahead = Path(); ahead.move(to: CGPoint(x: headX, y: y)); ahead.addLine(to: CGPoint(x: g.destinationX, y: y))
        context.stroke(ahead, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 4]))

        // Behind the head: the distance covered, brightest at the head.
        if headX > g.startX {
            var glow = Path(); glow.move(to: CGPoint(x: g.startX, y: y)); glow.addLine(to: CGPoint(x: headX, y: y))
            context.stroke(glow, with: .color(tint.opacity(0.18)), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            context.stroke(glow, with: .linearGradient(Gradient(colors: [tint.opacity(0.35), tint]),
                                                        startPoint: CGPoint(x: g.startX, y: y), endPoint: CGPoint(x: headX, y: y)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }

        // Waypoints.
        context.fill(Path(ellipseIn: CGRect(x: g.startX - 3, y: y - 3, width: 6, height: 6)), with: .color(tint))
        for index in 1...max(1, n) where index < g.points.count {
            let x = g.points[index]
            let status = g.statuses[index - 1]
            let isDestination = index == n
            let isHovered = hovered == index
            if g.isDense {
                var tick = Path(); tick.move(to: CGPoint(x: x, y: y - (status == .active ? 6 : 3))); tick.addLine(to: CGPoint(x: x, y: y + (status == .active ? 6 : 3)))
                context.stroke(tick, with: .color(status == .done ? tint : status == .active ? BridgeTheme.textPrimary : ink), lineWidth: status == .active ? 2 : 1)
                if isDestination { drawDestination(context, x: x, y: y, done: status == .done, tint: tint, ink: ink) }
                continue
            }
            switch status {
            case .done:
                context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)), with: .color(tint))
            case .active:
                context.stroke(Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12)), with: .color(tint), lineWidth: 1.5)
                context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(tint))
            case .pending:
                context.stroke(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(ink), lineWidth: 1)
            }
            if isDestination { drawDestination(context, x: x, y: y, done: status == .done, tint: tint, ink: ink) }
            if isHovered {
                context.stroke(Path(ellipseIn: CGRect(x: x - 8, y: y - 8, width: 16, height: 16)), with: .color(BridgeTheme.brand), lineWidth: 1)
            }
        }

        // The head: where the agent says it has reached.
        context.fill(Path(ellipseIn: CGRect(x: headX - 9, y: y - 9, width: 18, height: 18)), with: .color(tint.opacity(0.22)))
        context.fill(Path(ellipseIn: CGRect(x: headX - 4.5, y: y - 4.5, width: 9, height: 9)), with: .color(.white))
        context.stroke(Path(ellipseIn: CGRect(x: headX - 4.5, y: y - 4.5, width: 9, height: 9)), with: .color(tint), lineWidth: 2)

        // Re-routes: a diamond where the plan changed, with how many steps.
        for reroute in g.reroutes {
            let x = min(max(reroute.x, g.startX + 6), g.destinationX - 6)
            var diamond = Path()
            diamond.move(to: CGPoint(x: x, y: y - 14)); diamond.addLine(to: CGPoint(x: x + 4, y: y - 10))
            diamond.addLine(to: CGPoint(x: x, y: y - 6)); diamond.addLine(to: CGPoint(x: x - 4, y: y - 10)); diamond.closeSubpath()
            context.fill(diamond, with: .color(BridgeTheme.warning))
            let label = reroute.kind == .stepsAdded ? "+\(reroute.count)" : "−\(reroute.count)"
            context.draw(Text(label).font(.system(size: 8, weight: .semibold)).foregroundColor(BridgeTheme.warning),
                         at: CGPoint(x: x + 10, y: y - 10), anchor: .leading)
        }
    }

    private static func drawDestination(_ context: GraphicsContext, x: Double, y: Double, done: Bool, tint: Color, ink: Color) {
        context.stroke(Path(ellipseIn: CGRect(x: x - 8, y: y - 8, width: 16, height: 16)), with: .color(done ? tint : ink), lineWidth: 1.2)
        if done {
            var check = Path(); check.move(to: CGPoint(x: x - 3, y: y)); check.addLine(to: CGPoint(x: x - 0.8, y: y + 2.4)); check.addLine(to: CGPoint(x: x + 3.4, y: y - 2.6))
            context.stroke(check, with: .color(.white), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}

/// How a statement is known: a filled dot for something observed, a ring for
/// something the agent declared, a dashed ring for arithmetic.
struct EvidenceGlyph: View {
    var evidence: RouteStatus.Evidence
    var tint: Color

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(x: 2, y: 2, width: size.width - 4, height: size.height - 4)
            switch evidence {
            case .observed: context.fill(Path(ellipseIn: rect), with: .color(tint))
            case .declared: context.stroke(Path(ellipseIn: rect), with: .color(tint), lineWidth: 1.5)
            case .estimated: context.stroke(Path(ellipseIn: rect), with: .color(tint), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The goal's token budget as the provider reports it, with the recent rate's
/// projection in words. Never summed or re-derived: both numbers are the provider's.
struct BudgetGauge: View {
    var used: Int
    var budget: Int
    var projection: ArrivalRange?

    var body: some View {
        let fraction = min(1, max(0, Double(used) / Double(budget)))
        HStack(spacing: 6) {
            Text("Budget").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(fraction > 0.85 ? BridgeTheme.warning : BridgeTheme.brand).frame(width: 90 * fraction)
            }
            .frame(width: 90, height: 4)
            Text("\(Int((fraction * 100).rounded()))% used").font(BridgeFont.micro.monospacedDigit()).foregroundStyle(BridgeTheme.textSecondary)
            if let projection {
                let low = projection.low.timeIntervalSinceNow, high = projection.high.timeIntervalSinceNow
                Text(abs(high - low) < 60 ? "· lasts about \(LiveReading.duration(low))" : "· lasts \(LiveReading.duration(low))–\(LiveReading.duration(high))")
                    .font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
            }
        }
        .help(projection?.explanation ?? "The goal's token budget as the provider reports it")
        .accessibilityElement(children: .combine)
    }
}
