import BridgeCore
import SwiftUI

struct CaptainBriefCard: View {
    let brief: CaptainBrief
    let reviews: [CommitReview]?
    let incomplete: Bool
    let loadingGit: Bool
    let wide: Bool
    let choose: (CommitReview) -> Void
    @State private var expanded = false
    @State private var showCommits = false
    private var showcaseOnly: Bool { brief.lines.first?.kind == .highlight }

    private var checkpoint: String {
        if let date = brief.lines.first?.evidence?.observed, date != .distantPast {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = brief.zone
            formatter.dateFormat = "d MMM yyyy"
            return "Recorded \(formatter.string(from: date)) · not a live check"
        }
        return showcaseOnly ? "Local work · showcase figures are undated, not acceptance checks" : "Local work · no dated checkpoint"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: "Captain’s Brief", icon: "safari",
                       subtitle: checkpoint,
                       info: "Statements retain the scope and date of their source. Accepting a commit records your judgment of local work only. It never confirms deployment or someone else’s acceptance.")
            if incomplete {
                Label("Some linked worktrees could not be checked.", systemImage: "exclamationmark.triangle")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.warning)
            }
            if showcaseOnly || brief.lines.isEmpty {
                recentChanges
            }
            if wide, let next = brief.next, !brief.lines.isEmpty {
                HStack(alignment: .top, spacing: 18) {
                    observations
                    Divider()
                    row(next).frame(maxWidth: 325, alignment: .leading)
                }.fixedSize(horizontal: false, vertical: true)
            } else {
                if let next = brief.next { row(next) }
                observations
            }
            if !showcaseOnly && !brief.lines.isEmpty { recentChanges }
            Divider()
            if loadingGit {
                Text("Reading recent commits…").font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            } else if let reviews, !reviews.isEmpty {
                DisclosureGroup(isExpanded: $showCommits) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(reviews) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(item.commit.id.prefix(8)).font(BridgeFont.caption.monospaced())
                                    .foregroundStyle(BridgeTheme.textSecondary)
                                    .help(ProjectMemoryAssumptionsSection.timestamp(item.commit.timestamp, zone: brief.zone))
                                Text(verbatim: item.commit.subject).font(BridgeFont.secondary).lineLimit(2)
                                    .help(item.commit.subject)
                                Spacer(minLength: 4)
                                if let decision = item.decision {
                                    Text(decision.decision.rawValue.capitalized).font(BridgeFont.captionMedium)
                                        .foregroundStyle(BridgeTheme.textSecondary).help(decision.summary ?? decision.title)
                                } else {
                                    Button("Review") { choose(item) }
                                        .accessibilityLabel("Review \(item.commit.subject)")
                                        .accessibilityIdentifier("bridge.captain.review.\(item.commit.id)")
                                }
                            }
                        }
                    }.padding(.top, 8)
                } label: {
                    Text("Review recent commits · \(reviews.count)").font(BridgeFont.secondaryMedium)
                }.disclosureGroupStyle(BridgeDisclosureStyle())
            } else {
                Text(reviews == nil ? "Commit review unavailable. Check the repository and local ledger." : "No local commits available to review.")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .bridgeCard(padding: 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bridge.captain-brief")
    }

    @MainActor @ViewBuilder private var recentChanges: some View {
        if let reviews, let first = reviews.first {
            let many = showcaseOnly || brief.lines.isEmpty
            VStack(alignment: .leading, spacing: 6) {
                Label("Latest in Git · " + ProjectMemoryAssumptionsSection.timestamp(first.commit.timestamp, zone: brief.zone),
                      systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
                ForEach(reviews.prefix(many ? 3 : 1)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.commit.id.prefix(8)).font(BridgeFont.caption.monospaced())
                            .foregroundStyle(BridgeTheme.textSecondary)
                        Text(verbatim: item.commit.subject).font(BridgeFont.secondaryMedium)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .help(ProjectMemoryAssumptionsSection.timestamp(item.commit.timestamp, zone: brief.zone))
                }
            }
        }
    }

    @ViewBuilder private var observations: some View {
        VStack(alignment: .leading, spacing: 10) {
            if brief.lines.isEmpty {
                Text("No dated evidence in the project profile. Check the log and recent commits below.")
                    .font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            }
            if showcaseOnly {
                Label("From the showcase · not rechecked", systemImage: "bookmark")
                    .font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textSecondary)
            }
            ForEach(brief.lines.prefix(expanded ? brief.lines.count : 4)) { item in row(item) }
            if brief.lines.count > 4 {
                Button(expanded ? "Show less" : "Show \(brief.lines.count - 4) more") { expanded.toggle() }
                    .buttonStyle(.link).font(BridgeFont.captionMedium)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ item: CaptainBrief.Line) -> some View {
        let label: (String, String, Color) = {
            switch item.kind {
            case .next: return ("Next check", "scope", BridgeTheme.warning)
            case .observation: return ("Recorded", "doc.text", BridgeTheme.textSecondary)
            case .local: return ("Local only", "desktopcomputer", BridgeTheme.textSecondary)
            case .plan: return ("Plan", "calendar", BridgeTheme.textSecondary)
            case .held: return ("Held", "pause.circle", BridgeTheme.warning)
            case .unconfirmed: return ("Unconfirmed", "questionmark.circle", BridgeTheme.warning)
            case .contradicted: return ("Conflicting", "exclamationmark.triangle", BridgeTheme.danger)
            case .recheck: return ("Check source", "exclamationmark.triangle", BridgeTheme.warning)
            case .highlight: return ("Profile", "bookmark", BridgeTheme.textSecondary)
            }
        }()
        return VStack(alignment: .leading, spacing: 3) {
            if item.kind != .highlight {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(label.0, systemImage: label.1).font(BridgeFont.captionMedium).foregroundStyle(label.2).fixedSize()
                Text(verbatim: item.scope).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
              }
            }
            if item.kind == .next {
                title(item)
                if let detail = item.details { explanation(detail) }
                source(item)
            } else {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 5) {
                        if let detail = item.details { explanation(detail) }
                        source(item)
                    }.padding(.top, 4)
                } label: { title(item) }.disclosureGroupStyle(BridgeDisclosureStyle())
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ item: CaptainBrief.Line) -> some View {
        Text(verbatim: item.title).font(BridgeFont.bodyMedium).foregroundStyle(BridgeTheme.textPrimary)
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }

    private func explanation(_ text: String) -> some View {
        Text(verbatim: text).font(BridgeFont.secondary).foregroundStyle(BridgeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    @ViewBuilder private func source(_ item: CaptainBrief.Line) -> some View {
        if let evidence = item.evidence {
            EvidenceLine(evidence: evidence, lead: nil)
        } else { explanation("No source linked.") }
    }
}
