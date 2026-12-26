import Foundation

/// Which saved Codex tasks were read in full and saved, so an unchanged one is
/// not read again. A task counts as unchanged only while its rollout file, the
/// app-server's description of it, its goal and this build are all the same.
/// Entries take effect after the database has committed what was read.
final class CodexReadLedger: @unchecked Sendable {
    private struct Saved: Codable { var reader: String; var tasks: [String: String] }
    private let url: URL?
    private let reader: String
    private let lock = NSLock()
    private var done: [String: String] = [:]
    private var pending: [String: String] = [:]

    init(url: URL?, reader: String = CodexReadLedger.readerVersion) {
        self.url = url
        self.reader = reader
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.reader == reader {
            done = saved.tasks
        }
    }

    /// A rebuilt or updated app may parse the same file differently, so the
    /// running binary is part of the version.
    static let readerVersion: String = {
        let attributes = Bundle.main.executableURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        let size = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "codex-reader/1|\(size)|\(Int(modified))"
    }()

    /// Nil when the task's file can't be identified; such a task is always read.
    static func fingerprint(thread: [String: Any], goal: ActivityGoal?) -> String? {
        guard let path = CodexRollout.resolve(thread["path"] as? String) else { return nil }
        var info = stat()
        guard stat(path, &info) == 0,
              JSONSerialization.isValidJSONObject(thread),
              let described = try? JSONSerialization.data(withJSONObject: thread, options: [.sortedKeys]),
              let target = try? JSONEncoder.sortedKeys.encode(goal) else { return nil }
        let file = "\(info.st_ino)|\(info.st_size)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        return TraceCrypto.digest(described + Data([0]) + target + Data([0]) + Data(file.utf8))
    }

    func isUnchanged(_ id: String, fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return done[id] == fingerprint
    }

    func read(_ id: String, fingerprint: String) {
        lock.lock(); defer { lock.unlock() }
        pending[id] = fingerprint
    }

    func forget(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        done[id] = nil; pending[id] = nil
    }

    /// Call only after the sessions read in this pass are saved.
    func commit() {
        lock.lock(); defer { lock.unlock() }
        guard !pending.isEmpty else { return }
        done.merge(pending) { _, new in new }
        pending.removeAll()
        guard let url, let data = try? JSONEncoder().encode(Saved(reader: reader, tasks: done)) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

private extension JSONEncoder {
    static var sortedKeys: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
