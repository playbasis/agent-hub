import Foundation
import WorkspaceContracts

/// A decision about one exact revision of local work, not a deployment,
/// downstream acceptance, or attribution of the cost of a whole session.
public struct CommitReview: Identifiable, Sendable, Equatable {
    public struct Session: Identifiable, Decodable, Sendable {
        public let id: String
        public let title: String
        public let provider: AgentName
        public let projectPath: String?
        public let updatedAt: Date
    }

    public func sessionOptions(at url: URL = BridgePaths.applicationSupport.appendingPathComponent("activity.sqlite"),
                               identity: ProjectIdentity = .shared) async throws -> [Session] {
        let snapshot = try ActivityDatabase.savedReviewSessions(at: url)
        try Task.checkCancellation()
        // The picker may be opened before Activity. Use exactly the same
        // repository evidence as an explicit history report, including
        // recorded identities for worktrees that no longer exist.
        identity.observe(folders: snapshot.folders)
        let target = identity.canonical(project)
        return snapshot.sessions.filter { $0.projectPath != nil && identity.canonical($0.projectPath) == target }
            .sorted { lhs, rhs in
                let a = abs(lhs.updatedAt.timeIntervalSince(commit.timestamp))
                let b = abs(rhs.updatedAt.timeIntervalSince(commit.timestamp))
                return a == b ? lhs.id < rhs.id : a < b
            }
    }

    public let project: String
    public let repositoryID: String
    public let commit: ActivityCommit
    public let decision: AcceptedOutcomeRecord?
    public var id: String { repositoryID + ":" + commit.id }

    public static func recent(project: String, scope: ProjectLogScope, ledger: EconomicLedger = .shared,
                              git: WorktreeReader.Git? = nil) async throws -> [Self] {
        guard let repository = scope.repositoryID else { return [] }
        let run = git ?? WorktreeReader.runGit
        let root = ProjectProfileStore.canonical(project)
        guard await ProjectLogScope.repository(at: root, git: run) == repository,
              let result = await run(root, ["log", "--no-merges", "--max-count=10", "--no-show-signature", "-z",
                                            "--format=%H%x00%ct%x00%s", "HEAD", "--"]),
              result.status == 0 else { throw BridgeError.invalidRequest("Couldn’t read recent commits.") }
        let held = OutcomeCandidates.latestDecisions(try await ledger.state().outcomes)
        // A subject may itself contain line breaks or record separators.
        // Only Git's NUL boundaries delimit fields, not text in the subject.
        let fields = result.output.split(separator: "\0", omittingEmptySubsequences: false)
        let malformed = BridgeError.invalidRequest("Couldn’t verify the recent commit list.")
        guard fields.last == "", fields.count % 3 == 1, fields.count <= 31 else { throw malformed }
        return try stride(from: 0, to: fields.count - 1, by: 3).map { i in
            let hash = String(fields[i])
            guard validHash(hash), let seconds = Int(fields[i + 1]), seconds >= 0, seconds < 253_402_300_800 else { throw malformed }
            let clean = String(fields[i + 2]).components(separatedBy: .controlCharacters).joined(separator: " ")
            let commit = ActivityCommit(id: hash, subject: TraceRedactor.redact(clean, maximumCharacters: 300),
                                        timestamp: Date(timeIntervalSince1970: Double(seconds)))
            let decision = held.last { OutcomeCandidates.holds($0.commits, repositoryID: repository, commitID: hash) }
            return Self(project: root, repositoryID: repository, commit: commit, decision: decision?.record)
        }
    }

    private static func validHash(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func operatorTime(minutes: String) throws -> OperatorTime {
        let trimmed = minutes.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .unknown }
        guard trimmed.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int(trimmed),
              let hours = ExactDecimal(Decimal(count) / 60) else {
            throw BridgeError.invalidRequest("Enter whole minutes or leave the field empty.")
        }
        let time = OperatorTime.known(low: hours, high: hours)
        try time.validate("hands-on time")
        return time
    }

    public func record(accepted: Bool, minutes: String, sessions: [Session], note: String,
                       standard: DeliveryStandard, ledger: EconomicLedger = .shared,
                       git: WorktreeReader.Git? = nil) async throws -> AcceptedOutcomeRecord {
        let run = git ?? WorktreeReader.runGit
        guard decision == nil, Self.validHash(commit.id), commit.timestamp <= Date(),
              await ProjectLogScope.repository(at: project, git: run) == repositoryID,
              let check = await run(project, ["merge-base", "--is-ancestor", commit.id, "HEAD"]), check.status == 0 else {
            throw BridgeError.invalidRequest("The revision or checkout changed. Refresh the Bridge and review it again.")
        }
        let time = try Self.operatorTime(minutes: minutes)
        let refs = Set(sessions.map(\.id))
        let target = ProjectIdentity.shared.canonical(project)
        guard sessions.allSatisfy({ $0.projectPath != nil && ProjectIdentity.shared.canonical($0.projectPath) == target }) else {
            throw BridgeError.invalidRequest("Choose sessions in this project only.")
        }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "Local commit only. Excludes uncommitted files, deployment and downstream acceptance."
        let evidence = [OutcomeEvidence(kind: .commit, repositoryID: repositoryID, ref: commit.id)]
            + refs.sorted().map { OutcomeEvidence(kind: .session, ref: $0) }
        let id = "cand-" + String(ContractDigest.hex(Data(self.id.utf8)).prefix(16))
        let title = commit.subject.isEmpty ? "Commit \(commit.id.prefix(8))" : String(commit.subject.prefix(200))
        let draft = OutcomeDecision(decision: accepted ? .accepted : .rejected, title: title,
                                    summary: trimmed.isEmpty ? prefix : prefix + " " + trimmed,
                                    deliveryStandard: standard, evidence: evidence, landedAt: commit.timestamp,
                                    operatorTime: time, candidateID: id)
        try Task.checkCancellation()
        return try await ledger.decide(draft)
    }
}
