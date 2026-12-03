import Foundation

/// Optional, explicitly reviewed links from milestones to saved native work.
/// A local pin records the operator's association, not a claim of causal
/// contribution, authorization, acceptance, or attribution of usage.
public enum ProjectMilestoneEvidence {
    public static let schema = "project-memory-milestone-link/1"

    public struct Pin: Codable, Equatable, Sendable {
        public let path: String
        public let sha256: String
        fileprivate var valid: Bool {
            ProjectMemoryReviewedChanges.safePath(path) &&
            sha256.utf8.count == 64 && sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        fileprivate var matches: Bool { ProjectMemoryReviewedChanges.pinnedBytes(path: path, expected: sha256) != nil }
    }
    public struct Reference: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let projectID: String
        public let milestoneTitle: String
        public let milestoneDue: String
        public let milestoneSource: Pin
        public let manifest: Pin
        fileprivate func matches(_ milestone: ProjectProfile.Milestone) -> Bool {
            milestone.title == milestoneTitle && milestone.due == milestoneDue && milestone.source.path == milestoneSource.path
        }
    }
    public enum ArtifactKind: String, Codable, Sendable { case artifact, acceptanceReceipt }
    public struct ToolResult: Codable, Equatable, Sendable {
        public let turnID: String
        public let nativeItemID: String
        public let callID: String
        public let payloadSHA256: String
        public let output: Pin
        public let outputKind: ArtifactKind
        fileprivate var valid: Bool {
            [turnID, nativeItemID, callID].allSatisfy { token($0) } && output.valid &&
                payloadSHA256.utf8.count == 64 &&
                payloadSHA256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
    public struct Manifest: Codable, Sendable {
        public let schema: String
        public let id: String
        public let projectID: String
        public let milestoneTitle: String
        public let milestoneDue: String
        public let milestoneSourceSHA256: String
        public let provider: AgentName
        public let nativeSessionID: String
        /// Omission is an intentional session-only link. No turn is inferred.
        public let toolResult: ToolResult?
    }
    public struct Target: Equatable, Sendable {
        public let reference: Reference
        public let provider: AgentName
        public let sessionID: String
        public let tool: ToolResult
    }
    public enum Finding: Equatable, Sendable {
        case unavailable
        case notInSavedSnapshot
        case ambiguous
        case relatedSession(String)
        case turnNotInSavedSnapshot
        case recordedTurn(Target)
    }
    public enum ResultMatch: Equatable, Sendable { case matched, notInPage, differentResult, ambiguous }

    static func valid(_ refs: [Reference], in profile: ProjectProfile) -> Bool {
        guard refs.count <= 16, Set(refs.map(\.id)).count == refs.count else { return false }
        let milestones = profile.milestones ?? []
        return refs.allSatisfy { ref in
            token(ref.id) && token(ref.projectID) && ref.projectID == profile.memoryProjectID &&
            milestones.filter { ref.matches($0) }.count == 1 &&
            ref.manifest.valid && ref.milestoneSource.valid && ref.manifest.path != ref.milestoneSource.path
        }
    }

    public static func assess(_ reference: Reference, profile: ProjectProfile, sessions: [ActivitySession]) -> Finding {
        let approved = profile.milestoneEvidenceLinks ?? []
        guard valid(approved, in: profile), approved.contains(reference), reference.milestoneSource.matches,
              let data = ProjectMemoryReviewedChanges.pinnedBytes(path: reference.manifest.path, expected: reference.manifest.sha256),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.schema == schema,
              manifest.id == reference.id, manifest.projectID == reference.projectID,
              manifest.milestoneTitle == reference.milestoneTitle, manifest.milestoneDue == reference.milestoneDue,
              manifest.milestoneSourceSHA256 == reference.milestoneSource.sha256,
              manifest.provider == .codex || manifest.provider == .claude,
              validNativeSessionID(manifest.nativeSessionID, provider: manifest.provider),
              manifest.toolResult.map({ $0.valid && $0.output.path != reference.manifest.path }) ?? true else { return .unavailable }
        let sessionID = "\(manifest.provider.rawValue):\(manifest.nativeSessionID)"
        let candidates = sessions.filter { $0.id == sessionID }
        guard !candidates.isEmpty else { return .notInSavedSnapshot }
        guard candidates.count == 1, let session = candidates.first,
              session.provider == manifest.provider, session.nativeID == manifest.nativeSessionID else { return .ambiguous }
        guard let tool = manifest.toolResult else { return .relatedSession(sessionID) }
        let occurrences = session.turns.filter { $0.id == tool.turnID }
        guard !occurrences.isEmpty else { return .turnNotInSavedSnapshot }
        guard occurrences.count == 1, !sessions.contains(where: {
            $0.id != sessionID && $0.provider == manifest.provider && $0.turns.contains { $0.id == tool.turnID }
        }) else { return .ambiguous }
        return .recordedTurn(.init(reference: reference, provider: manifest.provider, sessionID: sessionID, tool: tool))
    }

    /// Only a native tool *result*, from the already selected turn, may
    /// unlock the pinned file. Partial pages are never filled by title/time.
    public static func match(_ target: Target, in batch: WorkEvidenceBatch) -> ResultMatch {
        let adapter = target.provider == .codex ? "codex-items/2" : "claude-items/1"
        guard batch.adapterVersion == adapter else { return .notInPage }
        let records = batch.items.filter { $0.nativeID == target.tool.nativeItemID }
        guard !records.isEmpty else { return .notInPage }
        guard records.count == 1, let record = records.first else { return .ambiguous }
        return record.kind == .toolResult && record.relatedID == target.tool.callID &&
            record.digest == target.tool.payloadSHA256 ? .matched : .differentResult
    }

    public static func mayReveal(_ target: Target, profile: ProjectProfile, sessions: [ActivitySession], batch: WorkEvidenceBatch) -> Bool {
        match(target, in: batch) == .matched && assess(target.reference, profile: profile, sessions: sessions) == .recordedTurn(target) &&
            target.tool.output.matches
    }

    /// A cheap recheck for navigation, not permission to reveal a file.
    public static func hasSavedTurn(_ target: Target, in sessions: [ActivitySession]) -> Bool {
        let candidates = sessions.filter { $0.id == target.sessionID }
        guard candidates.count == 1, let session = candidates.first, session.provider == target.provider,
              session.id == "\(session.provider.rawValue):\(session.nativeID)",
              session.turns.filter({ $0.id == target.tool.turnID }).count == 1 else { return false }
        return !sessions.contains { other in
            other.id != session.id && other.provider == target.provider && other.turns.contains { $0.id == target.tool.turnID }
        }
    }

    public static func references(for milestone: ProjectProfile.Milestone, profile: ProjectProfile) -> [Reference] {
        (profile.milestoneEvidenceLinks ?? []).filter { $0.matches(milestone) }
    }

    private static func token(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 320 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 58, 95].contains($0)
        }
    }
    private static func validNativeSessionID(_ value: String, provider: AgentName) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return (provider == .claude ? (1...2).contains(parts.count) : parts.count == 1) &&
            parts.allSatisfy { piece in
                piece != "." && piece != ".." && !piece.contains(":") && token(String(piece))
            }
    }
}
