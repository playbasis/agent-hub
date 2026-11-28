import CryptoKit
import Darwin
import Foundation
import WorkspaceContracts

/// Cooperative per-worktree lock for a local pilot. It does not lock out native
/// editors or unrelated agents: bracket each turn with snapshots to detect
/// drift, and reserve a dedicated checkout before granting any writer access.
final class NativeReviewWorkspace: @unchecked Sendable {
    let root: URL
    let id: UUID
    private let gitDirectory: URL
    private let rootFD: Int32
    private let lockFD: Int32
    private static let maxFiles = 20_000
    private static let maxBytes = 256 * 1_024 * 1_024

    private init(root: URL, id: UUID, gitDirectory: URL, rootFD: Int32, lockFD: Int32) {
        self.root = root; self.id = id; self.gitDirectory = gitDirectory
        self.rootFD = rootFD; self.lockFD = lockFD
    }

    deinit {
        // Never unlink a lock file: another process could already have its
        // inode open, then a third process would lock a different inode.
        close(lockFD)
        close(rootFD)
    }

    static func acquire(at directory: URL) async throws -> NativeReviewWorkspace {
        guard directory.isFileURL else { throw unavailable() }
        let root = try physicalDirectory(directory.path)
        guard !root.path.contains("\n"),
              try physicalDirectory(await gitLine(["rev-parse", "--show-toplevel"], at: root)).path == root.path else {
            throw unavailable()
        }
        let gitPath = try await gitLine(["rev-parse", "--absolute-git-dir"], at: root)
        let common = try await gitLine(["rev-parse", "--path-format=absolute", "--git-common-dir"], at: root)
        let gitDir = try physicalDirectory(gitPath)
        let linkedDirectory = try physicalDirectory(common).appendingPathComponent("worktrees")
        guard gitDir.deletingLastPathComponent().path == linkedDirectory.path else {
            throw BridgeError.invalidRequest("Reserve a linked Git worktree for the native review pilot.")
        }
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw unavailable() }
        let gitFD = open(gitDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard gitFD >= 0 else { close(rootFD); throw unavailable() }
        defer { close(gitFD) }
        var directoryStat = Darwin.stat()
        guard fstat(gitFD, &directoryStat) == 0, directoryStat.st_uid == geteuid(),
              directoryStat.st_mode & 0o022 == 0 else {
            close(rootFD)
            throw unavailable()
        }
        let lock = openat(gitFD, "agent-hub-native-review.lock",
                          O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
        guard lock >= 0 else { close(rootFD); throw unavailable() }
        var info = Darwin.stat()
        guard fstat(lock, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_mode & 0o777 == 0o600 else {
            close(lock); close(rootFD); throw unavailable()
        }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock); close(rootFD)
            throw BridgeError.invalidRequest("Another native review already holds this worktree.")
        }
        let digest = SHA256.hash(data: Data(gitDir.path.utf8))
        let bytes = Array(digest.prefix(16))
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return NativeReviewWorkspace(root: root, id: id, gitDirectory: gitDir, rootFD: rootFD, lockFD: lock)
    }

    /// Exact Git-visible file paths, content and modes plus HEAD and index
    /// entries. Ignores excluded/ignored files, including compiled products.
    /// Refuses to return a digest if two read passes disagree.
    func snapshot() async throws -> NativeReviewLoop.Target {
        let first = try await capture()
        guard try await capture() == first else {
            throw BridgeError.invalidRequest("The review tree changed during fingerprinting.")
        }
        return first
    }

    private func capture() async throws -> NativeReviewLoop.Target {
        var descriptor = Darwin.stat(), named = Darwin.stat()
        guard fstat(rootFD, &descriptor) == 0, lstat(root.path, &named) == 0,
              sameObject(descriptor, named),
              try Self.physicalDirectory(await Self.gitLine(["rev-parse", "--absolute-git-dir"], at: root)).path == gitDirectory.path else {
            throw Self.unavailable()
        }
        let head = try await Self.gitLine(["rev-parse", "--verify", "HEAD"], at: root)
        let index = try await Self.git(["ls-files", "--stage", "-z"], at: root)
        let files = try await Self.git(["ls-files", "--cached", "--others", "--exclude-standard", "-z"], at: root)
        let indexRows = try Self.rows(index)
        let tracked = try Set(indexRows.map { row -> Data in
            guard let separator = row.firstIndex(of: 9), !row[..<separator].starts(with: Data("160000 ".utf8)) else {
                throw Self.unavailable()
            }
            return Data(row[row.index(after: separator)...])
        })
        let paths = Set(try Self.rows(files)).union(tracked)
        guard paths.count <= Self.maxFiles else { throw Self.unavailable() }
        var hash = SHA256()
        func frame(_ bytes: Data) {
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }
        frame(Data("native-review-tree/1".utf8))
        frame(Data(head.utf8))
        frame(Data(index.utf8))
        var remaining = Self.maxBytes
        // Use byte identity, not Swift String canonical equivalence.
        for path in paths.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            try Task.checkCancellation()
            guard let name = String(data: path, encoding: .utf8) else { throw Self.unavailable() }
            frame(path)
            guard let file = try readFile(name, remaining: &remaining) else {
                guard tracked.contains(path) else { throw Self.unavailable() }
                frame(Data("deleted".utf8))
                continue
            }
            frame(Data("file:\(file.mode):\(file.size)".utf8))
            frame(file.digest)
        }
        let content = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return .init(worktreeID: id, head: head, contentDigest: content)
    }

    private func readFile(_ relative: String, remaining: inout Int) throws -> (mode: mode_t, size: off_t, digest: Data)? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard let leaf = parts.last, parts.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
        }) else { throw Self.unavailable() }
        var parent = rootFD
        defer { if parent != rootFD { close(parent) } }
        for part in parts.dropLast() {
            let fd = openat(parent, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0, errno == ENOENT { return nil }
            guard fd >= 0 else { throw Self.unavailable() }
            if parent != rootFD { close(parent) }
            parent = fd
        }
        let fd = openat(parent, String(leaf), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw Self.unavailable() }
        defer { close(fd) }
        var before = Darwin.stat()
        guard fstat(fd, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              before.st_uid == geteuid(), before.st_size >= 0, before.st_size <= remaining else { throw Self.unavailable() }
        var digest = SHA256()
        var readCount = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while true {
            try Task.checkCancellation()
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            guard n >= 0, n <= Int(before.st_size) - readCount else { throw Self.unavailable() }
            if n == 0 { break }
            digest.update(data: Data(buffer.prefix(n)))
            readCount += n
        }
        var after = Darwin.stat()
        guard fstat(fd, &after) == 0, sameObject(before, after), before.st_size == after.st_size,
              before.st_mode == after.st_mode, readCount == before.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw Self.unavailable()
        }
        remaining -= readCount
        return (before.st_mode & 0o7777, before.st_size, Data(digest.finalize()))
    }

    private func sameObject(_ lhs: Darwin.stat, _ rhs: Darwin.stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private static func rows(_ text: String) throws -> [Data] {
        let bytes = Data(text.utf8)
        guard bytes.isEmpty || bytes.last == 0 else { throw unavailable() }
        return bytes.split(separator: 0).map { Data($0) }
    }

    private static func gitLine(_ args: [String], at root: URL) async throws -> String {
        let line = try await git(args, at: root)
        guard line.hasSuffix("\n"), !line.dropLast().contains("\n") else { throw unavailable() }
        return String(line.dropLast())
    }

    private static func physicalDirectory(_ path: String) throws -> URL {
        // Foundation can remove the /private prefix on macOS. Use the same
        // physical path spelling for the caller and for Git's path results.
        guard path.hasPrefix("/"), let canonical = realpath(path, nil) else { throw unavailable() }
        defer { free(canonical) }
        return URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
    }

    private static func git(_ args: [String], at root: URL) async throws -> String {
        let blocked = ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_NAMESPACE", "GIT_CONFIG"]
        guard !blocked.contains(where: { ProcessInfo.processInfo.environment[$0] != nil }) else { throw unavailable() }
        // The desktop host can supply ephemeral Git config. Keep it out of
        // this read-only identity check without changing the host environment.
        let output = try await ProcessRunner.run(executable: "/usr/bin/git",
            arguments: ["--no-optional-locks", "-c", "core.fsmonitor=false"] + args,
            currentDirectory: root, stdin: "", timeoutSeconds: 10, maximumOutputCharacters: 2_000_000,
            environment: ["GIT_CONFIG_COUNT": "0", "GIT_CONFIG_PARAMETERS": ""])
        guard output.status == 0, !output.timedOut, !output.stdout.contains(BoundedProcessOutputCapture.truncationMarker),
              !output.stdout.contains("\u{FFFD}") else { throw unavailable() }
        return output.stdout
    }

    private static func unavailable() -> BridgeError {
        .invalidRequest("The native review worktree could not be identified or fingerprinted safely.")
    }
}
