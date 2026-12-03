import BridgeCore
import SwiftUI

/// On-demand, in-memory navigation hints. This state is intentionally not
/// consumed by Project Memory decisions, briefs, accounting, or exports.
@MainActor
final class ProjectTranscriptInspectionModel: ObservableObject {
    typealias Inspector = ProjectMemoryTranscriptInspection
    struct Selection: Equatable, Sendable {
        let project: String
        let memoryProjectID: String
        let approval: Inspector.Approval

        nonisolated init?(profile: ProjectProfile, approvalID: String) {
            guard let memory = profile.memoryProjectID,
                  let approval = profile.transcriptApprovals?.first(where: { $0.id == approvalID }) else { return nil }
            project = profile.project; memoryProjectID = memory; self.approval = approval
        }

        nonisolated func approved(in profiles: ProjectProfileStore.Loaded) -> ProjectProfile? {
            let key = ProjectProfileStore.canonical(project)
            guard let profile = profiles.profiles[key], Selection(profile: profile, approvalID: approval.id) == self else { return nil }
            return profile
        }
    }

    enum Page: Equatable, Sendable {
        case reading(Inspector.Reading)
        case approvalUnavailable
    }

    @Published private(set) var selection: Selection?
    @Published private(set) var pending = false
    @Published private(set) var page: Page?
    @Published private(set) var notes: [Inspector.Mention] = []
    private var cursor: Inspector.Cursor?
    private var generation = UUID()
    private var task: Task<Void, Never>?
    typealias Reader = @Sendable (Selection, Inspector.Cursor?) async -> Page
    private let reader: Reader

    init(reader: @escaping Reader = { await ProjectTranscriptInspectionModel.read($0, $1) }) {
        self.reader = reader
    }

    func select(_ next: Selection?) {
        guard selection != next else { return }
        clear()
        selection = next
    }

    func clear() {
        task?.cancel(); task = nil
        generation = UUID()
        page = nil; cursor = nil; pending = false; notes = []
        selection = nil
    }

    @discardableResult
    func readNext(for expected: Selection) -> Task<Void, Never>? {
        guard selection == expected, !pending, Self.canRead(page) else { return nil }
        pending = true
        let ticket = generation, next = cursor, read = reader
        let operation = Task { [weak self] in
            let result = await read(expected, next)
            guard let self, !Task.isCancelled, self.generation == ticket, self.selection == expected else { return }
            if case let .reading(reading) = result, let advanced = reading.cursor {
                self.cursor = advanced
                if !reading.mentions.isEmpty { self.notes = reading.mentions }
            } else {
                // Keep the old cursor on a transient read failure so a retry
                // must still verify the prefix. Hide its rows until then.
                self.notes = []
                if !Self.canRead(result) { self.cursor = nil }
            }
            self.page = result
            self.pending = false
            self.task = nil
        }
        task = operation
        return operation
    }

    static func canRead(_ page: Page?) -> Bool {
        guard let page else { return true }
        switch page {
        case .approvalUnavailable: return false
        case .reading(let reading):
            switch reading.state {
            case .caughtUp, .moreToRead, .awaitingLine, .unreadable, .missing: return true
            case .changed, .unauthorized, .wrongSession, .sourceTooLarge: return false
            }
        }
    }

    nonisolated static func read(_ selection: Selection, _ cursor: Inspector.Cursor?,
                                 load: @escaping @Sendable () -> ProjectProfileStore.Loaded = { ProjectProfileStore.load() }) async -> Page {
        let work = Task.detached(priority: .utility) { () -> Page in
            guard !Task.isCancelled, let profile = selection.approved(in: load()) else {
                return .approvalUnavailable
            }
            let reading = Inspector.inspect(profile: profile, approvalID: selection.approval.id, after: cursor)
            // The profile may have been changed while the descriptor was open.
            guard !Task.isCancelled, selection.approved(in: load()) != nil else {
                return .approvalUnavailable
            }
            return .reading(reading)
        }
        return await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
    }
}

struct ProjectTranscriptInspectionSection: View {
    let profile: ProjectProfile
    @State private var expanded: Bool
    @State private var showAll = false
    @State private var pickedID: String?
    @StateObject private var model = ProjectTranscriptInspectionModel()

    init(profile: ProjectProfile, initiallyExpanded: Bool = false) {
        self.profile = profile
        _expanded = State(initialValue: initiallyExpanded)
    }

    private typealias Inspector = ProjectMemoryTranscriptInspection
    private typealias Selection = ProjectTranscriptInspectionModel.Selection
    private var approvals: [Inspector.Approval] { profile.transcriptApprovals ?? [] }
    private var approvalID: String {
        if let pickedID, approvals.contains(where: { $0.id == pickedID }) { return pickedID }
        return approvals.first?.id ?? ""
    }
    private var selected: Selection? { Selection(profile: profile, approvalID: approvalID) }

    var body: some View {
        DisclosureGroup("Transcript notes", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Find where something was said. These notes don’t verify a decision or an outcome.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Approved transcript", selection: Binding(get: { approvalID }, set: { pickedID = $0 })) {
                    ForEach(approvals, id: \.id) { approval in
                        Text(Self.sourceLabel(approval)).tag(approval.id)
                    }
                }
                .accessibilityIdentifier("bridge.project.transcripts.source")

                if let selected {
                    let page = model.selection == selected ? model.page : nil
                    let pending = model.selection == selected && model.pending
                    if let page { result(page, source: selected.approval, notes: model.notes) }
                    if ProjectTranscriptInspectionModel.canRead(page) {
                        Button(pending ? "Reading…" : Self.buttonTitle(page)) { model.readNext(for: selected) }
                            .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                            .disabled(pending)
                            .accessibilityIdentifier("bridge.project.transcripts.inspect")
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(BridgeFont.caption)
        .onAppear { if expanded { model.select(selected) } }
        .onChange(of: selected) { if expanded { model.select($0) }; showAll = false }
        .onChange(of: expanded) { if $0 { model.select(selected) } else { model.clear(); showAll = false } }
        .onChange(of: profile.project) { _ in pickedID = nil; expanded = false; model.clear() }
        .onDisappear { model.clear() }
        .accessibilityIdentifier("bridge.project.transcripts")
    }

    private func result(_ page: ProjectTranscriptInspectionModel.Page, source: Inspector.Approval,
                        notes: [Inspector.Mention]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.status(page))
                .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bridge.project.transcripts.status")
            if case .reading(let reading) = page {
                if reading.unreadableRecords > 0 {
                    Text("Unreadable records in this batch: \(reading.unreadableRecords)")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                }
                if reading.mentions.isEmpty, !notes.isEmpty {
                    Text("Previous batch").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                }
                ForEach(showAll ? notes : Array(notes.suffix(5))) { note in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Self.label(note.hint)) · \(note.speaker == .user ? "User role" : "Assistant role")")
                            .font(BridgeFont.captionMedium)
                        let fileName = (source.path as NSString).lastPathComponent
                        Text("\(fileName):\(note.line)")
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                        Text(note.recordedAt.map { ProjectSourceReviewSection.displayDate($0, zone: profile.zone) }
                             ?? "Message time not recorded")
                    }
                    .font(BridgeFont.caption)
                    .foregroundStyle(BridgeTheme.textSecondary)
                    .accessibilityElement(children: .combine)
                }
                if notes.count > 5 {
                    Button(showAll ? "Show last 5 notes" : "Show all \(notes.count) notes") { showAll.toggle() }
                        .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                        .accessibilityIdentifier("bridge.project.transcripts.show-all")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func sourceLabel(_ approval: Inspector.Approval) -> String {
        "\(approval.provider == .codex ? "Codex" : "Claude") · \(approval.id)"
    }

    private static func label(_ hint: Inspector.Hint) -> String {
        switch hint {
        case .proposal: return "Proposal wording"
        case .observation: return "Observation wording"
        case .quotation: return "Quotation"
        case .decisionLanguage: return "Decision wording"
        case .unclassified: return "Unclassified message"
        }
    }

    static func status(_ page: ProjectTranscriptInspectionModel.Page) -> String {
        guard case let .reading(reading) = page else {
            return "This source is no longer approved or its profile could not be read. Refresh the project."
        }
        switch reading.state {
        case .caughtUp:
            return reading.mentions.isEmpty ? "No new displayable notes in this read." : "Reached the end at the time of this read."
        case .moreToRead: return "There are more lines in this transcript."
        case .awaitingLine: return "The last line is unfinished. Check again after it is written."
        case .changed: return "The source changed since it was last reviewed. Review the source before starting another inspection."
        case .wrongSession: return "The transcript does not match the approved session."
        case .missing: return "The approved file was not found."
        case .unreadable: return "Could not read the approved file. A file being written may be temporarily unreadable."
        case .unauthorized: return "The saved reading no longer matches this approval."
        case .sourceTooLarge: return "This file is too large to inspect here. Use an approved, smaller retained copy."
        }
    }

    private static func buttonTitle(_ page: ProjectTranscriptInspectionModel.Page?) -> String {
        guard case .reading(let reading) = page else { return "Inspect transcript" }
        switch reading.state {
        case .moreToRead: return "Read next batch"
        case .caughtUp, .awaitingLine: return "Check for new lines"
        default: return "Try again"
        }
    }
}
