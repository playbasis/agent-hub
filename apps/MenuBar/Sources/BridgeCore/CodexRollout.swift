import Darwin
import Foundation
import libzstd

/// Local Codex history has two representations. Offsets and read budgets
/// throughout the readers are *decoded* bytes, never the archive length.
/// A decoder belongs to one sequential reader; no plaintext file is created.
final class CodexRollout {
    enum Failure: Error { case unavailable, unsupported, damaged, changed, interrupted }
    struct Stamp: Equatable, Hashable {
        let device: dev_t
        let inode: ino_t
        let bytes: off_t
        let modified: timespec
        let changed: timespec

        init(_ s: stat) {
            device = s.st_dev; inode = s.st_ino; bytes = s.st_size
            modified = s.st_mtimespec; changed = s.st_ctimespec
        }
        static func == (a: Self, b: Self) -> Bool {
            a.device == b.device && a.inode == b.inode && a.bytes == b.bytes &&
            a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec &&
            a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }
        func hash(into h: inout Hasher) {
            h.combine(device); h.combine(inode); h.combine(bytes)
            h.combine(modified.tv_sec); h.combine(modified.tv_nsec)
            h.combine(changed.tv_sec); h.combine(changed.tv_nsec)
        }
    }

    let path: String
    let stamp: Stamp
    let size: UInt64
    var compressed: Bool { decoder != nil }
    private let file: FileHandle
    private let decoder: OpaquePointer?
    private var input = Data()
    private var position = 0
    private var compressedRead: UInt64 = 0
    private(set) var offset: UInt64 = 0
    private var end = false
    var deadline = Date.distantFuture

    /// Prefer the live file. Only an absent file permits a sibling lookup;
    /// never fall back around an inaccessible file, directory or symlink.
    static func resolve(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0),
              path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst"),
              !path.split(separator: "/").contains("..") else { return nil }
        let logical = path.hasSuffix(".jsonl.zst") ? String(path.dropLast(4)) : path
        var s = stat()
        if lstat(logical, &s) == 0 || errno != ENOENT { return logical }
        return logical + ".zst"
    }

    init(_ requested: String?, deadline: Date = .distantFuture) throws {
        guard let path = Self.resolve(requested) else { throw Failure.unavailable }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size >= 0,
              s.st_uid == geteuid() else { throw Failure.unavailable }
        self.path = path; self.file = handle; stamp = Stamp(s); self.deadline = deadline
        if path.hasSuffix(".zst") {
            // Codex writes a single, known-size frame. Do not trust its header
            // for allocations or silently consume the first of several frames.
            var header = [UInt8](repeating: 0, count: 18)
            let n = pread(fd, &header, header.count, 0)
            guard n >= 6, header.prefix(4).elementsEqual([0x28, 0xb5, 0x2f, 0xfd]) else { throw Failure.damaged }
            let count = ZSTD_getFrameContentSize(header, n)
            guard count > 0, count <= 2 * 1_024 * 1_024 * 1_024,
                  s.st_size <= 2 * 1_024 * 1_024 * 1_024,
                  let stream = ZSTD_createDStream() else { throw Failure.unsupported }
            guard ZSTD_isError(ZSTD_initDStream(stream)) == 0,
                  ZSTD_isError(ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, 23)) == 0 else {
                ZSTD_freeDStream(stream); throw Failure.unsupported
            }
            decoder = stream; size = count
        } else {
            size = UInt64(s.st_size); decoder = nil
        }
    }

    deinit { if let decoder { ZSTD_freeDStream(decoder) } }

    func isCurrent() -> Bool {
        var s = stat()
        return lstat(path, &s) == 0 && Stamp(s) == stamp
    }

    func seek(toOffset target: UInt64) throws {
        guard target <= size else { throw Failure.damaged }
        if !compressed { try file.seek(toOffset: target); offset = target; return }
        guard target >= offset else { throw Failure.unsupported }
        while offset < target {
            guard try read(upToCount: Int(min(65_536, target - offset))) != nil else { throw Failure.damaged }
        }
    }

    func read(upToCount maximum: Int) throws -> Data? {
        guard maximum > 0, offset < size else { return nil }
        guard !Task.isCancelled, Date() < deadline else { throw Failure.interrupted }
        let count = min(maximum, Int(size - offset))
        guard let decoder else {
            guard let data = try file.read(upToCount: count), !data.isEmpty else { throw Failure.changed }
            offset += UInt64(data.count)
            return data
        }
        var output = Data(count: min(65_536, count))
        let written = try output.withUnsafeMutableBytes { destination -> Int in
            var out = ZSTD_outBuffer(dst: destination.baseAddress, size: destination.count, pos: 0)
            while !end && (out.pos < out.size || offset + UInt64(out.pos) == size) {
                if position == input.count && compressedRead < UInt64(stamp.bytes) {
                    guard let data = try file.read(upToCount: 65_536), !data.isEmpty else { throw Failure.damaged }
                    input = data; position = 0; compressedRead += UInt64(data.count)
                }
                let before = out.pos
                let old = position
                let hint = input.withUnsafeBytes { raw -> Int in
                    var source = ZSTD_inBuffer(src: raw.baseAddress, size: raw.count, pos: position)
                    let value = ZSTD_decompressStream(decoder, &out, &source)
                    position = source.pos
                    return value
                }
                guard ZSTD_isError(hint) == 0 else { throw Failure.damaged }
                if hint == 0 {
                    guard offset + UInt64(out.pos) == size, position == input.count,
                          compressedRead == UInt64(stamp.bytes), isCurrent() else { throw Failure.damaged }
                    end = true
                } else if before == out.pos && old == position { throw Failure.damaged }
            }
            return out.pos
        }
        offset += UInt64(written)
        output.count = written
        return output
    }
}
