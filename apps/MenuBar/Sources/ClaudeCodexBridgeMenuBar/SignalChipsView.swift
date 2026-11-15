import BridgeCore
import SwiftUI

/// Which kinds of telemetry a followed session has actually produced, and which
/// this provider doesn't write at all. The same row is drawn for Claude Code
/// and Codex so the two can be compared at a glance.
///
/// Filled: appeared in the followed records. Hollow: the provider writes it but
/// none appeared. Dashed: the provider doesn't write it.
struct SignalChipsView: View {
    var lane: LiveTailLane

    var body: some View {
        let states = TelemetryCoverage.states(for: lane)
        ViewThatFits(in: .horizontal) {
            row(states, titles: true)
            row(states, titles: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary(states))
    }

    private func row(_ states: [TelemetryCoverage.SignalState], titles: Bool) -> some View {
        HStack(spacing: titles ? 9 : 6) {
            ForEach(states) { state in
                HStack(spacing: 4) {
                    Marker(seen: state.seen, tint: BridgeTheme.color(forParticipant: lane.provider.rawValue)).frame(width: 9, height: 9)
                    if titles {
                        Text(state.signal.title).font(BridgeFont.micro)
                            .foregroundStyle(state.seen == .seen ? BridgeTheme.textSecondary : BridgeTheme.textTertiary)
                            .strikethrough(state.seen == .notRecorded, color: BridgeTheme.textTertiary.opacity(0.6))
                    }
                }
                .help(help(state))
            }
        }
        .lineLimit(1)
    }

    private func help(_ state: TelemetryCoverage.SignalState) -> String {
        let provider = lane.provider == .claude ? "Claude Code" : "Codex"
        switch state.seen {
        case .seen: return "\(state.signal.meaning). Seen in the records being followed. \(state.entry.note)."
        case .notSeen: return "\(state.signal.meaning). \(provider) writes this, but none appeared in the part of the history being followed. \(state.entry.note)."
        case .notRecorded: return "\(state.signal.meaning). \(provider) doesn't write this to its session files. \(state.entry.note)."
        }
    }

    private func summary(_ states: [TelemetryCoverage.SignalState]) -> String {
        let seen = states.filter { $0.seen == .seen }.map(\.signal.title)
        let missing = states.filter { $0.seen == .notRecorded }.map(\.signal.title)
        var text = "Telemetry seen: \(seen.isEmpty ? "none yet" : seen.joined(separator: ", "))"
        if !missing.isEmpty { text += ". Not recorded by this tool: \(missing.joined(separator: ", "))" }
        return text
    }

    private struct Marker: View {
        var seen: TelemetryCoverage.Seen
        var tint: Color

        var body: some View {
            Canvas { context, size in
                let rect = CGRect(x: 1.5, y: 1.5, width: size.width - 3, height: size.height - 3)
                switch seen {
                case .seen: context.fill(Path(ellipseIn: rect), with: .color(tint))
                case .notSeen: context.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(0.7)), lineWidth: 1.2)
                case .notRecorded: context.stroke(Path(ellipseIn: rect), with: .color(BridgeTheme.textTertiary), style: StrokeStyle(lineWidth: 1, dash: [1.5, 1.5]))
                }
            }
        }
    }
}
