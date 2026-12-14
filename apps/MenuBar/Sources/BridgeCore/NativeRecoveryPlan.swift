import Foundation
import Darwin

/// Only a commitment to the proposed changes is persisted, never a list of
/// commands to trust later. Apply derives the edits from provider files again.
public struct NativeRecoveryPlan: Codable, Sendable, Identifiable {
    public var id: String = ""
    public let schema: String
    public let audit: NativeHistoryAudit
    public let fingerprint: String
    let nonce: UUID

    public var canApply: Bool {
        audit.skipped == 0 && (audit.proposed > 0 || audit.toolFills > 0 || audit.usageFills > 0)
    }
}

extension NativeHistoryReview {
    var sortedProposals: [AuditObservation] {
        proposals.sorted { ($0.key.session, $0.key.row) < ($1.key.session, $1.key.row) }
    }

    func verifySources() throws {
        for session in Set(proposals.map(\.key.session)) {
            guard let source = sourcesBySession[session] else { throw RecoveryFailure.unsafe }
            var s = stat()
            guard lstat(source.path, &s) == 0, s.st_uid == geteuid(), s.st_nlink == 1,
                  CodexRollout.Stamp(s) == source.stamp else { throw RecoveryFailure.stale }
        }
    }

    func fingerprint() throws -> String {
        try verifySources()
        var data = Data(report.provider.rawValue.utf8)
        let encoder = BridgeJSON.compactEncoder
        for row in sortedProposals {
            try Task.checkCancellation()
            guard let stamp = sourcesBySession[row.key.session]?.stamp else { throw RecoveryFailure.stale }
            let metadata = "\(stamp.device):\(stamp.inode):\(stamp.bytes):\(stamp.modified.tv_sec):\(stamp.modified.tv_nsec):\(stamp.changed.tv_sec):\(stamp.changed.tv_nsec)"
            data.append(contentsOf: TraceCrypto.digest(metadata).utf8)
            data.append(contentsOf: TraceCrypto.digest(try encoder.encode(row)).utf8)
            data.append(sessions.contains(row.key.session) ? 1 : 0)
            data.append(saved[row.key] == nil ? 0 : 1)
        }
        return TraceCrypto.digest(data)
    }
}

extension NativeHistoryAudit {
    func matchesChanges(_ other: Self) -> Bool {
        provider == other.provider && newSessions == other.newSessions && newSessionAdds == other.newSessionAdds &&
        existingSessionAdds == other.existingSessionAdds && toolFills == other.toolFills && usageFills == other.usageFills &&
        checkpointFills == other.checkpointFills && tokens == other.tokens && tools == other.tools
    }
}

extension AuditKey {
    func sessionID(_ provider: NativeHistoryAudit.Provider) -> String {
        provider.rawValue + ":" + session
    }
    func turnID(_ provider: NativeHistoryAudit.Provider) -> String {
        provider == .codex ? "codex:turn:" + row : sessionID(provider) + ":claude-request:" + row
    }
}
