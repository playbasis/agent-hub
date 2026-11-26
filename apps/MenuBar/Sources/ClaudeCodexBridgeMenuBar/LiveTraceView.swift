import BridgeCore
import AppKit
import SwiftUI

/// One agent's recent recorded events on a time axis, oldest at the left and
/// "now" at the right. Every mark is something the provider's own file says
/// happened, drawn where it says it happened. The lane makes no claim about
/// progress, success of a task, or whether anything is running.
struct TraceLaneView: View {
    enum Style { case full, compact }

    var lane: LiveTailLane
    /// The newest time this lane's file was looked at, read at each redraw.
    var checkedAt: () -> Date? = { nil }
    var style: Style
    var window: TraceWindow
    /// Opens the turn a mark belongs to.
    var inspect: (LiveMoment) -> Void
    /// Used when a click lands on empty lane.
    var fallback: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liveContentVisible) private var visible
    @State private var width: CGFloat = 0
    @State private var interaction = TraceInteraction()
    @FocusState private var focused: Bool
    /// The lane took focus from a click, which already shows its selection;
    /// the focus outline is for keyboard users.
    @State private var focusedByPointer = false

    struct Metrics {
        var rows: Int, height: Double, baselineY: Double, barHeight: Double, barGap: Double, glyphY: Double, glyphSize: Double
        static let full = Metrics(rows: 2, height: 32, baselineY: 21, barHeight: 6, barGap: 2, glyphY: 27.5, glyphSize: 6)
        static let compact = Metrics(rows: 1, height: 18, baselineY: 11, barHeight: 5, barGap: 1, glyphY: 15, glyphSize: 4)
        /// Top of the area the bars can occupy.
        var barsTop: Double { baselineY - 4 - barHeight * Double(rows) - barGap * Double(rows - 1) }
    }
    private var metrics: Metrics { style == .full ? .full : .compact }

    var body: some View {
        Group {
            if reduceMotion || !visible {
                content(at: checkedAt() ?? lane.lastCheckedAt ?? Date())
            } else {
                // The axis moves in small steps, never per frame, and only as
                // often as it has actually moved a visible distance.
                TimelineView(.periodic(from: .now, by: TraceLayout.redrawInterval(window: window, width: Double(width)))) { context in
                    content(at: context.date)
                }
            }
        }
        .background(GeometryReader { proxy in
            Color.clear.onAppear { width = proxy.size.width }.onChange(of: proxy.size.width) { width = $0 }
        })
    }

    // MARK: Content

    @ViewBuilder private func content(at date: Date) -> some View {
        let drawNow = interaction.frozenAt ?? date
        let marks = TraceLayout.marks(moments: lane.moments, now: drawNow, window: window, width: Double(width), maximumRows: metrics.rows)
        let shown = interaction.shownID
        let selectedMark = marks.first { $0.id == shown }
        let readings = laneWithCurrentCheckTime.observations(now: date)
        let caption = selectedMark?.description(now: drawNow) ?? readingText(readings)
        VStack(alignment: .leading, spacing: 3) {
            Canvas { context, size in
                Self.draw(context, size: size, marks: marks, metrics: metrics, selected: shown, window: window, now: drawNow)
            }
            .frame(height: metrics.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): interaction.pointerMoved(over: Self.nearest(marks, to: point.x)?.id, at: date)
                case .ended: interaction.pointerLeft()
                }
            }
            .onTapGesture { point in
                focusedByPointer = true
                if let hit = Self.nearest(marks, to: point.x) { interaction.select(hit.id); inspect(hit.moment) } else { fallback() }
            }
            .focusable()
            .quietFocusRing()
            .focused($focused)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(BridgeTheme.brand.opacity(0.7), lineWidth: 1)
                .opacity(focused && !focusedByPointer ? 1 : 0).allowsHitTesting(false))
            .onChange(of: focused) { isFocused in
                if !isFocused { focusedByPointer = false }
                interaction.focusChanged(isFocused, newestMarkID: marks.last?.id, at: date)
            }
            .onMoveCommand { direction in
                switch direction {
                case .left: interaction.step(.older, among: marks.map(\.id))
                case .right: interaction.step(.newer, among: marks.map(\.id))
                default: break
                }
            }
            .onCommand(#selector(NSResponder.insertNewline(_:))) {
                if let mark = marks.first(where: { $0.id == interaction.selectedID }) { inspect(mark.moment) }
            }
            .onExitCommand { focused = false }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary(marks: marks, readings: readings, now: drawNow))
            .accessibilityChildren {
                // Per-mark elements are only worth building for a screen reader.
                if NSWorkspace.shared.isVoiceOverEnabled {
                    VStack {
                        ForEach(marks.suffix(40)) { mark in
                            Button(mark.description(now: drawNow)) { inspect(mark.moment) }
                        }
                    }
                }
            }
            if style == .full {
                HStack(spacing: 8) {
                    Text(caption).font(BridgeFont.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 14, alignment: .topLeading)
                        .foregroundStyle(selectedMark == nil ? BridgeTheme.textSecondary : BridgeTheme.textPrimary)
                        .help(caption)
                    Spacer(minLength: 6)
                    if interaction.frozenAt != nil {
                        let fresh = interaction.newCount(in: lane.moments)
                        Button { interaction.catchUp() } label: {
                            Text(fresh == 0 ? "Paused" : "Paused · \(fresh) new").font(BridgeFont.micro)
                        }
                        .buttonStyle(.plain).foregroundStyle(BridgeTheme.brand)
                        .help("The lane is paused while you look at it. Click to catch up.")
                    } else {
                        Text("\(window.title) ago → now").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                    }
                }
                if let notice = lane.coverageNotice {
                    Text(notice).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                }
            }
        }
        .help(style == .compact ? [caption, lane.coverageNotice].compactMap { $0 }.joined(separator: " ") : "")
    }

    private var laneWithCurrentCheckTime: LiveTailLane {
        var current = lane
        current.lastCheckedAt = checkedAt() ?? lane.lastCheckedAt
        return current
    }

    private func readingText(_ readings: [LiveReading.Observation]) -> String {
        readings.prefix(2).map(\.text).joined(separator: " · ")
    }

    private func accessibilitySummary(marks: [TraceMark], readings: [LiveReading.Observation], now: Date) -> String {
        let failed = marks.filter { $0.glyph == .failed }.count
        var text = "Recorded activity over the last \(window.title): \(marks.count) \(marks.count == 1 ? "event" : "events")"
        if failed > 0 { text += ", \(failed) failed" }
        if let last = readingText(readings) as String?, !last.isEmpty { text += ". " + last }
        if let notice = lane.coverageNotice { text += ". " + notice }
        return text
    }

    // MARK: Hit testing

    /// The mark nearest to a horizontal position, within a few points.
    static func nearest(_ marks: [TraceMark], to x: Double) -> TraceMark? {
        let reach = 5.0
        return marks
            .map { mark -> (TraceMark, Double) in
                let distance = x < mark.x ? mark.x - x : (x > mark.x + mark.width ? x - (mark.x + mark.width) : 0)
                return (mark, distance)
            }
            .filter { $0.1 <= reach }
            // Prefer a mark under the pointer, then the shortest, then the newest.
            .min { ($0.1, $0.0.width, -$0.0.moment.startedAt.timeIntervalSince1970) < ($1.1, $1.0.width, -$1.0.moment.startedAt.timeIntervalSince1970) }?.0
    }

    // MARK: Drawing

    private static func color(for mark: TraceMark) -> Color {
        switch mark.moment.kind {
        case .modelStep: return BridgeTheme.textSecondary
        case .request, .question: return BridgeTheme.brand
        case .tool, .fileChange, .handoff, .helperJoined: return BridgeTheme.category(mark.categoryName)
        default: return BridgeTheme.textSecondary
        }
    }

    static func draw(_ context: GraphicsContext, size: CGSize, marks: [TraceMark], metrics m: Metrics,
                             selected: String?, window: TraceWindow, now: Date) {
        let width = size.width
        let baseline = m.baselineY
        // Baseline: solid up to the newest record, dashed after it.
        let lastX = TraceLayout.lastRecordX(marks: marks).map { min($0, width) } ?? 0
        let ink = BridgeTheme.textTertiary
        // The line starts where the records do: nothing is drawn before an agent
        // began, unless its first mark is cut off by the window's left edge.
        let firstX = marks.first.map { $0.clippedLeft ? 0 : max(0, $0.x) } ?? 0
        if lastX > firstX {
            var solid = Path(); solid.move(to: CGPoint(x: firstX, y: baseline)); solid.addLine(to: CGPoint(x: lastX, y: baseline))
            context.stroke(solid, with: .color(ink), lineWidth: 1)
        }
        if lastX < width, !marks.isEmpty || firstX == 0 {
            var dashed = Path(); dashed.move(to: CGPoint(x: lastX, y: baseline)); dashed.addLine(to: CGPoint(x: width, y: baseline))
            context.stroke(dashed, with: .color(ink), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        var edge = Path(); edge.move(to: CGPoint(x: width - 0.5, y: baseline - 4)); edge.addLine(to: CGPoint(x: width - 0.5, y: baseline + 4))
        context.stroke(edge, with: .color(ink), lineWidth: 1)

        for mark in marks {
            let tint = color(for: mark)
            let x = mark.x, w = mark.width
            switch mark.shape {
            case .bar:
                let row = Double(mark.row)
                let top = baseline - 4 - m.barHeight * (row + 1) - m.barGap * row
                let rect = CGRect(x: x, y: top, width: w, height: m.barHeight)
                let path = Path(roundedRect: rect, cornerRadius: 2)
                if mark.extendsToNow {
                    context.fill(path, with: .color(tint.opacity(0.16)))
                    context.stroke(path, with: .color(tint), lineWidth: 1)
                } else {
                    context.fill(path, with: .color(tint.opacity(mark.moment.outcome == .failed ? 0.95 : 0.8)))
                }
            case .dot:
                context.fill(Path(ellipseIn: CGRect(x: x, y: baseline - 2, width: 4, height: 4)), with: .color(tint))
            case .tick:
                var tick = Path(); tick.move(to: CGPoint(x: x + w / 2, y: baseline - 7)); tick.addLine(to: CGPoint(x: x + w / 2, y: baseline + 3))
                context.stroke(tick, with: .color(tint), lineWidth: 1.5)
            case .marker:
                // The agent re-declared its route: a small hollow diamond.
                let cx = x + w / 2, cy = baseline
                var diamond = Path()
                diamond.move(to: CGPoint(x: cx, y: cy - 3.5)); diamond.addLine(to: CGPoint(x: cx + 3.5, y: cy))
                diamond.addLine(to: CGPoint(x: cx, y: cy + 3.5)); diamond.addLine(to: CGPoint(x: cx - 3.5, y: cy)); diamond.closeSubpath()
                context.stroke(diamond, with: .color(BridgeTheme.textSecondary), lineWidth: 1)
            case .gap:
                let rect = CGRect(x: x, y: baseline - 3, width: max(w, 4), height: 6)
                context.fill(Path(rect), with: .color(ink.opacity(0.45)))
            }
            if let glyph = mark.glyph, mark.shape != .gap {
                drawGlyph(context, glyph, center: CGPoint(x: min(max(x + w / 2, 4), width - 4), y: m.glyphY), size: m.glyphSize)
            }
            if mark.id == selected {
                let top = m.barsTop - 2
                let rect = CGRect(x: x - 2, y: top, width: max(w, 4) + 4, height: baseline + 6 - top)
                context.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(BridgeTheme.brand), lineWidth: 1)
            }
        }
    }

    private static func drawGlyph(_ context: GraphicsContext, _ glyph: TraceMark.Glyph, center c: CGPoint, size s: Double) {
        let h = s / 2
        var path = Path()
        switch glyph {
        case .failed:
            path.move(to: CGPoint(x: c.x - h, y: c.y - h)); path.addLine(to: CGPoint(x: c.x + h, y: c.y + h))
            path.move(to: CGPoint(x: c.x + h, y: c.y - h)); path.addLine(to: CGPoint(x: c.x - h, y: c.y + h))
            context.stroke(path, with: .color(BridgeTheme.danger), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        case .denied:
            path.addEllipse(in: CGRect(x: c.x - h, y: c.y - h, width: s, height: s))
            path.move(to: CGPoint(x: c.x - h, y: c.y + h)); path.addLine(to: CGPoint(x: c.x + h, y: c.y - h))
            context.stroke(path, with: .color(BridgeTheme.warning), lineWidth: 1.2)
        case .interrupted:
            path.move(to: CGPoint(x: c.x - 1.3, y: c.y - h)); path.addLine(to: CGPoint(x: c.x - 1.3, y: c.y + h))
            path.move(to: CGPoint(x: c.x + 1.3, y: c.y - h)); path.addLine(to: CGPoint(x: c.x + 1.3, y: c.y + h))
            context.stroke(path, with: .color(BridgeTheme.warning), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        case .question:
            context.draw(Text("?").font(.system(size: s + 3, weight: .bold)).foregroundColor(BridgeTheme.brand), at: c)
        }
    }
}
