import SwiftUI
import BridgeCore

/// The list every page opens with when no project is chosen: the same projects,
/// names and order on Overview, Bridge and Brief. Projects come first, showcase
/// and profiled ones at the top; chats, temporary folders and other places no one
/// chose as a project sit in a collapsed group below, so they are findable
/// without crowding the real work.
struct ProjectChooserView<Trailing: View>: View {
    let projects: [ProjectCatalog.Entry]
    let scratch: [ProjectCatalog.Entry]
    var limit = 24
    /// What UI tests and assistive tools call each row.
    var rowIdentifier = "bridge.project.choose"
    let choose: (ProjectCatalog.Entry) -> Void
    @ViewBuilder var trailing: (ProjectCatalog.Entry) -> Trailing
    @State private var showAll = false
    /// Previews can open the group to render it (`BRIDGE_CHOOSER_SCRATCH_OPEN=1`); otherwise it starts closed.
    @State private var showScratch = ProcessInfo.processInfo.environment["BRIDGE_UI_PREVIEW"] == "1"
        && ProcessInfo.processInfo.environment["BRIDGE_CHOOSER_SCRATCH_OPEN"] == "1"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(showAll ? projects : Array(projects.prefix(limit))) { row($0) }
            if projects.count > limit && !showAll {
                Button("Show all \(projects.count) projects") { showAll = true }.buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand))
            }
            if !scratch.isEmpty { scratchGroup }
        }
    }

    private var scratchGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showScratch.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: showScratch ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).frame(width: 12)
                    Text("Chats and scratch folders").font(BridgeFont.captionMedium)
                    Text("\(scratch.count)").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                    Spacer()
                }.foregroundStyle(BridgeTheme.textSecondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .accessibilityLabel("Chats and scratch folders, \(scratch.count)")
            .accessibilityValue(showScratch ? "Shown" : "Hidden")
            .accessibilityHint("Folders no one chose as a project: one-off chats and temporary folders.")
            if showScratch {
                ForEach(scratch) { row($0) }
            }
        }
    }

    private func row(_ entry: ProjectCatalog.Entry) -> some View {
        Button { choose(entry) } label: {
            HStack(spacing: 10) {
                Image(systemName: Self.glyph(entry)).foregroundStyle(entry.hasShowcase ? BridgeTheme.brand : BridgeTheme.textTertiary).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: entry.name).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1)
                        if entry.hasProfile { Text(entry.hasShowcase ? "Showcase" : "Profile").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textSecondary) }
                    }
                    Text(verbatim: Self.detail(entry)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(1)
                }
                Spacer(minLength: 8)
                trailing(entry)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary)
            }.padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(.plain).bridgeWell(cornerRadius: BridgeTheme.radiusWell)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(rowIdentifier)
        .help(entry.members.first?.path ?? entry.path)
    }

    /// Plain words first: how much work, how recent, and for a folder that is not a project, what it is.
    static func detail(_ entry: ProjectCatalog.Entry, now: Date = Date()) -> String {
        var parts: [String] = []
        if let note = entry.note { parts.append(note) }
        if entry.sessions > 0 { parts.append("\(entry.sessions.formatted()) \(entry.sessions == 1 ? "session" : "sessions")") }
        if let last = entry.lastActiveAt {
            let text = last > now.addingTimeInterval(-60) ? "just now" : RelativeDateTimeFormatter.shortForm.localizedString(for: last, relativeTo: now)
            parts.append(text)
        }
        if entry.folderCount > 1 { parts.append("\(entry.folderCount) folders") }
        if !entry.folderExists && !entry.isScratch { parts.append("folder not on this Mac") }
        let agents = entry.providers.map { $0.rawValue.capitalized }
        if !agents.isEmpty && !entry.isScratch { parts.append(agents.joined(separator: " + ")) }
        return parts.isEmpty ? "No sessions yet" : parts.joined(separator: " · ")
    }

    static func glyph(_ entry: ProjectCatalog.Entry) -> String {
        if entry.hasShowcase { return "sparkles.rectangle.stack" }
        if entry.hasProfile { return "square.text.square" }
        switch entry.kind {
        case .project: return "folder"
        case .codexChat, .claudeScratch: return "bubble.left"
        case .codexWorktree: return "arrow.triangle.branch"
        case .codexOutput: return "tray"
        case .temporary: return "clock"
        case .appData: return "gearshape"
        case .homeOrRoot: return "house"
        case .noFolder: return "questionmark.folder"
        }
    }
}

extension ProjectChooserView where Trailing == EmptyView {
    init(projects: [ProjectCatalog.Entry], scratch: [ProjectCatalog.Entry], limit: Int = 24, rowIdentifier: String = "bridge.project.choose",
         choose: @escaping (ProjectCatalog.Entry) -> Void) {
        self.init(projects: projects, scratch: scratch, limit: limit, rowIdentifier: rowIdentifier, choose: choose, trailing: { _ in EmptyView() })
    }
}

private extension RelativeDateTimeFormatter {
    /// "3 days ago" in the Mac's own language and calendar; never an absolute year.
    static let shortForm: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.dateTimeStyle = .named
        return formatter
    }()
}
