import AppKit
import BridgeCore
import SwiftUI

/// A finished (or running) goal drawn the way the live view draws it: one lane
/// per session on a shared time axis, one bar per saved turn, in provider
/// colours, with failures marked by a glyph as well as a colour. Quiet
/// stretches are shortened and named. Selecting a bar selects that turn in the
/// list and detail beside it; stepping and playback walk the turns in recorded
/// order. It reads only what is already in the replay snapshot.
struct ReplayRecordingView: View {
    var recording: ReplayRecording
    var titles: [String: String]
    var selectedRowID: String?
    var busy: Bool
    var select: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var hovered: ReplayRecording.Bar?
    @State private var playing = false
    @FocusState private var focused: Bool

    private static let gutter = 92.0
    private static let laneHeight = 20.0
    private static let laneGap = 5.0
    private static let axisHeight = 16.0

    private var plotWidth: Double { max(0, Double(width) - Self.gutter) }
    private var plotHeight: Double {
        Double(recording.lanes.count) * (Self.laneHeight + Self.laneGap) + Self.axisHeight
    }

    private func title(_ lane: ReplayRecording.Lane) -> String {
        if lane.isRoot { return "Lead" }
        return titles[lane.sessionID] ?? ActivityTitles.providerName(lane.provider) + " helper"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Recording").font(BridgeFont.secondaryMedium)
                InfoButton(title: "About the recording", text: "Each bar is one saved turn, from its recorded start to its recorded end; a turn with no recorded end is a dot. Lanes are sessions, in provider colours. Quiet stretches longer than ten minutes are shortened, so the width is not a clock. A cross marks a turn the provider recorded as failed. Overlapping bars are concurrent work; overlap does not show that one caused another. Turns with no recorded start are left out and counted.")
                Spacer(minLength: 0)
                controls
            }
            Text(caption).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            plot
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: plotHeight)
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { width = proxy.size.width }.onChange(of: proxy.size.width) { width = $0 }
                })
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .task(id: playing) { await play() }
        .onDisappear { playing = false }
    }

    private var caption: String {
        if let bar = hovered, let lane = recording.lanes.first(where: { $0.bars.contains(bar) }) {
            return recording.description(of: bar, laneTitle: title(lane))
        }
        if let id = selectedRowID, let bar = recording.orderedBars.first(where: { $0.rowID == id }),
           let lane = recording.lanes.first(where: { $0.bars.contains(bar) }) {
            return recording.description(of: bar, laneTitle: title(lane))
        }
        return recording.summary
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button { step(forward: false) } label: { Image(systemName: "backward.frame") }
                .accessibilityLabel("Previous turn").help("Previous turn in recorded order")
                .disabled(busy || recording.neighbour(of: selectedRowID, forward: false) == nil)
            Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                .accessibilityLabel(playing ? "Pause playback" : "Play through the recorded turns")
                .help(playing ? "Pause" : "Step through the turns in recorded order. Reads saved history only.")
                .disabled(recording.isEmpty)
            Button { step(forward: true) } label: { Image(systemName: "forward.frame") }
                .accessibilityLabel("Next turn").help("Next turn in recorded order")
                .disabled(busy || recording.neighbour(of: selectedRowID, forward: true) == nil)
        }.buttonStyle(BridgeIconButtonStyle())
    }

    private func step(forward: Bool) {
        guard let next = recording.neighbour(of: selectedRowID, forward: forward) else { return }
        select(next.rowID)
    }

    /// Advances one turn at a time, waiting while a turn's detail is loading.
    private func play() async {
        guard playing else { return }
        if selectedRowID == nil, let first = recording.orderedBars.first { select(first.rowID) }
        while !Task.isCancelled, playing {
            try? await Task.sleep(nanoseconds: reduceMotion ? 2_000_000_000 : 1_300_000_000)
            guard !Task.isCancelled, playing else { return }
            if busy { continue }
            guard let next = recording.neighbour(of: selectedRowID, forward: true) else { playing = false; return }
            select(next.rowID)
        }
    }

    @ViewBuilder private var plot: some View {
        let laneWidth = plotWidth
        ZStack(alignment: .topLeading) {
            ForEach(Array(recording.lanes.enumerated()), id: \.element.id) { index, lane in
                Text(title(lane)).font(BridgeFont.micro).foregroundStyle(BridgeTheme.color(for: lane.provider))
                    .lineLimit(1).frame(width: Self.gutter - 8, alignment: .leading)
                    .offset(y: Double(index) * (Self.laneHeight + Self.laneGap) + 3)
            }
            Canvas { context, size in
                Self.draw(context, size: size, recording: recording, selected: selectedRowID, hovered: hovered?.rowID)
            }
            .frame(width: laneWidth, height: plotHeight)
            .offset(x: Self.gutter)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = hit(point, width: laneWidth)
                case .ended: hovered = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                if let bar = hit(value.location, width: laneWidth), !busy { select(bar.rowID) }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording of \(recording.barCount) turns across \(recording.lanes.count) sessions. \(recording.summary)")
            .accessibilityHint("Use the previous and next turn buttons to move through the turns.")
            axisLabels(laneWidth)
        }
    }

    private func hit(_ point: CGPoint, width: Double) -> ReplayRecording.Bar? {
        guard width > 0 else { return nil }
        let lane = Int(point.y / (Self.laneHeight + Self.laneGap))
        let tolerance = 5.0 / width
        return recording.bar(near: Double(point.x) / width, lane: lane, tolerance: tolerance)
    }

    private func axisLabels(_ laneWidth: Double) -> some View {
        let y = Double(recording.lanes.count) * (Self.laneHeight + Self.laneGap)
        return ZStack(alignment: .topLeading) {
            if let start = recording.start {
                Text(start.formatted(.dateTime.day().month().hour().minute())).offset(x: Self.gutter)
            }
            if let end = recording.end, laneWidth > 220 {
                Text(end.formatted(.dateTime.day().month().hour().minute()))
                    .frame(width: laneWidth, alignment: .trailing).offset(x: Self.gutter)
            }
            ForEach(Array(recording.skips.enumerated()), id: \.offset) { _, skip in
                if laneWidth > 220 {
                    Text(LiveReading.duration(skip.duration)).foregroundStyle(BridgeTheme.textTertiary)
                        .offset(x: Self.gutter + skip.x * laneWidth - 12)
                }
            }
        }
        .font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
        .offset(y: y).accessibilityHidden(true)
    }

    // MARK: Drawing

    static func draw(_ context: GraphicsContext, size: CGSize, recording: ReplayRecording, selected: String?, hovered: String?) {
        let width = size.width
        guard width > 0 else { return }
        for (index, lane) in recording.lanes.enumerated() {
            let top = Double(index) * (laneHeight + laneGap)
            let mid = top + laneHeight / 2
            let tint = BridgeTheme.color(for: lane.provider)
            var rail = Path(); rail.move(to: CGPoint(x: 0, y: mid)); rail.addLine(to: CGPoint(x: width, y: mid))
            context.stroke(rail, with: .color(BridgeTheme.textTertiary.opacity(0.35)), lineWidth: 1)
            for bar in lane.bars {
                let x0 = bar.x0 * width
                let w = max((bar.x1 - bar.x0) * width, bar.end == nil ? 4 : 3)
                let isSelected = bar.rowID == selected, isHovered = bar.rowID == hovered
                if bar.end == nil {
                    // No recorded end: a dot, not an invented duration.
                    let rect = CGRect(x: x0 - 2, y: mid - 3, width: 6, height: 6)
                    if bar.status == .inProgress { context.stroke(Path(ellipseIn: rect), with: .color(tint), lineWidth: 1.2) }
                    else { context.fill(Path(ellipseIn: rect), with: .color(tint)) }
                } else {
                    let rect = CGRect(x: x0, y: top + 4, width: w, height: laneHeight - 8)
                    let path = Path(roundedRect: rect, cornerRadius: 2)
                    context.fill(path, with: .color(tint.opacity(bar.status == .failed ? 0.95 : (isHovered ? 0.85 : 0.6))))
                }
                if bar.status == .failed || bar.status == .interrupted {
                    let c = CGPoint(x: min(max(x0 + w / 2, 4), width - 4), y: top + 2)
                    var glyph = Path()
                    if bar.status == .failed {
                        glyph.move(to: CGPoint(x: c.x - 2.5, y: c.y - 2.5)); glyph.addLine(to: CGPoint(x: c.x + 2.5, y: c.y + 2.5))
                        glyph.move(to: CGPoint(x: c.x + 2.5, y: c.y - 2.5)); glyph.addLine(to: CGPoint(x: c.x - 2.5, y: c.y + 2.5))
                        context.stroke(glyph, with: .color(BridgeTheme.danger), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    } else {
                        glyph.move(to: CGPoint(x: c.x - 1.3, y: c.y - 2.5)); glyph.addLine(to: CGPoint(x: c.x - 1.3, y: c.y + 2.5))
                        glyph.move(to: CGPoint(x: c.x + 1.3, y: c.y - 2.5)); glyph.addLine(to: CGPoint(x: c.x + 1.3, y: c.y + 2.5))
                        context.stroke(glyph, with: .color(BridgeTheme.warning), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    }
                }
                if isSelected {
                    let rect = CGRect(x: x0 - 3, y: top + 1, width: w + 6, height: laneHeight - 2)
                    context.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(BridgeTheme.brand), lineWidth: 1.2)
                }
            }
        }
        // Shortened stretches: a dashed vertical break across all lanes.
        let height = Double(recording.lanes.count) * (laneHeight + laneGap)
        for skip in recording.skips {
            var cut = Path(); cut.move(to: CGPoint(x: skip.x * width, y: 0)); cut.addLine(to: CGPoint(x: skip.x * width, y: height - laneGap))
            context.stroke(cut, with: .color(BridgeTheme.textTertiary), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        }
    }
}
