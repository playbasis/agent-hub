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
        .help("Review and recover local Codex, Claude Code or Antigravity activity.")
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
    @State private var provider: NativeHistoryAudit.Provider?
    @State private var nativePlan: NativeRecoveryPlan?
    private var audit: NativeHistoryAudit? { nativePlan?.audit }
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
        case apply(HistoryRecoveryPlan), native(NativeRecoveryPlan), undo(HistoryRecoveryReceipt)
        var id: String {
            switch self { case .apply(let p): return p.id; case .native(let p): return p.id; case .undo(let r): return r.id }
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
                    Text("History recovery").font(BridgeFont.heading)
                    Text("All saved dates · Local evidence only").foregroundStyle(BridgeTheme.textSecondary)
                }
                Spacer()
                if scanning {
                    Button("Cancel scan") { busy?.cancel() }
                } else {
                    Button(plan == nil && audit == nil ? "Scan history" : "Rescan") { scan() }
                        .disabled(busy != nil)
                }
            }
            Picker("Provider", selection: $provider) {
                Text("Antigravity").tag(NativeHistoryAudit.Provider?.none)
                ForEach(NativeHistoryAudit.Provider.allCases, id: \.self) { p in
                    Text(p.label).tag(Optional(p))
                }
            }.pickerStyle(.segmented).disabled(busy != nil)
                .onChange(of: provider) { _ in
                    nativePlan = nil; plan = nil; error = nil; message = nil; filter = .all
                }
            if let plan {
                summary(plan)
            } else if provider == nil && !scanning && filter != .log {
                Text("Inspect this Mac for missing responses, tool requests and errors. No provider files will be changed.")
                    .font(BridgeFont.body).foregroundStyle(BridgeTheme.textSecondary)
            }
            if scanning { ProgressView(value: progress).accessibilityLabel("History scan progress") }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(BridgeTheme.warning) }
            if let message { Label(message, systemImage: "checkmark.circle").foregroundStyle(BridgeTheme.success) }
            if let provider {
                Picker("Review", selection: $filter) {
                    Text("Preview").tag(Filter.all)
                    Text("Receipts").tag(Filter.log)
                }.pickerStyle(.segmented).disabled(busy != nil)
                ScrollView {
                    if filter == .log {
                        let batches = receipts.filter { $0.native?.provider == provider }
                        if batches.isEmpty { Text("No recoveries recorded for \(provider.label).") }
                        LazyVStack(spacing: 10) { ForEach(batches) { receiptRow($0) } }
                    } else {
                        Self.auditContent(provider, audit: audit, scanning: scanning)
                    }
                }.accessibilityIdentifier("history.native.audit")
            } else {
                antigravityResults
            }
            Divider()
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy != nil)
                Spacer()
                if busy != nil && !scanning {
                    ProgressView().controlSize(.small)
                    Text("Checking records…").font(BridgeFont.secondary)
                }
                if let nativePlan, nativePlan.canApply, filter != .log {
                    Button("Apply verified changes…") { confirmation = .native(nativePlan) }
                        .buttonStyle(BridgePrimaryButtonStyle(compact: true))
                        .accessibilityIdentifier("history.native.apply")
                        .disabled(busy != nil)
                }
                if provider == nil, let plan, filter != .log {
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
        .alert(item: $confirmation, content: confirm)
    }

    @ViewBuilder private var antigravityResults: some View {
        Picker("Evidence", selection: $filter) {
            ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden()
        if filter != .log {
            TextField("Find a conversation by name or ID", text: $query).textFieldStyle(.roundedBorder)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if filter == .log {
                    let batches = receipts.filter { $0.native == nil }
                    if batches.isEmpty { Text("No recoveries recorded.") }
                    ForEach(batches) { receipt in receiptRow(receipt) }
                } else if plan != nil {
                    let items = visible
                    if items.isEmpty { Text("No conversations match this filter.") }
                    ForEach(items) { item in row(item) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func auditContent(_ provider: NativeHistoryAudit.Provider, audit: NativeHistoryAudit?, scanning: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Preview · No changes until you confirm", systemImage: "lock")
                .font(BridgeFont.bodyMedium)
            if let audit {
                if audit.skipped > 0 {
                    Label("Incomplete inventory. \(audit.skipped) skipped. Candidates withheld.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(BridgeTheme.warning)
                } else if provider == .codex && !audit.indexChecked {
                    Label("Native index unavailable. Cannot verify Codex candidates.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(BridgeTheme.warning)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("Saved · \(audit.sessions) sessions · \(audit.rows) \(audit.unit)").font(BridgeFont.bodyMedium)
                    Text("Missing: \(audit.missingModel) model labels · \(audit.missingTotal) token totals · \(audit.missingTools) tool counts")
                    Text("\(audit.partialUsage) partial totals · \(audit.missingStepModel) unnamed model steps · \(audit.submissions) submissions excluded")
                }.frame(maxWidth: .infinity, alignment: .leading).bridgeCard(padding: 12)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Backfill candidates").font(BridgeFont.bodyMedium)
                    if provider == .codex {
                        Text("\(audit.usageFills) empty model and usage records · \(audit.checkpointFills) supporting checkpoints")
                    }
                    Text("\(audit.existingSessionAdds) \(audit.unit) in saved sessions · \(audit.newSessionAdds) in \(audit.newSessions) new sessions")
                    Text("\(audit.toolFills) existing tool counts to fill · \(audit.tools) calls and \(audit.tokens) tokens across all candidates")
                    Text("These are source observations, not a change to lifetime usage.").foregroundStyle(BridgeTheme.textSecondary)
                }.frame(maxWidth: .infinity, alignment: .leading).bridgeCard(padding: 12)
                DisclosureGroup("Evidence and limits") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ledger: \(Self.clock.string(from: audit.asOf)) · \(audit.files) files inspected · \(audit.heldFiles) held")
                        Text("\(audit.unseenRows) unseen \(audit.unit) · \(audit.heldRows) held · \(audit.conflicts) existing rows disagree")
                        Text("Repeated IDs: \(audit.repeatedInLedger) saved · \(audit.repeatedInSources) in local files")
                        Text(provider == .codex
                             ? "Requires matching rollout and index evidence. \(audit.extraCheckpoints) unmatched checkpoints on saved turns are not added."
                             : "One request per ID, including subagents. Repeated fragments are not additional usage.")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(scanning ? "Comparing \(provider.label) records with the saved ledger…" :
                        "Scan local \(provider.label) files for missing turns, model labels, token totals and tool calls. Large archives can take several minutes.")
                Text("Shared, incomplete or recently changed records are held for review. No provider connection is needed.")
                    .foregroundStyle(BridgeTheme.textSecondary)
            }
        }.font(BridgeFont.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor private func confirm(_ action: Action) -> Alert {
        let undo: Bool
        let count: Int
        switch action {
        case .native(let p):
            let a = p.audit
            let detail = "\(a.newSessions) new sessions · \(a.proposed) new \(a.unit)\n\(a.toolFills) tool counts and \(a.usageFills) empty usage records to fill\n\(a.tokens) tokens · \(a.tools) tool calls\n\nThe Hub will recheck the evidence and save a rollback receipt. This can take several minutes."
            return Alert(title: Text("Recover \(a.provider.label) history?"), message: Text(detail),
                         primaryButton: .default(Text("Apply")) { commit(action) }, secondaryButton: .cancel())
        case .apply(let p): undo = false; count = p.eligible.count
        case .undo(let r): undo = true; count = r.changes.count
        }
        let info = undo ? "Reverse only this batch. Changed records or new work in a recovered session block undo." :
            "This includes all \(count) verified conversations, even those hidden by filters. A rollback snapshot will be saved first."
        return Alert(title: Text(undo ? "Undo this recovery?" : "Apply verified history?"),
                     message: Text(info), primaryButton: .default(Text(undo ? "Undo recovery" : "Apply")) { commit(action) },
                     secondaryButton: .cancel())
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
            if let a = receipt.native {
                Text("\(a.provider.label) · \(a.newSessions) new sessions · \(receipt.counts.turns) affected records")
                Text("\(a.tokens) tokens · \(a.tools) tool calls")
            } else {
                Text("\(receipt.changes.count) conversations · \(receipt.counts.turns) turn groups")
                DisclosureGroup("Review batch") {
                    ForEach(receipt.changes) { change in
                        Text(verbatim: change.title + " · " + change.reason)
                    }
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
                let update: @Sendable (Int, Int) -> Void = { i,total in
                    Task { @MainActor in progress = Double(i) / Double(max(1,total)) }
                }
                if let provider {
                    nativePlan = nil
                    nativePlan = try await service.scanNative(provider, progress: update)
                } else {
                    plan = try await service.scan(progress: update)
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
                case .native(let p): _ = try await service.apply(planID: p.id, confirmed: true)
                case .apply(let plan): _ = try await service.apply(planID: plan.id, confirmed: true)
                case .undo(let receipt): _ = try await service.undo(receiptID: receipt.id, confirmed: true)
                }
                plan = nil; nativePlan = nil; filter = .log; message = "History updated. Review the receipt below."
                await readReceipts()
                changed()
            } catch {
                self.error = error.localizedDescription
                plan = nil; nativePlan = nil
                await readReceipts()
            }
        }
    }
}
