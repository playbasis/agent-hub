import BridgeCore
import SwiftUI

struct GeminiTeamModelSettings: View {
    @ObservedObject var accounts: AccountsModel
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Gemini API · Team Chat").font(BridgeFont.bodyMedium)
            Text("For new rooms only. Model choice is separate from the coordinator and Antigravity reporting.")
                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            ViewThatFits(in: .horizontal) {
                HStack { field; actions }
                VStack(alignment: .leading) { field; actions }
            }
            if let catalog = accounts.geminiCatalog {
                Text((catalog.isStale() ? "Outdated API listing · " : "API listing · ") + catalog.checkedAt.formatted())
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            }
            if let message = accounts.geminiMessage {
                Text(verbatim: message).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            }
        }
        .onAppear {
            accounts.reloadGeminiSettings()
            draft = accounts.geminiModel ?? ""
        }
    }

    private var field: some View {
        TextField("No model selected", text: $draft)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Default Gemini API model")
            .onSubmit(save)
    }

    private var actions: some View {
        HStack {
            Menu("Presets") {
                Section("Suggestions · availability not checked") {
                    ForEach(GeminiModelCatalog.recommended, id: \.self) { option in
                        Button(option) { draft = option }
                    }
                }
                if let catalog = accounts.geminiCatalog {
                    Section(catalog.isStale() ? "Previous API listing" : "Listed by the API") {
                        ForEach(catalog.models) { option in
                            Button(option.id) { draft = option.id }
                        }
                    }
                }
            }
            Button("Save", action: save).disabled(draft == (accounts.geminiModel ?? ""))
            Button("Refresh models") { Task { await accounts.refreshGeminiModels() } }
                .disabled(!accounts.geminiKeyStored || accounts.geminiRefreshing)
                .help("Explicitly requests the list of models from Google. Does not run a model.")
            if accounts.geminiRefreshing { ProgressView().controlSize(.small) }
        }
    }

    private func save() {
        accounts.selectGeminiModel(draft)
        draft = accounts.geminiModel ?? ""
    }
}
