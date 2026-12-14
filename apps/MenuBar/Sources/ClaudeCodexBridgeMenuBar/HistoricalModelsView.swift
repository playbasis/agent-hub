import Foundation
import SwiftUI
import BridgeCore

/// A separate scope from the roster: no archive turns are retained by the UI.
struct HistoricalModelsView<Fallback: View>: View {
    let provider: AgentName?
    let fallback: () -> Fallback
    @State private var snapshot: HistoricalModelIndex.Snapshot?
    @State private var loadedProvider: AgentName?
    @State private var loading = false
    @State private var failed = false
    @State private var rebuild = UUID()

    private struct Request: Hashable {
        let provider: AgentName?
        let rebuild: UUID
    }
    private var key: Request { .init(provider: provider, rebuild: rebuild) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    if let snapshot, loadedProvider == provider {
                        Text("All saved model history").font(BridgeFont.heading)
                        Text("\(snapshot.sessionsScanned.formatted()) sessions checked · as of \(snapshot.asOf.formatted(date: .abbreviated, time: .shortened))")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    } else {
                        Text(failed ? "Saved model history unavailable" : "Preparing saved model history").font(BridgeFont.heading)
                        Text("Showing the recent activity snapshot below.")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    }
                    if failed, snapshot != nil, loadedProvider == provider {
                        Label("Refresh failed. Keeping the last saved report.", systemImage: "exclamationmark.circle")
                            .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                    }
                }
                Spacer(minLength: 0)
                if loading { ProgressView().controlSize(.small).accessibilityLabel("Reading saved history") }
                Button(failed ? "Retry" : "Update history") { rebuild = UUID() }
                    .disabled(loading)
                    .help("Reads the local archive. Does not contact the providers.")
            }
            .padding(14).bridgeCard(padding: 0)
            if let snapshot, loadedProvider == provider {
                saved(snapshot)
            } else { fallback() }
        }
        .task(id: key, priority: .utility) {
            let request = key
            while !Task.isCancelled {
                loading = true
                do {
                    let result = try await ActivityReportingService.shared.historicalModels(provider: request.provider)
                    try Task.checkCancellation()
                    snapshot = result
                    loadedProvider = request.provider
                    failed = false
                } catch {
                    if Task.isCancelled { return }
                    failed = true
                }
                loading = false
                // Ordinary activity polls must not interrupt a cold build.
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    private func saved(_ value: HistoricalModelIndex.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(value.observedSteps.formatted()) observed model steps").font(BridgeFont.heading)
            Text("Saved native history, not provider billing. Missing figures aren’t counted as zero.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            if value.unmeasuredTurns > 0 || value.undatedOrUnallocatedTurns > 0 || value.omittedMalformedSessions > 0 {
                Text("\(value.unmeasuredTurns.formatted()) turns without a measured step count · \(value.undatedOrUnallocatedTurns.formatted()) unallocated turns" +
                     (value.omittedMalformedSessions > 0 ? " · \(value.omittedMalformedSessions.formatted()) unreadable session dates" : ""))
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(value.modelRows) { row in
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        identity(row); Spacer(minLength: 12); measurements(row)
                    }
                    VStack(alignment: .leading, spacing: 6) { identity(row); measurements(row) }
                }
                .accessibilityElement(children: .combine)
            }
            if value.modelRows.isEmpty {
                Text("No recorded model measurements match this provider.").font(BridgeFont.secondary)
            }
        }.padding(16).bridgeCard(padding: 0)
    }

    private func identity(_ row: HistoricalModelIndex.Model) -> some View {
        HStack(spacing: 8) {
            AgentAvatar(name: row.id.provider.rawValue, size: 19)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.id.model.map { ModelNaming.display($0) } ?? "Model not recorded")
                    .font(BridgeFont.secondaryMedium)
                Text("\(ActivityTitles.providerName(row.id.provider)) · \(row.sessions.formatted()) \(row.sessions == 1 ? "session" : "sessions")")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            }
        }
    }

    private func measurements(_ row: HistoricalModelIndex.Model) -> some View {
        HStack(alignment: .top, spacing: 12) {
            metric("steps", row.steps, partial: row.stepsArePartial)
            metric("tokens", row.tokens, partial: row.tokensArePartial).help(row.tokenCoverage)
            metric("output", row.output, partial: row.outputIsPartial).help(row.outputCoverage)
        }
    }

    private func metric(_ title: String, _ value: Int?, partial: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value.map { (partial ? "≥" : "") + ActivityFormat.compact($0) } ?? "—")
                .font(BridgeFont.bodyMedium.monospacedDigit())
            Text(title).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
        }.frame(minWidth: 52, alignment: .trailing)
    }
}
