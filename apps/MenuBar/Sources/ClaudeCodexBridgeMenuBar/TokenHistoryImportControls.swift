import AppKit
import BridgeCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings controls for adding earlier or outside token history (a billing
/// export, an archive of deleted transcripts) to the Token History page. The
/// person picks the file; the app keeps a validated copy, labels it as
/// imported everywhere it appears, and never adds it on top of what it
/// recorded itself.
struct TokenHistoryImportControls: View {
    @State private var current: TokenHistoryImport? = TokenHistoryImportStore.shared.current()
    @State private var message: Message?

    private struct Message { var text: String; var isError: Bool }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current {
                VStack(alignment: .leading, spacing: 4) {
                    Text(current.source).font(.callout.weight(.semibold)).lineLimit(2)
                    Text(summary(current)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("bridge.settings.token-import.summary")
            } else {
                Text("No history imported").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button(current == nil ? "Import file…" : "Replace file…") { choose() }
                    .accessibilityIdentifier("bridge.settings.token-import.choose")
                if current != nil {
                    Button("Remove import", role: .destructive) { remove() }
                        .accessibilityIdentifier("bridge.settings.token-import.remove")
                }
            }
            if let message {
                Label(message.text, systemImage: message.isError ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.caption).foregroundStyle(message.isError ? BridgeTheme.warning : BridgeTheme.success)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Add history this app couldn't record, such as an Azure billing export or an archive of transcripts you deleted. It appears on Token History as its own labelled series. For Claude Code and Codex it only adds what is above the count recorded here, so nothing is counted twice. The app keeps a copy; your file is never changed, and removing the import returns the page to what was recorded on this Mac. The file format is described in docs/TOKEN-HISTORY-IMPORT.md.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: TokenHistoryImportStore.didChange)) { _ in
            current = TokenHistoryImportStore.shared.current()
        }
    }

    private func summary(_ value: TokenHistoryImport) -> String {
        let days = value.series.flatMap { $0.days.keys }.sorted()
        let span = days.first.flatMap { first in days.last.map { first == $0 ? first : "\(first) to \($0)" } } ?? ""
        let names = value.series.map(\.label).joined(separator: ", ")
        let added = value.importedAt.map { " · added \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
        return "\(names) · \(span) · \(TokenHistory.compact(value.totalTokens)) tokens in the file\(added)"
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.message = "Choose a token history import file (token-history-import/1)"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let value = try TokenHistoryImportStore.shared.importFile(at: url)
            current = value
            message = Message(text: "Imported \(TokenHistory.compact(value.totalTokens)) tokens across \(value.series.count) series. Open Token History to see it.", isError: false)
        } catch {
            message = Message(text: (error as? LocalizedError)?.errorDescription ?? "That file couldn't be imported.", isError: true)
        }
    }

    private func remove() {
        do { try TokenHistoryImportStore.shared.remove() } catch {
            message = Message(text: "The saved import could not be removed.", isError: true)
            return
        }
        current = nil
        message = Message(text: "Removed. Token History now shows only what was recorded on this Mac.", isError: false)
    }
}
