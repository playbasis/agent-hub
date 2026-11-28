import Foundation

/// What became true between an earlier moment and now: the equivalent, for what can
/// be claimed, of a code diff. It compares each claim as it stood then (reconstructed
/// from the ledger's own history, so nothing recorded later leaks in) with how it
/// stands now, and says which results are newly verified, which no longer hold, which
/// standards moved and what is still unknown. A pass after the standard moved is never
/// reported as a pass of the old standard.
///
/// It describes evidence in the ledger and the checks the transcripts show; it does
/// not judge the work, and an unanalysed project says so rather than reporting quiet.
public struct ProofDiff: Equatable, Sendable {
    public enum Kind: Int, CaseIterable, Comparable, Sendable {
        case noLongerVerified, criterionChanged, newlyVerified, checkMoved, newClaim, decisionMade, stillUnknown

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        public var title: String {
            switch self {
            case .noLongerVerified: return "No longer verified"
            case .criterionChanged: return "Standard changed"
            case .newlyVerified: return "Newly verified"
            case .checkMoved: return "A check's bar moved"
            case .newClaim: return "New claim"
            case .decisionMade: return "Decision made"
            case .stillUnknown: return "Still unknown"
            }
        }
    }

    public struct Entry: Identifiable, Equatable, Sendable {
        public var id: String
        public var kind: Kind
        public var claimTitle: String?
        public var detail: String
        public var at: Date?
        public var text: String { (claimTitle.map { $0 + ": " } ?? "") + detail }
    }

    public var since: Date
    public var until: Date
    public var entries: [Entry]
    public var claimsConsidered: Int
    /// Limits of what this comparison could see.
    public var notes: [String]

    /// Everything but the open questions: what actually moved.
    public var changes: [Entry] { entries.filter { $0.kind != .stillUnknown } }
    public var unknowns: [Entry] { entries.filter { $0.kind == .stillUnknown } }
    public var isQuiet: Bool { changes.isEmpty }

    public var headline: String {
        let day = ResumeBrief.day(since)
        guard claimsConsidered > 0 || !changes.isEmpty else { return "No claims are recorded for this project yet, so there is nothing to compare" }
        if isQuiet {
            return notes.isEmpty ? "Nothing about what can be claimed changed since \(day)"
                : "No claim, standard or decision changed since \(day), but checks that moved can't be seen yet"
        }
        let counts = Kind.allCases.filter { $0 != .stillUnknown }.compactMap { kind -> String? in
            let n = changes.filter { $0.kind == kind }.count
            return n == 0 ? nil : "\(n) \(kind.title.lowercased())"
        }
        return "Since \(day): " + counts.joined(separator: ", ")
    }

    /// For the brief: what moved, most important first.
    public var lines: [String] { changes.map { "\($0.kind.title): \($0.text)" } }

    /// `claimsThen` must come from `OutcomeLedger.statuses(project:asOf:)` at `since`.
    /// `findings` is nil when the project's sessions haven't been analysed, which the
    /// diff reports instead of treating as "no check moved".
    public static func build(claimsThen: [ClaimStatus], claimsNow: [ClaimStatus], decisions: [ProjectDecision], findings: [SessionFinding]?,
                             since: Date, now: Date) -> ProofDiff {
        let before = Dictionary(claimsThen.map { ($0.claim.id, $0) }, uniquingKeysWith: { first, _ in first })
        var entries: [Entry] = []

        func standing(_ status: ClaimStatus, _ rung: OutcomeRung) -> Bool {
            if case .passed = status.rungs[rung] { return rung <= status.highest }
            return false
        }
        func latestPass(_ status: ClaimStatus, _ rung: OutcomeRung) -> ClaimEvidence? {
            status.evidence.filter { $0.rung == rung && $0.result == .pass && $0.provenance.canRaiseARung && $0.criterionVersion == status.claim.criterionVersion }.max { $0.at < $1.at }
        }
        func where_(_ evidence: ClaimEvidence?) -> String {
            guard let evidence else { return "" }
            return " (" + [evidence.environment, evidence.reference].compactMap { $0 }.joined(separator: ", ") + ")"
        }

        for current in claimsNow {
            let title = current.claim.title
            let id = current.claim.id
            if let earlier = before[id] {
                for change in current.changes where change.at > since {
                    entries.append(Entry(id: "\(id)|criterion|\(change.id)", kind: .criterionChanged, claimTitle: title,
                                         detail: "\"\(change.previous)\" became \"\(change.criterion)\"" + (change.rationale.map { ", because \($0)" } ?? ""), at: change.at))
                }
                let moved = current.claim.criterionVersion != earlier.claim.criterionVersion
                for rung in OutcomeRung.allCases where rung > .claimed {
                    let was = standing(earlier, rung), isNow = standing(current, rung)
                    if was, !isNow {
                        let detail: String
                        if case .failed(let at, _) = current.rungs[rung] { detail = "\(rung.title) failed on \(ResumeBrief.day(at)) after passing earlier" }
                        else if moved { detail = "\(rung.title) was shown against the earlier standard, and nothing yet against the new one" }
                        else if case .passed = current.rungs[rung], let lower = OutcomeRung.allCases.first(where: { if case .failed = current.rungs[$0] { return true } else { return false } }) {
                            detail = "\(rung.title) evidence stands, but a failure at \(lower.title.lowercased()) stops it counting"
                        }
                        else { detail = "\(rung.title) is no longer evidenced" }
                        entries.append(Entry(id: "\(id)|lost|\(rung.storedName)", kind: .noLongerVerified, claimTitle: title, detail: detail, at: nil))
                    } else if isNow, !was || moved {
                        let evidence = latestPass(current, rung)
                        entries.append(Entry(id: "\(id)|gained|\(rung.storedName)", kind: .newlyVerified, claimTitle: title,
                                             detail: "\(rung.title)" + (evidence.map { ": \($0.summary)" } ?? "") + where_(evidence) + (was ? ", shown again under the new standard" : ""), at: evidence?.at))
                    }
                }
            } else {
                entries.append(Entry(id: "\(id)|new", kind: .newClaim, claimTitle: title,
                                     detail: current.highest == .claimed ? "added, with no passing evidence yet" : "added, already \(current.highest.title.lowercased())", at: current.claim.createdAt))
            }
            if let boundary = current.boundary {
                let skipped = current.unevidencedBelow.isEmpty ? "" : ", and nothing recorded for " + current.unevidencedBelow.map { $0.title.lowercased() }.joined(separator: ", ")
                entries.append(Entry(id: "\(id)|unknown", kind: .stillUnknown, claimTitle: title,
                                     detail: "evidence stops before \(boundary.title.lowercased()): \(boundary.missing.lowercased())\(skipped)", at: nil))
            }
        }

        var notes: [String] = []
        if let findings {
            for finding in findings where finding.kind == .passedAfterCheckChanged && finding.at > since {
                entries.append(Entry(id: "check|\(finding.id)", kind: .checkMoved, claimTitle: nil, detail: "\(finding.subject): \(finding.summary) (\(ResumeBrief.day(finding.at)))", at: finding.at))
            }
        } else {
            notes.append("This project's sessions haven't been analyzed, so checks whose bar moved aren't included. Analyze sessions to add them.")
        }
        for decision in decisions where decision.madeAt > since {
            entries.append(Entry(id: "decision|\(decision.id)", kind: .decisionMade, claimTitle: nil,
                                 detail: decision.title + (decision.reopenIf.map { ". Reopen if: \($0)" } ?? ""), at: decision.madeAt))
        }
        entries.sort { ($0.kind, $0.at ?? .distantPast, $0.id) < ($1.kind, $1.at ?? .distantPast, $1.id) }
        return ProofDiff(since: since, until: now, entries: entries, claimsConsidered: claimsNow.count, notes: notes)
    }
}
