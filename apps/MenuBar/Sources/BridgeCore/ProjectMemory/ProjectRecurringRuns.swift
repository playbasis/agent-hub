import Darwin
import Foundation

/// Read-only monitoring of explicitly configured recurring-run receipts.
/// No scheduler, publication status, or candidate acceptance is inferred.
public enum ProjectRecurringRuns {
    public typealias Environment = RecurringRunObservation.Environment
    public typealias Coverage = RecurringRunObservation.Coverage

    public struct Binding: Codable, Equatable, Sendable {
        public let runID: String
        public let path: String
        public let dueAt: String
        /// Nil for an expected run until the operator reviews its exact bytes.
        public let approvedSHA256: String?
    }

    public struct Track: Codable, Equatable, Sendable, Identifiable {
        public let projectID: String
        public let workstream: String
        public let environment: Environment
        public let title: String
        public let expected: Binding
        public let history: [Binding]?
        /// A configured date, not proof that a job was scheduled or fired.
        public let nextExpectedAt: String?
        public var id: String { "\(projectID):\(workstream):\(environment.rawValue)" }
    }

    public enum State: Equatable, Sendable {
        case awaiting, missed, unreadable, changed, scopeMismatch, pendingReview
        case failed, incomplete, successZero, success
    }

    public struct RecordedRun: Equatable, Sendable {
        public let runID: String
        public let receiptAt: Date
        public let succeeded: Bool
        public let coverage: Coverage
        public let newCandidates: Int?
        public let holds: Int?
        /// Local provenance; never included in decision or model context exports.
        public let source: Binding
    }

    public struct Report: Equatable, Sendable, Identifiable {
        public let track: Track
        public let expectedDueAt: Date
        public let nextExpectedAt: Date?
        public let state: State
        public let lastRecorded: RecordedRun?
        /// Distinct IDs, not a sum of sweeps. Nil when no matching success
        /// supplies listing IDs; partial coverage may supply a lower bound.
        public let distinctListings: Int?
        public let exactAcrossMatchingRuns: Bool
        public let listingRunCount: Int
        public let excludedHistoryCount: Int
        public var id: String { track.id }
    }

    private struct Receipt: Decodable {
        let projectID: String
        let workstream: String
        let run: RecurringRunObservation.Receipt
        private enum Keys: String, CodingKey { case projectID, workstream }
        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: Keys.self)
            projectID = try keys.decode(String.self, forKey: .projectID)
            workstream = try keys.decode(String.self, forKey: .workstream)
            run = try RecurringRunObservation.Receipt(from: decoder)
        }
    }

    private struct Accepted {
        let summary: RecordedRun
        let listings: [String]?
    }

    static func valid(_ tracks: [Track], project: String?) -> Bool {
        if tracks.isEmpty { return true }
        guard let project, key(project), tracks.count <= 8, Set(tracks.map(\.id)).count == tracks.count else { return false }
        var paths = Set<String>()
        for track in tracks {
            let history = track.history ?? []
            guard track.projectID == project, key(track.workstream), readableName(track.title), history.count <= 12,
                  let due = timestamp(track.expected.dueAt) else { return false }
            if let value = track.nextExpectedAt {
                guard let next = timestamp(value), next > due else { return false }
            }
            var runs = Set<String>()
            for binding in [track.expected] + history {
                guard key(binding.runID), runs.insert(binding.runID).inserted, safePath(binding.path),
                      paths.insert(binding.path).inserted,
                      binding.approvedSHA256.map(digest) ?? true else { return false }
            }
            for binding in history {
                guard binding.approvedSHA256 != nil, let date = timestamp(binding.dueAt), date < due else { return false }
            }
        }
        return paths.count <= 32
    }

    public static func inspect(profile: ProjectProfile, now: Date = Date()) -> [Report] {
        let tracks = profile.recurringRuns ?? []
        guard now.timeIntervalSince1970.isFinite, valid(tracks, project: profile.memoryProjectID) else { return [] }
        return tracks.compactMap { track in
            guard !Task.isCancelled, let due = timestamp(track.expected.dueAt) else { return nil }
            let (state, current) = read(track.expected, in: track, due: due, now: now)
            let history = track.history ?? []
            let prior = history.compactMap { binding -> Accepted? in
                guard !Task.isCancelled, let due = timestamp(binding.dueAt) else { return nil }
                return read(binding, in: track, due: due, now: now).1
            }
            let accepted = prior + [current].compactMap { $0 }
            let listingRuns = accepted.filter { $0.summary.succeeded }
            var distinct = Set<String>()
            for record in listingRuns { distinct.formUnion(record.listings ?? []) }
            let known = listingRuns.contains { $0.listings != nil }
            let exact = known && listingRuns.allSatisfy { $0.summary.coverage == .complete && $0.listings != nil }
            let last = accepted.map(\.summary).max {
                ($0.receiptAt, $0.runID) < ($1.receiptAt, $1.runID)
            }
            return Report(track: track, expectedDueAt: due, nextExpectedAt: track.nextExpectedAt.flatMap(timestamp),
                          state: state, lastRecorded: last, distinctListings: known ? distinct.count : nil,
                          exactAcrossMatchingRuns: exact, listingRunCount: listingRuns.count,
                          excludedHistoryCount: history.count - prior.count)
        }
    }

    private static func read(_ binding: Binding, in track: Track, due: Date, now: Date) -> (State, Accepted?) {
        let (fd, error) = openReceipt(binding.path)
        guard fd >= 0 else {
            return (error == ENOENT ? (now < due ? .awaiting : .missed) : .unreadable, nil)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat(), named = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_uid == getuid(),
              before.st_size > 0, before.st_size <= 1_048_576,
              let data = readBytes(handle, count: Int(before.st_size)),
              fstat(fd, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
              lstat(binding.path, &named) == 0, named.st_dev == after.st_dev, named.st_ino == after.st_ino,
              named.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, named.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else { return (.unreadable, nil) }
        let run = receipt.run
        guard run.schema == "recurring-run/2" else { return (.unreadable, nil) }
        guard run.runID == binding.runID, receipt.projectID == track.projectID,
              receipt.workstream == track.workstream, run.environment == track.environment else { return (.scopeMismatch, nil) }
        guard let recorded = timestamp(run.observedAt), recorded <= now,
              run.holds.map({ $0 >= 0 }) ?? true, validIDs(run.listingIDs), validIDs(run.newCandidateIDs),
              run.coverage != .complete || run.listingIDs != nil else { return (.unreadable, nil) }
        guard let pin = binding.approvedSHA256 else { return (.pendingReview, nil) }
        guard TraceCrypto.digest(data) == pin else { return (.changed, nil) }
        let additions = run.succeeded && run.coverage == .complete ? run.newCandidateIDs.map { Set($0).count } : nil
        let summary = RecordedRun(runID: run.runID, receiptAt: recorded, succeeded: run.succeeded, coverage: run.coverage,
                                  newCandidates: additions, holds: run.holds, source: binding)
        let state: State
        if !run.succeeded { state = .failed }
        else if let additions { state = additions == 0 ? .successZero : .success }
        else { state = .incomplete }
        return (state, Accepted(summary: summary, listings: run.listingIDs))
    }

    private static func readBytes(_ handle: FileHandle, count: Int) -> Data? {
        var data = Data()
        do {
            while data.count < count {
                guard !Task.isCancelled, let part = try handle.read(upToCount: min(65_536, count - data.count)),
                      !part.isEmpty else { return nil }
                data.append(part)
            }
            return data
        } catch { return nil }
    }

    private static func openReceipt(_ path: String) -> (Int32, Int32) {
        let parts = path.split(separator: "/")
        guard let leaf = parts.last else { return (-1, EINVAL) }
        var dir = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { return (-1, errno) }
        for part in parts.dropLast() {
            let next = openat(dir, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            let error = errno
            close(dir)
            guard next >= 0 else { return (-1, error) }
            dir = next
        }
        defer { close(dir) }
        let fd = openat(dir, String(leaf), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        return (fd, errno)
    }

    private static func key(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }
    }
    private static func digest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func safePath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 4_096 && !path.contains("\0") && path.hasSuffix(".json") &&
        !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().contains {
            $0.isEmpty || $0 == "." || $0 == ".."
        }
    }
    private static func timestamp(_ text: String) -> Date? {
        // Foundation's permissive fallback can roll impossible dates (Feb 30,
        // 24:00) forward. Validate the literal calendar time before applying
        // the supplied UTC offset and fractional seconds.
        guard text.utf8.count <= 35, text.prefix(4) != "0000",
              text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])$"#,
                         options: .regularExpression) != nil,
              ISO8601.fastDate(String(text.prefix(19)) + "Z") != nil else { return nil }
        return ISO8601.date(text)
    }
    private static func readableName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        name.utf8.count <= 128 && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
    private static func validIDs(_ ids: [String]?) -> Bool {
        guard let ids else { return true }
        return ids.count <= 10_000 && ids.allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 256 && $0.trimmingCharacters(in: .whitespacesAndNewlines) == $0 &&
            !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }
    }
}
