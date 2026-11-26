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
    public var evidence: [ClaimEvidence]

    public var hasFailure: Bool { rungs.values.contains { if case .failed = $0 { return true } else { return false } } }
}

public enum OutcomeDerivation {
    public static func status(claim: OutcomeClaim, evidence: [ClaimEvidence], changes: [CriterionChange]) -> ClaimStatus {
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
        let environment = ProcessInfo.processInfo.environment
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

        private enum CodingKeys: String, CodingKey { case type, claim, evidence, change, decision, forecast }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            switch try c.decode(String.self, forKey: .type) {
            case "claim": self = .claim(try c.decode(OutcomeClaim.self, forKey: .claim))
            case "evidence": self = .evidence(try c.decode(ClaimEvidence.self, forKey: .evidence))
            case "change": self = .change(try c.decode(CriterionChange.self, forKey: .change))
            case "decision": self = .decision(try c.decode(ProjectDecision.self, forKey: .decision))
            case "forecast": self = .forecast(try c.decode(GoalForecast.self, forKey: .forecast))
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
    private var entryCount = 0
    private var loaded = false
    private var unreadable = false
    private var skippedLines = 0

    public init(url: URL?) { self.url = url }

    // MARK: Reading

    public func statuses(project: String? = nil) -> [ClaimStatus] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return claims.values.filter { project == nil || $0.project == project }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
            .map { OutcomeDerivation.status(claim: $0, evidence: Array(evidence.values), changes: Array(changes.values)) }
    }

    /// Decisions still standing, newest first, or all of them with their replacements.
    public func decisions(project: String? = nil, includeSuperseded: Bool = false) -> [ProjectDecision] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return decisionsByID.values.filter { (project == nil || $0.project == project) && (includeSuperseded || $0.isActive) }
            .sorted { ($0.madeAt, $0.id) > ($1.madeAt, $1.id) }
    }

    public func forecasts(project: String? = nil) -> [GoalForecast] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return forecastsByID.values.filter { project == nil || $0.project == project }.sorted { ($0.madeAt, $0.id) > ($1.madeAt, $1.id) }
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
        return claims[claimID].map { OutcomeDerivation.status(claim: $0, evidence: Array(evidence.values), changes: Array(changes.values)) }
    }

    // MARK: Writing

    public enum Failure: LocalizedError, Equatable {
        case full, unknownClaim, empty(String), unreadable, alreadyClosed
        public var errorDescription: String? {
            switch self {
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

    private func append(_ entry: Entry) throws {
        try write { () throws -> (Void, [Entry]) in ((), [entry]) }
    }

    /// Reads state and appends under one lock. Entries reach memory only after they
    /// are on disk, so a failed write never shows as saved.
    private func write<T>(_ build: () throws -> (T, [Entry])) throws -> T {
        lock.lock()
        loadIfNeeded()
        guard !unreadable else { lock.unlock(); throw Failure.unreadable }
        let result: T, entries: [Entry]
        do { (result, entries) = try build() } catch { lock.unlock(); throw error }
        guard entryCount + entries.count <= Self.maximumEntries else { lock.unlock(); throw Failure.full }
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var lines = Data()
                for entry in entries { lines.append(try BridgeJSON.compactEncoder.encode(entry)); lines.append(10) }
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: lines)
            } catch { lock.unlock(); throw error }
        }
        for entry in entries { apply(entry); entryCount += 1 }
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        return result
    }

    // MARK: Storage

    private func apply(_ entry: Entry) {
        switch entry {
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
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        guard let handle = try? FileHandle(forReadingFrom: url) else { unreadable = true; return }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maximumBytes + 1), data.count <= Self.maximumBytes else { unreadable = true; return }
        let lines = data.split(separator: 10, omittingEmptySubsequences: true)
        guard lines.count <= Self.maximumEntries else { unreadable = true; return }
        for line in lines {
            guard let entry = try? BridgeJSON.decoder.decode(Entry.self, from: Data(line)) else { skippedLines += 1; continue }
            apply(entry); entryCount += 1
        }
    }

    static func clean(_ text: String, _ limit: Int) -> String {
        let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit).description
    }
}
