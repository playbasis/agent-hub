import AppKit
import BridgeCore
import SwiftUI

/// Explicitly configured local files are compared, never applied automatically.
struct ProjectSourceReviewSection: View {
    let project: String
    let observers: [ProjectProfile.SourceObserver]
    /// The parent changes this when a new profile or worktree refresh completes.
    let revision: Date
    var timeZone: TimeZone = .current
    var onReviewed: @MainActor (String, Date) -> Void = { _, _ in }
    @State private var current: (key: Key, rows: [Entry])?
    @State private var revealTicket: UUID?
    @State private var revealError: String?

    private struct Key: Equatable, Sendable {
        let project: String
        let revision: Date
        let observers: [ProjectProfile.SourceObserver]
    }
    private struct Entry: Sendable {
        let observer: ProjectProfile.SourceObserver
        let row: ProjectSourceObservation.Review
    }
    private var request: Key { .init(project: project, revision: revision, observers: observers) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            OverviewSubheader(title: "Source review", count: observers.count,
                              detail: "Local receipt fields compared with your saved reference. A match is not a live health check.")
            if let current, current.key.project == project, current.key.observers == observers {
                if current.key.revision != revision {
                    Text("Updating · showing previous source review")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if current.rows.isEmpty && !observers.isEmpty {
                        Text("No source matched this checkpoint.").font(BridgeFont.caption).padding(.vertical, 10)
                    }
                    ForEach(Array(current.rows.enumerated()), id: \.offset) { index, entry in
                        if index > 0 { Divider().overlay(BridgeTheme.separator) }
                        reviewRow(entry.row, observer: entry.observer, canReveal: current.key == request).padding(.vertical, 10)
                    }
                }.padding(.horizontal, 14).bridgeCard(padding: 0)
            } else {
                Text("Reading configured sources…").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
            }
            if let revealError { Text(revealError).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
        }
        .task(id: request) { @MainActor in
            let key = request
            let rows = await Task.detached(priority: .utility) {
                let now = ProjectOverviewDatedReplay.now
                return key.observers.compactMap { observer -> Entry? in
                    let row = ProjectSourceObservation.review(observer, asOf: now)
                    guard Self.admits(row, mode: ProjectOverviewDatedReplay.mode, zone: timeZone) else { return nil }
                    return Entry(observer: observer, row: row)
                }
            }.value
            guard !Task.isCancelled else { return }
            current = (key, rows)
            onReviewed(key.project, key.revision)
        }
        .onChange(of: request) { _ in revealTicket = nil; revealError = nil }
        .onDisappear { revealTicket = nil }
        .accessibilityIdentifier("bridge.project.source-review")
    }

    static func admits(_ row: ProjectSourceObservation.Review, mode: ProjectOverviewDatedReplay.Mode, zone: TimeZone) -> Bool {
        switch mode {
        case .live: return true
        case .invalid: return false
        case .fixture(let checkpoint):
            return row.digest != nil && checkpoint.manifest.sources.contains { $0.path == row.path && $0.sha256 == row.digest } &&
                row.observed.map { ProjectOverviewDatedReplay.allows($0, zone: zone, asOf: checkpoint.cutoff) } == true
        }
    }

    private func reviewRow(_ row: ProjectSourceObservation.Review, observer: ProjectProfile.SourceObserver, canReveal: Bool) -> some View {
        let matches = row.state == .unchanged
        let status = row.state == .changed ? "Review changes" : matches ?
            (row.configuredPinMatched == true ? "Pinned file matches" : "Selected fields match") : "Unavailable"
        let observedDate = row.observed.map { "Receipt observed \(Self.displayDate($0, zone: timeZone))" }
        // A match is already stated by the status on the right and the
        // section's note; repeat only messages that add something.
        let detail = matches ? (observedDate ?? row.message) : ([row.message] + [observedDate].compactMap { $0 }).joined(separator: " · ")
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                Text(detail).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let recovery = row.recovery {
                    let summary = Self.recoveryText(recovery, pinMatched: row.configuredPinMatched)
                    Text(summary).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("bridge.project.recovery-rehearsal")
                }
                ForEach(Array(row.differences.enumerated()), id: \.offset) { _, difference in
                    Text("\(difference.label): saved \(difference.expected) · source \(difference.observed)")
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Label(status, systemImage: matches ? "checkmark.circle" : "exclamationmark.triangle.fill")
                .font(BridgeFont.captionMedium).foregroundStyle(matches ? BridgeTheme.textSecondary : BridgeTheme.warning).fixedSize()
            Button(ProjectOverviewFileAction.wording(live: "Reveal source", replay: "Open checked historical source")) { Task { @MainActor in await reveal(row, observer: observer) } }
                .buttonStyle(BridgeSecondaryButtonStyle(compact: true)).fixedSize()
                .disabled(row.state == .unavailable || !canReveal || revealTicket != nil)
                .accessibilityHint(ProjectOverviewFileAction.wording(live: "Rechecks the observed file before showing it in Finder.", replay: "Opens the checked historical source."))
        }
        .accessibilityElement(children: .contain)
    }

    static func recoveryText(_ recovery: ProjectRecoveryRehearsal.Readback, pinMatched: Bool?) -> String {
        switch recovery {
        case .unavailable:
            return "Local rehearsal details could not be verified from this receipt. Production recovery remains unconfirmed."
        case .reported(let value):
            let receipt = pinMatched == true ? "Pinned local receipt" : "Local receipt · selected fields only"
            return "\(receipt): synthetic restore and read/write probes reported passed; \(value.protectedWitnesses) protected witnesses reported unchanged. This does not establish production recovery or latest-write recovery."
        }
    }

    @MainActor private func reveal(_ row: ProjectSourceObservation.Review, observer: ProjectProfile.SourceObserver) async {
        let key = request, ticket = UUID()
        guard revealTicket == nil, current?.key == key, observer.path == row.path, let digest = row.digest else { return }
        revealTicket = ticket; revealError = nil
        let result: ProjectMemoryReadPool.Result<Bool> = await ProjectMemoryReadPool.shared.perform { () -> Bool in
            let before = ProjectProfileStore.load()
            guard let approved = before.profiles[key.project]?.sourceObservers, approved == key.observers else { return false }
            let checked = ProjectSourceObservation.review(observer)
            guard checked.state != .unavailable, checked.digest == digest else { return false }
            let after = ProjectProfileStore.load()
            guard let currentObservers = after.profiles[key.project]?.sourceObservers else { return false }
            return currentObservers == key.observers
        }
        guard revealTicket == ticket, !Task.isCancelled, current?.key == key else { return }
        revealTicket = nil
        guard case .success(true) = result else {
            revealError = "The source could not be rechecked. Refresh the project before opening it."
            return
        }
        ProjectOverviewFileAction.reveal(row.path)
    }

    static func displayDate(_ value: ProjectSourceObservation.ObservedDate, zone: TimeZone) -> String {
        if case let .day(year, month, day) = value {
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            guard (1...12).contains(month) else { return "date unavailable" }
            return "\(day) \(months[month - 1]) \(year)"
        }
        guard case let .timestamp(instant) = value else { return "date unavailable" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "d MMM yyyy, HH:mm"
        return formatter.string(from: instant)
    }

    /// Other report windows are instants, not source calendar-day fields.
    static func displayDate(_ value: Date, zone: TimeZone) -> String {
        displayDate(.timestamp(value), zone: zone)
    }
}
