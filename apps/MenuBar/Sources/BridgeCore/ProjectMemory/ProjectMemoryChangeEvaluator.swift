import Foundation
import CryptoKit

/// Deterministic comparison of already-structured evidence. This type performs
/// no extraction, model calls, authority inference, persistence, or I/O. The
/// caller must authenticate source authority and persist immutable evidence-ID
/// bindings; a stateless evaluator cannot authenticate or remember identities.
public enum ProjectMemoryChangeEvaluator {
    public enum Authority: String, Codable, Sendable { case owner, receipt, unverified }
    public enum ClaimKind: String, Codable, Sendable { case plan, observation, proof }
    public enum ProofOutcome: String, Codable, Sendable { case pass, fail, unknown }
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case supersededPlan = "superseded-plan"
        case prerequisiteMismatch = "prerequisite-mismatch"
        case missingProof = "missing-proof"
        case failedProof = "failed-proof"
        case unresolvedContradiction = "unresolved-contradiction"
    }
    public struct Period: Codable, Equatable, Sendable {
        public let from: String
        /// Exclusive; nil means only `from` is established, not ongoing validity.
        public let until: String?
        public init(from: String, until: String? = nil) { self.from = from; self.until = until }
    }
    /// A caller-verified exact target. An authorized singleton is explicit,
    /// never inferred from a missing artifact; authority is checked separately.
    public enum TargetBinding: Codable, Equatable, Sendable {
        case artifactSHA256(String)
        case revision(consumer: String, syncID: String, revision: Int)
        case authorizedSingleton(namespace: String, identifier: String)
    }
    public struct Scope: Codable, Equatable, Sendable {
        public let project: String, decision: String, key: String, component: String, environment: String
        public let artifact: String?
        public let target: TargetBinding?
        public init(project: String, decision: String, key: String, component: String, environment: String, artifact: String? = nil, target: TargetBinding? = nil) {
            self.project = project; self.decision = decision; self.key = key; self.component = component
            self.environment = environment; self.artifact = artifact
            if case let .some(.revision(consumer, id, revision)) = target, let uuid = UUID(uuidString: id) {
                self.target = .revision(consumer: consumer, syncID: uuid.uuidString.lowercased(), revision: revision)
            } else { self.target = target }
        }
        /// `artifact` is legacy display metadata and never changes identity.
        public static func == (lhs: Scope, rhs: Scope) -> Bool {
            lhs.project == rhs.project && lhs.decision == rhs.decision && lhs.key == rhs.key &&
            lhs.component == rhs.component && lhs.environment == rhs.environment && lhs.target == rhs.target
        }
    }
    public struct Claim: Codable, Sendable {
        public let evidenceID: String
        public let sourceDigest: String
        public let scope: Scope
        public let kind: ClaimKind
        public let value: String
        public let authority: Authority
        public let proofOutcome: ProofOutcome?
        public let period: Period
        public let learnedAt: Date
        public init(evidenceID: String, sourceDigest: String, scope: Scope, kind: ClaimKind, value: String, authority: Authority, period: Period, learnedAt: Date, proofOutcome: ProofOutcome? = nil) {
            self.evidenceID = evidenceID; self.sourceDigest = sourceDigest; self.scope = scope; self.kind = kind; self.value = value
            self.authority = authority; self.period = period; self.learnedAt = learnedAt; self.proofOutcome = proofOutcome
        }
    }
    /// Only an owner decision explicitly naming a plan can supersede it.
    public struct Supersession: Codable, Sendable {
        public let evidenceID: String, planEvidenceID: String
        public let sourceDigest: String
        public let scope: Scope
        public let authority: Authority
        public let period: Period
        public let learnedAt: Date
        public let nextCheck: String
        public init(evidenceID: String, sourceDigest: String, planEvidenceID: String, scope: Scope, authority: Authority, period: Period, learnedAt: Date, nextCheck: String) {
            self.evidenceID = evidenceID; self.sourceDigest = sourceDigest; self.planEvidenceID = planEvidenceID; self.scope = scope
            self.authority = authority; self.period = period; self.learnedAt = learnedAt; self.nextCheck = nextCheck
        }
    }
    /// An owner-specified same-manifest prerequisite for exactly two receipts.
    /// Cross-environment comparison is explicit, never inferred from proximity.
    public struct Comparison: Codable, Sendable {
        public let evidenceID: String, project: String, decision: String, leftEvidenceID: String, rightEvidenceID: String
        /// Exact owner-specified artifacts on each side, not arbitrary targets.
        public let leftArtifactSHA256: String, rightArtifactSHA256: String
        public let sourceDigest: String
        public let authority: Authority
        public let period: Period
        public let learnedAt: Date
        public let nextCheck: String
        public init(evidenceID: String, sourceDigest: String, project: String, decision: String, leftEvidenceID: String, rightEvidenceID: String, leftArtifactSHA256: String, rightArtifactSHA256: String, authority: Authority, period: Period, learnedAt: Date, nextCheck: String) {
            self.evidenceID = evidenceID; self.sourceDigest = sourceDigest; self.project = project; self.decision = decision; self.leftEvidenceID = leftEvidenceID
            self.rightEvidenceID = rightEvidenceID; self.leftArtifactSHA256 = leftArtifactSHA256; self.rightArtifactSHA256 = rightArtifactSHA256
            self.authority = authority; self.period = period; self.learnedAt = learnedAt; self.nextCheck = nextCheck
        }
    }
    public struct ProofRequirement: Codable, Sendable {
        public let evidenceID: String
        public let sourceDigest: String
        public let scope: Scope
        public let authority: Authority
        public let period: Period
        public let learnedAt: Date
        public let nextCheck: String
        public init(evidenceID: String, sourceDigest: String, scope: Scope, authority: Authority, period: Period, learnedAt: Date, nextCheck: String) {
            self.evidenceID = evidenceID; self.sourceDigest = sourceDigest; self.scope = scope; self.authority = authority; self.period = period; self.learnedAt = learnedAt; self.nextCheck = nextCheck
        }
    }
    /// Append-only owner resolution for one exact issue and evidence set.
    /// Unlike an observation's unknown end, a nil resolution end keeps that
    /// resolution in force for this exact evidence set until explicitly bounded.
    public struct Resolution: Codable, Sendable {
        public let evidenceID: String, project: String, decision: String
        public let sourceDigest: String
        public let kind: Kind
        public let targetEvidenceIDs: [String]
        /// Content-bound fingerprint returned by a previous evaluation.
        public let targetFingerprint: String
        public let authority: Authority
        public let period: Period
        public let learnedAt: Date
        public init(evidenceID: String, sourceDigest: String, project: String, decision: String, kind: Kind, targetEvidenceIDs: [String], targetFingerprint: String, authority: Authority, period: Period, learnedAt: Date) {
            self.evidenceID = evidenceID; self.sourceDigest = sourceDigest; self.project = project; self.decision = decision; self.kind = kind
            self.targetEvidenceIDs = targetEvidenceIDs; self.targetFingerprint = targetFingerprint; self.authority = authority; self.period = period; self.learnedAt = learnedAt
        }
    }
    public struct Issue: Sendable {
        public enum ProofState: Sendable { case missing, unknown, failed }
        public let kind: Kind
        public let project: String, decision: String
        /// Stable content identities, not display aliases.
        public let evidenceIDs: [String]
        /// Exact source references known by this cutoff, grouped by identity.
        public let evidenceAliases: [String: [String]]
        /// Components of fingerprint, for independently verified persistence.
        public let evidenceContentDigests: [String: String]
        public let fingerprint: String
        public let nextCheck: String
        public let proofState: ProofState?
        /// Retained as evidence; nil means still open.
        public let resolutionEvidenceIDs: [String]
        public var isResolved: Bool { !resolutionEvidenceIDs.isEmpty }
    }
    public enum Failure: Error, Equatable { case invalidInput }
    public enum IncompleteReason: Equatable, Sendable { case inputLimit, workLimit, outputLimit, temporalCoverage, chronologyUnknown, identityUnbound, unverifiedManifest, authorityUnknown }
    public struct Evaluation: RandomAccessCollection {
        public typealias Index = Int
        public let issues: [Issue]
        /// Non-nil means results are partial and must never be treated as clear,
        /// even if issues is empty.
        public let incomplete: IncompleteReason?
        public var startIndex: Int { issues.startIndex }
        public var endIndex: Int { issues.endIndex }
        public subscript(index: Int) -> Issue { issues[index] }
    }

    public static func evaluate(claims: [Claim], supersessions: [Supersession] = [], comparisons: [Comparison] = [],
                                proofRequirements: [ProofRequirement] = [], resolutions: [Resolution] = [],
                                validAt: String, knownAt: Date) throws -> Evaluation {
        guard claims.count + supersessions.count + comparisons.count + proofRequirements.count + resolutions.count <= 512 else {
            return Evaluation(issues: [], incomplete: .inputLimit)
        }
        let allIDs = claims.map(\.evidenceID) + supersessions.map(\.evidenceID) + comparisons.map(\.evidenceID) + proofRequirements.map(\.evidenceID) + resolutions.map(\.evidenceID)
        guard validDay(validAt), knownAt.timeIntervalSince1970.isFinite,
              Set(allIDs).count == allIDs.count, allIDs.allSatisfy({ nonempty($0) && !$0.hasPrefix("source:") }),
              claims.allSatisfy({ digestValid($0.sourceDigest) && valid($0.scope) && nonempty($0.value) && valid($0.period, $0.learnedAt) && (($0.kind == .proof) == ($0.proofOutcome != nil)) }),
              supersessions.allSatisfy({ digestValid($0.sourceDigest) && valid($0.scope) && nonempty($0.planEvidenceID) && nonempty($0.nextCheck) && valid($0.period, $0.learnedAt) }),
              comparisons.allSatisfy({ digestValid($0.sourceDigest) && nonempty($0.project) && nonempty($0.decision) && nonempty($0.leftEvidenceID) && nonempty($0.rightEvidenceID) && $0.leftEvidenceID != $0.rightEvidenceID && digestValid($0.leftArtifactSHA256) && digestValid($0.rightArtifactSHA256) && nonempty($0.nextCheck) && valid($0.period, $0.learnedAt) }),
              proofRequirements.allSatisfy({ digestValid($0.sourceDigest) && valid($0.scope) && nonempty($0.nextCheck) && valid($0.period, $0.learnedAt) }),
              resolutions.allSatisfy({ digestValid($0.sourceDigest) && nonempty($0.project) && nonempty($0.decision) && !$0.targetEvidenceIDs.isEmpty && $0.targetEvidenceIDs.count <= 3 && $0.targetEvidenceIDs.allSatisfy(nonempty) && Set($0.targetEvidenceIDs).count == $0.targetEvidenceIDs.count && digestValid($0.targetFingerprint) && valid($0.period, $0.learnedAt) }) else { throw Failure.invalidInput }
        func applies(_ period: Period, _ learned: Date) -> Bool {
            learned <= knownAt && period.from <= validAt && (period.until.map { validAt < $0 } ?? (period.from == validAt))
        }
        func authoritative(_ authority: Authority) -> Bool { authority == .owner || authority == .receipt }
        let applicable = claims.filter { applies($0.period, $0.learnedAt) }
        let byID = Dictionary(uniqueKeysWithValues: applicable.map { ($0.evidenceID, $0) })
        let knownPlans = Dictionary(uniqueKeysWithValues: claims.filter { $0.kind == .plan && $0.learnedAt <= knownAt && $0.period.from <= validAt }.map { ($0.evidenceID, $0) })
        // Bind resolutions to the complete scoped content, not just reusable
        // labels. Source authentication and cross-run ID reuse detection remain
        // the caller's responsibility.
        var fingerprints: [String: String] = [:], times: [String: Date] = [:], aliases: [String: [String]] = [:]
        func record(_ id: String, _ parts: [String], _ date: Date) { fingerprints[id] = hash(parts); times[id] = date; aliases[id] = [id] }
        func periodParts(_ p: Period, _ t: Date) -> [String] { [p.from, p.until.map { "value:" + $0 } ?? "none", String(t.timeIntervalSince1970.bitPattern)] }
        func scopeParts(_ s: Scope) -> [String] {
            let target: [String]
            switch s.target {
            case .artifactSHA256(let digest): target = ["artifact", digest]
            case .revision(let consumer, let id, let revision): target = ["revision", consumer, id, String(revision)]
            case .authorizedSingleton(let namespace, let identifier): target = ["singleton", namespace, identifier]
            case nil: target = ["unbound"]
            }
            return [s.project, s.decision, s.key, s.component, s.environment] + target
        }
        for item in claims { record(item.evidenceID, ["claim", item.evidenceID, item.sourceDigest] + scopeParts(item.scope) + [item.kind.rawValue, item.value, item.authority.rawValue, item.proofOutcome?.rawValue ?? "none"] + periodParts(item.period, item.learnedAt), item.learnedAt) }
        for item in supersessions { record(item.evidenceID, ["supersession", item.evidenceID, item.sourceDigest, item.planEvidenceID] + scopeParts(item.scope) + [item.authority.rawValue, item.nextCheck] + periodParts(item.period, item.learnedAt), item.learnedAt) }
        for item in comparisons { record(item.evidenceID, ["comparison", item.evidenceID, item.sourceDigest, item.project, item.decision, item.leftEvidenceID, item.rightEvidenceID, item.leftArtifactSHA256, item.rightArtifactSHA256, item.authority.rawValue, item.nextCheck] + periodParts(item.period, item.learnedAt), item.learnedAt) }
        for item in proofRequirements { record(item.evidenceID, ["requirement", item.evidenceID, item.sourceDigest] + scopeParts(item.scope) + [item.authority.rawValue, item.nextCheck] + periodParts(item.period, item.learnedAt), item.learnedAt) }
        // Normalize multiple quotations of one source into a stable identity.
        // Alias IDs and ingestion times are intentionally excluded from the
        // identity; the earliest known alias establishes causal availability.
        var canonical: [String: CanonicalClaim] = [:], groupIdentities: [String: String] = [:]
        for item in applicable where (item.kind == .observation || item.kind == .proof) && authoritative(item.authority) && item.scope.target != nil {
            let group = hash(["source-scope-v1", item.sourceDigest] + scopeParts(item.scope) + [item.kind.rawValue])
            let content = hash(["assertion-v1", item.sourceDigest] + scopeParts(item.scope) + [item.kind.rawValue, item.value, item.authority.rawValue, item.proofOutcome?.rawValue ?? "none", item.period.from, item.period.until.map { "value:" + $0 } ?? "none"])
            if let prior = groupIdentities[group], prior != content { throw Failure.invalidInput }
            groupIdentities[group] = content
            let identity = "source:" + content
            if var existing = canonical[identity] {
                existing.aliases.append(item.evidenceID)
                existing.firstKnown = min(existing.firstKnown, item.learnedAt)
                canonical[identity] = existing
            } else {
                canonical[identity] = CanonicalClaim(identity: identity, claim: item, aliases: [item.evidenceID], firstKnown: item.learnedAt)
            }
        }
        for entry in canonical.values {
            fingerprints[entry.identity] = hash(["canonical-claim-v1", entry.identity])
            times[entry.identity] = entry.firstKnown
            aliases[entry.identity] = entry.aliases.sorted()
        }
        let canonicalClaims = canonical.values.sorted { $0.identity < $1.identity }
        let temporalCoverageUnknown = claims.contains { ($0.kind == .plan || authoritative($0.authority)) && $0.learnedAt <= knownAt && $0.period.until == nil && $0.period.from < validAt } ||
            proofRequirements.contains { $0.authority == .owner && $0.learnedAt <= knownAt && $0.period.until == nil && $0.period.from < validAt } ||
            comparisons.contains { $0.authority == .owner && $0.learnedAt <= knownAt && $0.period.until == nil && $0.period.from < validAt } ||
            supersessions.contains { $0.authority == .owner && $0.learnedAt <= knownAt && $0.period.until == nil && $0.period.from < validAt }
        var output: [Issue] = []
        let authorityUnknown = applicable.contains { ($0.kind == .observation || $0.kind == .proof) && $0.authority == .unverified } ||
            supersessions.contains { $0.authority == .unverified && applies($0.period, $0.learnedAt) } ||
            comparisons.contains { $0.authority == .unverified && applies($0.period, $0.learnedAt) } ||
            proofRequirements.contains { $0.authority == .unverified && applies($0.period, $0.learnedAt) } ||
            resolutions.contains { $0.authority == .unverified && $0.learnedAt <= knownAt && $0.period.from <= validAt && ($0.period.until.map { validAt < $0 } ?? true) }
        var incomplete: IncompleteReason?, chronologyUnknown = false, identityUnbound = applicable.contains { ($0.kind == .observation || $0.kind == .proof) && authoritative($0.authority) && $0.scope.target == nil }, unverifiedManifest = false, work = 0
        func spend() -> Bool {
            guard incomplete == nil else { return false }
            guard work < 10_000 else { incomplete = .workLimit; return false }
            work += 1; return true
        }
        func add(_ kind: Kind, project: String, decision: String, evidence: [String], next: String, proofState: Issue.ProofState? = nil) {
            guard incomplete == nil else { return }
            guard output.count < 200 else { incomplete = .outputLimit; return }
            let ids = evidence.sorted()
            guard ids.allSatisfy({ fingerprints[$0] != nil && times[$0] != nil }) else { incomplete = .workLimit; return }
            let fingerprint = hash(["issue-v1", kind.rawValue, project, decision] + ids.flatMap { [$0, fingerprints[$0]!] })
            let latestTarget = ids.compactMap { times[$0] }.max()!
            var matching: [String] = []
            for resolution in resolutions {
                guard spend() else { return }
                if resolution.authority == .owner && resolution.learnedAt > latestTarget && resolution.learnedAt <= knownAt && resolution.period.from <= validAt &&
                    (resolution.period.until.map { validAt < $0 } ?? true) && resolution.project == project && resolution.decision == decision &&
                    resolution.kind == kind && resolution.targetEvidenceIDs.sorted() == ids && resolution.targetFingerprint == fingerprint {
                    matching.append(resolution.evidenceID)
                }
            }
            let sourceAliases = Dictionary(uniqueKeysWithValues: ids.map { ($0, aliases[$0] ?? [$0]) })
            let contentDigests = Dictionary(uniqueKeysWithValues: ids.map { ($0, fingerprints[$0]!) })
            output.append(Issue(kind: kind, project: project, decision: decision, evidenceIDs: ids, evidenceAliases: sourceAliases, evidenceContentDigests: contentDigests, fingerprint: fingerprint, nextCheck: next, proofState: proofState, resolutionEvidenceIDs: matching.sorted()))
        }
        for event in supersessions where event.authority == .owner && applies(event.period, event.learnedAt) {
            guard spend() else { break }
            guard let plan = knownPlans[event.planEvidenceID], plan.scope == event.scope,
                  plan.period.from <= event.period.from else { continue }
            guard plan.learnedAt < event.learnedAt else { chronologyUnknown = true; continue }
            add(.supersededPlan, project: event.scope.project, decision: event.scope.decision, evidence: [plan.evidenceID, event.evidenceID], next: event.nextCheck)
        }
        for rule in comparisons where rule.authority == .owner && applies(rule.period, rule.learnedAt) {
            guard spend() else { break }
            guard let left = byID[rule.leftEvidenceID], let right = byID[rule.rightEvidenceID] else { identityUnbound = true; continue }
            guard
                  left.kind == .observation, right.kind == .observation, authoritative(left.authority), authoritative(right.authority),
                  left.scope.project == rule.project, right.scope.project == rule.project,
                  left.scope.decision == rule.decision, right.scope.decision == rule.decision,
                  left.scope.key == right.scope.key, left.scope.component == right.scope.component else { identityUnbound = true; continue }
            guard left.scope.target == .artifactSHA256(rule.leftArtifactSHA256), right.scope.target == .artifactSHA256(rule.rightArtifactSHA256) else { identityUnbound = true; continue }
            // Values are verified digests of complete canonical manifests, not
            // migration suffixes or unqualified short identifiers.
            guard digestValid(left.value), digestValid(right.value) else { unverifiedManifest = true; continue }
            guard left.value != right.value else { continue }
            add(.prerequisiteMismatch, project: rule.project, decision: rule.decision, evidence: [rule.evidenceID, left.evidenceID, right.evidenceID], next: rule.nextCheck)
        }
        for requirement in proofRequirements where requirement.authority == .owner && applies(requirement.period, requirement.learnedAt) {
            guard spend() else { break }
            guard requirement.scope.target != nil else {
                identityUnbound = true
                add(.missingProof, project: requirement.scope.project, decision: requirement.scope.decision, evidence: [requirement.evidenceID], next: requirement.nextCheck, proofState: .missing)
                continue
            }
            var proofs: [CanonicalClaim] = []
            for item in canonicalClaims {
                guard spend() else { break }
                if item.claim.kind == .proof && item.claim.scope == requirement.scope { proofs.append(item) }
            }
            guard incomplete == nil else { break }
            let failures = proofs.filter { $0.claim.proofOutcome == .fail }
            for failed in failures {
                add(.failedProof, project: requirement.scope.project, decision: requirement.scope.decision, evidence: [requirement.evidenceID, failed.identity], next: requirement.nextCheck, proofState: .failed)
            }
            if !proofs.contains(where: { $0.claim.proofOutcome == .pass }) && failures.isEmpty {
                let unknown = proofs.filter { $0.claim.proofOutcome == .unknown }
                // Each unknown remains evidence, not a passing assertion.
                if unknown.isEmpty { add(.missingProof, project: requirement.scope.project, decision: requirement.scope.decision, evidence: [requirement.evidenceID], next: requirement.nextCheck, proofState: .missing) }
                else { for item in unknown { add(.missingProof, project: requirement.scope.project, decision: requirement.scope.decision, evidence: [requirement.evidenceID, item.identity], next: requirement.nextCheck, proofState: .unknown) } }
            }
        }
        let observations = canonicalClaims.filter { $0.claim.kind == .observation || ($0.claim.kind == .proof && $0.claim.proofOutcome != .unknown) }
        if observations.count > 1 {
            for i in 0..<(observations.count - 1) {
                for j in (i + 1)..<observations.count {
                    guard spend() else { break }
                    let a = observations[i], b = observations[j]
                    guard a.claim.scope == b.claim.scope, a.claim.kind == b.claim.kind else { continue }
                    let differs = a.claim.kind == .proof ? a.claim.proofOutcome != b.claim.proofOutcome : a.claim.value != b.claim.value
                    guard differs else { continue }
                    add(.unresolvedContradiction, project: a.claim.scope.project, decision: a.claim.scope.decision, evidence: [a.identity, b.identity], next: "Reconcile the incompatible evidence with an authorized source.")
                }
                if incomplete != nil { break }
            }
        }
        let sorted = output.sorted {
            if $0.project != $1.project { return $0.project < $1.project }
            if $0.decision != $1.decision { return $0.decision < $1.decision }
            if $0.kind.rawValue != $1.kind.rawValue { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.evidenceIDs.lexicographicallyPrecedes($1.evidenceIDs)
        }
        return Evaluation(issues: sorted, incomplete: incomplete ?? (identityUnbound ? .identityUnbound : (unverifiedManifest ? .unverifiedManifest : (authorityUnknown ? .authorityUnknown : (chronologyUnknown ? .chronologyUnknown : (temporalCoverageUnknown ? .temporalCoverage : nil))))))
    }
    private struct CanonicalClaim {
        let identity: String
        let claim: Claim
        var aliases: [String]
        var firstKnown: Date
    }
    private static func hash(_ parts: [String]) -> String {
        var digest = SHA256()
        for part in parts {
            let bytes = Data(part.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { digest.update(data: Data($0)) }
            digest.update(data: bytes)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private static func nonempty(_ s: String) -> Bool { !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.utf8.count <= 4096 }
    private static func digestValid(_ s: String) -> Bool { s.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }
    private static func valid(_ s: Scope) -> Bool {
        guard [s.project,s.decision,s.key,s.component,s.environment].allSatisfy(nonempty), s.artifact.map(nonempty) ?? true else { return false }
        switch s.target {
        case .artifactSHA256(let digest): return digestValid(digest)
        case .revision(let consumer, let id, let revision): return nonempty(consumer) && UUID(uuidString: id) != nil && revision > 0
        case .authorizedSingleton(let namespace, let identifier): return nonempty(namespace) && nonempty(identifier)
        case nil: return true // Unknown target is carried, never a proof pass.
        }
    }
    private static func valid(_ p: Period, _ learned: Date) -> Bool { validDay(p.from) && (p.until.map(validDay) ?? true) && (p.until.map { $0 > p.from } ?? true) && learned.timeIntervalSince1970.isFinite }
    private static func validDay(_ value: String) -> Bool {
        guard value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { return false }
        let p = value.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...9999).contains(p[0]), (1...12).contains(p[1]) else { return false }
        let leap = p[0] % 4 == 0 && (p[0] % 100 != 0 || p[0] % 400 == 0)
        return (1...[31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][p[1]-1]).contains(p[2])
    }
}
