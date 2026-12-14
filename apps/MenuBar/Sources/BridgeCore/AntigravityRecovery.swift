import Foundation
import Darwin

/// The index is the only source of candidate IDs. No search of arbitrary
/// directories, trajectory decoding, or copying message text into the plan.
enum AntigravityRecovery {
    static func archive(_ root: URL, _ id: String) -> Bool {
        guard UUID(uuidString: id)?.uuidString.lowercased() == id else { return false }
        let url = root.appendingPathComponent("conversations/\(id).pb")
        var info = stat()
        return url.resolvingSymlinksInPath().path == url.path &&
            lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
            info.st_uid == geteuid() && info.st_size > 0
    }

    struct Source {
        var files: [String: Data] = [:]
        var hashes: [String: String] { files.mapValues { TraceCrypto.digest($0) } }

        init(root: URL, id: String, remaining: inout Int) throws {
            guard UUID(uuidString: id)?.uuidString.lowercased() == id else { throw RecoveryFailure.unsafe }
            let base = root.appendingPathComponent("brain/\(id)/.system_generated/logs")
            for name in ["overview.txt", "transcript.jsonl"] {
                try Task.checkCancellation()
                let path = base.appendingPathComponent(name).path
                var info = stat()
                if lstat(path, &info) != 0 {
                    if errno == ENOENT { continue }
                    throw RecoveryFailure.unsafe
                }
                guard info.st_nlink == 1, info.st_size <= remaining,
                      let bytes = ProjectMemoryReviewedChanges.stableBytes(path: path, limit: 32 * 1_024 * 1_024),
                      bytes.count <= remaining, bytes.last == 10 else { throw RecoveryFailure.unsafe }
                remaining -= bytes.count
                files[name] = bytes
            }
        }
    }

    /// Validate before interpreting. A reset is admissible only between
    /// separate, strictly ordered, explicit error-only attempts.
    private struct Envelope: Decodable {
        let step_index: Int
        let created_at, type, source, status: String
        let conversation_id, conversationId: String?
    }

    static func parse(_ bytes: Data, session: ActivitySession, now: Date) throws -> ActivitySession {
        guard bytes.last == 10 else { throw RecoveryFailure.unsafe }
        var projection = AntigravityTranscript.Projection(nativeID: session.nativeID)
        var reset = false, errorsOnly = true, previous = -1, rows = 0
        var last: Date?
        var attempts: [ActivitySession] = []
        let decoder = JSONDecoder()
        var start = bytes.startIndex
        while start < bytes.endIndex {
            guard let end = bytes[start...].firstIndex(of: 10),
                  end - start <= AntigravityTranscript.maximumLineBytes,
                  rows < AntigravityTranscript.maximumRows else { throw RecoveryFailure.unsafe }
            try Task.checkCancellation()
            let line = bytes[start..<end]
            start = end + 1
            let item = try decoder.decode(Envelope.self, from: Data(line))
            guard [item.conversation_id, item.conversationId].compactMap({ $0 }).allSatisfy({ $0.lowercased() == session.nativeID }),
                  let date = ISO8601.date(item.created_at), date >= Date(timeIntervalSince1970: 0),
                  date <= now else { throw RecoveryFailure.conflict }
            let input = item.type == "USER_INPUT" && item.source == "USER_EXPLICIT" && item.step_index == 0
            errorsOnly = errorsOnly && (input || (item.type == "ERROR_MESSAGE" && item.source == "SYSTEM"))
            if let last, date <= last { errorsOnly = false }
            if item.step_index <= previous {
                guard errorsOnly, input, attempts.count < 32 else { throw RecoveryFailure.conflict }
                var part = session
                projection.apply(to: &part)
                guard part.turns.count == 1, part.antigravityDiagnostics != nil else { throw RecoveryFailure.conflict }
                attempts.append(part)
                reset = true
                projection = .init(nativeID: session.nativeID)
            }
            guard projection.ingest(line, now: now) else { throw RecoveryFailure.unsafe }
            last = date; previous = item.step_index; rows += 1
        }
        var result = session
        projection.apply(to: &result)
        if reset {
            guard errorsOnly, result.turns.count == 1, result.antigravityDiagnostics != nil else { throw RecoveryFailure.conflict }
            attempts.append(result)
            result.createdAt = attempts[0].createdAt
            result.turns = attempts.flatMap(\.turns)
            result.antigravityDiagnostics = combine(attempts.compactMap(\.antigravityDiagnostics))
        }
        guard !result.turns.isEmpty, result.turns.allSatisfy({ $0.id.hasPrefix(session.id + ":") }) else { throw RecoveryFailure.unsafe }
        return result
    }

    static func combine(_ records: [AntigravityTranscriptDiagnostics]) -> AntigravityTranscriptDiagnostics? {
        guard !records.isEmpty else { return nil }
        var result = AntigravityTranscriptDiagnostics()
        for record in records {
            result.errorRows += record.errorRows
            result.capacityErrorRows += record.capacityErrorRows
            result.recent = Array((result.recent + record.recent).suffix(128))
        }
        return result
    }
}
