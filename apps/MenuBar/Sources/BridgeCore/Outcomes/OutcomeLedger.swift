import Darwin
import Foundation

/// How far a claim has been shown to hold, from "someone said so" to "the
/// outside world confirmed it". Each rung needs its own evidence: a green check
/// on one rung says nothing about the next. Release shipped, live feed verified
/// and the partner's import confirmed are three different rungs.
public enum OutcomeRung: Int, Codable, CaseIterable, Comparable, Sendable {
    case claimed = 0
    case checkedLocally
    case checkedIndependently
    case merged
    case deployed
    case confirmedExternally

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Saved by name, never by position, so reordering or adding a step can't
    /// change what an old ledger line means.
    var storedName: String {
        switch self {
        case .claimed: return "claimed"
        case .checkedLocally: return "checked_locally"
        case .checkedIndependently: return "checked_independently"
        case .merged: return "merged"
        case .deployed: return "deployed"
        case .confirmedExternally: return "confirmed_externally"
        }
    }

    public init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let rung = Self.allCases.first(where: { $0.storedName == name }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown rung \(name)"))
        }
        self = rung
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storedName)
    }

    public var title: String {
        switch self {
        case .claimed: return "Claimed"
        case .checkedLocally: return "Checked locally"
        case .checkedIndependently: return "Checked independently"
        case .merged: return "Merged"
        case .deployed: return "Deployed"
        case .confirmedExternally: return "Confirmed by others"
        }
    }

    /// A phrase for what is missing when this is the next rung.
    public var missing: String {
        switch self {
        case .claimed: return "Nothing recorded yet"
        case .checkedLocally: return "No local check recorded"
        case .checkedIndependently: return "No independent check recorded"
        case .merged: return "No merge recorded"
        case .deployed: return "No deployment evidence"
        case .confirmedExternally: return "No outside confirmation"
        }
    }
}

/// Where a piece of evidence came from. Only observed and declared evidence can
/// raise a rung; a model's reading of the facts is an opinion, shown as one.
public enum EvidenceProvenance: String, Codable, Sendable {
    /// Read from the agents' own records (a check run, a commit).
    case observed
    /// Stated by the operator or imported from a receipt they chose.
    case declared
    /// A model's assessment (JEV): an opinion, never proof.
    case assessed

    public var canRaiseARung: Bool { self != .assessed }
}

public struct OutcomeClaim: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// The project folder it belongs to (see `ProjectIdentity`).
    public var project: String
    public var title: String
    /// What would make it true, in the operator's words.
    public var criterion: String
    public var criterionVersion: Int
    public var createdAt: Date
}

public struct ClaimEvidence: Codable, Equatable, Identifiable, Sendable {
    public enum Result: String, Codable, Sendable { case pass, fail, inconclusive }
    public enum Kind: String, Codable, Sendable { case check, commit, deploy, receipt, acceptance, note }

    public var id: String
    public var claimID: String
    public var rung: OutcomeRung
    public var kind: Kind
    public var result: Result
    public var provenance: EvidenceProvenance
    public var at: Date
    /// Which version of the criterion this was measured against.
    public var criterionVersion: Int
    /// The artifact or revision it is about: a commit, a build, a release.
    public var subject: String?
    /// Where it ran: "local", "staging", "production", "Northwind".
    public var environment: String?
    public var summary: String
    /// A pointer back to the record: a file, a commit, a session and turn. Never content.
    public var reference: String?
}

/// A change to the standard a claim is judged by, kept so a pass after the
/// bar moved is not mistaken for a pass of the original bar.
public struct CriterionChange: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var claimID: String
    public var version: Int
    public var previous: String
    public var criterion: String
    public var rationale: String?
    public var at: Date
}

/// A call the operator made that later work should build on rather than reopen:
/// "ship the release separately from the database move". Declared by a person,
/// never inferred, and replaced rather than edited so the history stays readable.
public struct ProjectDecision: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var project: String
    public var title: String
    public var rationale: String?
    /// What new information would justify reopening it.
    public var reopenIf: String?
    public var madeAt: Date
    /// The decision that replaced this one, if any.
    public var supersededBy: String?
    public var isActive: Bool { supersededBy == nil }
}

/// A forecast for a goal, frozen when it was made and scored against what happened.
/// Never revised: closing it records the actual beside the original range.
public struct GoalForecast: Codable, Equatable, Identifiable, Sendable {
    public enum Metric: String, Codable, CaseIterable, Sendable {
        case tokens, days, costUSD
        public var title: String {
            switch self { case .tokens: return "Tokens"; case .days: return "Days"; case .costUSD: return "Cost (USD)" }
        }
    }
    public var id: String
    public var project: String
    public var title: String
    public var metric: Metric
    public var low: Double
    public var high: Double
    public var madeAt: Date
    public var basis: String?
    public var actual: Double?
    public var closedAt: Date?
    public var isClosed: Bool { actual != nil }
}

public enum ForecastScore: Equatable, Sendable {
    case pending
    case within
    /// Actual relative to the nearest end of the range (below the low, above the high).
    case below(ratio: Double)
    case above(ratio: Double)
}

public enum ForecastCalibration {
    public static func score(_ forecast: GoalForecast) -> ForecastScore {
        guard let actual = forecast.actual else { return .pending }
        if actual < forecast.low { return .below(ratio: forecast.low > 0 ? actual / forecast.low : 0) }
        if actual > forecast.high { return .above(ratio: forecast.high > 0 ? actual / forecast.high : 0) }
        return .within
    }

    /// A sentence only once three forecasts have closed: fewer says nothing about a habit.
    public static func summary(_ forecasts: [GoalForecast]) -> String? {
        let closed = forecasts.filter(\.isClosed)
        guard closed.count >= 3 else { return nil }
        let within = closed.filter { score($0) == .within }.count
        let over = closed.filter { if case .above = score($0) { return true } else { return false } }.count
        let under = closed.count - within - over
        return "\(within) of \(closed.count) forecasts held their range; \(over) ran above it and \(under) below."
    }
}

/// What the ledger says about one claim, derived and never stored.
public struct ClaimStatus: Equatable, Sendable {
    public enum Rung: Equatable, Sendable {
        case notEvidenced
        case passed(at: Date, evidence: [String])
        case failed(at: Date, evidence: [String])
        /// Only a model opinion exists; it doesn't count.
        case opinionOnly(at: Date)
    }
    public var claim: OutcomeClaim
    public var rungs: [OutcomeRung: Rung]
    /// The highest rung with passing evidence from a record or a person.
    public var highest: OutcomeRung
    /// The next rung up that has no passing evidence: where the evidence stops.
    public var boundary: OutcomeRung?
    /// Rungs below the highest that have no passing evidence of their own (for
    /// example deployed with nothing recorded for merged): gaps, not passes.
    public var unevidencedBelow: [OutcomeRung] = []
    /// Evidence gathered against an earlier version of the criterion.
    public var staleEvidence: [ClaimEvidence]
    public var changes: [CriterionChange]
    /// The evidence the rungs were worked out from. Once a verification target
    /// governs the local check, that is the counted receipts rather than the
    /// entries in `setAside`.
    public var evidence: [ClaimEvidence]
    /// What the verification target says the local check proves, and why each result does or doesn't count.
    public var verification: VerificationAssessment = .none
    /// Your own local-check entries and acceptances that no longer decide the
    /// local check because a target governs it. Kept whole for reading.
    public var setAside: [ClaimEvidence] = []

    public var hasFailure: Bool { rungs.values.contains { if case .failed = $0 { return true } else { return false } } }

    /// The claim alone is not evidence. The highest rung can also be capped
    /// below a failure at a rung that never had a pass of its own.
    public var hasStandingPass: Bool {
        rungs.contains { rung, state in
            guard rung > .claimed, rung <= highest, case .passed = state else { return false }
            return true
        }
    }
}

public enum OutcomeDerivation {
    /// The claim as it stood at a past moment, from the ledger's own history: only the
    /// evidence, criterion changes, verification targets (by when they were selected) and
    /// receipts (by when they were recorded, never by when the producer says they ran)
    /// dated by then, with the criterion and version in force then. Nil if the claim didn't
    /// exist yet. Nothing recorded later leaks in, so an earlier call is never made to look
    /// obvious by what came after.
    public static func status(claim: OutcomeClaim, evidence: [ClaimEvidence], changes: [CriterionChange],
                              targets: [VerificationTarget] = [], receipts: [VerificationReceipt] = [], asOf: Date) -> ClaimStatus? {
        guard claim.createdAt <= asOf else { return nil }
        let mine = changes.filter { $0.claimID == claim.id }.sorted { $0.version < $1.version }
        let applied = mine.filter { $0.at <= asOf }
        var then = claim
        then.criterionVersion = applied.last?.version ?? 1
        then.criterion = applied.last?.criterion ?? mine.first?.previous ?? claim.criterion
        return status(claim: then, evidence: evidence.filter { $0.at <= asOf }, changes: applied,
                      targets: targets.filter { $0.createdAt <= asOf }, receipts: receipts.filter { $0.recordedAt <= asOf })
    }

    public static func status(claim: OutcomeClaim, evidence: [ClaimEvidence], changes: [CriterionChange],
                              targets: [VerificationTarget] = [], receipts: [VerificationReceipt] = []) -> ClaimStatus {
        let own = evidence.filter { $0.claimID == claim.id }
        let assessment = VerificationJudge.assess(claim: claim, targets: targets, receipts: receipts, evidence: own)
        var effective = own
        var setAside: [ClaimEvidence] = []
        if assessment.governsLocalCheck {
            let ids = Set(assessment.unboundEntries.map(\.id))
            setAside = own.filter { ids.contains($0.id) }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
            effective = own.filter { !ids.contains($0.id) } + VerificationJudge.derivedEvidence(assessment, claim: claim)
        }
        var status = derive(claim: claim, evidence: effective, changes: changes)
        status.verification = assessment
        status.setAside = setAside
        return status
    }

    private static func derive(claim: OutcomeClaim, evidence: [ClaimEvidence], changes: [CriterionChange]) -> ClaimStatus {
        let mine = evidence.filter { $0.claimID == claim.id }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        let current = mine.filter { $0.criterionVersion == claim.criterionVersion }
        let stale = mine.filter { $0.criterionVersion != claim.criterionVersion }
        var rungs: [OutcomeRung: ClaimStatus.Rung] = [:]
        for rung in OutcomeRung.allCases {
            let here = current.filter { $0.rung == rung }
            let usable = here.filter { $0.provenance.canRaiseARung && $0.result != .inconclusive }
            // The latest usable result decides: a later failure overturns an earlier pass.
            if let last = usable.last {
                let same = usable.filter { $0.result == last.result }.map(\.id)
                rungs[rung] = last.result == .pass ? .passed(at: last.at, evidence: same) : .failed(at: last.at, evidence: same)
            } else if let opinion = here.last(where: { !$0.provenance.canRaiseARung }) {
                rungs[rung] = .opinionOnly(at: opinion.at)
            } else {
                rungs[rung] = .notEvidenced
            }
        }
        rungs[.claimed] = .passed(at: claim.createdAt, evidence: [])
        var highest = OutcomeRung.claimed
        for rung in OutcomeRung.allCases { if case .passed = rungs[rung] { highest = max(highest, rung) } }
        // A rung above a failure doesn't stand: the failure is where it stopped.
        let firstFailure = OutcomeRung.allCases.first { if case .failed = rungs[$0] { return true } else { return false } }
        if let firstFailure, firstFailure < highest { highest = OutcomeRung(rawValue: firstFailure.rawValue - 1) ?? .claimed }
        let boundary = OutcomeRung.allCases.first { $0 > highest }
        let gaps = OutcomeRung.allCases.filter { rung in
            guard rung > .claimed, rung < highest else { return false }
            if case .passed = rungs[rung] { return false }
            return true
        }
        return ClaimStatus(claim: claim, rungs: rungs, highest: highest, boundary: boundary, unevidencedBelow: gaps, staleEvidence: stale,
                           changes: changes.filter { $0.claimID == claim.id }.sorted { $0.version < $1.version }, evidence: mine)
    }
}

/// The ledger: an append-only file of claims, evidence and criterion changes.
/// Nothing is edited or deleted; a later entry supersedes an earlier one, so
/// the history of what was believed, and why it changed, stays readable. Local
/// only, owner-only, bounded, and never part of `activity/1`.
public final class OutcomeLedger: @unchecked Sendable {
    public static let didChange = Notification.Name("OutcomeLedgerDidChange")

    public static let shared: OutcomeLedger = {
        let environment = TestIsolation.storageEnvironment()
        if environment["BRIDGE_UI_PREVIEW"] == "1" {
            return OutcomeLedger(url: environment["BRIDGE_OUTCOME_LEDGER"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil })
        }
        return OutcomeLedger(url: BridgePaths.applicationSupport.appendingPathComponent("outcome-ledger.jsonl"))
    }()

    enum Entry: Codable {
        case claim(OutcomeClaim)
        case evidence(ClaimEvidence)
        case change(CriterionChange)
        case decision(ProjectDecision)
        case forecast(GoalForecast)
        case verificationTarget(VerificationTarget)
        case verificationReceipt(VerificationReceipt)

        private enum CodingKeys: String, CodingKey { case type, claim, evidence, change, decision, forecast, verificationTarget, verificationReceipt }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            switch try c.decode(String.self, forKey: .type) {
            case "claim": self = .claim(try c.decode(OutcomeClaim.self, forKey: .claim))
            case "evidence": self = .evidence(try c.decode(ClaimEvidence.self, forKey: .evidence))
            case "change": self = .change(try c.decode(CriterionChange.self, forKey: .change))
            case "decision": self = .decision(try c.decode(ProjectDecision.self, forKey: .decision))
            case "forecast": self = .forecast(try c.decode(GoalForecast.self, forKey: .forecast))
            case "verification_target": self = .verificationTarget(try c.decode(VerificationTarget.self, forKey: .verificationTarget))
            case "verification_receipt": self = .verificationReceipt(try c.decode(VerificationReceipt.self, forKey: .verificationReceipt))
            default: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown entry")
            }
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .claim(let v): try c.encode("claim", forKey: .type); try c.encode(v, forKey: .claim)
            case .evidence(let v): try c.encode("evidence", forKey: .type); try c.encode(v, forKey: .evidence)
            case .change(let v): try c.encode("change", forKey: .type); try c.encode(v, forKey: .change)
            case .decision(let v): try c.encode("decision", forKey: .type); try c.encode(v, forKey: .decision)
            case .forecast(let v): try c.encode("forecast", forKey: .type); try c.encode(v, forKey: .forecast)
            case .verificationTarget(let v): try c.encode("verification_target", forKey: .type); try c.encode(v, forKey: .verificationTarget)
            case .verificationReceipt(let v): try c.encode("verification_receipt", forKey: .type); try c.encode(v, forKey: .verificationReceipt)
            }
        }
    }

    public static let maximumEntries = 20_000
    public static let maximumBytes = 8 * 1_024 * 1_024

    private let url: URL?
    private let lock = NSLock()
    private var claims: [String: OutcomeClaim] = [:]
    private var evidence: [String: ClaimEvidence] = [:]
    private var changes: [String: CriterionChange] = [:]
    private var decisionsByID: [String: ProjectDecision] = [:]
    private var forecastsByID: [String: GoalForecast] = [:]
    private var targetSelections: [VerificationTarget] = []
    private var receiptsByID: [String: VerificationReceipt] = [:]
    private var entryCount = 0
    private var loaded = false
    private var unreadable = false
    private var skippedLines = 0
    /// Bytes of the file already applied; later bytes are other writers' appends.
    private var readOffset: UInt64 = 0
    /// Bumped whenever the in-memory state changes, so a refresh can tell whether anything did.
    private var revision = 0

    public init(url: URL?) { self.url = url }

    // MARK: Reading

    /// Whether a record belongs to `project`. Records are append-only and keep
    /// the folder they were written under, so one made before a folder was
    /// regrouped still belongs to the project that folder is filed under now.
    private static func belongs(_ stored: String, to project: String?, canonical: (String) -> String?) -> Bool {
        guard let project else { return true }
        return stored == project || canonical(stored) == project
    }

    public func statuses(project: String? = nil, canonical: (String) -> String? = { ProjectIdentity.shared.canonical($0) }) -> [ClaimStatus] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        // Each claim's derivation filters by its ID; handing it only its own entries keeps this linear.
        let evidenceByClaim = Dictionary(grouping: evidence.values, by: \.claimID), changesByClaim = Dictionary(grouping: changes.values, by: \.claimID)
        let targetsByClaim = Dictionary(grouping: targetSelections, by: \.claimID), receiptsByClaim = Dictionary(grouping: receiptsByID.values, by: \.claimID)
        return claims.values.filter { Self.belongs($0.project, to: project, canonical: canonical) }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
            .map { OutcomeDerivation.status(claim: $0, evidence: evidenceByClaim[$0.id] ?? [], changes: changesByClaim[$0.id] ?? [],
                                            targets: targetsByClaim[$0.id] ?? [], receipts: receiptsByClaim[$0.id] ?? []) }
    }

    /// Every claim as it stood at `asOf`, from the history alone; claims made later are absent.
    public func statuses(project: String? = nil, asOf: Date, canonical: (String) -> String? = { ProjectIdentity.shared.canonical($0) }) -> [ClaimStatus] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        let evidenceByClaim = Dictionary(grouping: evidence.values, by: \.claimID), changesByClaim = Dictionary(grouping: changes.values, by: \.claimID)
        let targetsByClaim = Dictionary(grouping: targetSelections, by: \.claimID), receiptsByClaim = Dictionary(grouping: receiptsByID.values, by: \.claimID)
        return claims.values.filter { Self.belongs($0.project, to: project, canonical: canonical) }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
            .compactMap { OutcomeDerivation.status(claim: $0, evidence: evidenceByClaim[$0.id] ?? [], changes: changesByClaim[$0.id] ?? [],
                                                   targets: targetsByClaim[$0.id] ?? [], receipts: receiptsByClaim[$0.id] ?? [], asOf: asOf) }
    }

    /// Every dated target selection, oldest first.
    public func verificationTargets(claimID: String? = nil) -> [VerificationTarget] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return targetSelections.filter { claimID == nil || $0.claimID == claimID }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Every recorded receipt, in the order it was recorded.
    public func verificationReceipts(claimID: String? = nil) -> [VerificationReceipt] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return receiptsByID.values.filter { claimID == nil || $0.claimID == claimID }.sorted { ($0.recordedAt, $0.id) < ($1.recordedAt, $1.id) }
    }

    /// Picks up lines another writer appended (the `bridge verify` command, or a second
    /// window) without discarding anything already read. A file that was replaced or
    /// shortened is read again from the start. Returns whether anything changed.
    @discardableResult
    public func refreshFromDisk() -> Bool {
        lock.lock()
        loadIfNeeded()
        let before = revision
        if !unreadable, let url, FileManager.default.fileExists(atPath: url.path), let handle = try? FileHandle(forReadingFrom: url) {
            _ = flock(handle.fileDescriptor, LOCK_SH)
            try? syncTail(handle)
            _ = flock(handle.fileDescriptor, LOCK_UN)
            try? handle.close()
        }
        let changed = revision != before
        lock.unlock()
        if changed { NotificationCenter.default.post(name: Self.didChange, object: nil) }
        return changed
    }

    /// Decisions still standing, newest first, or all of them with their replacements.
    public func decisions(project: String? = nil, includeSuperseded: Bool = false, canonical: (String) -> String? = { ProjectIdentity.shared.canonical($0) }) -> [ProjectDecision] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return decisionsByID.values.filter { Self.belongs($0.project, to: project, canonical: canonical) && (includeSuperseded || $0.isActive) }
            .sorted { ($0.madeAt, $0.id) > ($1.madeAt, $1.id) }
    }

    public func forecasts(project: String? = nil, canonical: (String) -> String? = { ProjectIdentity.shared.canonical($0) }) -> [GoalForecast] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return forecastsByID.values.filter { Self.belongs($0.project, to: project, canonical: canonical) }.sorted { ($0.madeAt, $0.id) > ($1.madeAt, $1.id) }
    }

    /// Set when the ledger file could not be read in full: it is then shown as
    /// partial rather than as an empty or complete history.
    public var readProblem: String? {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        if unreadable { return "The outcome ledger file couldn't be read, so nothing is shown and nothing new is saved until it can be." }
        if skippedLines > 0 { return "\(skippedLines) ledger \(skippedLines == 1 ? "entry" : "entries") couldn't be read (perhaps written by a newer version) and \(skippedLines == 1 ? "is" : "are") left out." }
        return nil
    }

    public func status(claimID: String) -> ClaimStatus? {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return claims[claimID].map {
            OutcomeDerivation.status(claim: $0, evidence: Array(evidence.values), changes: Array(changes.values),
                                     targets: targetSelections, receipts: Array(receiptsByID.values))
        }
    }

    // MARK: Writing

    public enum Failure: LocalizedError, Equatable {
        case full, unknownClaim, empty(String), unreadable, alreadyClosed, invalid(String)
        public var errorDescription: String? {
            switch self {
            case .invalid(let why): return why
            case .full: return "The outcome ledger is full."
            case .unknownClaim: return "That claim isn't in the ledger."
            case .empty(let what): return "\(what) can't be empty."
            case .unreadable: return "The outcome ledger file couldn't be read, so nothing new is saved."
            case .alreadyClosed: return "That forecast is already closed."
            }
        }
    }

    @discardableResult
    public func addClaim(project: String, title: String, criterion: String, now: Date = Date()) throws -> OutcomeClaim {
        let title = Self.clean(title, 120), criterion = Self.clean(criterion, 400)
        guard !title.isEmpty else { throw Failure.empty("A claim's title") }
        guard !criterion.isEmpty else { throw Failure.empty("A claim's criterion") }
        let claim = OutcomeClaim(id: "claim-" + UUID().uuidString.lowercased().prefix(12), project: project, title: title, criterion: criterion, criterionVersion: 1, createdAt: now)
        try append(.claim(claim))
        return claim
    }

    @discardableResult
    public func addEvidence(claimID: String, rung: OutcomeRung, kind: ClaimEvidence.Kind, result: ClaimEvidence.Result, provenance: EvidenceProvenance,
                            summary: String, subject: String? = nil, environment: String? = nil, reference: String? = nil, at: Date = Date()) throws -> ClaimEvidence {
        let text = Self.clean(summary, 300)
        guard !text.isEmpty else { throw Failure.empty("Evidence's summary") }
        // The claim's version is read and the evidence written under one lock, so a
        // criterion change can't slip in between and mislabel it.
        return try write { () throws -> (ClaimEvidence, [Entry]) in
        guard let claim = claims[claimID] else { throw Failure.unknownClaim }
        let value = ClaimEvidence(id: "ev-" + UUID().uuidString.lowercased().prefix(12), claimID: claimID, rung: rung, kind: kind, result: result, provenance: provenance,
                                    at: at, criterionVersion: claim.criterionVersion, subject: subject.map { Self.clean($0, 120) }, environment: environment.map { Self.clean($0, 60) },
                                    summary: text, reference: reference.map { Self.clean($0, 300) })
        return (value, [.evidence(value)])
        }
    }

    @discardableResult
    public func addDecision(project: String, title: String, rationale: String?, reopenIf: String?, replacing old: String? = nil, now: Date = Date()) throws -> ProjectDecision {
        let title = Self.clean(title, 160)
        guard !title.isEmpty else { throw Failure.empty("A decision's title") }
        let value = ProjectDecision(id: "dec-" + UUID().uuidString.lowercased().prefix(12), project: project, title: title,
                                    rationale: rationale.map { Self.clean($0, 400) }.flatMap { $0.isEmpty ? nil : $0 },
                                    reopenIf: reopenIf.map { Self.clean($0, 300) }.flatMap { $0.isEmpty ? nil : $0 }, madeAt: now, supersededBy: nil)
        return try write { () throws -> (ProjectDecision, [Entry]) in
            var entries: [Entry] = [.decision(value)]
            if let old, var previous = decisionsByID[old] { previous.supersededBy = value.id; entries.append(.decision(previous)) }
            return (value, entries)
        }
    }

    /// Freezes a forecast: its range can never be edited, only scored later.
    @discardableResult
    public func addForecast(project: String, title: String, metric: GoalForecast.Metric, low: Double, high: Double, basis: String?, now: Date = Date()) throws -> GoalForecast {
        let title = Self.clean(title, 140)
        guard !title.isEmpty else { throw Failure.empty("A forecast's title") }
        guard low.isFinite, high.isFinite, low > 0, high >= low, high < 1e15 else { throw Failure.empty("A forecast's range") }
        let value = GoalForecast(id: "fc-" + UUID().uuidString.lowercased().prefix(12), project: project, title: title, metric: metric, low: low, high: high, madeAt: now,
                                 basis: basis.map { Self.clean($0, 300) }.flatMap { $0.isEmpty ? nil : $0 }, actual: nil, closedAt: nil)
        try append(.forecast(value))
        return value
    }

    /// Records what actually happened beside the frozen range.
    @discardableResult
    public func closeForecast(id: String, actual: Double, now: Date = Date()) throws -> GoalForecast {
        guard actual.isFinite, actual >= 0, actual < 1e15 else { throw Failure.empty("An actual") }
        return try write { () throws -> (GoalForecast, [Entry]) in
            guard var forecast = forecastsByID[id] else { throw Failure.unknownClaim }
            guard forecast.actual == nil else { throw Failure.alreadyClosed }
            forecast.actual = actual; forecast.closedAt = now
            return (forecast, [.forecast(forecast)])
        }
    }

    /// Changes the standard a claim is judged by. Evidence gathered before is kept,
    /// and shown as measured against the earlier standard.
    @discardableResult
    public func changeCriterion(claimID: String, to criterion: String, rationale: String?, at: Date = Date()) throws -> CriterionChange {
        let text = Self.clean(criterion, 400)
        guard !text.isEmpty else { throw Failure.empty("A criterion") }
        return try write { () throws -> (CriterionChange, [Entry]) in
        guard var claim = claims[claimID] else { throw Failure.unknownClaim }
        let change = CriterionChange(id: "chg-" + UUID().uuidString.lowercased().prefix(12), claimID: claimID, version: claim.criterionVersion + 1,
                                     previous: claim.criterion, criterion: text, rationale: rationale.map { Self.clean($0, 300) }, at: at)
        claim.criterion = text; claim.criterionVersion = change.version
        return (change, [.change(change), .claim(claim)])
        }
    }

    /// Sets what a claim is to be proven against: the build, the environment and the
    /// named check, with the standard's version and exact words frozen as they are now.
    /// Choosing the target already in force changes nothing. Choosing another is a new
    /// dated entry; the earlier one and its results stay in the ledger.
    @discardableResult
    public func addVerificationTarget(claimID: String, artifact: String, environment: String, checkName: String, checkIdentity: String,
                                      note: String? = nil, now: Date = Date()) throws -> VerificationTarget {
        let artifact = artifact.trimmingCharacters(in: .whitespacesAndNewlines), environment = environment.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = checkName.trimmingCharacters(in: .whitespacesAndNewlines), identity = checkIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = note.map { Self.clean($0, 300) }.flatMap { $0.isEmpty ? nil : $0 }
        guard VerificationFormat.isArtifact(artifact) else {
            throw Failure.invalid("Name the build as kind:value, such as commit:a1b2c3d or tree:sha256:…, not a word like “latest”.")
        }
        guard VerificationFormat.isEnvironment(environment) else { throw Failure.invalid("Name the environment, such as local or staging.") }
        guard VerificationFormat.isLabel(name, maximum: 120) else { throw Failure.invalid("Give the check a name.") }
        guard VerificationFormat.isIdentifier(identity) else {
            throw Failure.invalid("Give the check a stable test identity, such as ProjectOrderTests/testBFinishesAfterAOpens.")
        }
        guard VerificationFormat.isPlausible(now) else { throw Failure.invalid("The clock gave a date the ledger can't use.") }
        return try write { () throws -> (VerificationTarget, [Entry]) in
            guard let claim = claims[claimID] else { throw Failure.unknownClaim }
            let subject = VerificationSubject(criterionVersion: claim.criterionVersion, criterionDigest: VerificationFormat.criterionDigest(claim.criterion),
                                              artifact: artifact, environment: environment, check: VerificationCheck(name: name, identity: identity))
            let latest = Self.latestSelection(targetSelections.filter { $0.claimID == claimID })
            let probe = VerificationTarget(claimID: claimID, subject: subject, note: note, createdAt: now)
            if let latest, latest.id == probe.id { return (latest, []) }
            let at = VerificationFormat.wholeMilliseconds(max(now, (latest?.createdAt ?? .distantPast).addingTimeInterval(0.001)))
            let target = VerificationTarget(claimID: claimID, subject: subject, note: note, createdAt: at)
            guard target.isWellFormed else { throw Failure.invalid("That target isn't well formed, so it wasn't saved.") }
            return (target, [.verificationTarget(target)])
        }
    }

    /// Records an imported check result against the target now in force. The ledger
    /// stamps when it was recorded; the producer's own finish time is kept as stated and
    /// never decides the order of events. The same result imported twice is one receipt.
    @discardableResult
    public func addVerificationReceipt(_ receipt: VerificationReceipt, now: Date = Date()) throws -> VerificationReceipt {
        guard VerificationFormat.isPlausible(now) else { throw Failure.invalid("The clock gave a date the ledger can't use.") }
        return try write { () throws -> (VerificationReceipt, [Entry]) in
            guard claims[receipt.claimID] != nil else { throw Failure.unknownClaim }
            guard let latest = Self.latestSelection(targetSelections.filter { $0.claimID == receipt.claimID }) else {
                throw Failure.invalid("Set a verification target for this claim before importing a result.")
            }
            guard receipt.targetID == latest.id else {
                throw Failure.invalid("This result was prepared for a different target than the one now in force.")
            }
            if let existing = receiptsByID[receipt.id] { return (existing, []) }
            var stored = receipt
            stored.recordedAt = VerificationFormat.wholeMilliseconds(max(now, latest.createdAt))
            guard stored.hasMatchingID else { throw Failure.invalid("The result's ID doesn't match its contents.") }
            guard stored.hasPlausibleTimes else { throw Failure.invalid("The result's finish time is missing, out of range, or later than now.") }
            guard stored.isWellFormed else { throw Failure.invalid("The result's build, environment, check or standard binding is missing or malformed.") }
            return (stored, [.verificationReceipt(stored)])
        }
    }

    private static func latestSelection(_ selections: [VerificationTarget]) -> VerificationTarget? {
        selections.max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    private func append(_ entry: Entry) throws {
        try write { () throws -> (Void, [Entry]) in ((), [entry]) }
    }

    /// Reads state and appends under one in-process lock plus an exclusive file lock, so
    /// a second writer (a second window, or `bridge verify`) can't interleave with this
    /// one, and what it appended is read first. Entries reach memory only after they are
    /// on disk, so a failed write never shows as saved.
    private func write<T>(_ build: () throws -> (T, [Entry])) throws -> T {
        lock.lock()
        let result: T
        do { result = try writeLocked(build) } catch { lock.unlock(); throw error }
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        return result
    }

    private func writeLocked<T>(_ build: () throws -> (T, [Entry])) throws -> T {
        loadIfNeeded()
        guard !unreadable else { throw Failure.unreadable }
        guard let url else {
            let (result, entries) = try build()
            guard entryCount + entries.count <= Self.maximumEntries else { throw Failure.full }
            for entry in entries { apply(entry); entryCount += 1 }
            return result
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // One open that creates the file if it is absent and never truncates it, so a writer that
        // arrives while another is creating or writing a brand-new ledger gets the same file and
        // then waits for the lock; there is no gap between "does it exist" and "create it".
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        defer { try? handle.close() }
        guard flock(handle.fileDescriptor, LOCK_EX) == 0 else { throw Failure.unreadable }
        defer { _ = flock(handle.fileDescriptor, LOCK_UN) }
        try syncTail(handle)
        guard !unreadable else { throw Failure.unreadable }
        let (result, entries) = try build()
        guard !entries.isEmpty else { return result }
        guard entryCount + entries.count <= Self.maximumEntries else { throw Failure.full }
        var lines = Data()
        let end = try handle.seekToEnd()
        // A line cut short by a crash must not swallow the next entry.
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([10]) { lines.append(10) }
        }
        for entry in entries { lines.append(try BridgeJSON.compactEncoder.encode(entry)); lines.append(10) }
        guard end + UInt64(lines.count) <= UInt64(Self.maximumBytes) else { throw Failure.full }
        try handle.write(contentsOf: lines)
        readOffset = end + UInt64(lines.count)
        for entry in entries { apply(entry); entryCount += 1 }
        return result
    }

    // MARK: Storage

    private func apply(_ entry: Entry) {
        revision += 1
        switch entry {
        case .verificationTarget(let value):
            // A selection names its scope by hash; one whose ID doesn't match its contents was edited by hand.
            guard value.isWellFormed else { skippedLines += 1; return }
            if !targetSelections.contains(value) { targetSelections.append(value) }
        case .verificationReceipt(let value):
            // The first receipt with an ID is the one recorded; a later line can't replace it.
            if receiptsByID[value.id] == nil { receiptsByID[value.id] = value }
        case .claim(let value): claims[value.id] = value
        case .evidence(let value): evidence[value.id] = value
        case .change(let value): changes[value.id] = value
        case .decision(let value): decisionsByID[value.id] = value
        case .forecast(let value):
            // A forecast's range is frozen by its first entry; a later entry can only close it, once.
            if let first = forecastsByID[value.id] {
                guard first.actual == nil, value.actual != nil, value.low == first.low, value.high == first.high, value.metric == first.metric else { return }
                var closed = first; closed.actual = value.actual; closed.closedAt = value.closedAt
                forecastsByID[value.id] = closed
            } else { forecastsByID[value.id] = value }
        }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        var isDirectory: ObjCBool = false
        guard let url, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }
        guard !isDirectory.boolValue, let handle = try? FileHandle(forReadingFrom: url) else { unreadable = true; return }
        defer { try? handle.close() }
        _ = flock(handle.fileDescriptor, LOCK_SH)
        defer { _ = flock(handle.fileDescriptor, LOCK_UN) }
        do { try syncTail(handle) } catch { unreadable = true }
    }

    private func resetState() {
        claims = [:]; evidence = [:]; changes = [:]; decisionsByID = [:]; forecastsByID = [:]
        targetSelections = []; receiptsByID = [:]
        entryCount = 0; skippedLines = 0; unreadable = false; readOffset = 0
        revision += 1
    }

    /// Applies whatever was appended after what is already read. A file that is now shorter
    /// than what was read was replaced, so it is read again in full.
    private func syncTail(_ handle: FileHandle) throws {
        let size = try handle.seekToEnd()
        if size < readOffset { resetState() }
        guard size > readOffset else { return }
        guard size <= UInt64(Self.maximumBytes) else { unreadable = true; return }
        try handle.seek(toOffset: readOffset)
        guard let data = try handle.read(upToCount: Int(size - readOffset)) else { return }
        let lines = data.split(separator: 10, omittingEmptySubsequences: true)
        guard entryCount + lines.count <= Self.maximumEntries else { unreadable = true; return }
        for line in lines {
            guard let entry = try? BridgeJSON.decoder.decode(Entry.self, from: Data(line)) else { skippedLines += 1; continue }
            apply(entry); entryCount += 1
        }
        readOffset = size
    }

    static func clean(_ text: String, _ limit: Int) -> String {
        let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit).description
    }
}
