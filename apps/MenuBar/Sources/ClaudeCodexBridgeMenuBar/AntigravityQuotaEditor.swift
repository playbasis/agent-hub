import BridgeCore
import SwiftUI

/// Manual capture only: no connection, credential prompt or account action.
struct AntigravityQuotaEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var observedAt = Date()
    @State private var plan: String
    @State private var modelGroup: String
    @State private var percent = ""
    @State private var period: String
    @State private var resetShown = ""
    @State private var selectedModel = ""
    @State private var selectedEffort = ""
    @State private var saving = false
    @State private var issue: String?
    private let onSave: () -> Void

    init(previous: AntigravityQuotaObservation?, onSave: @escaping () -> Void) {
        self.onSave = onSave
        _plan = State(initialValue: previous?.plan ?? "")
        _modelGroup = State(initialValue: previous?.modelGroup ?? "")
        _period = State(initialValue: previous?.period ?? "weekly")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Record Antigravity usage").font(BridgeFont.heading)
            Text("Copy the reading you see in Antigravity. This is a dated note, not a live limit.")
                .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)

            DatePicker("Observed (\(ActivityAnalytics.reportingTimeZone.identifier))", selection: $observedAt, in: ...Date(),
                       displayedComponents: [.date, .hourAndMinute])
            TextField("Plan", text: $plan, prompt: Text("As shown in Antigravity"))
            TextField("Model group", text: $modelGroup, prompt: Text("As shown in Antigravity"))
            TextField("Percent left", text: $percent, prompt: Text("0–100"))
            Picker("Period", selection: $period) {
                Text("Weekly").tag("weekly")
                Text("Five hours").tag("5-hour")
            }
            DisclosureGroup("Optional details") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Reset shown", text: $resetShown, prompt: Text("For example, 2d 4h"))
                    TextField("Selected model", text: $selectedModel)
                    TextField("Selected effort", text: $selectedEffort)
                }.padding(.top, 6)
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save reading") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 355)
        .disabled(saving)
        .environment(\.timeZone, ActivityAnalytics.reportingTimeZone)
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .accessibilityIdentifier("bridge.antigravity.quota-editor")
    }

    static func displayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = ActivityAnalytics.reportingTimeZone
        formatter.setLocalizedDateFormatFromTemplate("d MMM y HH:mm z")
        return formatter.string(from: date)
    }

    private func save() {
        guard !saving else { return }
        let value = percent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let remaining = Int(value), (0...100).contains(remaining) else {
            issue = "Enter a whole percentage from 0 to 100."
            return
        }
        do {
            let reading = try AntigravityQuotaObservation.manual(observedAt: observedAt, plan: plan, modelGroup: modelGroup,
                remainingPercent: remaining, period: period, resetShown: resetShown,
                selectedModel: selectedModel, selectedEffort: selectedEffort)
            issue = nil
            saving = true
            Task {
                do {
                    try await Task.detached(priority: .utility) { try AntigravityQuotaStore().save(reading) }.value
                    onSave()
                } catch {
                    saving = false
                    issue = error.localizedDescription
                }
            }
        } catch {
            issue = error.localizedDescription
        }
    }
}
