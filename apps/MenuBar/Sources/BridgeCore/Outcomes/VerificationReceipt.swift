import CryptoKit
import Foundation

/// Field rules shared by targets, receipts and the importer. A value that is
/// empty, padded, a placeholder ("latest", "unknown") or not the documented
/// shape is rejected, never repaired, because a repaired binding is a guess.
public enum VerificationFormat {
    public static func sha256(_ data: Data) -> String {
        "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(_ text: String) -> String { sha256(Data(text.utf8)) }

    /// The standard's exact words, frozen into a target so a reworded standard can't inherit its results.
    public static func criterionDigest(_ criterion: String) -> String { sha256(criterion) }

    static let placeholders: Set<String> = ["unknown", "none", "null", "nil", "n/a", "na", "latest", "current", "head", "any", "all", "*", "default", "tbd", "todo"]

    /// Dates outside 1970 to 2100, or not finite, never reach hashing or comparison:
    /// a decoded timestamp is untrusted input and converting it blindly can trap.
    public static func isPlausible(_ date: Date) -> Bool {
        let t = date.timeIntervalSince1970
        return t.isFinite && t >= 0 && t <= 4_102_444_800
    }

    /// Whole milliseconds as text, or nil for an implausible date.
    static func milliseconds(_ date: Date) -> String? {
        guard isPlausible(date) else { return nil }
        return String(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
    }

    /// The date at whole-millisecond precision, which is what the ledger's timestamps keep.
    /// An implausible date is returned unchanged for the caller's plausibility check to reject.
    public static func wholeMilliseconds(_ date: Date) -> Date {
        guard isPlausible(date) else { return date }
        return Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded() / 1_000)
    }

    static func isDigest(_ value: String) -> Bool {
        value.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    static func isLabel(_ value: String, maximum: Int) -> Bool {
        guard !value.isEmpty, value.count <= maximum, value == value.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func isIdentifier(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9._:/#@+()-]{3,200}$", options: .regularExpression) != nil && !placeholders.contains(value.lowercased())
    }

    /// `kind:value`, such as `tree:sha256:<hex>` or `commit:a1b2c3d`.
    static func isArtifact(_ value: String) -> Bool {
        guard value.range(of: "^[a-z][a-z0-9-]{1,23}:[A-Za-z0-9._+:@/-]{7,160}$", options: .regularExpression) != nil else { return false }
        let last = value.split(separator: ":").last.map { String($0).lowercased() } ?? ""
        return !placeholders.contains(last)
    }

    static func isEnvironment(_ value: String) -> Bool {
        isLabel(value, maximum: 80) && !placeholders.contains(value.lowercased())
    }

    /// A short, readable form of an artifact for sentences: `tree 3f9a1c2b4d5e`.
    public static func shortArtifact(_ artifact: String) -> String {
        guard let colon = artifact.firstIndex(of: ":") else { return artifact }
        let kind = String(artifact[..<colon])
        let value = String(artifact[artifact.index(after: colon)...])
        let tail = value.split(separator: ":").last.map(String.init) ?? value
        return kind + " " + String(tail.prefix(12))
    }

    /// The native review driver's tree identity as an artifact, so a review run
    /// and a check can name the same build. The driver's own checks carry no
    /// assertion count or test identity and can't stand in for a receipt.
    public static func artifact(nativeReviewHead head: String, contentDigest: String) -> String {
        "native-tree:" + head + ":" + contentDigest
    }
}

/// The named check a claim expects: a display name and a stable test identity.
/// Both must match: two checks that share a name but not an identity are different checks.
public struct VerificationCheck: Codable, Hashable, Sendable {
    public var name: String
    public var identity: String

    public init(name: String, identity: String) { self.name = name; self.identity = identity }

    public var isWellFormed: Bool { VerificationFormat.isLabel(name, maximum: 120) && VerificationFormat.isIdentifier(identity) }
}

/// Everything a check result has to agree on before it can speak for a claim.
public struct VerificationSubject: Codable, Hashable, Sendable {
    public var criterionVersion: Int
    public var criterionDigest: String
    public var artifact: String
    public var environment: String
    public var check: VerificationCheck

    public init(criterionVersion: Int, criterionDigest: String, artifact: String, environment: String, check: VerificationCheck) {
        self.criterionVersion = criterionVersion; self.criterionDigest = criterionDigest
        self.artifact = artifact; self.environment = environment; self.check = check
    }

    public var isWellFormed: Bool {
        criterionVersion >= 1 && VerificationFormat.isDigest(criterionDigest) && VerificationFormat.isArtifact(artifact)
            && VerificationFormat.isEnvironment(environment) && check.isWellFormed
    }

    var canonical: String {
        [String(criterionVersion), criterionDigest, artifact, environment, check.name, check.identity].joined(separator: "\u{1F}")
    }
}

/// What a claim is to be proven against, frozen when it is set: the exact
/// standard, the build, where it runs and which named check. A later result
/// proves this and only this.
///
/// The ID is a durable scope ID: a hash of the claim and the subject. Selecting
/// the same subject again is the same scope, so earlier results for it stand
/// again (returning to a build can't wash out a failure recorded on it), and a
/// different subject is a different scope whose results never carry over. Each
/// selection is its own dated entry; the latest one is the target in force.
public struct VerificationTarget: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var claimID: String
    public var subject: VerificationSubject
    public var note: String?
    /// When this selection was made.
    public var createdAt: Date

    public init(claimID: String, subject: VerificationSubject, note: String?, createdAt: Date) {
        self.claimID = claimID; self.subject = subject; self.note = note; self.createdAt = createdAt
        self.id = ""
        self.id = Self.scopeID(claimID: claimID, subject: subject)
    }

    public static func scopeID(claimID: String, subject: VerificationSubject) -> String {
        "vt-" + String(VerificationFormat.sha256(claimID + "\u{1F}" + subject.canonical).dropFirst(7).prefix(24))
    }

    public static func isScopeID(_ value: String) -> Bool {
        value.range(of: "^vt-[0-9a-f]{24}$", options: .regularExpression) != nil
    }

    /// What a person needs to hand a check runner so its result names this exact target:
    /// the fixed fields of a `verification-result/1` document. The runner adds the result,
    /// the assertion count and its own finish time.
    public var runnerDetails: String {
        let fixed: [String: Any] = [
            "schema": "verification-result/1", "target_id": id,
            "check": ["name": subject.check.name, "identity": subject.check.identity],
            "artifact": subject.artifact, "environment": subject.environment,
            "criterion": ["version": subject.criterionVersion, "digest": subject.criterionDigest],
        ]
        let json = (try? JSONSerialization.data(withJSONObject: fixed, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
        Verification target \(id)
        Standard v\(subject.criterionVersion), digest \(subject.criterionDigest)
        Build \(subject.artifact) · environment \(subject.environment)
        Check \(subject.check.name) [\(subject.check.identity)]

        Have the check write a verification-result/1 file with these fields, plus "result" ("passed" or "failed"), "assertions_executed" (how many assertions actually ran) and "ran_at" (UTC, ISO 8601):
        \(json)
        """
    }

    public var isWellFormed: Bool {
        id == Self.scopeID(claimID: claimID, subject: subject) && subject.isWellFormed && !claimID.isEmpty
            && (note.map { $0.count <= 300 } ?? true) && VerificationFormat.isPlausible(createdAt)
    }
}

/// One executed check's result, bound to the build, environment, test identity
/// and standard it reports having run. It is not a signature and not a model's
/// say-so: it is a structured file the operator chose, its digest and where it
/// came from. `exitCode` is kept for reading only and never decides anything.
public struct VerificationReceipt: Codable, Equatable, Identifiable, Sendable {
    public static let schema = "verification-receipt/1"

    public enum Result: String, Codable, Sendable { case passed, failed }

    public struct Provenance: Codable, Equatable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case localImport = "local_import" }
        public var kind: Kind
        /// The first-party action that recorded it.
        public var importer: String
        public var inputName: String
        /// Digest of the exact bytes imported: lets a reader see the file is unchanged, and proves nothing about who wrote it.
        public var inputSHA256: String
        /// Where the file was when imported; a pointer, never its content.
        public var sourcePath: String?

        public init(kind: Kind = .localImport, importer: String, inputName: String, inputSHA256: String, sourcePath: String?) {
            self.kind = kind; self.importer = importer; self.inputName = inputName; self.inputSHA256 = inputSHA256; self.sourcePath = sourcePath
        }
    }

    public var schemaVersion: String
    public var id: String
    public var claimID: String
    /// The target the operator selected when importing it.
    public var targetID: String
    /// What the check reports having run against.
    public var subject: VerificationSubject
    public var result: Result
    /// Nil when the producer didn't say. Nil or zero never counts.
    public var assertionsExecuted: Int?
    public var exitCode: Int?
    /// When the check finished, as the producer's structured file states it.
    public var ranAt: Date
    /// When the ledger recorded it. Historical views order by this, never by the producer's clock.
    public var recordedAt: Date
    public var provenance: Provenance

    public init(claimID: String, targetID: String, subject: VerificationSubject, result: Result, assertionsExecuted: Int?, exitCode: Int?,
                ranAt: Date, recordedAt: Date, provenance: Provenance) {
        self.schemaVersion = Self.schema; self.claimID = claimID; self.targetID = targetID; self.subject = subject; self.result = result
        self.assertionsExecuted = assertionsExecuted; self.exitCode = exitCode; self.ranAt = ranAt; self.recordedAt = recordedAt; self.provenance = provenance
        self.id = ""
        self.id = expectedID
    }

    /// A content hash, so importing the same file against the same target twice
    /// is one receipt, and a line edited by hand no longer matches its ID.
    public var expectedID: String {
        let parts: [String] = [
            Self.schema, claimID, targetID, subject.canonical, result.rawValue,
            assertionsExecuted.map { String($0) } ?? "-", exitCode.map { String($0) } ?? "-",
            VerificationFormat.milliseconds(ranAt) ?? "invalid", provenance.inputSHA256,
        ]
        return "vr-" + String(VerificationFormat.sha256(parts.joined(separator: "\u{1F}")).dropFirst(7).prefix(24))
    }

    public var hasMatchingID: Bool { id == expectedID }

    /// A run can't finish meaningfully after the ledger recorded it; a little clock skew is allowed.
    public static let clockSkew: TimeInterval = 300

    public var hasPlausibleTimes: Bool {
        VerificationFormat.isPlausible(ranAt) && VerificationFormat.isPlausible(recordedAt)
            && ranAt.timeIntervalSince(recordedAt) <= Self.clockSkew
    }

    public var isWellFormed: Bool {
        schemaVersion == Self.schema && hasPlausibleTimes && hasMatchingID && !claimID.isEmpty && targetID.hasPrefix("vt-") && subject.isWellFormed
            && (assertionsExecuted.map { $0 >= 0 && $0 <= 100_000_000 } ?? true) && VerificationFormat.isDigest(provenance.inputSHA256)
            && VerificationFormat.isLabel(provenance.importer, maximum: 80) && VerificationFormat.isLabel(provenance.inputName, maximum: 200)
    }
}

public enum VerificationDisposition: Equatable, Sendable {
    case counts
    case otherBuild
    case otherEnvironment
    case otherCheck
    case olderStandard
    case otherTarget
    case ranBeforeTarget
    case noAssertions
    case invalidBinding
    case duplicate(of: String)
    case conflicting

    public var title: String {
        switch self {
        case .counts: return "Counts"
        case .otherBuild: return "Other build"
        case .otherEnvironment: return "Other environment"
        case .otherCheck: return "Other check"
        case .olderStandard: return "Older standard"
        case .otherTarget: return "Other target"
        case .ranBeforeTarget: return "Ran before the target"
        case .noAssertions: return "No assertions ran"
        case .invalidBinding: return "Binding incomplete"
        case .duplicate: return "Duplicate result"
        case .conflicting: return "Conflicting check results"
        }
    }

    public var isCounted: Bool { self == .counts }
}

public struct JudgedReceipt: Equatable, Identifiable, Sendable {
    public var receipt: VerificationReceipt
    public var disposition: VerificationDisposition
    /// Why, in a sentence, naming both sides of any mismatch.
    public var reason: String
    public var id: String { receipt.id }
}

/// What the ledger can say a claim's local check proves, derived and never stored.
public struct VerificationAssessment: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case noTarget
        case targetOutdated
        case needsMatchingCheck
        case passed
        case failed
        case conflicting
    }

    public var state: State
    /// The target in force: the latest one set, as of the moment judged.
    public var target: VerificationTarget?
    /// Every recorded receipt, oldest first, each with whether and why it counts.
    public var receipts: [JudgedReceipt]
    /// Your own earlier local-check entries. They name no build, environment or test.
    public var unboundEntries: [ClaimEvidence]
    /// A person's acceptance: context, never a check result.
    public var acceptance: [ClaimEvidence]
    public var headline: String
    public var detail: String
    /// The next check worth running, specific to this claim's target.
    public var nextCheck: String

    /// With a target set, only receipts matched to it decide the local check.
    public var governsLocalCheck: Bool { state != .noTarget }
    public var countedReceipts: [VerificationReceipt] { receipts.filter { $0.disposition.isCounted }.map(\.receipt) }

    public static let none = VerificationAssessment(state: .noTarget, target: nil, receipts: [], unboundEntries: [], acceptance: [],
                                                    headline: "No verification target set", detail: "", nextCheck: "")
}

public enum VerificationJudge {
    public static func assess(claim: OutcomeClaim, targets: [VerificationTarget], receipts: [VerificationReceipt], evidence: [ClaimEvidence]) -> VerificationAssessment {
        let ownTargets = targets.filter { $0.claimID == claim.id && $0.isWellFormed }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        let ownReceipts = receipts.filter { $0.claimID == claim.id }.sorted { ($0.recordedAt, $0.id) < ($1.recordedAt, $1.id) }
        let own = evidence.filter { $0.claimID == claim.id }
        let unbound = own.filter { $0.rung == .checkedLocally && $0.provenance.canRaiseARung }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        let acceptance = own.filter { $0.kind == .acceptance }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        let digest = VerificationFormat.criterionDigest(claim.criterion)

        guard let target = ownTargets.last else {
            let judged = ownReceipts.map {
                JudgedReceipt(receipt: $0, disposition: .invalidBinding, reason: "No verification target had been set when this was recorded.")
            }
            let detail = unbound.isEmpty
                ? "Nothing ties a check to a specific build, environment and test."
                : "Earlier local-check entries name no build, environment or test, so they show what was declared, not what a check proved."
            return VerificationAssessment(state: .noTarget, target: nil, receipts: judged, unboundEntries: unbound, acceptance: acceptance,
                                          headline: "No verification target set", detail: detail,
                                          nextCheck: "Set a target: the build, environment and named check that would prove this claim, then import that check's result.")
        }

        let t = target.subject
        let outdated = t.criterionVersion != claim.criterionVersion || t.criterionDigest != digest
        // Selections of one scope are dated entries; proof may not predate the scope's first selection.
        let scopeStart = ownTargets.filter { $0.id == target.id }.map(\.createdAt).min() ?? target.createdAt
        var judged: [JudgedReceipt] = []
        for receipt in ownReceipts {
            let (disposition, reason) = classify(receipt, target: target, scopeStart: scopeStart, claim: claim, digest: digest)
            judged.append(JudgedReceipt(receipt: receipt, disposition: disposition, reason: reason))
        }

        // Receipts that match the target in every respect still have to agree with each other.
        let matching = judged.indices.filter { judged[$0].disposition == .counts }
        let results = Set(matching.map { judged[$0].receipt.result })
        if results.count > 1 {
            for index in matching {
                judged[index].disposition = .conflicting
                judged[index].reason = "Another result for the same build, environment and check says the opposite."
            }
        } else if let first = matching.first {
            for index in matching.dropFirst() {
                judged[index].disposition = .duplicate(of: judged[first].receipt.id)
                judged[index].reason = "Same result as \(judged[first].receipt.id), which already counts."
            }
        }

        let counted = judged.filter { $0.disposition.isCounted }
        let conflicted = judged.filter { $0.disposition == .conflicting }
        let state: VerificationAssessment.State
        if outdated { state = .targetOutdated }
        else if !conflicted.isEmpty { state = .conflicting }
        else if let first = counted.first { state = first.receipt.result == .passed ? .passed : .failed }
        else { state = .needsMatchingCheck }

        let (headline, detail, next) = describe(state: state, target: target, claim: claim, judged: judged, counted: counted, conflicted: conflicted)
        return VerificationAssessment(state: state, target: target, receipts: judged, unboundEntries: unbound, acceptance: acceptance,
                                      headline: headline, detail: detail, nextCheck: next)
    }

    /// The evidence a counted receipt contributes to the claim's local-check step.
    public static func derivedEvidence(_ assessment: VerificationAssessment, claim: OutcomeClaim) -> [ClaimEvidence] {
        assessment.receipts.filter { $0.disposition.isCounted }.map { judged in
            let receipt = judged.receipt
            let n = receipt.assertionsExecuted ?? 0
            let verb = receipt.result == .passed ? "passed" : "failed"
            return ClaimEvidence(id: receipt.id, claimID: claim.id, rung: .checkedLocally, kind: .check, result: receipt.result == .passed ? .pass : .fail,
                                 provenance: .declared, at: receipt.recordedAt, criterionVersion: claim.criterionVersion, subject: receipt.subject.artifact,
                                 environment: receipt.subject.environment, summary: "\(receipt.subject.check.name) \(verb) (\(n) \(n == 1 ? "assertion" : "assertions"))",
                                 reference: "verification:" + receipt.id)
        }
    }

    private static func classify(_ receipt: VerificationReceipt, target: VerificationTarget, scopeStart: Date, claim: OutcomeClaim, digest: String) -> (VerificationDisposition, String) {
        let t = target.subject
        guard receipt.isWellFormed else {
            let reason = receipt.hasMatchingID
                ? "Its build, environment, check or standard binding is missing or malformed, so it can't be matched to a target."
                : "Its ID doesn't match its contents, so it can't be trusted as recorded."
            return (.invalidBinding, reason)
        }
        let r = receipt.subject
        if r.criterionVersion != claim.criterionVersion || r.criterionDigest != digest || r.criterionVersion != t.criterionVersion || r.criterionDigest != t.criterionDigest {
            if r.criterionVersion != claim.criterionVersion {
                return (.olderStandard, "Measured against standard v\(r.criterionVersion); the claim is at v\(claim.criterionVersion).")
            }
            return (.olderStandard, "The standard's wording differs from the one this was measured against or targeted.")
        }
        if r.artifact != t.artifact {
            return (.otherBuild, "Ran on \(VerificationFormat.shortArtifact(r.artifact)); the target is \(VerificationFormat.shortArtifact(t.artifact)).")
        }
        if r.environment != t.environment {
            return (.otherEnvironment, "Ran in \(r.environment); the target is \(t.environment).")
        }
        if r.check != t.check {
            if r.check.name == t.check.name {
                return (.otherCheck, "Same name, different test identity (\(r.check.identity); the target expects \(t.check.identity)).")
            }
            return (.otherCheck, "Ran \(r.check.name); the target expects \(t.check.name).")
        }
        if receipt.targetID != target.id {
            return (.otherTarget, "Recorded for target \(receipt.targetID), not the one in force (\(target.id)).")
        }
        if receipt.ranAt < scopeStart {
            return (.ranBeforeTarget, "It ran before this target was set, so it can't count as proof of it.")
        }
        if (receipt.assertionsExecuted ?? 0) <= 0 {
            let exit = receipt.exitCode == 0 ? " An exit code of 0 doesn't count." : ""
            return (.noAssertions, "No assertions ran, so this shows nothing about behavior.\(exit)")
        }
        let n = receipt.assertionsExecuted ?? 0
        let verb = receipt.result == .passed ? "passed" : "failed"
        return (.counts, "Matches the target: \(r.check.name) \(verb) on \(VerificationFormat.shortArtifact(r.artifact)) in \(r.environment), \(n) \(n == 1 ? "assertion" : "assertions").")
    }

    private static func describe(state: VerificationAssessment.State, target: VerificationTarget, claim: OutcomeClaim, judged: [JudgedReceipt],
                                 counted: [JudgedReceipt], conflicted: [JudgedReceipt]) -> (String, String, String) {
        let t = target.subject
        let build = VerificationFormat.shortArtifact(t.artifact)
        let scope = "\(build) in \(t.environment)"
        switch state {
        case .noTarget:
            return ("No verification target set", "", "")
        case .targetOutdated:
            return ("Target is for an older standard",
                    "The standard moved from v\(t.criterionVersion) to v\(claim.criterionVersion) after this target was set, so earlier results no longer show the current claim.",
                    "Set a new target for standard v\(claim.criterionVersion), run \(t.check.name), then import its result.")
        case .needsMatchingCheck:
            let why: String
            if let latest = judged.last {
                why = "\(judged.count) \(judged.count == 1 ? "result is" : "results are") recorded, none matching. Latest: \(latest.disposition.title.lowercased()). \(latest.reason)"
            } else {
                why = "No result has been recorded for this target."
            }
            return ("Needs a matching check", why,
                    "Run \(t.check.name) on \(build) in \(t.environment), then import its structured result. It has to report at least one assertion.")
        case .passed:
            let n = counted.first?.receipt.assertionsExecuted ?? 0
            return ("Verified: \(t.check.name) passed",
                    "On \(scope), \(n) \(n == 1 ? "assertion" : "assertions") ran. This covers that build and environment only.",
                    "Nothing to rerun for this build. A different build, environment or standard needs a new target and check.")
        case .failed:
            let n = counted.first?.receipt.assertionsExecuted ?? 0
            return ("Failed: \(t.check.name)",
                    "It failed on \(scope) with \(n) \(n == 1 ? "assertion" : "assertions") run. A pass on another build or environment doesn't change that.",
                    "Fix the problem, set a target for the fixed build, then run \(t.check.name) there and import its result.")
        case .conflicting:
            let passed = conflicted.filter { $0.receipt.result == .passed }.count
            return ("Conflicting check results",
                    "Results for the same build, environment and check disagree (\(passed) passed, \(conflicted.count - passed) failed), so neither counts.",
                    "Find out why one build gives two answers (a flaky check or a mislabeled build) before relying on either.")
        }
    }
}
