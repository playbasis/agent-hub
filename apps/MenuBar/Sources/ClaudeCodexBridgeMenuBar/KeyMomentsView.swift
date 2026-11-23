import BridgeCore
import SwiftUI

/// Moments from the live trace worth reading about, for Claude Code and Codex
/// sessions in one list. Observed items carry a filled dot; items the agent
/// declared (its plan, its goal) carry a ring.
struct KeyMomentsView: View {
    var lanes: [LiveTailLane]
    var titles: [String: String]
    var open: (KeyMoment) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            let moments = KeyMoments.moments(lanes: lanes, titles: titles, now: context.date)
            if !moments.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Key moments").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
                        Text("live · last 30 min").font(BridgeFont.micro).foregroundStyle(BridgeTheme.brand)
                        Spacer()
                        InfoButton(title: "Key moments", text: "Moments from each session's own records that are worth a look: repeated failures, what was recorded after them (order only, never a claimed fix), hand-offs the tool recorded, changes to the agent's plan, questions and the goal's status. A filled dot was observed in a record; a ring was declared by the agent.")
                    }
                    ForEach(moments.prefix(8)) { moment in
                        Button { open(moment) } label: { row(moment, now: context.date) }
                            .buttonStyle(HoverRowButtonStyle())
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
                .padding(14)
                .background(BridgeTheme.surface, in: RoundedRectangle(cornerRadius: BridgeTheme.radiusCard, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: BridgeTheme.radiusCard, style: .continuous).strokeBorder(BridgeTheme.surfaceBorder, lineWidth: 1))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Key moments")
            }
        }
    }

    private func row(_ moment: KeyMoment, now: Date) -> some View {
        HStack(alignment: .top, spacing: 8) {
            EvidenceGlyph(evidence: moment.evidence, tint: BridgeTheme.color(forParticipant: moment.provider.rawValue)).frame(width: 11, height: 11).padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(moment.headline).font(BridgeFont.secondary).foregroundStyle(tint(moment.kind)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let detail = moment.detail { Text(detail).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(1) }
            }
            Spacer(minLength: 6)
            Text(LiveReading.duration(now.timeIntervalSince(moment.at)) + " ago").font(BridgeFont.micro.monospacedDigit()).foregroundStyle(BridgeTheme.textTertiary)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .help(moment.evidence == .declared ? "Declared by the agent in its own plan or goal" : "Observed in the session's own records")
    }

    private func tint(_ kind: KeyMoment.Kind) -> Color {
        switch kind {
        case .failures, .denied: return BridgeTheme.danger
        case .interrupted, .goalStatus: return BridgeTheme.warning
        case .question: return BridgeTheme.brand
        default: return BridgeTheme.textPrimary
        }
    }
}
