import BridgeCore
import SwiftUI
import WorkspaceContracts

/// Decisions are saved in the private economics ledger, never in Git or the
/// ship's log. No inference from filenames, nearby activity, or elapsed time.
struct CommitReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: CommitReview
    @State private var sessions: [CommitReview.Session]?
    @State private var filter = ""
    @State private var loadingFailed = false
    let saved: () -> Void
    @State private var selected = Set<String>()
    @State private var minutes = ""
    @State private var note = ""
    @State private var standard: DeliveryStandard = .internalTool
    @State private var saving = false
    @State private var issue: String?

    private var suggestions: [CommitReview.Session] {
        guard let sessions else { return [] }
        if filter.isEmpty { return sessions }
        return sessions.filter { $0.title.localizedCaseInsensitiveContains(filter)
            || $0.id.localizedCaseInsensitiveContains(filter)
            || $0.projectPath?.localizedCaseInsensitiveContains(filter) == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Review local work").font(BridgeFont.title)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: item.commit.subject).font(BridgeFont.heading).fixedSize(horizontal: false, vertical: true)
                    Text("Commit date · " + ProjectMemoryAssumptionsSection.timestamp(item.commit.timestamp, zone: .current))
                        .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
                    Text(verbatim: item.project + "\n" + item.commit.id).font(BridgeFont.caption.monospaced())
                        .foregroundStyle(BridgeTheme.textSecondary).textSelection(.enabled)
                    Text("Only this commit is covered. Uncommitted files, deployment and downstream acceptance are not included.")
                        .font(BridgeFont.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Picker("Delivery standard", selection: $standard) {
                        ForEach(DeliveryStandard.allCases, id: \.self) { value in Text(value.title).tag(value) }
                    }
                    HStack {
                        Text("Your time (minutes)")
                        TextField("Unknown", text: $minutes).frame(width: 100)
                            .accessibilityLabel("Hands-on minutes, optional")
                        Text("Leave blank if unknown").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    TextField("Decision note (optional)", text: $note, axis: .vertical).lineLimit(1...4)
                    let choices = suggestions
                    if loadingFailed {
                        Text("Saved sessions could not be read. Attribution stays unknown.")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                    } else if sessions == nil {
                        Text("Finding saved sessions…").font(BridgeFont.caption)
                    } else if sessions?.isEmpty == false {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Nearest activity first. Link only sessions you can confirm, including retries. No session costs are assigned.")
                                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                                TextField("Find by title, session ID or folder", text: $filter)
                                Text("Showing \(min(20, choices.count)) of \(choices.count) matching sessions")
                                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                                ForEach(choices.prefix(20)) { session in
                                    Toggle(isOn: Binding(get: { selected.contains(session.id) }, set: { on in
                                        if on { selected.insert(session.id) } else { selected.remove(session.id) }
                                    })) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(verbatim: "\(session.provider.rawValue) · \(session.title)").lineLimit(2)
                                            Text(verbatim: "\(session.updatedAt.formatted()) · \(session.id)")
                                                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                                                .lineLimit(1).truncationMode(.middle)
                                        }.help(session.id + "\n" + (session.projectPath ?? ""))
                                    }
                                }
                            }.padding(.top, 6)
                        } label: { Text("Link sessions · \(selected.count) selected") }
                    } else {
                        Text("No saved sessions matched this project. Attribution stays unknown.")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    if let issue { Text(verbatim: issue).foregroundStyle(BridgeTheme.danger).fixedSize(horizontal: false, vertical: true) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }
            Divider()
            HStack {
                Button("Later") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Reject") { save(false) }
                Button("Accept commit") { save(true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(22).frame(width: 520, height: 480)
        .disabled(saving).interactiveDismissDisabled(saving)
        .task(id: item.id) {
            do { sessions = try await item.sessionOptions() }
            catch { if !Task.isCancelled { loadingFailed = true } }
        }
    }

    private func save(_ accepted: Bool) {
        guard !saving else { return }
        guard ProcessInfo.processInfo.environment["BRIDGE_UI_PREVIEW"] != "1" else {
            issue = "This preview can’t save decisions."
            return
        }
        saving = true
        let linked = (sessions ?? []).filter { selected.contains($0.id) }
        Task {
            do {
                _ = try await item.record(accepted: accepted, minutes: minutes, sessions: linked, note: note, standard: standard)
                dismiss()
                saved()
            } catch {
                issue = error.localizedDescription
                saving = false
            }
        }
    }
}
