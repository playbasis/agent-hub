import Foundation
import CryptoKit
import Darwin

/// Narrow adapters for two explicitly pinned local Search receipts. These read
/// no network and do not authenticate the author, approve a release, infer the
/// current artifact, or treat an API response as a user-interface acceptance.
public enum SearchEvidenceReadback {
    public enum State: Equatable, Sendable { case observed, changed, missing, unreadable }
    public enum ReportedCheck: Equatable, Sendable { case reportedPass, unknown }
    public enum ArtifactRelation: Equatable, Sendable { case unrecorded }
    public enum RecordedEnvironment: Equatable, Sendable { case localIsolated, unrecorded }

    /// Scope and requested artifact are supplied by the operator; they are not
    /// authenticated by either source. A source base is never a tested head.
    public struct Scope: Equatable, Sendable {
        public let project: String
        public let environment: String
        public let requestedArtifact: String?
        public init(project: String, environment: String, requestedArtifact: String? = nil) {
            self.project = project; self.environment = environment; self.requestedArtifact = requestedArtifact
        }
    }
    public struct Source: Equatable, Sendable {
        public let path: String
        public let sha256: String
        public let scope: Scope
        public init(path: String, sha256: String, scope: Scope) {
            self.path = path; self.sha256 = sha256; self.scope = scope
        }
    }
    public struct Desktop: Equatable, Sendable {
        public let scope: Scope
        public let recordedDay: ProjectSourceObservation.ObservedDate
        public let timeZone: String
        public let recordedEnvironment: RecordedEnvironment
        /// The handoff describes a historical local browser journey but does
        /// not pin a viewport, so it cannot independently establish desktop.
        public let browserJourney: ReportedCheck
        public let desktop: ReportedCheck
        public let phone: ReportedCheck
        public let testedArtifact: ArtifactRelation
    }
    public struct APISmoke: Equatable, Sendable {
        public let scope: Scope
        public let observedAt: ProjectSourceObservation.ObservedDate
        public let apiVersion: String
        public let recordedEnvironment: RecordedEnvironment
        public let openAPIStatus: Int
        public let feedStatus: Int
        public let catalogStatus: Int
        /// Number recorded in this first-page shape; not a complete inventory.
        public let firstPageRecordCount: Int
        public let testedArtifact: ArtifactRelation
        public let uiAcceptance: ReportedCheck
    }
    public struct Review<Value: Equatable & Sendable>: Equatable, Sendable {
        public let state: State
        public let observation: Value?
    }

    /// Maps only the known compact handoff shape. A matching, pinned sentence
    /// is still only an author's historical report, not a fresh browser test.
    public static func desktop(_ source: Source) -> Review<Desktop> {
        switch bytes(source) {
        case .failure(let status): return .init(state: status, observation: nil)
        case .success(let data):
            guard let raw = try? JSONDecoder().decode(DesktopSource.self, from: data),
                  raw.task == "Local ChatKit read-only partner catalog takeover",
                  let date = dateAndZone(raw.date) else { return .init(state: .unreadable, observation: nil) }
            let pattern = #"^AI-disabled isolated local runtime: [A-Za-z ]+ search returned two current cards; details opened and Save showed Saved\. No live map/geocoder check\.$"#
            let browser: ReportedCheck = raw.verification.browser.range(of: pattern, options: .regularExpression) != nil ? .reportedPass : .unknown
            return .init(state: .observed, observation: .init(scope: source.scope, recordedDay: date.day, timeZone: date.zone, recordedEnvironment: browser == .reportedPass ? .localIsolated : .unrecorded,
                browserJourney: browser, desktop: .unknown, phone: .unknown, testedArtifact: .unrecorded))
        }
    }

    /// Reports only status codes and page count present in the GET receipt.
    public static func apiSmoke(_ source: Source) -> Review<APISmoke> {
        switch bytes(source) {
        case .failure(let status): return .init(state: status, observation: nil)
        case .success(let data):
            guard let raw = try? JSONDecoder().decode(APISource.self, from: data), raw.method == "GET",
                  raw.utc.hasSuffix("Z"), let observed = ProjectSourceObservation.ObservedDate.parse(raw.utc),
                  case .timestamp = observed, raw.apiVersion.range(of: #"^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$"#, options: .regularExpression) != nil,
                  [raw.openapi, raw.feed, raw.catalogFirstPage].allSatisfy({ (100...599).contains($0.status) && validDigest($0.sha256) && $0.ms.isFinite && $0.ms >= 0 }),
                  (0...100_000).contains(raw.catalogPageShape.data) else { return .init(state: .unreadable, observation: nil) }
            return .init(state: .observed, observation: .init(scope: source.scope, observedAt: observed,
                apiVersion: raw.apiVersion, recordedEnvironment: .unrecorded, openAPIStatus: raw.openapi.status, feedStatus: raw.feed.status,
                catalogStatus: raw.catalogFirstPage.status, firstPageRecordCount: raw.catalogPageShape.data,
                testedArtifact: .unrecorded, uiAcceptance: .unknown))
        }
    }

    private struct DesktopSource: Decodable {
        struct Verification: Decodable { let browser: String }
        let task: String, date: String
        let verification: Verification
    }
    private struct APISource: Decodable {
        struct Check: Decodable { let status: Int, sha256: String; let ms: Double }
        struct Shape: Decodable { let data: Int }
        let utc: String, method: String, apiVersion: String
        let openapi: Check, feed: Check, catalogFirstPage: Check
        let catalogPageShape: Shape
    }
    private enum ReadResult { case success(Data), failure(State) }
    private static func bytes(_ source: Source) -> ReadResult {
        let path = source.path
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("://"),
              !components.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              validDigest(source.sha256), nonempty(source.scope.project), nonempty(source.scope.environment),
              source.scope.requestedArtifact.map(nonempty) ?? true else { return .failure(.unreadable) }
        let parent = (path as NSString).deletingLastPathComponent
        guard let resolved = realpath(parent, nil) else { return .failure(errno == ENOENT ? .missing : .unreadable) }
        defer { free(resolved) }
        guard parent == String(cString: resolved) else { return .failure(.unreadable) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return .failure(errno == ENOENT ? .missing : .unreadable) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size >= 0, before.st_size <= 1_048_576,
              let data = try? handle.read(upToCount: 1_048_577), data.count == Int(before.st_size),
              fstat(fd, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { return .failure(.unreadable) }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return actual == source.sha256 ? .success(data) : .failure(.changed)
    }
    private static func dateAndZone(_ text: String) -> (day: ProjectSourceObservation.ObservedDate, zone: String)? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, let day = ProjectSourceObservation.ObservedDate.parse(String(parts[0])),
              case .day = day, TimeZone(identifier: String(parts[1])) != nil else { return nil }
        return (day, String(parts[1]))
    }
    private static func nonempty(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func validDigest(_ value: String) -> Bool {
        value.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil
    }
}
