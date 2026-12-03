import Foundation

/// Evaluates only a separately approved, immutable set of exact decision
/// receipts. CLI outputs, feed GETs and historical browser reports
/// cannot enter this evaluator as acceptance. Local pins check bytes; the
/// profile operator is responsible for reviewing actual issuer authority.
public enum ProjectMemoryAcceptance {
    public typealias Decision = ProjectMemoryDecision
    public struct Pin: Codable, Equatable, Sendable {
        public let path: String
        public let sha256: String
        fileprivate var valid: Bool { ProjectMemoryReviewedChanges.safePath(path) && hex(sha256) }
        fileprivate var bytes: Data? { ProjectMemoryReviewedChanges.pinnedBytes(path: path, expected: sha256) }
    }
    public struct ReceiptApproval: Codable, Equatable, Sendable {
        public let readback: Pin
        /// Independent retained evidence of issuer, role and exact scope
        /// reviewed by the operator, not the readback's self-asserted role.
        public let authorityRecord: Pin
        public let role: Decision.Authority
        public let knownAt: String
    }
    public struct ManifestPair: Codable, Equatable, Sendable {
        public let branch: Pin
        public let production: Pin
        public let deployedArtifactSHA256: String
    }
    public struct Binding: Codable, Equatable, Sendable {
        public let projectID: String
        public let decisionKey: String
        public let contract: Pin
        public let knownAt: String
        public let receipts: [ReceiptApproval]
        public var manifests: ManifestPair? = nil
    }
    public struct ContractFile: Codable {
        public let schema: String
        public let projectID: String
        public let decisionKey: String
        public let contract: Decision.Contract
    }
    public struct ReceiptFile: Codable {
        public let schema: String
        public let projectID: String
        public let decisionKey: String
        public let contractSHA256: String
        public let authorityRecordSHA256: String
        public let observedAt: String
        public let receipt: Decision.Receipt
    }
    struct ManifestFile: Codable {
        let schema: String
        let artifactSHA256: String
        let environment: String
        let complete: Bool
        let entries: [String: String]
    }
    public enum State: String, Sendable {
        case notConfigured, notKnownYet, invalid, outsideEffectiveDay, unverifiedInput, targetUnavailable, evaluated
    }
    public struct Citation: Equatable, Identifiable, Sendable {
        public let pin: Pin
        public let observedAt: Date
        public let criterion: String
        public let outcome: Decision.Outcome
        public var id: String { pin.path }
    }
    public struct Report: Sendable {
        public let decisionKey: String
        public let state: State
        public let status: Decision.Status
        public var missingCount = 0
        public var failedCount = 0
        public var conflictingCount = 0
        public var prerequisiteMismatch = false
        public var evidence: [Citation] = []
        public var artifact: String? = nil
        public var environment: String? = nil
        public var effectiveDay: String? = nil
    }

    static func valid(_ bindings: [Binding], in profile: ProjectProfile) -> Bool {
        guard bindings.count <= 8, Set(bindings.map(\.decisionKey)).count == bindings.count,
              bindings.reduce(0, { $0 + $1.receipts.count }) <= 64 else { return false }
        return bindings.allSatisfy { binding in
            let rows = profile.memoryDecisions?.filter { $0.decisionKey == binding.decisionKey } ?? []
            guard binding.projectID == profile.memoryProjectID, token(binding.projectID), token(binding.decisionKey),
                  rows.count == 1, let row = rows.first, let decision = kind(row.kind),
                  binding.contract.valid, let known = instant(binding.knownAt),
                  Set(binding.receipts.map { $0.readback.path }).count == binding.receipts.count,
                  binding.receipts.allSatisfy({ item in
                      item.readback.valid && item.authorityRecord.valid &&
                      item.readback.path != item.authorityRecord.path && item.readback.sha256 != item.authorityRecord.sha256 &&
                      item.readback.path != binding.contract.path && item.authorityRecord.path != binding.contract.path &&
                      item.role == requiredRole(decision) && instant(item.knownAt).map { $0 >= known } == true
                  }) else { return false }
            if let pair = binding.manifests {
                return decision == .searchPromotion && pair.branch.valid && pair.production.valid &&
                    pair.branch.path != pair.production.path && hex(pair.deployedArtifactSHA256)
            }
            return true
        }
    }

    public static func inspect(profile: ProjectProfile, decisionKey: String, asOf: Date = Date()) -> Report {
        func empty(_ state: State) -> Report { .init(decisionKey: decisionKey, state: state, status: .unconfirmed) }
        let bindings = profile.decisionAcceptance ?? []
        guard let ref = bindings.first(where: { $0.decisionKey == decisionKey }) else { return empty(.notConfigured) }
        guard valid(bindings, in: profile), asOf.timeIntervalSince1970.isFinite,
              let zone = profile.timeZone.flatMap(TimeZone.init(identifier:)),
              let known = instant(ref.knownAt),
              let decision = profile.memoryDecisions?.first(where: { $0.decisionKey == decisionKey }),
              let kind = kind(decision.kind) else { return empty(.invalid) }
        guard known <= asOf else { return empty(.notKnownYet) }
        guard let data = ref.contract.bytes else { return empty(.unverifiedInput) }
        guard let file = try? JSONDecoder().decode(ContractFile.self, from: data),
              file.schema == "project-decision-contract/1", file.projectID == ref.projectID,
              file.decisionKey == decisionKey else { return empty(.invalid) }
        let original = file.contract
        let today = day(asOf, zone: zone)
        guard original.kind == kind, original.owner == decision.owner, !original.owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              original.deadline == decision.deadline, original.environment == environment(kind),
              hex(original.artifact), original.importTargets == nil,
              !original.reopenWhen.isEmpty, original.reopenWhen.count <= 12,
              original.reopenWhen.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 300 }),
              original.requirements.count <= 24, Set(original.requirements).count == original.requirements.count,
              original.requirements.allSatisfy(token) else { return empty(.invalid) }
        guard original.effectivePeriod == today else { return empty(.outsideEffectiveDay) }
        var contract = original
        var branchSchema: String?, productionSchema: String?
        var feedAt: Date?
        if kind == .partnerImport {
            guard let config = profile.partnerImportEvidence, approvedFeed(config, profile: profile, decisionKey: decisionKey) else {
                return empty(.targetUnavailable)
            }
            let feed = PartnerImportEvidence.review(
                feed: .init(path: config.feed.path, expectedDigest: config.feed.sourceDigest),
                expectedFeedStatus: config.expectedFeedStatus, consumer: config.consumer, environment: config.environment,
                ackSources: nil, asOf: asOf
            )
            guard feed.state == .noExpectedACKSource, let observed = feed.feedObservedAt, !feed.sourceReportedTargetRevisions.isEmpty else {
                return empty(.targetUnavailable)
            }
            let revisions = revisionKeys(feed.sourceReportedTargetRevisions)
            guard original.artifact == feedArtifact(consumer: config.consumer, digest: config.feed.sourceDigest, revisions: revisions),
                  original.manifestID == nil, Set(original.requirements) == Set(revisions) else { return empty(.targetUnavailable) }
            feedAt = observed
            contract = .init(kind: kind, owner: original.owner, deadline: original.deadline, artifact: original.artifact,
                             environment: original.environment, requirements: revisions, effectivePeriod: today, reopenWhen: original.reopenWhen,
                             importTargets: .init(revisions: revisions, sourceDigest: config.feed.sourceDigest, sourceVerified: true))
        } else {
            guard Set(required(kind)).isSubset(of: Set(original.requirements)) else { return empty(.invalid) }
            if kind == .searchPromotion {
                guard let pair = ref.manifests, original.manifestID == pair.branch.sha256,
                      let branch = manifest(pair.branch, artifact: original.artifact, environment: "branch"),
                      let production = manifest(pair.production, artifact: pair.deployedArtifactSHA256, environment: "production") else {
                    return empty(.targetUnavailable)
                }
                branchSchema = branch
                productionSchema = production
            } else if original.manifestID != nil { return empty(.invalid) }
        }

        var receipts: [Decision.Receipt] = []
        var evidence: [Citation] = []
        for approval in ref.receipts {
            guard let learnedAt = instant(approval.knownAt) else { return empty(.invalid) }
            if learnedAt > asOf { continue }
            guard !Task.isCancelled, let data = approval.readback.bytes, approval.authorityRecord.bytes != nil else { return empty(.unverifiedInput) }
            guard let file = try? JSONDecoder().decode(ReceiptFile.self, from: data), file.schema == "project-decision-receipt/1",
                  file.projectID == ref.projectID, file.decisionKey == decisionKey, file.contractSHA256 == ref.contract.sha256,
                  file.authorityRecordSHA256 == approval.authorityRecord.sha256,
                  let observed = instant(file.observedAt), observed <= learnedAt,
                  day(observed, zone: zone) == today,
                  feedAt.map({ observed >= $0 }) ?? true else { return empty(.invalid) }
            let receipt = file.receipt
            guard receipt.identity.artifact == contract.artifact, receipt.identity.environment == contract.environment,
                  contract.requirements.contains(receipt.identity.criterion),
                  receipt.manifestID == contract.manifestID, receipt.authority == approval.role,
                  receipt.kind == (kind == .partnerImport ? .importerAcknowledgement : .acceptance),
                  receipt.provenance.effectivePeriod == today, receipt.provenance.observedAt == today else { return empty(.invalid) }
            receipts.append(.init(identity: receipt.identity, outcome: receipt.outcome, kind: receipt.kind, authority: receipt.authority,
                provenance: .init(locator: approval.readback.path, observedAt: today, effectivePeriod: today), manifestID: receipt.manifestID))
            evidence.append(.init(pin: approval.readback, observedAt: observed, criterion: receipt.identity.criterion, outcome: receipt.outcome))
        }
        let result = Decision.evaluate(contract, receipts: receipts, branchSchema: branchSchema, productionSchema: productionSchema)
        return Report(decisionKey: decisionKey, state: .evaluated, status: result.status, missingCount: result.missing.count,
                      failedCount: result.failed.count, conflictingCount: result.conflicting.count,
                      prerequisiteMismatch: result.prerequisiteMismatch,
                      evidence: evidence.sorted { ($0.observedAt, $0.id) > ($1.observedAt, $1.id) },
                      artifact: contract.artifact, environment: contract.environment, effectiveDay: today)
    }

    public static func mayReveal(_ citation: Citation, in profile: ProjectProfile, decisionKey: String, asOf: Date = Date()) -> Bool {
        // Re-evaluate the whole current approval, not just one file.
        inspect(profile: profile, decisionKey: decisionKey, asOf: asOf).evidence.contains(citation)
    }

    static func revisionKeys(_ entries: [PartnerImportEvidence.Revision]) -> [String] {
        entries.map { "\($0.syncID):\($0.revision):\($0.fingerprint)" }.sorted()
    }
    static func feedArtifact(consumer: String, digest: String, revisions: [String]) -> String {
        TraceCrypto.digest((["partner-target/1", consumer, "production", digest] + revisions.sorted()).joined(separator: "\0"))
    }
    private static func approvedFeed(_ config: ProjectProfile.PartnerImportConfiguration, profile: ProjectProfile, decisionKey: String) -> Bool {
        config.environment == "production" && token(config.consumer) &&
        config.feed.freshnessBinding?.projectID == profile.memoryProjectID &&
        config.feed.freshnessBinding?.decisionKey == decisionKey &&
        ProjectMemoryReviewedChanges.safePath(config.feed.path) && hex(config.feed.sourceDigest)
    }
    private static func manifest(_ pin: Pin, artifact: String, environment: String) -> String? {
        guard let data = pin.bytes, let file = try? JSONDecoder().decode(ManifestFile.self, from: data),
              file.schema == "project-migration-manifest/1", file.artifactSHA256 == artifact, file.environment == environment,
              file.complete, (1...2_000).contains(file.entries.count),
              file.entries.allSatisfy({ token($0.key) && hex($0.value) }) else { return nil }
        let stable = file.entries.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        return TraceCrypto.digest(stable)
    }
    private static func kind(_ value: String) -> Decision.Kind? {
        switch value {
        case "searchDemo": return .searchDemo
        case "searchPromotion": return .searchPromotion
        case "partnerImport": return .partnerImport
        case "practiceIndependent": return .practiceIndependentDecision
        default: return nil
        }
    }
    private static func environment(_ kind: Decision.Kind) -> String {
        switch kind {
        case .searchDemo: return "local"
        case .searchPromotion, .partnerImport: return "production"
        case .practiceIndependentDecision, .practiceSweep: return "practice"
        }
    }
    private static func requiredRole(_ kind: Decision.Kind) -> Decision.Authority {
        switch kind {
        case .searchDemo: return .builder
        case .searchPromotion: return .releaseOwner
        case .partnerImport: return .partnerImporter
        case .practiceIndependentDecision, .practiceSweep: return .independentVerifier
        }
    }
    private static func required(_ kind: Decision.Kind) -> [String] {
        switch kind {
        case .searchDemo: return Decision.searchDemoCriteria
        case .searchPromotion: return Decision.promotionCriteria
        case .practiceIndependentDecision, .practiceSweep: return Decision.practiceDecisionCriteria
        case .partnerImport: return []
        }
    }
    private static func day(_ date: Date, zone: TimeZone) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        format.timeZone = zone
        return format.string(from: date)
    }
    private static func instant(_ text: String) -> Date? {
        guard text.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])\z"#, options: .regularExpression) != nil,
              ISO8601.fastDate(String(text.prefix(19)) + "Z") != nil else { return nil }
        return ISO8601.date(text)
    }
    private static func token(_ value: String) -> Bool {
        (1...180).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 58, 95].contains($0)
        }
    }
    private static func hex(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
