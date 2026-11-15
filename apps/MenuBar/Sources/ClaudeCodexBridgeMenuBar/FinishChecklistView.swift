import BridgeCore
import SwiftUI

/// What a session's own records show once its latest turn has stopped writing.
/// Collapsed to one line until asked; each row that rests on a record opens it.
/// Glyphs differ by tone as well as colour, so nothing depends on colour alone.
struct FinishChecklistView: View {
    var lane: LiveTailLane
    var now: Date
    var open: (LiveMoment) -> Void
    @State private var expanded = ProcessInfo.processInfo.environment["BRIDGE_CHECKLIST_OPEN"] == "1"  // preview-only: lets screenshots show the list

    var body: some View {
        if let list = FinishChecklist.build(moments: lane.moments, now: now) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Button { withAnimation(BridgeTheme.reduceMotion ? nil : .easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                        HStack(spacing: 5) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                            Text("What the record shows").font(BridgeFont.captionMedium)
                            Text(summary(list)).font(BridgeFont.caption)
                                .foregroundStyle(list.needsAttention > 0 ? BridgeTheme.warning : BridgeTheme.textTertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(BridgeTheme.textSecondary)
                    .accessibilityLabel("What the record shows, \(summary(list))")
                    .accessibilityHint(expanded ? "Collapse" : "Expand")
                    InfoButton(title: "What the record shows",
                               text: "Facts from this session's own records once the latest turn stopped writing: how it ended, calls with no result, failures with no later call of the same kind, files changed, and whether a test run came after the last edit. It is not a verdict. A passing test run is the recorded outcome of a command, not proof the work is correct, and the list says so where parts of the history weren't followed.")
                    Spacer(minLength: 0)
                }
                if expanded {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(list.rows) { row in rowView(row) }
                    }
                    .padding(.leading, 13)
                }
            }
        }
    }

    private func summary(_ list: FinishChecklist) -> String {
        list.needsAttention == 0 ? "nothing flagged" : "\(list.needsAttention) to check"
    }

    @ViewBuilder private func rowView(_ row: FinishChecklist.Row) -> some View {
        let moment = row.momentID.flatMap { id in lane.moments.first { $0.id == id } }
        let content = HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: glyph(row.tone)).font(.system(size: 9, weight: .semibold)).foregroundStyle(tint(row.tone))
            VStack(alignment: .leading, spacing: 1) {
                Text(row.text).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                if let detail = row.detail {
                    Text(detail).font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        if let moment {
            Button { open(moment) } label: { content.contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Open the record this rests on")
                .accessibilityLabel(label(row)).accessibilityHint("Opens the record this rests on")
        } else {
            content.accessibilityElement(children: .combine).accessibilityLabel(label(row))
        }
    }

    private func label(_ row: FinishChecklist.Row) -> String {
        let tone = row.tone == .attention ? "To check: " : row.tone == .unknown ? "Not known: " : ""
        return tone + row.text + (row.detail.map { ". \($0)" } ?? "")
    }

    private func glyph(_ tone: FinishChecklist.Tone) -> String {
        switch tone {
        case .clear: return "checkmark.circle"
        case .attention: return "exclamationmark.circle"
        case .unknown: return "questionmark.circle"
        }
    }

    private func tint(_ tone: FinishChecklist.Tone) -> Color {
        switch tone {
        case .clear: return BridgeTheme.success
        case .attention: return BridgeTheme.warning
        case .unknown: return BridgeTheme.textTertiary
        }
    }
}
