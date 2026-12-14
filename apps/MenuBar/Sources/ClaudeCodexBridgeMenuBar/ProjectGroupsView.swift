import BridgeCore
import SwiftUI

/// Which folders are one project. Folders Git proves are worktrees of one
/// repository group on their own; this panel is for the rest: removed
/// worktrees, nested folders, independent clones and non-Git folders. Grouping
/// only changes where a session is filed, never a count: every session keeps
/// its own folder and no record is merged, copied or dropped.
struct ProjectGroupsView: View {
    var roots: Set<String>
    var sessionCounts: [String: Int]
    var labels: [String: String]

    @State private var expanded = false
    @State private var tick = 0
    @State private var combineName = ""
    @State private var combineMembers: Set<String> = []
    @State private var combinePrimary: String?

    private var identity: ProjectIdentity { ProjectIdentity.shared }

    var body: some View {
        _ = tick
        let suggestions = identity.suggestions(for: roots)
        let groups = identity.confirmedGroups
        let projects = Array(Set(roots.compactMap { identity.canonical($0) })).sorted()
        let grouped = roots.filter { identity.link(for: $0) != .own }.count
        return DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                if !suggestions.isEmpty { suggested(suggestions) }
                if !groups.isEmpty { confirmed(groups) }
                combine(projects)
            }.padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up").foregroundStyle(BridgeTheme.brand)
                Text("Project folders").font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary)
                Text("\(roots.count) \(roots.count == 1 ? "folder" : "folders") in \(projects.count) \(projects.count == 1 ? "project" : "projects")" + (grouped > 0 ? " · \(grouped) grouped by proof" : ""))
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                if !suggestions.isEmpty {
                    Text("\(suggestions.count) to review").font(BridgeFont.micro).foregroundStyle(BridgeTheme.brand)
                        .padding(.horizontal, 7).padding(.vertical, 2).background(BridgeTheme.brand.opacity(0.14), in: Capsule())
                }
                InfoButton(title: "Project folders", text: "Work reaches the same project through several folders: the main checkout, Git worktrees Codex and Claude Code create, and clones. These are grouped automatically, because something on this Mac says so: Git itself (worktrees of one repository), Claude Code's own .claude/worktrees folders and scratch folders it started inside a project, folders your project profile lists, and Codex worktrees that were removed but recorded the same remote repository as a project you already have. Anything else is only a suggestion until you confirm it. Grouping changes where sessions are filed, never a total: each session keeps its own folder and branch, and nothing is merged, copied or dropped.")
                Spacer()
            }
        }
        .bridgeCard(padding: 14)
        .accessibilityIdentifier("bridge.projects.folders")
    }

    private func name(_ path: String) -> String { labels[path] ?? (path as NSString).lastPathComponent }

    private func suggested(_ items: [ProjectSuggestion]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Suggested, not applied").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
            ForEach(items) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(name(item.path)) → \(name(item.into))").font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                        Text(reason(item)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(2)
                            .help(item.path)
                    }
                    Spacer()
                    Text("\(sessionCounts[item.path] ?? 0) sessions").font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                    Button("Group") {
                        identity.accept(item, name: name(item.into))
                        tick += 1
                    }.buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    private func reason(_ item: ProjectSuggestion) -> String {
        switch item.reason {
        case .removedWorktreeName: return "A Codex worktree that no longer exists, with the same folder name. Nothing proves it was this project."
        case .nestedFolder: return "A folder inside \(name(item.into)) that isn't its own repository."
        case .sameRepository: return "Another copy of the same repository as \(name(item.into)). Join them if this copy is the same project, not a separate experiment."
        }
    }

    private func confirmed(_ groups: [ConfirmedProjectGroup]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Confirmed by you").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
            ForEach(groups) { group in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                        Text(group.members.map(name).joined(separator: " · ")).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(2)
                    }
                    Spacer()
                    Button("Ungroup") { identity.removeGroup(primary: group.primary); tick += 1 }
                        .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    private func combine(_ projects: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Combine projects").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
            Text("For related repositories, independent clones and folders outside Git, such as an app, its backend and its research folder.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(projects, id: \.self) { path in
                        Toggle(isOn: Binding(get: { combineMembers.contains(path) },
                                             set: { on in if on { combineMembers.insert(path); if combinePrimary == nil { combinePrimary = path } } else { combineMembers.remove(path); if combinePrimary == path { combinePrimary = combineMembers.first } } })) {
                            HStack { Text(name(path)).font(BridgeFont.secondary); Text(path).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).lineLimit(1).truncationMode(.middle) }
                        }.toggleStyle(.checkbox)
                    }
                }
            }.frame(maxHeight: 150)
            HStack(spacing: 10) {
                TextField("Project name", text: $combineName).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Button("Combine \(combineMembers.count) projects") {
                    guard let primary = combinePrimary ?? combineMembers.first else { return }
                    identity.confirm(name: combineName.isEmpty ? name(primary) : combineName, primary: primary, members: Array(combineMembers))
                    combineMembers = []; combinePrimary = nil; combineName = ""; tick += 1
                }
                .disabled(combineMembers.count < 2)
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
            }
        }
    }
}
