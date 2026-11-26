import BridgeCore
import SwiftUI

/// One job on one time axis: the lead agent and its helpers as stacked lanes,
/// with an arc wherever the provider recorded one agent passing work to another.
/// Lanes keep their provider's colour, so Claude Code and Codex agents in the
/// same job (or side by side across jobs) read with the same visual grammar.
struct JobTraceView: View {
    struct Entry: Identifiable {
        var lane: LiveTailLane
        var title: String
        var agent: LiveWork.Agent
        var id: String { lane.sessionID }
    }

    var entries: [Entry]
    var checkedAt: (String) -> Date?
    var window: TraceWindow
    var open: (LiveWork.Agent, LiveMoment) -> Void
    var fallback: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liveContentVisible) private var visible
    @State private var width: CGFloat = 0
    @State private var interaction = TraceInteraction()
    @FocusState private var focused: Bool
    @State private var focusedByPointer = false

    private static let gutter = 88.0
    private static let gap = 4.0

    private func metrics(_ index: Int) -> TraceLaneView.Metrics { index == 0 ? .full : .compact }

    private var offsets: [Double] {
        var y = 0.0
        return entries.indices.map { index in
            defer { y += metrics(index).height + Self.gap }
            return y
        }
    }

    private var totalHeight: Double { (offsets.last ?? 0) + metrics(entries.count - 1).height }

    var body: some View {
        Group {
            if reduceMotion || !visible {
                content(at: entries.first.flatMap { checkedAt($0.id) } ?? Date())
            } else {
                TimelineView(.periodic(from: .now, by: TraceLayout.redrawInterval(window: window, width: Double(width) - Self.gutter))) { context in
                    content(at: context.date)
                }
            }
        }
        .background(GeometryReader { proxy in
            Color.clear.onAppear { width = proxy.size.width }.onChange(of: proxy.size.width) { width = $0 }
        })
    }

    @ViewBuilder private func content(at date: Date) -> some View {
        let drawNow = interaction.frozenAt ?? date
        let laneWidth = max(0, Double(width) - Self.gutter)
        let marks = entries.indices.map { index in
            TraceLayout.marks(moments: entries[index].lane.moments, now: drawNow, window: window, width: laneWidth, maximumRows: metrics(index).rows)
        }
        let links = TraceLinks.links(lanes: entries.indices.map { (entries[$0].lane.sessionID, marks[$0]) })
        let shown = interaction.shownID
        let lead = entries.first
        let readings: [LiveReading.Observation] = {
            guard var copy = lead?.lane else { return [] }
            copy.lastCheckedAt = lead.flatMap { checkedAt($0.id) } ?? copy.lastCheckedAt
            return copy.observations(now: date)
        }()
        let selected = shown.flatMap { Self.split($0) }
        let caption: String = {
            if let selected, selected.lane < entries.count, let mark = marks[selected.lane].first(where: { $0.id == selected.mark }) {
                return "\(entries[selected.lane].title): \(mark.description(now: drawNow))"
            }
            return readings.prefix(2).map(\.text).joined(separator: " · ")
        }()
        let offsets = self.offsets
        VStack(alignment: .leading, spacing: 3) {
            Canvas { context, size in
                Self.draw(context, size: size, entries: entries, marks: marks, links: links, offsets: offsets, laneWidth: laneWidth,
                          selected: selected, window: window, now: drawNow)
            }
            .frame(height: totalHeight)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    interaction.pointerMoved(over: hit(at: point, marks: marks, offsets: offsets), at: date)
                case .ended: interaction.pointerLeft()
                }
            }
            .onTapGesture { point in
                if let id = hit(at: point, marks: marks, offsets: offsets), let target = Self.split(id), target.lane < entries.count,
                   let mark = marks[target.lane].first(where: { $0.id == target.mark }) {
                    interaction.select(id)
                    open(entries[target.lane].agent, mark.moment)
                } else { fallback() }
            }
            .simultaneousGesture(TapGesture().onEnded { focusedByPointer = true })
            .focusable()
            .quietFocusRing()
            .focused($focused)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(BridgeTheme.brand.opacity(0.7), lineWidth: 1)
                .opacity(focused && !focusedByPointer ? 1 : 0).allowsHitTesting(false))
            .onChange(of: focused) { isFocused in
                if !isFocused { focusedByPointer = false }
                interaction.focusChanged(isFocused, newestMarkID: Self.join(0, marks.first?.last?.id), at: date)
            }
            .onMoveCommand { direction in
                let flat = marks.indices.flatMap { lane in marks[lane].map { Self.join(lane, $0.id) } }
                switch direction {
                case .left: interaction.step(.older, among: flat)
                case .right: interaction.step(.newer, among: flat)
                default: break
                }
            }
            .onCommand(#selector(NSResponder.insertNewline(_:))) {
                if let id = interaction.selectedID, let target = Self.split(id), target.lane < entries.count,
                   let mark = marks[target.lane].first(where: { $0.id == target.mark }) { open(entries[target.lane].agent, mark.moment) }
            }
            .onExitCommand { focused = false }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary(marks: marks, links: links, caption: caption))
            HStack(spacing: 8) {
                Text(caption).font(BridgeFont.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 14, alignment: .topLeading)
                    .foregroundStyle(selected == nil ? BridgeTheme.textSecondary : BridgeTheme.textPrimary).help(caption)
                Spacer(minLength: 6)
                if interaction.frozenAt != nil {
                    let fresh = entries.reduce(0) { $0 + interaction.newCount(in: $1.lane.moments) }
                    Button { interaction.catchUp() } label: { Text(fresh == 0 ? "Paused" : "Paused · \(fresh) new").font(BridgeFont.micro) }
                        .buttonStyle(.plain).foregroundStyle(BridgeTheme.brand)
                        .help("The trace is paused while you look at it. Click to catch up.")
                } else {
                    Text("\(window.title) ago → now").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
        }
    }

    // MARK: Hit testing

    private static let separator = "\u{1F}"
    static func join(_ lane: Int, _ mark: String?) -> String { "\(lane)\(separator)\(mark ?? "")" }
    static func split(_ id: String) -> (lane: Int, mark: String)? {
        let parts = id.components(separatedBy: separator)
        guard parts.count == 2, let lane = Int(parts[0]), !parts[1].isEmpty else { return nil }
        return (lane, parts[1])
    }

    private func hit(at point: CGPoint, marks: [[TraceMark]], offsets: [Double]) -> String? {
        guard point.x >= Self.gutter else { return nil }
        guard let lane = entries.indices.last(where: { point.y >= offsets[$0] - Self.gap / 2 }), lane < marks.count else { return nil }
        guard let mark = TraceLaneView.nearest(marks[lane], to: point.x - Self.gutter) else { return nil }
        return Self.join(lane, mark.id)
    }

    private func accessibilitySummary(marks: [[TraceMark]], links: [TraceLink], caption: String) -> String {
        let agents = entries.map(\.title).joined(separator: ", ")
        let events = marks.reduce(0) { $0 + $1.count }
        var text = "Job trace over the last \(window.title) for \(entries.count) agents: \(agents). \(events) recorded events"
        if !links.isEmpty { text += ", \(links.count) hand-offs between agents" }
        if !caption.isEmpty { text += ". " + caption }
        return text
    }

    // MARK: Drawing

    private static func draw(_ context: GraphicsContext, size: CGSize, entries: [Entry], marks: [[TraceMark]], links: [TraceLink],
                             offsets: [Double], laneWidth: Double, selected: (lane: Int, mark: String)?, window: TraceWindow, now: Date) {
        for index in entries.indices {
            let m: TraceLaneView.Metrics = index == 0 ? .full : .compact
            let y = offsets[index]
            // Label: the provider's colour, then a short name.
            let tint = BridgeTheme.color(forParticipant: entries[index].lane.provider.rawValue)
            context.fill(Path(ellipseIn: CGRect(x: 0, y: y + m.baselineY - 3, width: 6, height: 6)), with: .color(tint))
            let title = entries[index].title
            let label = index == 0 ? "Lead" : title.count > 13 ? String(title.prefix(12)) + "…" : title
            context.draw(Text(label).font(.system(size: 10, weight: .medium)).foregroundColor(BridgeTheme.textSecondary),
                         at: CGPoint(x: 11, y: y + m.baselineY), anchor: .leading)
            var lane = context
            lane.translateBy(x: gutter, y: y)
            TraceLaneView.draw(lane, size: CGSize(width: laneWidth, height: m.height), marks: marks[index], metrics: m,
                               selected: selected?.lane == index ? selected?.mark : nil, window: window, now: now)
        }
        // Hand-offs: a curve from where one agent passed work to where the
        // receiving agent's own records begin.
        for link in links {
            let from = CGPoint(x: gutter + link.fromX, y: offsets[link.fromLane] + (link.fromLane == 0 ? TraceLaneView.Metrics.full.baselineY : TraceLaneView.Metrics.compact.baselineY))
            let to = CGPoint(x: gutter + link.toX, y: offsets[link.toLane] + (link.toLane == 0 ? TraceLaneView.Metrics.full.baselineY : TraceLaneView.Metrics.compact.baselineY))
            let tint = BridgeTheme.color(forParticipant: entries[link.fromLane].lane.provider.rawValue)
            var curve = Path()
            curve.move(to: from)
            let mid = (from.y + to.y) / 2
            curve.addCurve(to: to, control1: CGPoint(x: from.x, y: mid), control2: CGPoint(x: to.x, y: mid))
            context.stroke(curve, with: .color(tint.opacity(0.18)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            context.stroke(curve, with: .color(tint.opacity(0.85)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            context.fill(Path(ellipseIn: CGRect(x: to.x - 3, y: to.y - 3, width: 6, height: 6)), with: .color(tint))
        }
    }
}
