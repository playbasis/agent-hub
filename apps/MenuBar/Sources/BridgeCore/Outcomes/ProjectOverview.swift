import Foundation
import Darwin

/// A private, operator-written map of one project: what is deployed, which
/// worktrees carry development, which milestones are coming and what is still
/// unproven. Every statement names its source file and the date it was
/// observed; the Hub never makes old evidence look fresh by refreshing.
///
/// Profiles live in `project-profiles/*.json` under Application Support
/// (owner-only). Nothing here calls the network or a production system.
public struct ProjectProfile: Codable, Sendable, Equatable {
    public static let schemaName = "project-profile/1"

    public struct Source: Codable, Sendable, Equatable, Hashable {
        public var path: String
        public var line: Int?
        public var label: String?
        public init(path: String, line: Int? = nil, label: String? = nil) { self.path = path; self.line = line; self.label = label }
    }

    /// Explicit operator binding for one source, not an authority assertion.
    public struct MemorySourceBinding: Codable, Sendable, Equatable {
        public var projectID: String
        public var decisionKey: String
        public init(projectID: String, decisionKey: String) { self.projectID = projectID; self.decisionKey = decisionKey }
    }

    /// Operator-configured intent, not a verified readiness decision.
    public struct MemoryDecision: Codable, Sendable, Equatable {
        public var kind: String
        public var title: String
        public var outcome: String
        public var owner: String
        public var environment: String
        public var observedAt: String
        public var deadline: String?
        public var nextProof: String
        public var source: Source?
        public var sourceDigest: String?
        public var freshnessBinding: MemorySourceBinding? = nil
        /// Exact decision identity in the local Project Memory register.
        public var decisionKey: String? = nil
        /// Exact operator-approved register scope strings for this decision.
        /// This is independent of the human-readable environment label.
        public var allowedMemoryScopes: [String]? = nil
        /// Optional priority for the independently listed next-proof queue;
        /// lower numbers rank first. It makes no claim of readiness.
        public var recheckRank: Int? = nil
    }

    /// An operator-approved retained readback; this is neither a live service
    /// query nor an independent acceptance receipt.
    public struct PracticeReadback: Codable, Sendable, Equatable {
        public var path: String
        public var sourceDigest: String
        public var freshnessBinding: MemorySourceBinding? = nil
        public init(path: String, sourceDigest: String, freshnessBinding: MemorySourceBinding? = nil) { self.path = path; self.sourceDigest = sourceDigest; self.freshnessBinding = freshnessBinding }
    }
    /// An explicitly pinned Search source and operator-declared scope. The
    /// scopeProject label is display context, not an authenticated identity;
    /// freshnessBinding separately selects the exact profile decision. The
    /// source itself may not record its environment or tested artifact.
    public struct SearchSource: Codable, Sendable, Equatable {
        public var path: String
        public var sourceDigest: String
        public var scopeProject: String
        public var scopeEnvironment: String
        public var requestedArtifact: String?
        public var freshnessBinding: MemorySourceBinding? = nil
        public init(path: String, sourceDigest: String, scopeProject: String, scopeEnvironment: String, requestedArtifact: String? = nil, freshnessBinding: MemorySourceBinding? = nil) {
            self.path = path; self.sourceDigest = sourceDigest; self.scopeProject = scopeProject
            self.scopeEnvironment = scopeEnvironment; self.requestedArtifact = requestedArtifact; self.freshnessBinding = freshnessBinding
        }
    }

    /// Local candidate sources; binding and digest do not authenticate ACKs.
    public struct PartnerImportSource: Codable, Sendable, Equatable {
        public var path: String
        public var sourceDigest: String
        public var freshnessBinding: MemorySourceBinding?
        public init(path: String, sourceDigest: String, freshnessBinding: MemorySourceBinding? = nil) {
            self.path = path; self.sourceDigest = sourceDigest; self.freshnessBinding = freshnessBinding
        }
    }
    public struct PartnerImportConfiguration: Codable, Sendable, Equatable {
        public var feed: PartnerImportSource
        public var expectedFeedStatus: String
        public var consumer: String
        public var environment: String
        /// Nil or empty means no independently approved candidate ACK source.
        public var ackSources: [PartnerImportSource]?
        public init(feed: PartnerImportSource, expectedFeedStatus: String, consumer: String, environment: String, ackSources: [PartnerImportSource]? = nil) {
            self.feed = feed; self.expectedFeedStatus = expectedFeedStatus; self.consumer = consumer; self.environment = environment; self.ackSources = ackSources
        }
    }

    /// What the evidence for a statement is. Each establishes something
    /// different: Git shows ancestry, a deploy receipt what was deployed, a
    /// feed readback delivery, a partner acknowledgement import.
    public enum Basis: String, Codable, Sendable, CaseIterable {
        case deployReceipt = "deploy-receipt", feedReadback = "feed-readback", partnerAcknowledgement = "partner-ack"
        case git, practiceRun = "practice-run", localCheck = "local-check", report, plan
        public var label: String {
            switch self {
            case .deployReceipt: return "Deploy receipt"
            case .feedReadback: return "Feed readback"
            case .partnerAcknowledgement: return "Partner acknowledgement"
            case .git: return "Git"
            case .practiceRun: return "Practice run"
            case .localCheck: return "Local check"
            case .report: return "Report"
            case .plan: return "Plan"
            }
        }
    }

    public enum Status: String, Codable, Sendable { case verified, unconfirmed, contradicted, held }

    public struct Release: Codable, Sendable, Equatable {
        public var service: String
        public var revision: String
        public var environment: String
        public var observedAt: String
        public var summary: String
        public var migration: String?
        public var basis: Basis?
        public var source: Source
    }

    public struct Fact: Codable, Sendable, Equatable {
        public var title: String
        public var detail: String?
        public var status: Status
        public var basis: Basis
        public var environment: String?
        public var observedAt: String
        public var source: Source
    }

    public struct Worktree: Codable, Sendable, Equatable {
        public var name: String
        public var path: String
        public var workstream: String?
    }

    /// An operator-confirmed folder used by saved sessions, including a
    /// removed checkout. This is not a worktree to scan or a deploy claim.
    public struct HistoryAlias: Codable, Sendable, Equatable {
        public var path: String
        public var workstream: String
        public var note: String?
        public init(path: String, workstream: String, note: String? = nil) {
            self.path = path; self.workstream = workstream; self.note = note
        }
    }

    /// A reviewed exact provider session, never a project-folder or title match.
    public struct SessionAlias: Codable, Sendable, Equatable {
        public var sessionID: String
        public var workstream: String
        public var source: Source
        /// SHA-256 of the reviewed evidence bytes; no mtime-based trust.
        public var sourceDigest: String
        public var note: String?
        public init(sessionID: String, workstream: String, source: Source, sourceDigest: String, note: String? = nil) {
            self.sessionID = sessionID; self.workstream = workstream; self.source = source; self.sourceDigest = sourceDigest; self.note = note
        }
    }

    public struct Milestone: Codable, Sendable, Equatable {
        public var title: String
        public var due: String
        public var owner: String?
        public var promises: String
        public var notPromised: String?
        public var missingProof: [String]?
        public var source: Source
    }

    public struct Risk: Codable, Sendable, Equatable {
        public var title: String
        public var detail: String?
        public var owner: String?
        public var observedAt: String
        public var source: Source
    }

    /// Operator-approved local receipt and scalar fields to compare against a
    /// curated baseline. Results are observations, never automatic fact writes.
    public struct SourceObserver: Codable, Sendable, Equatable {
        public struct Field: Codable, Sendable, Equatable {
            public var key: String
            public var label: String
            public var expected: String
            public init(key: String, label: String, expected: String) {
                self.key = key; self.label = label; self.expected = expected
            }
        }
        public var name: String
        public var path: String
        public var dateField: String
        public var fields: [Field]
        public var sourceDigest: String? = nil
        public init(name: String, path: String, dateField: String, fields: [Field], sourceDigest: String? = nil) {
            self.name = name; self.path = path; self.dateField = dateField; self.fields = fields
            self.sourceDigest = sourceDigest
        }
    }

    /// Separate observed cohorts, never a synthetic conversion funnel.
    public struct EditorialCohort: Codable, Sendable, Equatable {
        public struct Measure: Codable, Sendable, Equatable {
            public var label: String
            /// Nil means not measured; zero is a recorded value.
            public var count: Int?
            public var denominator: Int?
            public var note: String?
        }
        public var title: String
        public var environment: String
        public var observedAt: String
        public var measures: [Measure]
        public var humanBoundary: String?
        public var nextProof: String?
        public var source: Source
        /// Optional pin for the retained cohort source, not authority to publish.
        public var sourceDigest: String? = nil
    }

    /// One step of the work pipeline (discovery → … → partner acknowledgement).
    /// There is deliberately no overall "percent autonomous": a stage a person
    /// owns by design is a decision, not unfinished automation.
    public struct Stage: Codable, Sendable, Equatable {
        public enum State: String, Codable, Sendable {
            case demonstrated, partial, humanOwned = "human-owned", notDemonstrated = "not-demonstrated"
            public var label: String {
                switch self {
                case .demonstrated: return "Demonstrated"
                case .partial: return "Partly demonstrated"
                case .humanOwned: return "Human-owned by design"
                case .notDemonstrated: return "Not demonstrated"
                }
            }
        }
        public var name: String
        public var state: State
        public var environment: String?
        public var demonstrated: String?
        public var observedAt: String?
        public var humanBoundary: String?
        public var nextProof: String?
        public var source: Source?
    }

    /// Something that happened, for "How we got here".
    public struct Event: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case release, backout, decision, verification, incident, milestone }
        public var date: String
        public var title: String
        public var kind: Kind
        public var detail: String?
        public var source: Source?
    }

    public var schema: String
    public var project: String
    public var name: String
    public var timeZone: String?
    /// Relative path of a folder whose files start with a migration number.
    public var migrations: String?
    public var production: [Release]
    public var facts: [Fact]?
    public var worktrees: [Worktree]?
    public var milestones: [Milestone]?
    public var risks: [Risk]?
    public var stages: [Stage]?
    public var events: [Event]?
    public var editorial: [EditorialCohort]? = nil
    public var sourceObservers: [SourceObserver]? = nil
    /// Optional values from named studies; not part of Hub accounting/1.
    public var costContext: [ProjectCostContext]? = nil
    public var historyAliases: [HistoryAlias]? = nil
    public var sessionAliases: [SessionAlias]? = nil
    /// Private opt-in approvals for local transcript metadata inspection.
    /// Not used for decisions, source freshness, attribution, or exports.
    public var transcriptApprovals: [ProjectMemoryTranscriptInspection.Approval]? = nil
    /// Local, advisory scans of exact, pinned line ranges for one decision.
    public var documentApprovals: [ProjectMemoryDocumentInspection.Approval]? = nil
    /// Explicit recurring receipts and expected runs, separate from decisions.
    public var recurringRuns: [ProjectRecurringRuns.Track]? = nil
    /// Exact, manually approved inputs to the decision change evaluator.
    public var reviewedDecisionChanges: [ProjectMemoryReviewedChanges.Reference]? = nil
    /// Separate, approved acceptance receipts. Never derived from overview prose.
    public var decisionAcceptance: [ProjectMemoryAcceptance.Binding]? = nil
    /// Approved navigation references; never an accounting or readiness input.
    public var milestoneEvidenceLinks: [ProjectMilestoneEvidence.Reference]? = nil
    public var memoryDecisions: [MemoryDecision]? = nil
    /// Explicit register project identity; never inferred from a folder path.
    public var memoryProjectID: String? = nil
    /// Explicit existing private register path; read-only UI never creates it.
    public var memoryRegisterPath: String? = nil
    public var practiceSweepReadback: PracticeReadback? = nil
    public var searchBrowserHandoff: SearchSource? = nil
    public var searchAPISmoke: SearchSource? = nil
    public var partnerImportEvidence: PartnerImportConfiguration? = nil
    public var handover: ProjectHandover? = nil

    /// Optional presentation for a project worth showing: a tagline, a cover
    /// image, a few gallery stills and headline numbers. Every number names
    /// its source; images are local files the operator chose. Nothing here
    /// is evidence of a release or a check.
    public var showcase: Showcase? = nil

    public struct Showcase: Codable, Sendable, Equatable {
        public struct Image: Codable, Sendable, Equatable {
            public var path: String
            public var caption: String?
            /// A local file the image opens instead of itself, such as a trailer.
            public var opens: String?
            public init(path: String, caption: String? = nil, opens: String? = nil) { self.path = path; self.caption = caption; self.opens = opens }
        }
        public struct Highlight: Codable, Sendable, Equatable {
            public var value: String
            public var label: String
            public var source: Source?
            public init(value: String, label: String, source: Source? = nil) { self.value = value; self.label = label; self.source = source }
        }
        public var tagline: String?
        public var cover: Image?
        public var gallery: [Image]?
        public var highlights: [Highlight]?
        public init(tagline: String? = nil, cover: Image? = nil, gallery: [Image]? = nil, highlights: [Highlight]? = nil) {
            self.tagline = tagline; self.cover = cover; self.gallery = gallery; self.highlights = highlights
        }
        public static let maxGallery = 6, maxHighlights = 6
        var paths: [String] {
            ([cover].compactMap { $0 } + (gallery ?? [])).flatMap { [$0.path] + [$0.opens].compactMap { $0 } }
                + (highlights ?? []).compactMap(\.source?.path)
        }
        var isValid: Bool {
            (gallery?.count ?? 0) <= Self.maxGallery && (highlights?.count ?? 0) <= Self.maxHighlights
                && (highlights ?? []).allSatisfy { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty && !$0.label.trimmingCharacters(in: .whitespaces).isEmpty }
        }
    }

    public var zone: TimeZone { timeZone.flatMap(TimeZone.init(identifier:)) ?? .current }

    public enum Problem: Error, Equatable, LocalizedError {
        case schema(String), relativePath(String), date(String), showcase, editorialCount, historyAlias, sessionAlias, transcriptApproval, documentApproval, recurringRuns, reviewedDecisionChanges, decisionAcceptance, milestoneEvidenceLinks, costContext, practiceReadback, searchSource, handover
        public var errorDescription: String? {
            switch self {
            case .schema(let value): return "Unsupported profile schema “\(value)”; expected \(ProjectProfile.schemaName)."
            case .relativePath(let value): return "“\(value)” must be an absolute path."
            case .date(let value): return "“\(value)” isn't a date (use 2026-11-24 or an ISO 8601 time)."
            case .showcase: return "A showcase allows up to six gallery images and six highlights, each with a value and a label."
            case .editorialCount: return "An editorial measure has an invalid count or denominator."
            case .historyAlias: return "A historical workstream alias needs a nonempty name and an absolute folder path."
            case .sessionAlias: return "A session alias needs a provider-prefixed native ID, nonempty workstream and source."
            case .transcriptApproval: return "Transcript approvals need a Project Memory ID, distinct approval IDs and exact pinned local sources."
            case .documentApproval: return "Document approvals need an exact Project Memory decision, a pinned local text file and a bounded line range."
            case .recurringRuns: return "Recurring runs need an exact project and workstream, distinct local receipts, and dated expectations."
            case .reviewedDecisionChanges: return "Reviewed changes need a unique exact project decision and individually approved evidence sources."
            case .decisionAcceptance: return "Decision acceptance needs one exact decision and separately approved contract and authority records."
            case .milestoneEvidenceLinks: return "Milestone links need a unique exact project and milestone source plus a pinned manifest."
            case .costContext: return "A cost context entry is incomplete or has an invalid amount."
            case .practiceReadback: return "The Practice readback needs an absolute JSON path and a saved SHA-256 digest."
            case .searchSource: return "A Search source needs an absolute JSON path, saved SHA-256, and an explicit project and environment scope."
            case .handover: return "The operating handover needs dates, a pinned text document within the project and bounded evidence and open checks."
            }
        }
    }

    /// Rejects what would make the page misleading rather than empty.
    public func validate() throws {
        guard schema == Self.schemaName else { throw Problem.schema(schema) }
        var paths = [project] + (worktrees ?? []).map(\.path)
        paths += production.map(\.source.path) + (facts ?? []).map(\.source.path) + (milestones ?? []).map(\.source.path) + (risks ?? []).map(\.source.path)
        paths += (stages ?? []).compactMap(\.source?.path) + (events ?? []).compactMap(\.source?.path)
        paths += (editorial ?? []).map(\.source.path)
        paths += (sourceObservers ?? []).map(\.path)
        paths += (costContext ?? []).map(\.source.path)
        paths += (historyAliases ?? []).map(\.path)
        paths += (sessionAliases ?? []).map(\.source.path)
        paths += (memoryDecisions ?? []).compactMap(\.source?.path)
        if let readback = practiceSweepReadback { paths.append(readback.path) }
        paths += [searchBrowserHandoff, searchAPISmoke].compactMap { $0?.path }
        paths += showcase?.paths ?? []
        if let showcase, !showcase.isValid { throw Problem.showcase }
        if let handover, !handover.isValid(project: project, zone: zone) { throw Problem.handover }
        if let bad = paths.first(where: { !$0.hasPrefix("/") }) { throw Problem.relativePath(bad) }
        if (historyAliases ?? []).contains(where: { $0.workstream.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw Problem.historyAlias
        }
        if (sessionAliases ?? []).contains(where: {
            $0.sessionID.range(of: #"^(codex|claude|grok|gemini):[A-Za-z0-9._-]{1,200}$"#, options: .regularExpression) == nil ||
            $0.workstream.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            $0.sourceDigest.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) == nil
        }) { throw Problem.sessionAlias }
        if !ProjectRecurringRuns.valid(recurringRuns ?? [], project: memoryProjectID) { throw Problem.recurringRuns }
        if !ProjectMemoryReviewedChanges.valid(reviewedDecisionChanges ?? [], in: self) { throw Problem.reviewedDecisionChanges }
        if !ProjectMemoryAcceptance.valid(decisionAcceptance ?? [], in: self) { throw Problem.decisionAcceptance }
        if !ProjectMilestoneEvidence.valid(milestoneEvidenceLinks ?? [], in: self) { throw Problem.milestoneEvidenceLinks }
        if !ProjectMemoryDocumentInspection.valid(documentApprovals ?? [], profile: self) { throw Problem.documentApproval }
        if let approvals = transcriptApprovals, !approvals.isEmpty {
            guard memoryProjectID?.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$"#, options: .regularExpression) != nil,
                  approvals.count <= 12, approvals.allSatisfy(\.isValid),
                  Set(approvals.map(\.id)).count == approvals.count,
                  Set(approvals.map(\.path)).count == approvals.count,
                  Set(approvals.map { "\($0.provider.rawValue):\($0.sessionID.uuidString)" }).count == approvals.count else {
                throw Problem.transcriptApproval
            }
        }
        if let readback = practiceSweepReadback,
           (readback.sourceDigest.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) == nil ||
            URL(fileURLWithPath: readback.path).pathExtension.lowercased() != "json") { throw Problem.practiceReadback }
        for source in [searchBrowserHandoff, searchAPISmoke].compactMap({ $0 }) {
            if source.sourceDigest.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) == nil ||
                URL(fileURLWithPath: source.path).pathExtension.lowercased() != "json" ||
                source.scopeProject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                source.scopeEnvironment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Problem.searchSource }
        }
        var dates = production.map(\.observedAt) + (facts ?? []).map(\.observedAt) + (risks ?? []).map(\.observedAt)
        dates += (milestones ?? []).map(\.due) + (events ?? []).map(\.date) + (stages ?? []).compactMap(\.observedAt)
        dates += (editorial ?? []).map(\.observedAt)
        dates += (costContext ?? []).map(\.observedAt)
        dates += (memoryDecisions ?? []).map(\.observedAt) + (memoryDecisions ?? []).compactMap(\.deadline)
        if let bad = dates.first(where: { Self.date($0, in: zone) == nil }) { throw Problem.date(bad) }
        if (costContext ?? []).contains(where: { !$0.isWellFormed }) { throw Problem.costContext }
        for cohort in editorial ?? [] {
            for measure in cohort.measures {
                if let count = measure.count, count < 0 { throw Problem.editorialCount }
                if let denominator = measure.denominator, denominator < 0 || (measure.count ?? 0) > denominator { throw Problem.editorialCount }
            }
        }
    }

    /// A day ("2026-11-24", read as that day's start in the project zone) or an ISO 8601 time.
    public static func date(_ text: String, in zone: TimeZone) -> Date? {
        if text.count == 10 {
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
            let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
            guard let date = calendar.date(from: components), calendar.component(.day, from: date) == parts[2] else { return nil }
            return date
        }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

/// What one worktree looked like when it was read. Read-only Git: HEAD,
/// branch, uncommitted entries, whether each production revision is an
/// ancestor, and the highest migration number on disk.
public struct WorktreeReading: Sendable, Equatable {
    public var path: String
    public var head: String?
    public var branch: String?
    public var uncommitted: Int?
    /// Production revision → whether HEAD contains it (nil when Git couldn't say).
    public var contains: [String: Bool]
    public var latestMigration: String?
    public var problem: String?
    public var readAt: Date

    public init(path: String, head: String? = nil, branch: String? = nil, uncommitted: Int? = nil, contains: [String: Bool] = [:],
                latestMigration: String? = nil, problem: String? = nil, readAt: Date) {
        self.path = path; self.head = head; self.branch = branch; self.uncommitted = uncommitted; self.contains = contains
        self.latestMigration = latestMigration; self.problem = problem; self.readAt = readAt
    }
}

public struct ProjectOverview: Sendable, Equatable {
    public enum SourceState: Sendable, Equatable { case present(modified: Date?), missing }

    public struct Evidence: Sendable, Equatable {
        public var source: ProjectProfile.Source
        public var state: SourceState
        public var observed: Date
        /// "observed 4 days ago" — the evidence's age, never the read time.
        public var age: String
        /// The file was edited after the date the statement was observed.
        public var changedSinceObserved: Bool
    }

    public struct ProductionCard: Sendable, Equatable {
        public var release: ProjectProfile.Release
        public var evidence: Evidence
    }

    public struct FactRow: Sendable, Equatable {
        public var fact: ProjectProfile.Fact
        public var evidence: Evidence
    }

    public struct WorktreeRow: Sendable, Equatable {
        public enum Relation: Sendable, Equatable {
            /// HEAD contains every recorded production revision.
            case includesProduction
            /// HEAD lacks at least one; listed by service.
            case missing([String])
            case unknown
        }
        public var worktree: ProjectProfile.Worktree
        public var reading: WorktreeReading?
        public var relation: Relation
        /// "ends at migration 0098; production has 0099".
        public var migrationGap: String?
        public var summary: String
    }

    public struct MilestoneRow: Sendable, Equatable {
        public var milestone: ProjectProfile.Milestone
        public var due: Date
        public var daysLeft: Int
        public var evidence: Evidence
        public var dueText: String
        /// Dates tied to the handover are planning targets even after they pass.
        public var isPlanningTarget = false
    }

    public struct RiskRow: Sendable, Equatable {
        public var risk: ProjectProfile.Risk
        public var evidence: Evidence
    }

    public struct StageRow: Sendable, Equatable {
        public var stage: ProjectProfile.Stage
        public var evidence: Evidence?
    }

    public struct EventRow: Sendable, Equatable {
        public var event: ProjectProfile.Event
        public var date: Date
        public var evidence: Evidence?
    }
    public struct EditorialRow: Sendable, Equatable {
        public var cohort: ProjectProfile.EditorialCohort
        public var evidence: Evidence
    }
    public struct CostRow: Sendable, Equatable {
        public var cost: ProjectCostContext
        public var evidence: Evidence
    }

    /// One thing observed inside a reporting window, newest first.
    public struct Change: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case release, fact(ProjectProfile.Status), event(ProjectProfile.Event.Kind), risk }
        public var kind: Kind
        public var title: String
        public var observed: Date
        public var evidence: Evidence?
    }

    public var name: String
    public var production: [ProductionCard]
    public var facts: [FactRow]
    public var development: [WorktreeRow]
    public var watchlist: [MilestoneRow]
    public var risks: [RiskRow]
    public var productionMigration: String?
    public var builtAt: Date
    public var stages: [StageRow] = []
    public var timeline: [EventRow] = []
    public var zone: TimeZone = .current
    public var editorial: [EditorialRow] = []
    public var costs: [CostRow] = []
    public var handover: Handover? = nil

    /// What was observed in [start, builtAt]: releases, facts, events and risks
    /// by their own dates. Later evidence shows up as a change; nothing earlier is rewritten.
    public func changes(since start: Date) -> [Change] {
        var values: [Change] = []
        for card in production where card.evidence.observed >= start {
            values.append(Change(kind: .release, title: "\(card.release.service) at \(card.release.revision.prefix(8))", observed: card.evidence.observed, evidence: card.evidence))
        }
        for row in facts where row.evidence.observed >= start {
            values.append(Change(kind: .fact(row.fact.status), title: row.fact.title, observed: row.evidence.observed, evidence: row.evidence))
        }
        // A release event naming a deployment already listed above is the same
        // change told twice; the deployment row keeps its revision and receipt.
        let listed = production.filter { $0.evidence.observed >= start }.map { String($0.release.revision.prefix(8)).lowercased() }.filter { $0.count >= 7 }
        for row in timeline where row.date >= start && row.date <= builtAt {
            if row.event.kind == .release, listed.contains(where: { row.event.title.lowercased().contains($0) }) { continue }
            values.append(Change(kind: .event(row.event.kind), title: row.event.title, observed: row.date, evidence: row.evidence))
        }
        for row in risks where row.evidence.observed >= start {
            values.append(Change(kind: .risk, title: row.risk.title, observed: row.evidence.observed, evidence: row.evidence))
        }
        return values.sorted { $0.observed > $1.observed }
    }

    /// Start of the reporting window: today and this week in the project's zone (weeks start Monday).
    public func windowStart(_ window: Window, lastBrief: Date?) -> Date? {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone; calendar.firstWeekday = 2
        switch window {
        case .sinceLastBrief: return lastBrief
        case .today: return calendar.startOfDay(for: builtAt)
        case .thisWeek: return calendar.dateInterval(of: .weekOfYear, for: builtAt)?.start
        }
    }

    public enum Window: String, CaseIterable, Sendable, Identifiable {
        case sinceLastBrief = "Since last brief", today = "Today", thisWeek = "This week"
        public var id: String { rawValue }
    }

    /// Production comes only from the profile's releases. A newer worktree,
    /// a passing local check or a refresh never changes it.
    public static func build(profile: ProjectProfile, readings: [WorktreeReading], now: Date,
                             fileState: (String) -> SourceState = ProjectOverview.fileState) -> ProjectOverview {
        let zone = profile.zone
        func evidence(_ source: ProjectProfile.Source, _ observedText: String) -> Evidence {
            let observed = ProjectProfile.date(observedText, in: zone) ?? .distantPast
            let state = fileState(source.path)
            var changed = false
            if observed == .distantPast {
                // Undated: there is no observation to have edited after.
            } else if case .present(let modified?) = state, observedText.count == 10 {
                // A day-precision observation covers that whole day.
                changed = modified > observed.addingTimeInterval(86_400)
            } else if case .present(let modified?) = state {
                // A receipt is usually written moments after the time it records.
                changed = modified > observed.addingTimeInterval(3_600)
            }
            return Evidence(source: source, state: state, observed: observed, age: age(observed, now: now, zone: zone), changedSinceObserved: changed)
        }
        let production = profile.production
            .map { ProductionCard(release: $0, evidence: evidence($0.source, $0.observedAt)) }
            .sorted { $0.evidence.observed > $1.evidence.observed }
        let productionMigration = profile.production.compactMap(\.migration).max { migrationNumber($0) < migrationNumber($1) }
        let byPath = Dictionary(readings.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let development = (profile.worktrees ?? []).map { worktree -> WorktreeRow in
            let reading = byPath[worktree.path]
            var relation = WorktreeRow.Relation.unknown
            if let reading, reading.problem == nil, !profile.production.isEmpty {
                let known = profile.production.map { ($0.service, reading.contains[$0.revision]) }
                if known.allSatisfy({ $0.1 == true }) { relation = .includesProduction }
                else if known.contains(where: { $0.1 == false }) { relation = .missing(known.filter { $0.1 == false }.map(\.0)) }
            }
            var gap: String?
            if let latest = reading?.latestMigration, let productionMigration, migrationNumber(latest) < migrationNumber(productionMigration) {
                gap = "Ends at migration \(latest); production has \(productionMigration)"
            }
            return WorktreeRow(worktree: worktree, reading: reading, relation: relation, migrationGap: gap, summary: summary(reading))
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        let plan = profile.handover.flatMap { $0.isValid(project: profile.project, zone: zone) ? $0 : nil }
        let watchlist = (profile.milestones ?? []).compactMap { milestone -> MilestoneRow? in
            guard let due = ProjectProfile.date(milestone.due, in: zone) else { return nil }
            let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: due)).day ?? 0
            let planning = plan?.documentPath == milestone.source.path
            let text: String
            if planning {
                text = days < 0 ? "Target passed · not confirmed" : days == 0 ? "Target today" : days == 1 ? "Target tomorrow" : "Target in \(days) days"
            } else {
                text = days == 0 ? "Due today" : days == 1 ? "Due tomorrow" : days > 1 ? "In \(days) days" : "\(-days) day\(days == -1 ? "" : "s") overdue"
            }
            return MilestoneRow(milestone: milestone, due: due, daysLeft: days, evidence: evidence(milestone.source, milestone.due),
                                dueText: text, isPlanningTarget: planning)
        }.sorted { $0.due < $1.due }
        let facts = (profile.facts ?? []).map { FactRow(fact: $0, evidence: evidence($0.source, $0.observedAt)) }
            .sorted { $0.evidence.observed > $1.evidence.observed }
        let risks = (profile.risks ?? []).map { RiskRow(risk: $0, evidence: evidence($0.source, $0.observedAt)) }
        let stages = (profile.stages ?? []).map { stage in
            StageRow(stage: stage, evidence: stage.source.map { evidence($0, stage.observedAt ?? "") })
        }
        let timeline = (profile.events ?? []).compactMap { event -> EventRow? in
            guard let date = ProjectProfile.date(event.date, in: zone) else { return nil }
            return EventRow(event: event, date: date, evidence: event.source.map { evidence($0, event.date) })
        }.sorted { $0.date < $1.date }
        let editorial = (profile.editorial ?? []).map {
            EditorialRow(cohort: $0, evidence: evidence($0.source, $0.observedAt))
        }
        let costs = (profile.costContext ?? []).map {
            CostRow(cost: $0, evidence: evidence($0.source, $0.observedAt))
        }
        let handover = plan.flatMap { plan in
            plan.date(in: zone).map {
                Handover(plan: plan, target: $0, today: today, now: now, documentState: fileState(plan.documentPath),
                         facts: facts, milestones: watchlist)
            }
        }
        return ProjectOverview(name: profile.name, production: production, facts: facts, development: development, watchlist: watchlist,
                               risks: risks, productionMigration: productionMigration, builtAt: now, stages: stages, timeline: timeline, zone: zone, editorial: editorial, costs: costs, handover: handover)
    }

    public static func fileState(_ path: String) -> SourceState {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return .missing }
        return .present(modified: attributes[.modificationDate] as? Date)
    }

    static func migrationNumber(_ text: String) -> Int { Int(text.prefix { $0.isNumber }) ?? -1 }

    static func age(_ observed: Date, now: Date, zone: TimeZone) -> String {
        guard observed != .distantPast else { return "date unreadable" }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: observed), to: calendar.startOfDay(for: now)).day ?? 0
        if days < 0 { return "dated in the future" }
        if days == 0 { return "observed today" }
        if days == 1 { return "observed yesterday" }
        return "observed \(days) days ago"
    }

    static func summary(_ reading: WorktreeReading?) -> String {
        guard let reading else { return "Not read yet" }
        if let problem = reading.problem { return problem }
        var parts: [String] = []
        if let branch = reading.branch { parts.append(branch == "HEAD" ? "detached" : branch) }
        if let head = reading.head { parts.append(String(head.prefix(8))) }
        if let count = reading.uncommitted { parts.append(count == 0 ? "clean" : "\(count) uncommitted") }
        return parts.joined(separator: " · ")
    }
}

/// Reads the profile's worktrees with read-only Git (no fetch, no hooks, no
/// optional locks) and lists the migrations folder on disk.
public struct WorktreeReader: Sendable {
    public typealias Git = @Sendable (_ path: String, _ args: [String]) async -> (status: Int32, output: String)?
    private let git: Git

    public init(git: Git? = nil) { self.git = git ?? Self.runGit }

    public func read(_ profile: ProjectProfile, now: Date = Date()) async -> [WorktreeReading] {
        var readings: [WorktreeReading] = []
        for worktree in profile.worktrees ?? [] {
            if Task.isCancelled { break }
            readings.append(await read(worktree.path, revisions: profile.production.map(\.revision), migrations: profile.migrations, now: now))
        }
        return readings
    }

    func read(_ path: String, revisions: [String], migrations: String?, now: Date) async -> WorktreeReading {
        var reading = WorktreeReading(path: path, readAt: now)
        guard FileManager.default.fileExists(atPath: path) else { reading.problem = "Folder not found"; return reading }
        guard let head = await git(path, ["rev-parse", "HEAD"]), head.status == 0 else { reading.problem = "Not a Git worktree"; return reading }
        reading.head = head.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if let branch = await git(path, ["rev-parse", "--abbrev-ref", "HEAD"]), branch.status == 0 {
            reading.branch = branch.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Worktree-content inspection can invoke repo-configured filters.
        // Leave dirty state unknown and only query refs and ancestry.
        for revision in Set(revisions) where revision.allSatisfy({ $0.isHexDigit }) && !revision.isEmpty {
            // Exit 0: ancestor; 1: not; anything else (unknown commit): can't say.
            if let result = await git(path, ["merge-base", "--is-ancestor", revision, "HEAD"]) {
                if result.status == 0 { reading.contains[revision] = true } else if result.status == 1 { reading.contains[revision] = false }
            }
        }
        if let migrations, !migrations.hasPrefix("/"), !migrations.contains("..") {
            let folder = URL(fileURLWithPath: path).appendingPathComponent(migrations)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            reading.latestMigration = names.map { String($0.prefix { $0.isNumber }) }.filter { !$0.isEmpty }
                .max { ProjectOverview.migrationNumber($0) < ProjectOverview.migrationNumber($1) }
        }
        return reading
    }

    @Sendable static func runGit(_ path: String, _ args: [String]) async -> (status: Int32, output: String)? {
        guard let result = try? await ProcessRunner.run(executable: "/usr/bin/git", arguments: ["--no-optional-locks", "-c", "core.fsmonitor=false", "-C", path] + args,
                                                        currentDirectory: BridgePaths.providerProbeDirectory, stdin: "", timeoutSeconds: 6,
                                                        maximumOutputCharacters: 200_000, environment: ["GIT_NO_LAZY_FETCH": "1"]),
              !result.timedOut else { return nil }
        return (result.status, result.stdout)
    }
}

/// Loads every profile in the private profiles folder, keyed by project path.
public enum ProjectProfileStore {
    public static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["BRIDGE_PROJECT_PROFILES"], override.hasPrefix("/") { return URL(fileURLWithPath: override) }
        return BridgePaths.applicationSupport.appendingPathComponent("project-profiles")
    }

    public struct Loaded: Sendable {
        public var profiles: [String: ProjectProfile]
        /// File name → why it was skipped. Shown, never silently dropped.
        public var problems: [String: String]
    }

    public static func load(from directory: URL = directory) -> Loaded {
        var profiles: [String: ProjectProfile] = [:]
        var problems: [String: String] = [:]
        guard let physicalPath = realpath(directory.path, nil) else { return Loaded(profiles: [:], problems: [:]) }
        defer { free(physicalPath) }
        let root = URL(fileURLWithPath: String(cString: physicalPath), isDirectory: true)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        for name in names {
            let url = root.appendingPathComponent(name)
            do {
                guard let data = ProjectMemoryReviewedChanges.stableBytes(path: url.path, limit: 999_999) else {
                    problems[name] = "Not a readable, owned regular profile under 1 MB"; continue
                }
                let profile = try JSONDecoder().decode(ProjectProfile.self, from: data)
                try profile.validate()
                let key = canonical(profile.project)
                if profiles[key] != nil { problems[name] = "Another profile already covers \(profile.project)"; continue }
                profiles[key] = profile
            } catch let problem as ProjectProfile.Problem {
                problems[name] = problem.errorDescription
            } catch {
                problems[name] = "Couldn't read it as \(ProjectProfile.schemaName) JSON"
            }
        }
        return Loaded(profiles: profiles, problems: problems)
    }

    public static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}

extension ProjectOverview {
    /// Plain text of the same overview, for the CLI and for pasting. Every
    /// line keeps its basis, observation age and source.
    public var text: String {
        func cite(_ evidence: Evidence) -> String {
            var name = URL(fileURLWithPath: evidence.source.path).lastPathComponent
            if let line = evidence.source.line { name += ":\(line)" }
            var note = "\(evidence.age) · \(name)"
            if evidence.state == .missing { note += " · SOURCE MISSING" } else if evidence.changedSinceObserved { note += " · source edited since" }
            return note
        }
        var lines = ["# \(name) — overview", ""]
        if let handover {
            lines += ["## Operating handover (conditional plan, not a release date)",
                      "- Target: \(handover.plan.targetDate)" + (handover.targetDatePassed ? " · target passed, not confirmed" : ""),
                      "- Recorded \(handover.plan.recordedAt): \(handover.plan.summary)",
                      "- Handover document: \(URL(fileURLWithPath: handover.plan.documentPath).lastPathComponent)" +
                        (handover.documentState == .missing ? " · SOURCE MISSING" : "")]
            for proof in handover.proofs {
                let scope = proof.reference.scope == .hosted ? "Hosted observation" : "Local proof"
                lines.append("- \(scope) · \(proof.state.rawValue): \(proof.reference.factTitle)" +
                    (proof.fact.map { " (\(cite($0.evidence)))" } ?? ""))
            }
            for gate in handover.plan.openGates {
                lines.append("- Open · \(gate.title) (\(gate.owner)): \(gate.nextProof)")
            }
            lines.append("")
        }
        lines.append("## In production (last recorded deployments and checks; not a live health check)")
        if production.isEmpty { lines.append("- Nothing recorded as deployed.") }
        for card in production {
            let release = card.release
            lines.append("- \(release.service): \(release.summary) [\(release.revision.prefix(8)), \(release.environment)]")
            lines.append("  \(release.basis?.label ?? "Unspecified basis") · \(cite(card.evidence))")
        }
        for row in facts {
            lines.append("- \(row.fact.status.rawValue.uppercased()): \(row.fact.title)" + (row.fact.environment.map { " (\($0))" } ?? ""))
            if let detail = row.fact.detail { lines.append("  \(detail)") }
            lines.append("  \(row.fact.basis.label) · \(cite(row.evidence))")
        }
        lines += ["", "## In development (worktrees never change what's in production)"]
        for row in development {
            let relation: String
            switch row.relation {
            case .includesProduction: relation = "built on the production commit"
            case .missing(let services): relation = "not built on the production commit for \(services.joined(separator: ", "))"
            case .unknown: relation = "can't compare with production yet"
            }
            lines.append("- \(row.worktree.name)" + (row.worktree.workstream.map { " — \($0)" } ?? "") + ": \(row.summary); \(relation)")
            if let gap = row.migrationGap { lines.append("  ⚠︎ \(gap)") }
        }
        lines += ["", "## Watchlist"]
        for row in watchlist {
            lines.append("- \(row.dueText) (\(row.milestone.due)): \(row.milestone.title)" + (row.milestone.owner.map { " — \($0)" } ?? ""))
            lines.append("  Promises: \(row.milestone.promises)")
            if let not = row.milestone.notPromised { lines.append("  Not promised: \(not)") }
            for proof in row.milestone.missingProof ?? [] { lines.append("  Still to prove: \(proof)") }
        }
        if !risks.isEmpty { lines += ["", "## Risks"] }
        for row in risks {
            lines.append("- \(row.risk.title)")
            if let detail = row.risk.detail { lines.append("  \(detail)") }
            lines.append("  \(cite(row.evidence))")
        }
        return lines.joined(separator: "\n")
    }
}

/// One milestone due soon, across every profiled project (Today's "Coming up").
public struct UpcomingMilestone: Sendable, Equatable {
    public var project: String
    public var projectName: String
    public var milestone: ProjectProfile.Milestone
    public var daysLeft: Int
    public var dueText: String

    /// Milestones from overdue up to `days` ahead, soonest first; each day counted in its project's zone.
    public static func list(_ profiles: [String: ProjectProfile], now: Date, within days: Int = 14) -> [UpcomingMilestone] {
        profiles.flatMap { key, profile in
            ProjectOverview.build(profile: profile, readings: [], now: now, fileState: { _ in .missing }).watchlist
                .filter { $0.daysLeft <= days && $0.daysLeft >= -7 }
                .map { UpcomingMilestone(project: key, projectName: profile.name, milestone: $0.milestone, daysLeft: $0.daysLeft, dueText: $0.dueText) }
        }.sorted { ($0.daysLeft, $0.projectName, $0.milestone.title) < ($1.daysLeft, $1.projectName, $1.milestone.title) }
    }
}
