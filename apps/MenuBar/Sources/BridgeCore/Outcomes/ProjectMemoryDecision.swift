import Foundation

/// A bounded, deterministic evaluation of an explicitly supplied evidence set.
/// It does not retrieve evidence, establish authority, or authorize an action.
public enum ProjectMemoryDecision {
    public enum Kind: String, Codable, CaseIterable {
        case searchDemo, searchPromotion, partnerImport, practiceIndependentDecision, practiceSweep
    }
    public enum Status: String, Codable, Sendable { case unconfirmed, failed, unresolved, ready }
    public enum Outcome: String, Codable, Sendable { case pass, fail }
    public enum EvidenceKind: String, Codable { case acceptance, importerAcknowledgement, feedReadback }
    /// Claimed role supplied by the caller, not authentication or verification.
    public enum Authority: String, Codable, Sendable { case builder, releaseOwner, partnerImporter, independentVerifier }

    /// Exact, case-sensitive identity. Different artifact, environment or criterion
    /// receipts cannot be combined to resolve a check.
    public struct Identity: Hashable, Codable {
        public let artifact: String
        public let environment: String
        public let criterion: String
        public init(artifact: String, environment: String, criterion: String) {
            self.artifact = artifact; self.environment = environment; self.criterion = criterion
        }
    }
    public struct Provenance: Hashable, Codable {
        public let locator: String
        public let observedAt: String
        public let effectivePeriod: String
        public init(locator: String, observedAt: String, effectivePeriod: String) {
            self.locator = locator; self.observedAt = observedAt; self.effectivePeriod = effectivePeriod
        }
    }
    public struct Receipt: Codable {
        public let identity: Identity
        public let outcome: Outcome
        public let kind: EvidenceKind
        public let authority: Authority
        public let provenance: Provenance
        public let manifestID: String?
        public init(identity: Identity, outcome: Outcome, kind: EvidenceKind, authority: Authority, provenance: Provenance, manifestID: String? = nil) {
            self.identity = identity; self.outcome = outcome; self.kind = kind
            self.authority = authority; self.provenance = provenance; self.manifestID = manifestID
        }
    }
    /// A caller-supplied source verification result; this type does not verify it.
    public struct ImportTargetSet: Codable {
        public let revisions: [String]
        public let sourceDigest: String
        public let sourceVerified: Bool
        public init(revisions: [String], sourceDigest: String, sourceVerified: Bool) {
            self.revisions = revisions; self.sourceDigest = sourceDigest; self.sourceVerified = sourceVerified
        }
    }
    public struct Contract: Codable {
        public let kind: Kind
        public let owner: String
        public let deadline: String?
        public let artifact: String
        public let environment: String
        /// For import these are distinct exact revision IDs; otherwise
        /// these are the required acceptance criteria for this specific scope.
        public let requirements: [String]
        public let effectivePeriod: String
        public let reopenWhen: [String]
        public let manifestID: String?
        public let importTargets: ImportTargetSet?
        public init(kind: Kind, owner: String, deadline: String?, artifact: String, environment: String,
                    requirements: [String], effectivePeriod: String, reopenWhen: [String], manifestID: String? = nil,
                    importTargets: ImportTargetSet? = nil) {
            self.kind = kind; self.owner = owner; self.deadline = deadline
            self.artifact = artifact; self.environment = environment; self.requirements = requirements
            self.effectivePeriod = effectivePeriod; self.reopenWhen = reopenWhen; self.manifestID = manifestID; self.importTargets = importTargets
        }
    }
    public struct Result: Codable {
        public let kind: Kind
        public let status: Status
        public let owner: String
        public let deadline: String?
        public let missing: [String]
        public let failed: [String]
        public let conflicting: [String]
        public let prerequisiteMismatch: Bool
        public let evidence: [Provenance]
        public let reopenWhen: [String]
    }

    /// Stable pilot criterion IDs; callers may add narrower checks but cannot
    /// omit these and obtain an overall demo pass.
    public static let searchDemoCriteria: [String] = [
        "desktop", "phone", "refinement", "stale", "scorecard",
        "keyboard", "uncertainty", "empty-failure", "fallback",
        "approved-catalog-details-save-revalidation", "pinned-occurrence-revision",
        "pinned-dataset-clock", "reviewer-and-chatkit-surfaces"
    ]
    public static let promotionCriteria = ["exact-artifact", "manifest-compatibility", "representative-restore", "release-checks", "release-owner-decision"]
    public static let practiceDecisionCriteria = ["draft-decision", "adverse-control"]

    /// Schema mismatch is a release prerequisite only, never a demo result.
    /// Empty/incomplete contracts cannot accidentally pass. Callers supply a
    /// trusted contract and receipt authority classification; prose and GETs
    /// are not upgraded into authoritative acknowledgements here.
    public static func evaluate(_ contract: Contract, receipts: [Receipt],
                                branchSchema: String? = nil, productionSchema: String? = nil) -> Result {
        let requirements = Array(Set(contract.requirements.filter { !$0.isEmpty })).sorted()
        let targets = contract.importTargets
        let digest = targets?.sourceDigest ?? ""
        let targetValid = targets?.sourceVerified == true && digest.count == 64 && digest.allSatisfy({ "0123456789abcdef".contains($0) }) &&
            (1...100).contains(targets?.revisions.count ?? 0) &&
            Set(targets?.revisions ?? []).count == targets?.revisions.count &&
            (targets?.revisions ?? []).allSatisfy(meaningful) && Set(requirements) == Set(targets?.revisions ?? []) &&
            contract.requirements.count == targets?.revisions.count
        let validContract = meaningful(contract.artifact) && meaningful(contract.environment) && meaningful(contract.owner) &&
            day(contract.effectivePeriod) && (contract.deadline == nil || day(contract.deadline!)) &&
            !contract.reopenWhen.isEmpty && contract.reopenWhen.allSatisfy(meaningful) && !requirements.isEmpty &&
            contract.requirements.allSatisfy(meaningful) &&
            (contract.kind != .searchPromotion || meaningful(contract.manifestID ?? "")) &&
            (contract.kind != .partnerImport || targetValid)
        let schemasKnown = meaningful(branchSchema ?? "") && meaningful(productionSchema ?? "")
        let mismatch = contract.kind == .searchPromotion && schemasKnown && branchSchema != productionSchema
        var missing: [String] = [], failed: [String] = [], conflicting: [String] = []
        var used = Set<Provenance>()
        var uncertainPeriod = false
        for requirement in requirements {
            let identity = Identity(artifact: contract.artifact, environment: contract.environment, criterion: requirement)
            let relevant = receipts.filter { $0.identity == identity && permits($0, for: contract.kind) &&
                (contract.kind != .searchPromotion || (meaningful(contract.manifestID ?? "") && $0.manifestID == contract.manifestID)) }
            // Period strings represent single effective days only. Different or
            // malformed periods cannot be ordered/resolved by this evaluator.
            if relevant.contains(where: { !day($0.provenance.effectivePeriod) || $0.provenance.effectivePeriod != contract.effectivePeriod || !meaningful($0.provenance.locator) || !day($0.provenance.observedAt) }) {
                uncertainPeriod = true
            }
            let matched = relevant.filter {
                $0.identity == identity && $0.provenance.effectivePeriod == contract.effectivePeriod &&
                meaningful($0.provenance.locator) && day($0.provenance.observedAt)
            }
            matched.forEach { used.insert($0.provenance) }
            let outcomes = Set(matched.map { $0.outcome.rawValue })
            if outcomes.count > 1 { conflicting.append(requirement) }
            else if outcomes.contains(Outcome.fail.rawValue) { failed.append(requirement) }
            else if outcomes.isEmpty { missing.append(requirement) }
        }
        if !validContract { missing.append("valid decision contract") }
        let mandatory: [String]
        switch contract.kind {
        case .searchDemo: mandatory = searchDemoCriteria
        case .searchPromotion: mandatory = promotionCriteria
        case .practiceIndependentDecision: mandatory = practiceDecisionCriteria
        case .practiceSweep: mandatory = practiceDecisionCriteria + ["recovery", "stop"]
        case .partnerImport: mandatory = targets?.revisions ?? []
        }
        do {
            let declared = Set(requirements)
            missing.append(contentsOf: mandatory.filter { !declared.contains($0) }.map { "contract: " + $0 })
        }
        if uncertainPeriod { missing.append("resolve evidence effective periods") }
        if contract.kind == .searchPromotion && !schemasKnown {
            missing.append("schema compatibility")
        }
        let status: Status
        if !conflicting.isEmpty { status = .unresolved }
        else if !failed.isEmpty { status = .failed }
        else if mismatch || !missing.isEmpty { status = .unconfirmed }
        else { status = .ready }
        return Result(kind: contract.kind, status: status, owner: contract.owner, deadline: contract.deadline,
                      missing: missing, failed: failed, conflicting: conflicting, prerequisiteMismatch: mismatch,
                      evidence: used.sorted { ($0.locator, $0.observedAt, $0.effectivePeriod) < ($1.locator, $1.observedAt, $1.effectivePeriod) },
                      reopenWhen: contract.reopenWhen)
    }

    private static func meaningful(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func day(_ text: String) -> Bool {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard text.count == 10, let date = formatter.date(from: text) else { return false }
        return formatter.string(from: date) == text
    }

    private static func permits(_ receipt: Receipt, for kind: Kind) -> Bool {
        switch kind {
        case .searchDemo: return receipt.kind == .acceptance && receipt.authority == .builder
        case .searchPromotion: return receipt.kind == .acceptance && receipt.authority == .releaseOwner
        case .partnerImport: return receipt.kind == .importerAcknowledgement && receipt.authority == .partnerImporter
        case .practiceIndependentDecision, .practiceSweep: return receipt.kind == .acceptance && receipt.authority == .independentVerifier
        }
    }
}
