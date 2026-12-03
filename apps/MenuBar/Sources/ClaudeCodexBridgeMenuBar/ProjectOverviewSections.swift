import AppKit
import BridgeCore
import SwiftUI

// The overview's lower sections: what changed in a window, autonomy by stage,
// and how we got here. Each statement keeps its date and source; agent
// activity appears only as *nearby work*, never as a cause.

extension ProjectProfile.Event.Kind {
    var icon: String {
        switch self {
        case .release: return "shippingbox.fill"
        case .backout: return "arrow.uturn.backward.circle.fill"
        case .decision: return "signpost.right.fill"
        case .verification: return "checkmark.seal.fill"
        case .incident: return "exclamationmark.triangle.fill"
        case .milestone: return "flag.fill"
        }
    }
    var color: Color {
        switch self {
        case .release: return BridgeTheme.brand
        case .backout: return BridgeTheme.warning
        case .decision: return BridgeTheme.textPrimary
        case .verification: return BridgeTheme.success
        case .incident: return BridgeTheme.danger
        case .milestone: return BridgeTheme.textSecondary
        }
    }
    var label: String {
        switch self {
        case .release: return "Release"
        case .backout: return "Backout"
        case .decision: return "Decision"
        case .verification: return "Verification"
        case .incident: return "Incident"
        case .milestone: return "Milestone"
        }
    }
}

// MARK: What changed

struct OverviewChangesSection: View {
    var overview: ProjectOverview
    /// When the newest brief for this project was saved, if any.
    var lastBrief: Date?
    var openBrief: () -> Void
    @Binding var window: ProjectOverview.Window
    @State private var showsAll = false
    /// Enough to see the shape of the week without pushing the details off the page.
    private let visible = 5

    var body: some View {
        let start = overview.windowStart(window, lastBrief: lastBrief)
        let changes = start.map { overview.changes(since: $0) } ?? []
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                OverviewHeader(title: "What changed", icon: "clock.arrow.circlepath", count: changes.count)
                Spacer(minLength: 8)
                Picker("Window", selection: $window) {
                    ForEach(ProjectOverview.Window.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
                if let start {
                    Text(caption(start: start, count: changes.count))
                        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).padding(.vertical, 8)
                    if changes.isEmpty {
                        Text("Nothing in the profile was observed in this window. Older evidence still stands; it just isn't new.")
                            .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
                    }
                    ForEach(Array(changes.prefix(showsAll ? changes.count : visible).enumerated()), id: \.offset) { index, change in
                        if index > 0 { Divider().overlay(BridgeTheme.separator) }
                        changeRow(change).padding(.vertical, 8)
                    }
                    if changes.count > visible {
                        Divider().overlay(BridgeTheme.separator)
                        Button(showsAll ? "Show fewer" : "Show all \(changes.count) changes") { showsAll.toggle() }
                            .buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.textSecondary)).padding(.vertical, 9)
                    }
                } else {
                    HStack(spacing: 10) {
                        Text("No brief has been saved for this project, so there is nothing to compare against yet.")
                            .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if !ProjectOverviewDatedReplay.isRequested {
                            Button("Open brief", action: openBrief).buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                        }
                    }.padding(.vertical, 10)
                }
            }.padding(.horizontal, 12).bridgeCard(padding: 0)
        }
    }

    private func caption(start: Date, count: Int) -> String {
        let from = start.formatted(.dateTime.month(.abbreviated).day().hour().minute().timeZone(.exemplarLocation))
        let what = count == 1 ? "1 change" : "\(count) changes"
        switch window {
        case .sinceLastBrief: return "\(what) observed since your last saved brief (\(from))"
        case .today: return "\(what) observed today, \(overview.zone.identifier) time"
        case .thisWeek: return "\(what) observed since Monday, \(overview.zone.identifier) time"
        }
    }

    @ViewBuilder private func changeRow(_ change: ProjectOverview.Change) -> some View {
        let style = changeStyle(change.kind)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: style.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(style.color).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(change.title).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    Tag(text: style.label, color: style.tint)
                }
                if let evidence = change.evidence { EvidenceLine(evidence: evidence, lead: nil, showsReference: false) }
                else { Text(change.observed.formatted(date: .abbreviated, time: .omitted)).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func changeStyle(_ kind: ProjectOverview.Change.Kind) -> (icon: String, color: Color, label: String, tint: Color?) {
        switch kind {
        case .release: return ("shippingbox.fill", BridgeTheme.brand, "Release", nil)
        case .fact(let status):
            switch status {
            case .verified: return ("checkmark.circle.fill", BridgeTheme.success, "Verified", BridgeTheme.success)
            case .unconfirmed: return ("questionmark.circle.fill", BridgeTheme.warning, "Unconfirmed", BridgeTheme.warning)
            case .contradicted: return ("xmark.octagon.fill", BridgeTheme.danger, "Contradicted", BridgeTheme.danger)
            case .held: return ("pause.circle.fill", BridgeTheme.textSecondary, "Held", nil)
            }
        case .event(let kind): return (kind.icon, kind.color, kind.label, nil)
        case .risk: return ("exclamationmark.triangle.fill", BridgeTheme.warning, "Risk", BridgeTheme.warning)
        }
    }
}

// MARK: Autonomy by stage

struct AutonomyStagesSection: View {
    var stages: [ProjectOverview.StageRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            OverviewHeader(title: "Who decides, by stage", icon: "point.3.connected.trianglepath.dotted", count: stages.count)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                ForEach(Array(stages.enumerated()), id: \.offset) { index, row in
                    stageCard(index: index, row: row)
                }
            }
            Text("There is no overall “percent autonomous”. A stage a person owns by design is a decision, not unfinished automation.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func style(_ state: ProjectProfile.Stage.State) -> (icon: String, color: Color) {
        switch state {
        case .demonstrated: return ("checkmark.circle.fill", BridgeTheme.success)
        case .partial: return ("circle.lefthalf.filled", BridgeTheme.warning)
        case .humanOwned: return ("person.fill", BridgeTheme.brand)
        case .notDemonstrated: return ("circle.dashed", BridgeTheme.textSecondary)
        }
    }

    private func stageCard(index: Int, row: ProjectOverview.StageRow) -> some View {
        let stage = row.stage
        let style = style(stage.state)
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("\(index + 1)").font(BridgeFont.captionMedium).monospacedDigit().foregroundStyle(BridgeTheme.textSecondary)
                        .frame(width: 20, height: 20).background(Circle().fill(Color.white.opacity(0.07)))
                    Text(stage.name).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary).lineLimit(2)
                    Spacer(minLength: 0)
                    if index < stages.count - 1 {
                        Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(BridgeTheme.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
                HStack(spacing: 6) {
                    Label(stage.state.label, systemImage: style.icon).font(BridgeFont.micro).foregroundStyle(style.color)
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(style.color.opacity(0.14))).fixedSize()
                    if let environment = stage.environment { Tag(text: environment) }
                }
                if let shown = stage.demonstrated { labelled("Shown", shown) }
                if let boundary = stage.humanBoundary { labelled("Person", boundary) }
                if let next = stage.nextProof { labelled("Next proof", next, emphasis: true) }
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let evidence = row.evidence { EvidenceLine(evidence: evidence, lead: nil, showsAge: stage.observedAt != nil) }
        }
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .bridgeCard(padding: 12)
    }

    private func labelled(_ label: String, _ text: String, emphasis: Bool = false) -> some View {
        (Text("\(label)  ").font(BridgeFont.captionMedium).foregroundColor(BridgeTheme.textTertiary)
         + Text(text).font(BridgeFont.secondary).foregroundColor(emphasis ? BridgeTheme.textPrimary : BridgeTheme.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: How we got here

/// Agent sessions per project day, read from the Hub's own activity.
struct NearbyWork: Equatable, Sendable {
    var perDay: [Date: Int] = [:]
    private var sessionsByDay: [Date: Set<String>] = [:]
    /// Distinct sessions, not a sum of sessions across multiple days.
    var total = 0

    /// Counts distinct top-level sessions with dated native observations.
    /// A session's creation and update dates do not establish activity in
    /// between; missing days are unmeasured rather than evidence of zero work.
    static func build(sessions: [ActivitySession], paths: [String], zone: TimeZone, range: ClosedRange<Date>) -> NearbyWork {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let roots = paths.map { ProjectProfileStore.canonical($0) }
        // Do not settle conflicting observations using input array order.
        let groups = Dictionary(grouping: sessions, by: \.id)
        let ids = Set(groups.compactMap { id, copies -> String? in
            guard let original = copies.first, copies.allSatisfy({ $0.parentSessionID == nil &&
                      $0.provider == original.provider && $0.nativeID == original.nativeID }),
                  let first = original.projectPath else { return nil }
            let folder = ProjectProfileStore.canonical(first)
            guard copies.allSatisfy({ $0.projectPath.map(ProjectProfileStore.canonical) == folder }),
                  roots.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) else { return nil }
            return id
        })
        let end = range.upperBound.addingTimeInterval(0.001)
        let report = ActivityAccounting.build(overview: ActivityOverview(generatedAt: end, sessions: sessions),
                                              sessionIDs: ids, from: range.lowerBound, to: end)
        guard report.isValid else { return NearbyWork() }
        var byDay: [Date: Set<String>] = [:]
        func point(_ date: Date, id: String) {
            guard range.contains(date) else { return }
            byDay[calendar.startOfDay(for: date), default: []].insert(id)
        }
        func interval(_ start: Date, _ finish: Date, id: String) {
            guard finish >= start, !ActivityAnalytics.isSuspectLength(start: start, end: finish),
                  start <= range.upperBound, finish >= range.lowerBound else { return }
            if start == finish { point(start, id: id); return }
            var day = calendar.startOfDay(for: max(start, range.lowerBound))
            var count = 0
            while day <= range.upperBound, day < finish, count < 120 {
                byDay[day, default: []].insert(id)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
                day = next; count += 1
            }
        }
        for observation in report.nativeObservations {
            if let start = observation.startedAt, let finish = observation.completedAt {
                interval(start, finish, id: observation.sessionID)
            } else if let timestamp = observation.timestamp {
                point(timestamp, id: observation.sessionID)
            }
        }
        for receipt in report.receipts where receipt.countsAsModelStep {
            if let timestamp = receipt.timestamp { point(timestamp, id: receipt.sessionID) }
        }
        let unique = byDay.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        return NearbyWork(perDay: byDay.mapValues(\.count), sessionsByDay: byDay, total: unique.count)
    }

    /// Distinct sessions with dated evidence on the event's day or either side.
    func around(_ date: Date, zone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let day = calendar.startOfDay(for: date)
        let days = (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: day) }
        return days.reduce(into: Set<String>()) { $0.formUnion(sessionsByDay[$1] ?? []) }.count
    }
}

struct HowWeGotHereSection: View {
    var overview: ProjectOverview
    var nearby: NearbyWork?
    var openSessions: () -> Void
    /// Newest events shown before "Show all"; nil shows every event.
    var visible: Int? = nil
    var includesNearbyActivity = true
    @State private var showsAll = false

    var body: some View {
        let newestFirst = Array(overview.timeline.reversed())
        let shown = visible.map { showsAll ? newestFirst.count : min($0, newestFirst.count) } ?? newestFirst.count
        VStack(alignment: .leading, spacing: 10) {
            OverviewHeader(title: "How we got here", icon: "point.topleft.down.to.point.bottomright.curvepath", count: overview.timeline.count)
            VStack(alignment: .leading, spacing: 14) {
                if let range = range {
                    strip(range: range).frame(height: 78)
                    legend
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(newestFirst.prefix(shown).enumerated()), id: \.offset) { index, row in
                        eventRow(row, isLast: index == shown - 1)
                    }
                }
                if shown < newestFirst.count || showsAll {
                    Divider().overlay(BridgeTheme.separator)
                    Button(showsAll ? "Show the newest \(visible ?? 0)" : "Show all \(newestFirst.count) events, back to \(newestFirst.last.map { $0.date.formatted(.dateTime.month(.abbreviated).day()) } ?? "")") {
                        showsAll.toggle()
                    }.buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.textSecondary))
                }
            }.bridgeCard(padding: 14)
            if includesNearbyActivity {
                Text("Bars count top-level sessions with dated activity; sub-agents and missing history are not counted. Being close in time doesn't mean a session caused an event.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// From the day before the first event to today (or the last event), at most 120 days.
    private var range: ClosedRange<Date>? {
        guard let first = overview.timeline.first?.date else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = overview.zone
        let start = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: first)) ?? first
        let lastEvent = overview.timeline.last?.date ?? first
        let end = calendar.startOfDay(for: max(overview.builtAt, lastEvent)).addingTimeInterval(86_399)
        let capped = max(start, end.addingTimeInterval(-120 * 86_400))
        return capped...end
    }

    private var legend: some View {
        HStack(spacing: 14) {
            if includesNearbyActivity {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1.5).fill(BridgeTheme.textTertiary).frame(width: 8, height: 10)
                    Text(nearby == nil ? "Top-level sessions with dated activity (reading…)" : "Top-level sessions with dated activity · \(nearby?.total ?? 0) distinct in range")
                }
            } else {
                Text("Session activity excluded from this replay")
            }
            HStack(spacing: 5) {
                Rectangle().fill(BridgeTheme.textTertiary.opacity(0.6)).frame(width: 1, height: 10)
                Text(includesNearbyActivity ? "Today" : "Checkpoint")
            }
            Spacer()
            if nearby != nil {
                Button("Open sessions", action: openSessions).buttonStyle(BridgeLinkButtonStyle(color: BridgeTheme.brand))
            }
        }
        .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
    }

    /// One shared time axis: activity bars underneath, event markers on top.
    private func strip(range: ClosedRange<Date>) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let span = max(range.upperBound.timeIntervalSince(range.lowerBound), 1)
            let x: (Date) -> CGFloat = { CGFloat($0.timeIntervalSince(range.lowerBound) / span) * width }
            let days = max(1, Int((span / 86_400).rounded(.up)))
            let dayWidth = width / CGFloat(days)
            let barWidth = min(14, max(2, dayWidth - 2))
            let peak = max(1, nearby?.perDay.values.max() ?? 1)
            ZStack(alignment: .topLeading) {
                // Baseline
                Rectangle().fill(BridgeTheme.separator).frame(width: width, height: 1).offset(y: 62)
                // Activity bars, anchored to the baseline.
                ForEach(Array((nearby?.perDay ?? [:]).filter { range.contains($0.key) }.sorted { $0.key < $1.key }), id: \.key) { day, count in
                    let height = max(2, CGFloat(count) / CGFloat(peak) * 34)
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(BridgeTheme.textTertiary.opacity(0.55))
                        .frame(width: barWidth, height: height)
                        .offset(x: x(day) + (dayWidth - barWidth) / 2, y: 62 - height)
                        .help("\(day.formatted(.dateTime.month(.abbreviated).day())): \(count) top-level session\(count == 1 ? "" : "s") with dated activity")
                }
                // Today
                Rectangle().fill(BridgeTheme.textTertiary.opacity(0.6)).frame(width: 1, height: 52).offset(x: min(width - 1, x(overview.builtAt)), y: 12)
                // Event markers, one per day: same-day events share a marker with a count.
                ForEach(markers(range: range), id: \.day) { marker in
                    let kind = marker.rows[0].event.kind
                    let centre = x(marker.day) + dayWidth / 2
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: kind.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(kind.color)
                            .frame(width: 18, height: 18).background(Circle().fill(BridgeTheme.ink))
                        if marker.rows.count > 1 {
                            Text("\(marker.rows.count)").font(.system(size: 8, weight: .bold)).monospacedDigit().foregroundStyle(BridgeTheme.ink)
                                .padding(.horizontal, 3).background(Capsule().fill(BridgeTheme.textSecondary)).offset(x: 6, y: -4)
                        }
                    }
                    .offset(x: min(max(0, centre - 9), width - 18), y: 2)
                    .help(marker.rows.map { "\($0.event.kind.label): \($0.event.title)" }.joined(separator: "\n"))
                }
                // Axis labels: first, middle, last day.
                ForEach([range.lowerBound, Date(timeIntervalSince1970: (range.lowerBound.timeIntervalSince1970 + range.upperBound.timeIntervalSince1970) / 2), range.upperBound], id: \.self) { date in
                    Text(date.formatted(.dateTime.month(.abbreviated).day()))
                        .font(BridgeFont.micro).foregroundStyle(BridgeTheme.textTertiary)
                        .fixedSize()
                        .frame(width: 60, alignment: date == range.lowerBound ? .leading : date == range.upperBound ? .trailing : .center)
                        .offset(x: date == range.lowerBound ? 0 : date == range.upperBound ? width - 60 : x(date) - 30, y: 66)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(includesNearbyActivity ? "Timeline of \(overview.timeline.count) events with recorded top-level sessions per day" :
            "Timeline of \(overview.timeline.count) events at the replay checkpoint. Session activity is excluded.")
    }

    private struct Marker { var day: Date; var rows: [ProjectOverview.EventRow] }

    private func markers(range: ClosedRange<Date>) -> [Marker] {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = overview.zone
        let grouped = Dictionary(grouping: overview.timeline.filter { range.contains($0.date) }) { calendar.startOfDay(for: $0.date) }
        return grouped.map { Marker(day: $0.key, rows: $0.value) }.sorted { $0.day < $1.day }
    }

    private func eventRow(_ row: ProjectOverview.EventRow, isLast: Bool) -> some View {
        let kind = row.event.kind
        let count = nearby?.around(row.date, zone: overview.zone)
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Image(systemName: kind.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(kind.color).frame(width: 22, height: 22)
                if !isLast { Rectangle().fill(BridgeTheme.separator).frame(width: 1).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.date.formatted(.dateTime.month(.abbreviated).day())).font(BridgeFont.captionMedium).monospacedDigit()
                        .foregroundStyle(BridgeTheme.textSecondary).frame(minWidth: 44, alignment: .leading)
                        .help(includesNearbyActivity ? (count.map { $0 > 0 ? "\($0) top-level session\($0 == 1 ? "" : "s") with dated activity on this day or a neighbouring day. Nearby work is not necessarily related." : "No top-level sessions with dated activity nearby." } ?? "Nearby work is still being read.") : "Session activity excluded from this replay.")
                    Text(row.event.title).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary).fixedSize(horizontal: false, vertical: true)
                    Tag(text: kind.label)
                }
                if let detail = row.event.detail {
                    Text(detail).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if let evidence = row.evidence { EvidenceLine(evidence: evidence, lead: nil, showsAge: false) }
            }.padding(.bottom, isLast ? 0 : 12)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Chrome

/// A section header: a quiet glyph, a title and an optional count.
struct OverviewHeader: View {
    var title: String
    var icon: String
    var count: Int? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(BridgeTheme.textTertiary)
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(BridgeTheme.textPrimary).lineLimit(1).fixedSize()
            if let count { Text("\(count)").font(BridgeFont.secondary).monospacedDigit().foregroundStyle(BridgeTheme.textTertiary).fixedSize() }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// A subsection inside a section: smaller than `OverviewHeader`, with an
/// optional one-line explanation beside it.
struct OverviewSubheader: View {
    var title: String
    var count: Int? = nil
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(BridgeFont.heading).foregroundStyle(BridgeTheme.textPrimary).fixedSize()
                if let count { Text("\(count)").font(BridgeFont.caption).monospacedDigit().foregroundStyle(BridgeTheme.textTertiary) }
            }
            if let detail {
                Text(detail).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// How many comparable worktrees sit behind production's migration.
enum OverviewSchemaCoverage {
    /// nil means the worktree couldn't be compared, not that it is current.
    static func counts(_ values: [Bool?]) -> (behind: Int, comparable: Int, unknown: Int) {
        (values.filter { $0 == true }.count, values.compactMap { $0 }.count, values.filter { $0 == nil }.count)
    }
}
