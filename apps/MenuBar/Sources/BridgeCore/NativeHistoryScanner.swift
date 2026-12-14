import Darwin
import Foundation

/// Deliberately separate from the windowed refresh and the Antigravity
/// receipt writer. An incomplete inventory cannot establish unique ownership.
enum NativeHistoryScanner {
    typealias Provider = NativeHistoryAudit.Provider
    typealias Progress = @Sendable (Int, Int) -> Void

    struct Source {
        var path: String
        var session: String
        var stamp: CodexRollout.Stamp
    }

    static func scan(provider: Provider, home: URL, overview: ActivityOverview,
                     progress: Progress = { _,_ in }) throws -> NativeHistoryReview {
        var review = NativeHistoryReview(provider, overview)
        // Foundation can shorten /private/var to /var on macOS. Pin the
        // canonical home once, then reject symlinks at any level below it.
        guard let canonical = realpath(home.path, nil) else { throw RecoveryFailure.unsafe }
        defer { free(canonical) }
        let base = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let roots = provider == .codex ? [".codex/sessions", ".codex/archived_sessions"] : [".claude/projects"]
        var files: [Source] = []
        for folder in roots {
            try enumerate(base.appendingPathComponent(folder), provider, &files, &review.report.skipped)
        }
        guard !files.isEmpty else { throw BridgeError.configuration("No readable local history files found for this provider.") }
        progress(0, files.count)
        let indexURL = base.appendingPathComponent(".codex/thread_history_1.sqlite")
        let index = provider == .codex && clean(indexURL) ? try? CodexAuditIndex(path: indexURL.path) : nil
        review.report.indexChecked = index != nil
        files.sort { $0.stamp.modified.tv_sec > $1.stamp.modified.tv_sec }
        var budget: UInt64 = 64 * 1_024 * 1_024 * 1_024
        let deadline = Date().addingTimeInterval(1_200)
        for (i, source) in files.enumerated() {
            try Task.checkCancellation()
            do {
                let file = try CodexRollout(source.path, deadline: deadline)
                let quiet = Double(file.stamp.modified.tv_sec) < overview.generatedAt.timeIntervalSince1970 - 900
                guard file.path == source.path, (!quiet || file.stamp == source.stamp), file.size <= budget,
                      file.size <= 1_073_741_824 else { throw RecoveryFailure.unsafe }
                budget -= file.size
                let result: ([AuditObservation], Bool)
                switch provider {
                case .claude: result = try ClaudeHistoryEvidence.read(file, session: source.session)
                case .codex: result = try CodexHistoryEvidence.read(file, session: source.session, index: index, saved: review.saved)
                }
                guard file.isCurrent() else { throw RecoveryFailure.stale }
                if quiet { review.sourcesBySession[source.session] = source }
                review.include(session: source.session, rows: result.0, trusted: result.1 && quiet)
                guard review.observations.count <= 500_000 else { throw RecoveryFailure.invalid }
            } catch {
                try Task.checkCancellation()
                review.report.skipped += 1
            }
            if (i + 1) % 10 == 0 || i + 1 == files.count { progress(i + 1, files.count) }
        }
        try Task.checkCancellation()
        try review.reconcile()
        return review
    }

    private static func clean(_ url: URL) -> Bool {
        guard let p = realpath(url.path,nil) else { return false }
        defer { free(p) }
        return String(cString: p) == url.path
    }

    private static func enumerate(_ root: URL, _ provider: Provider, _ files: inout [Source], _ skipped: inout Int) throws {
        var s = stat()
        if lstat(root.path, &s) != 0 && errno == ENOENT { return }
        var failed = false
        guard clean(root), s.st_mode & S_IFMT == S_IFDIR, s.st_uid == geteuid(),
              let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles], errorHandler: { _,_ in failed = true; return true })
        else { throw RecoveryFailure.unsafe }
        var scanned = 0
        for case let url as URL in iterator {
            scanned += 1
            try Task.checkCancellation()
            guard scanned <= 100_000 else { throw RecoveryFailure.invalid }
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT != S_IFLNK else {
                iterator.skipDescendants(); skipped += 1; continue
            }
            if info.st_mode & S_IFMT == S_IFDIR { continue }
            let parts = url.pathComponents.dropFirst(root.pathComponents.count).map { $0 }
            let name = url.lastPathComponent
            let id: String
            if provider == .codex {
                guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst") else { continue }
                id = String(name.dropFirst(28).prefix(36))
            } else {
                guard name.hasSuffix(".jsonl"), name != "journal.jsonl" else { continue }
                let stem = String(name.dropLast(6))
                if parts.count == 2 { id = stem }
                else if (parts.count == 4 || (parts.count == 6 && parts[3] == "workflows")),
                        parts[2] == "subagents", stem.hasPrefix("agent-") {
                    id = parts[1] + "/" + stem
                } else { skipped += 1; continue }
            }
            guard UUID(uuidString: String(id.prefix(36))) != nil, clean(url),
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { skipped += 1; continue }
            files.append(Source(path: url.path, session: id, stamp: .init(info)))
        }
        if failed { skipped += 1 }
    }

    static func lines(_ file: CodexRollout, _ consume: (Data) throws -> Void) throws {
        var pending = Data()
        while file.offset < file.size {
            try autoreleasepool {
                guard let chunk = try file.read(upToCount: 65_536) else { throw RecoveryFailure.stale }
                try chunk.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { throw RecoveryFailure.stale }
                    var start = 0
                    while start < raw.count {
                        let hit = memchr(base + start, 10, raw.count - start)
                        let end = hit.map { UnsafeRawPointer($0) - base } ?? raw.count
                        pending.append((base + start).assumingMemoryBound(to: UInt8.self), count: end - start)
                        guard pending.count <= 64 * 1_024 * 1_024 else { throw RecoveryFailure.invalid }
                        guard hit != nil else { break }
                        if !pending.isEmpty { try autoreleasepool { try consume(pending) } }
                        pending.removeAll(keepingCapacity: pending.count < 1_048_576)
                        start = end + 1
                    }
                }
            }
        }
        guard pending.isEmpty else { throw RecoveryFailure.stale }
    }
}
