import AppKit
import BridgeCore
import SwiftUI

/// The Journal's dated briefs: each one exactly as it was saved from a
/// project's brief, to read again or copy and share. Nothing is rebuilt.
struct SavedBriefsView: View {
    /// One project's briefs, or every project's when nil.
    var project: String?
    var openBrief: () -> Void
    @State private var entries: [BriefJournal.Entry] = []
    @State private var problem: String?
    @State private var tick = 0
    @State private var open: String?
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(BridgeTheme.brand)
                Text("Saved briefs").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                InfoButton(title: "Saved briefs", text: "A dated copy of a project's brief, saved with Save to journal on the brief. It is kept exactly as it read that day, so it can be shared or compared later without rebuilding it from records that have since moved on. Stored only on this Mac.")
                Spacer()
                Button("Go to project brief", action: openBrief).buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand))
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            if entries.isEmpty {
                Text(project == nil ? "No brief has been saved yet. Save one from a project's brief and it appears here with its date." : "No brief for this project has been saved yet. Save one from its brief and it appears here with its date.")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textTertiary)
            }
            ForEach(entries.prefix(30)) { entry in row(entry) }
            if entries.count > 30 { Text("and \(entries.count - 30) older").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary) }
        }
        .bridgeCard(padding: 16).frame(maxWidth: .infinity, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: BriefJournal.didChange)) { _ in tick += 1 }
        .task(id: "\(project ?? "all")|\(tick)") {
            let project = project
            let value = await Task.detached(priority: .utility) { (BriefJournal.shared.entries(project: project), BriefJournal.shared.readProblem) }.value
            entries = value.0; problem = value.1
        }
        .accessibilityIdentifier("bridge.journal.briefs")
    }

    private func row(_ entry: BriefJournal.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open = open == entry.id ? nil : entry.id } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: open == entry.id ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary).frame(width: 10)
                    Text(entry.savedAt.formatted(date: .abbreviated, time: .shortened)).font(BridgeFont.caption.monospacedDigit()).foregroundStyle(BridgeTheme.textTertiary).frame(width: 150, alignment: .leading)
                    if project == nil { Text(entry.name).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary) }
                    Text(entry.headline).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).lineLimit(1)
                    Spacer(minLength: 6)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open == entry.id {
                ScrollView {
                    Text(entry.markdown).font(BridgeFont.mono).foregroundStyle(BridgeTheme.textPrimary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .frame(maxHeight: 320).bridgeWell(cornerRadius: BridgeTheme.radiusWell)
                HStack {
                    Spacer()
                    Button { copy(entry) } label: { Label(copied == entry.id ? "Copied" : "Copy this brief", systemImage: copied == entry.id ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    private func copy(_ entry: BriefJournal.Entry) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.markdown, forType: .string)
        copied = entry.id
        Task { try? await Task.sleep(for: .seconds(2)); if copied == entry.id { copied = nil } }
    }
}
