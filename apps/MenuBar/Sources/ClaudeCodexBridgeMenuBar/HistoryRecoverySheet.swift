import BridgeCore
import SwiftUI

struct HistoryRecoveryButton: View {
    var changed: () -> Void
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Label("Review recovery", systemImage: "clock.arrow.circlepath")
        }
        .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
        .accessibilityIdentifier("history.recovery.open")
        .help("Check saved Antigravity conversations for missing activity.")
        .sheet(isPresented: $presented) {
            HistoryRecoverySheet(changed: changed)
        }
    }
}

struct HistoryRecoverySheet: View {
    // Match dated receipts even on Macs using a non-Gregorian system calendar.
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "d MMM yyyy, HH:mm"
        return f
    }()
    var changed: () -> Void
    var service = HistoryRecoveryService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var plan: HistoryRecoveryPlan?
    @State private var receipts: [HistoryRecoveryReceipt] = []
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var busy: Task<Void, Never>?
    @State private var scanning = false
    @State private var progress = 0.0
    @State private var error: String?
    @State private var message: String?
    @State private var confirmation: Action?

    private enum Filter: String, CaseIterable {
        case all = "All", ready = "Ready", errors = "Errors", missing = "Missing detail", held = "Review", log = "Receipts"
    }
    private enum Action: Identifiable {
        case apply(HistoryRecoveryPlan), undo(HistoryRecoveryReceipt)
        var id: String {
            switch self { case .apply(let p): return p.id; case .undo(let r): return r.id }
        }
    }

    private var visible: [HistoryRecoveryPlan.Item] {
        (plan?.items ?? []).filter { item in
            guard query.isEmpty || item.title.localizedCaseInsensitiveContains(query) ||
                    item.id.localizedCaseInsensitiveContains(query) else { return false }
            switch filter {
            case .all: return true
            case .ready: return item.status == .ready
            case .errors: return item.proposed.errors > 0
            case .missing: return item.coverage.responses == 0 || item.coverage.measured < item.coverage.responses
            case .held: return item.status == .conflict
            case .log: return false
            }
        }.sorted { a,b in
            let rank: [HistoryRecoveryPlan.Status: Int] = [.ready:0,.conflict:1,.retained:2,.unsupported:3,.unavailable:4]
            return (rank[a.status] ?? 5, a.title, a.id) < (rank[b.status] ?? 5, b.title, b.id)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recover Antigravity history").font(BridgeFont.heading)
                    Text("All saved dates · Local evidence only").foregroundStyle(BridgeTheme.textSecondary)
                }
                Spacer()
                if scanning {
                    Button("Cancel scan") { busy?.cancel() }
                } else {
                    Button(plan == nil ? "Scan history" : "Rescan") { scan() }
                        .disabled(busy != nil)
                }
            }
            if let plan {
                summary(plan)
            } else if !scanning && filter != .log {
                Text("Inspect this Mac for missing responses, tool requests and errors. No provider files will be changed.")
                    .font(BridgeFont.body).foregroundStyle(BridgeTheme.textSecondary)
            }
            if scanning { ProgressView(value: progress).accessibilityLabel("History scan progress") }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(BridgeTheme.warning) }
            if let message { Label(message, systemImage: "checkmark.circle").foregroundStyle(BridgeTheme.success) }
            Picker("Evidence", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if filter != .log {
                TextField("Find a conversation by name or ID", text: $query).textFieldStyle(.roundedBorder)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if filter == .log {
                        if receipts.isEmpty { Text("No recoveries recorded.") }
                        ForEach(receipts) { receipt in receiptRow(receipt) }
                    } else if plan != nil {
                        let items = visible
                        if items.isEmpty { Text("No conversations match this filter.") }
                        ForEach(items) { item in row(item) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy != nil)
                Spacer()
                if busy != nil && !scanning { ProgressView().controlSize(.small) }
                if let plan, filter != .log {
                    Button("Apply all verified (\(plan.eligible.count))…") { confirmation = .apply(plan) }
                        .buttonStyle(BridgePrimaryButtonStyle(compact: true))
                        .disabled(plan.eligible.isEmpty || busy != nil)
                }
            }
        }
        .padding(22).frame(width: 730, height: 568)
        .background(BridgeTheme.ink).foregroundStyle(BridgeTheme.textPrimary)
        .interactiveDismissDisabled(busy != nil)
        .task { await readReceipts() }
        .onDisappear { if scanning { busy?.cancel() } }
        .alert(item: $confirmation) { action in
            let undo: Bool
            let count: Int
            switch action {
            case .apply(let p): undo = false; count = p.eligible.count
            case .undo(let r): undo = true; count = r.changes.count
            }
            let info = undo ? "Remove this batch’s additions only. Changed records block undo." :
                "This includes all \(count) verified conversations, even those hidden by filters. A rollback snapshot will be saved first."
            return Alert(title: Text(undo ? "Undo this recovery?" : "Apply verified history?"),
                         message: Text(info), primaryButton: .default(Text(undo ? "Undo recovery" : "Apply")) { commit(action) },
                         secondaryButton: .cancel())
        }
    }

    private func summary(_ plan: HistoryRecoveryPlan) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("\(plan.items.count) of \(plan.coverage.totalSaved) inspected · \(plan.eligible.count) ready · \(plan.items.filter { $0.status == .unsupported }.count) archive only")
                .font(BridgeFont.bodyMedium)
            Text(delta(plan.additions)).foregroundStyle(BridgeTheme.brand)
            Text("Checked \(Self.clock.string(from: plan.scannedAt)) · No combined tokens or active time inferred.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
        }.frame(maxWidth: .infinity, alignment: .leading).bridgeCard(padding: 12)
    }

    private func delta(_ counts: HistoryRecoveryPlan.Counts) -> String {
        "+\(counts.responses) responses · +\(counts.requests) tool requests · +\(counts.errors) errors · +\(counts.output) reported output tokens"
    }

    private func row(_ item: HistoryRecoveryPlan.Item) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(verbatim: item.title).font(BridgeFont.bodyMedium).lineLimit(1)
                Spacer()
                Text(String(item.id.split(separator: ":").last?.prefix(8) ?? ""))
                    .font(BridgeFont.caption.monospaced()).foregroundStyle(BridgeTheme.textSecondary)
                    .help(item.id)
                Tag(text: item.status.rawValue.capitalized, color: item.status == .ready ? BridgeTheme.success : .secondary)
            }
            Text(item.reason).font(BridgeFont.secondary)
            if item.status == .ready { Text(delta(item.additions)).foregroundStyle(BridgeTheme.brand) }
            DisclosureGroup("Evidence · " + item.coverage.level.label) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.id).textSelection(.enabled)
                    Text("Saved: \(item.coverage.responses) responses · \(item.coverage.errors) errors")
                    Text("After review: \(item.proposed.measured) of \(item.proposed.responses) responses with measured output.")
                    if let start = item.proposed.firstResponse, let end = item.proposed.lastResponse {
                        Text("Observed responses: \(Self.clock.string(from: start)) – \(Self.clock.string(from: end))")
                    }
                    ForEach(item.sources.keys.sorted(), id: \.self) { name in
                        Text(name + " · " + (item.sources[name] ?? "")).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.foregroundStyle(BridgeTheme.textSecondary)
        }.font(BridgeFont.caption).bridgeCard(padding: 11)
    }

    private func receiptRow(_ receipt: HistoryRecoveryReceipt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text((receipt.undoOf == nil ? "Applied · " : "Undone · ") + Self.clock.string(from: receipt.date)).font(BridgeFont.bodyMedium)
                Spacer()
                if receipt.undoOf == nil && !receipts.contains(where: { $0.undoOf == receipt.id }) {
                    Button("Undo…") { confirmation = .undo(receipt) }.disabled(busy != nil)
                }
            }
            Text(receipt.id).font(BridgeFont.caption).textSelection(.enabled)
            Text("\(receipt.changes.count) conversations · \(receipt.counts.turns) turn groups")
            DisclosureGroup("Review batch") {
                ForEach(receipt.changes) { change in
                    Text(verbatim: change.title + " · " + change.reason)
                }
            }
        }.bridgeCard(padding: 12)
    }

    @MainActor private func readReceipts() async {
        do { receipts = try await service.receipts() }
        catch { self.error = error.localizedDescription }
    }

    @MainActor private func scan() {
        guard busy == nil else { return }
        scanning = true; progress = 0; query = ""; error = nil; message = nil; plan = nil; filter = .all
        busy = Task { @MainActor in
            defer { busy = nil; scanning = false }
            do {
                plan = try await service.scan { i,total in
                    Task { @MainActor in progress = Double(i) / Double(max(1,total)) }
                }
            } catch is CancellationError { message = "Scan cancelled. No activity was changed." }
            catch { self.error = error.localizedDescription }
        }
    }

    @MainActor private func commit(_ action: Action) {
        guard busy == nil else { return }
        error = nil; message = nil
        busy = Task { @MainActor in
            defer { busy = nil }
            do {
                switch action {
                case .apply(let plan): _ = try await service.apply(planID: plan.id, confirmed: true)
                case .undo(let receipt): _ = try await service.undo(receiptID: receipt.id, confirmed: true)
                }
                plan = nil; filter = .log; message = "History updated. Review the receipt below."
                await readReceipts()
                changed()
            } catch {
                self.error = error.localizedDescription
                plan = nil
                await readReceipts()
            }
        }
    }
}
