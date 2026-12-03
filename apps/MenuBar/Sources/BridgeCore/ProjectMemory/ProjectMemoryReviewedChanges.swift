import Darwin
import Foundation

/// A profile-pinned, manually reviewed input to the change evaluator. This
/// runs no extractor, owns no decision state, and writes no files or register
/// records. Source hashes check equality with reviewed bytes, not authorship.
public enum ProjectMemoryReviewedChanges {
    public typealias Evaluator = ProjectMemoryChangeEvaluator
    public static let schema = "project-memory-reviewed-changes/1"

    /// The profile, not the bundle or a filename, assigns a role to this
    /// exact event in the exact separately pinned bundle. The operator must
    /// verify that role and its extraction before approving.
    public struct Approval: Codable, Equatable, Sendable {
        public let evidenceID: String
        public let path: String
        public let sha256: String
        public let role: Evaluator.Authority
        public let label: String
    }

    public struct Reference: Codable, Equatable, Sendable, Identifiable {
        public let projectID: String
        public let decisionKey: String
        public let path: String
        public let sha256: String
        public let sources: [Approval]
        public var id: String { decisionKey }
    }

    public struct Bundle: Codable, Sendable {
        public let schema: String
        public let projectID: String
        public let decisionKey: String
        public let claims: [Evaluator.Claim]?
        public let supersessions: [Evaluator.Supersession]?
        public let comparisons: [Evaluator.Comparison]?
        public let proofRequirements: [Evaluator.ProofRequirement]?
        public let resolutions: [Evaluator.Resolution]?
    }

    public struct Citation: Equatable, Sendable, Identifiable {
        public let source: Approval
        public let learnedAt: Date
        public let effective: Evaluator.Period
        public let environment: String?
        public var ledgerAction: ProjectMemoryStore.IssueResolution.Action? = nil
        public var id: String { ledgerAction == nil ? source.evidenceID : "ledger:" + source.evidenceID }
    }

    public struct Issue: Sendable, Identifiable {
        public let id: String
        public let kind: Evaluator.Kind
        public let input: [Citation]
        public let nextCheck: String
        public let resolutions: [Citation]
        public var resolutionHistory: [Citation] = []
        public var isResolved: Bool { !resolutions.isEmpty }
    }

    public enum State: Equatable, Sendable {
        case bundleUnavailable, sourceUnavailable, invalid, noInputsAtCutoff, evaluated
    }

    public struct Report: Sendable {
        public let state: State
        public let issues: [Issue]
        public let incomplete: Evaluator.IncompleteReason?
        public var resolutionLedger: LedgerState = .notConfigured
    }

    public enum LedgerState: Equatable, Sendable {
        case notConfigured, legacy, checked, unavailable, incompleteEvidence
    }

    static func valid(_ references: [Reference], in profile: ProjectProfile) -> Bool {
        guard references.count <= 8, Set(references.map(\.id)).count == references.count else { return false }
        for ref in references {
            guard ref.projectID == profile.memoryProjectID, safeID(ref.projectID), safeID(ref.decisionKey),
                  (profile.memoryDecisions ?? []).filter({ $0.decisionKey == ref.decisionKey }).count == 1,
                  safePath(ref.path), digest(ref.sha256), !ref.sources.isEmpty, ref.sources.count <= 64,
                  Set(ref.sources.map(\.evidenceID)).count == ref.sources.count,
                  ref.sources.allSatisfy({ safeID($0.evidenceID) && $0.path != ref.path && safePath($0.path) && digest($0.sha256) &&
                      !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                      $0.label.utf8.count <= 128 && !$0.label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                  }) else { return false }
        }
        return references.reduce(0) { $0 + $1.sources.count } <= 96
    }

    public static func inspect(profile: ProjectProfile, decisionKey: String, validAt: String, knownAt: Date) -> Report {
        func empty(_ reason: State) -> Report { .init(state: reason, issues: [], incomplete: nil) }
        let refs = profile.reviewedDecisionChanges ?? []
        guard valid(refs, in: profile), let ref = refs.first(where: { $0.decisionKey == decisionKey }),
              let _ = try? Evaluator.evaluate(claims: [], validAt: validAt, knownAt: knownAt) else { return empty(.invalid) }
        guard let bytes = pinnedBytes(path: ref.path, expected: ref.sha256) else { return empty(.bundleUnavailable) }
        guard let bundle = try? BridgeJSON.decoder.decode(Bundle.self, from: bytes), bundle.schema == schema,
              bundle.projectID == ref.projectID, bundle.decisionKey == ref.decisionKey else { return empty(.invalid) }
        let events = inputs(bundle)
        guard events.count == ref.sources.count, Set(events.map(\.id)).count == events.count else { return empty(.invalid) }
        let history: ProjectMemorySnapshotReader.ResolutionHistory?
        if let path = profile.memoryRegisterPath {
            history = safePath(path) ? ProjectMemorySnapshotReader.readResolutionHistory(
                url: URL(fileURLWithPath: path), project: ref.projectID, decisionKey: decisionKey,
                validAt: validAt, knownAt: knownAt) : .unavailable(.unsafePath)
        } else {
            history = nil
        }
        var ledgerState: LedgerState
        let allowBundleResolutions: Bool
        switch history {
        case nil: ledgerState = .notConfigured; allowBundleResolutions = true
        case .legacy: ledgerState = .legacy; allowBundleResolutions = true
        case .available: ledgerState = .checked; allowBundleResolutions = false
        case .unavailable: ledgerState = .unavailable; allowBundleResolutions = false
        }
        let obsoleteResolutionIDs = allowBundleResolutions ? [] : Set((bundle.resolutions ?? []).map(\.evidenceID))
        let approvalByID = Dictionary(uniqueKeysWithValues: ref.sources.map { ($0.evidenceID, $0) })
        var citations: [String: Citation] = [:]
        var verified = Set<FilePin>()
        for event in events where event.learnedAt <= knownAt {
            guard !Task.isCancelled,
                  event.project == ref.projectID, event.decision == ref.decisionKey,
                  event.identityIsCanonical,
                  let approval = approvalByID[event.id], approval.role == event.declaredRole,
                  approval.sha256 == event.digest else { return empty(.invalid) }
            // The ledger supersedes the bundle's resolution list. Older
            // owner files are not inputs to the current issue evaluation.
            if obsoleteResolutionIDs.contains(event.id) { continue }
            // One changed input can conceal an incompatible receipt. Do not
            // evaluate a subset as if all of its inputs were available.
            let pin = FilePin(path: approval.path, hash: approval.sha256)
            if verified.insert(pin).inserted {
                guard pinnedBytes(path: approval.path, expected: approval.sha256) != nil else { return empty(.sourceUnavailable) }
            }
            citations[event.id] = Citation(source: approval, learnedAt: event.learnedAt, effective: event.period, environment: event.environment)
        }
        guard !citations.isEmpty else { return empty(.noInputsAtCutoff) }
        func admitted(_ key: String) -> Bool { citations[key] != nil }
        guard let outcome = try? Evaluator.evaluate(
            claims: (bundle.claims ?? []).filter { admitted($0.evidenceID) },
            supersessions: (bundle.supersessions ?? []).filter { admitted($0.evidenceID) },
            comparisons: (bundle.comparisons ?? []).filter { admitted($0.evidenceID) },
            proofRequirements: (bundle.proofRequirements ?? []).filter { admitted($0.evidenceID) },
            resolutions: allowBundleResolutions ? (bundle.resolutions ?? []).filter { admitted($0.evidenceID) } : [],
            validAt: validAt, knownAt: knownAt) else { return empty(.invalid) }
        var verifiedOwners: [FilePin: Bool] = [:]
        let issues = outcome.issues.map { issue -> Issue in
            let references = Set(issue.evidenceAliases.values.flatMap { $0 }).sorted().compactMap { citations[$0] }
            if case let .available(records) = history {
                let matches = records.filter { $0.stored.event.issueFingerprint == issue.fingerprint }
                let rendered = ledgerCitations(matches, issue: issue, inputs: citations, validAt: validAt, verify: { evidence in
                    let pin = FilePin(path: evidence.locator, hash: evidence.digest)
                    if let current = verifiedOwners[pin] { return current }
                    let current = pinnedBytes(path: pin.path, expected: pin.hash) != nil
                    verifiedOwners[pin] = current
                    return current
                })
                if rendered == nil { ledgerState = .incompleteEvidence }
                return Issue(id: issue.fingerprint, kind: issue.kind, input: references,
                             nextCheck: TraceRedactor.redact(issue.nextCheck, maximumCharacters: 500),
                             resolutions: rendered?.active ?? [], resolutionHistory: rendered?.history ?? [])
            }
            return Issue(id: issue.fingerprint, kind: issue.kind, input: references,
                         nextCheck: TraceRedactor.redact(issue.nextCheck, maximumCharacters: 500),
                         resolutions: issue.resolutionEvidenceIDs.sorted().compactMap { citations[$0] })
        }
        return Report(state: .evaluated, issues: issues, incomplete: outcome.incomplete, resolutionLedger: ledgerState)
    }

    /// A closure matches current evaluator content, not merely the displayed
    /// decision or issue label. Verify the entire relevant resolve/reopen
    /// chain: dropping just an unreadable reopen could restore a closed state.
    private static func ledgerCitations(_ records: [ProjectMemoryStore.ResolutionRecord], issue: Evaluator.Issue,
                                        inputs: [String: Citation], validAt: String,
                                        verify: (ProjectMemoryStore.Evidence) -> Bool) -> (active: [Citation], history: [Citation])? {
        var cited: [Citation] = []
        for record in records {
            let stored = record.stored, event = stored.event
            guard event.project == issue.project, event.decisionKey == issue.decision,
                  event.kind == issue.kind.rawValue, event.targetIDs == issue.evidenceIDs,
                  record.targets.map({ $0.target.id }) == issue.evidenceIDs,
                  record.targets.allSatisfy({ storedTarget in
                      let target = storedTarget.target
                      let aliases = (issue.evidenceAliases[target.id] ?? []).compactMap { inputs[$0] }
                      guard !aliases.isEmpty, aliases.allSatisfy({ $0.source.sha256 == target.sourceDigest }),
                            let firstKnown = aliases.map(\.learnedAt).min() else { return false }
                      return target.contentDigest == issue.evidenceContentDigests[target.id] && firstKnown < stored.learnedAt
                  }),
                  verify(record.owner) else { return nil }
            let label = event.action == .resolve ? "Saved resolution record" : "Saved reopen record"
            let approval = Approval(evidenceID: event.id, path: record.owner.locator, sha256: record.owner.digest, role: .owner, label: label)
            cited.append(Citation(source: approval, learnedAt: stored.learnedAt,
                                  effective: .init(from: event.validFrom, until: event.validUntil), environment: nil,
                                  ledgerAction: event.action))
        }
        let active = ProjectMemoryStore.replayResolutions(records.map(\.stored).filter { $0.event.validUntil.map { validAt < $0 } ?? true })
        let activeIDs = Set(active.map(\.event.id))
        return (cited.filter { activeIDs.contains($0.source.evidenceID) }, cited)
    }

    /// Only for revealing a previously shown evidence file in Finder; never
    /// reinterprets this check as proof or authorizes reading unrelated files.
    public static func mayReveal(_ citation: Citation, reference: Reference, in profile: ProjectProfile,
                                 validAt: String? = nil, knownAt: Date? = nil) -> Bool {
        let refs = profile.reviewedDecisionChanges ?? []
        guard valid(refs, in: profile), refs.contains(reference) else { return false }
        if citation.ledgerAction != nil {
            guard let validAt, let knownAt else { return false }
            let report = inspect(profile: profile, decisionKey: reference.decisionKey, validAt: validAt, knownAt: knownAt)
            return report.issues.contains { $0.resolutionHistory.contains(citation) }
        }
        return reference.sources.contains(citation.source) &&
            pinnedBytes(path: reference.path, expected: reference.sha256) != nil &&
            pinnedBytes(path: citation.source.path, expected: citation.source.sha256) != nil
    }

    private struct Input {
        let id: String, digest: String, project: String, decision: String
        let declaredRole: Evaluator.Authority, learnedAt: Date, period: Evaluator.Period
        var environment: String? = nil
        var identityIsCanonical = true
    }
    private static func inputs(_ b: Bundle) -> [Input] {
        func canonical(_ s: Evaluator.Scope) -> Bool {
            if case let .revision(_, uuid, _) = s.target { return UUID(uuidString: uuid)?.uuidString.lowercased() == uuid }
            return true
        }
        var result: [Input] = []
        for e in b.claims ?? [] {
            result.append(.init(id: e.evidenceID, digest: e.sourceDigest, project: e.scope.project, decision: e.scope.decision,
                                declaredRole: e.authority, learnedAt: e.learnedAt, period: e.period,
                                environment: e.scope.environment, identityIsCanonical: canonical(e.scope)))
        }
        for e in b.supersessions ?? [] {
            result.append(.init(id: e.evidenceID, digest: e.sourceDigest, project: e.scope.project, decision: e.scope.decision,
                                declaredRole: e.authority, learnedAt: e.learnedAt, period: e.period,
                                environment: e.scope.environment, identityIsCanonical: canonical(e.scope)))
        }
        for e in b.comparisons ?? [] {
            result.append(.init(id: e.evidenceID, digest: e.sourceDigest, project: e.project, decision: e.decision,
                                declaredRole: e.authority, learnedAt: e.learnedAt, period: e.period))
        }
        for e in b.proofRequirements ?? [] {
            result.append(.init(id: e.evidenceID, digest: e.sourceDigest, project: e.scope.project, decision: e.scope.decision,
                                declaredRole: e.authority, learnedAt: e.learnedAt, period: e.period,
                                environment: e.scope.environment, identityIsCanonical: canonical(e.scope)))
        }
        for e in b.resolutions ?? [] {
            result.append(.init(id: e.evidenceID, digest: e.sourceDigest, project: e.project, decision: e.decision,
                                declaredRole: e.authority, learnedAt: e.learnedAt, period: e.period))
        }
        return result
    }

    private struct FilePin: Hashable {
        let path: String
        let hash: String
    }
    private static func safeID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 &&
        value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
    }
    private static func digest(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func safePath(_ path: String) -> Bool {
        let restricted = [".env", ".ssh", ".aws", ".gnupg", "id_rsa", "id_ed25519", "auth.json"]
        return path.hasPrefix("/") && path.utf8.count <= 4_096 && !path.contains("://") &&
            !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().contains {
                let part = $0.lowercased()
                return part.isEmpty || part == "." || part == ".." || restricted.contains(part) ||
                    part.hasPrefix(".env.") || part.contains("credential") || part.hasSuffix(".key") || part.hasSuffix(".pem")
            }
    }

    static func pinnedBytes(path: String, expected: String) -> Data? {
        guard digest(expected), let bytes = stableBytes(path: path), TraceCrypto.digest(bytes) == expected else { return nil }
        return bytes
    }

    /// Descriptor-bound local bytes without a claim of authenticity. Callers
    /// must check their own approved scope and any separately configured pin.
    package static func stableBytes(path: String, limit: Int = 1_048_576) -> Data? {
        let parts = path.split(separator: "/")
        guard safePath(path), let leaf = parts.last else { return nil }
        var dir = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { return nil }
        for part in parts.dropLast() {
            let next = openat(dir, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            close(dir)
            guard next >= 0 else { return nil }
            dir = next
        }
        defer { close(dir) }
        let fd = openat(dir, String(leaf), O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat(), named = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_uid == getuid(), before.st_size > 0, before.st_size <= limit else { return nil }
        var data = Data()
        do {
            while data.count < Int(before.st_size) {
                guard !Task.isCancelled, let chunk = try handle.read(upToCount: min(65_536, Int(before.st_size) - data.count)),
                      !chunk.isEmpty else { return nil }
                data.append(chunk)
            }
        } catch { return nil }
        guard fstat(fd, &after) == 0, lstat(path, &named) == 0,
              named.st_dev == after.st_dev, named.st_ino == after.st_ino,
              after.st_size == before.st_size,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { return nil }
        return data
    }

    /// Dated evidence can be up to four MiB. Keep the tighter one-MiB default
    /// on all existing register and change-review reads.
    package static func datedSourceBytes(path: String, sha256: String) -> Data? {
        guard digest(sha256), let data = stableBytes(path: path, limit: 4 * 1024 * 1024),
              TraceCrypto.digest(data) == sha256 else { return nil }
        return data
    }
}
