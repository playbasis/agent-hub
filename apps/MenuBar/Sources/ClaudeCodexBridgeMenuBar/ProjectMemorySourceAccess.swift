import Foundation
import BridgeCore
import CryptoKit
import Darwin
import AppKit
import SwiftUI

/// Confirms an operator-approved reference without retaining its contents.
/// Finder reveal is not an assertion about bytes opened later by another app.
enum ProjectMemorySourceAccess {
    static func mayReveal(_ path: String, profile: ProjectProfile) -> Bool {
        verifiedData(path, profile: profile) != nil
    }

    /// Reuse the pinned-byte read, but retain no neighboring lines or text.
    static func hasPinnedLine(_ path: String, line: Int, profile: ProjectProfile) -> Bool {
        let plan = ProjectMemoryFreshnessSelection.plan(profile)
        let decision = (profile.memoryDecisions ?? []).enumerated().contains { index, item in
            plan.primaryIndices.contains(index) && item.source?.path == path && item.source?.line == line
        }
        guard (1...100_000).contains(line), decision,
              let data = verifiedData(path, profile: profile) else { return false }
        let lines = data.split(separator: 0x0A, maxSplits: line, omittingEmptySubsequences: false)
        guard line <= lines.count, let selected = String(bytes: lines[line - 1], encoding: .utf8) else { return false }
        return !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// This excerpt comes only from the exact bytes read and hashed on the
    /// same descriptor. Redaction is best-effort, not a confidentiality proof.
    static func excerpt(_ path: String, line: Int, profile: ProjectProfile) -> String? {
        let plan = ProjectMemoryFreshnessSelection.plan(profile)
        let decisions = (profile.memoryDecisions ?? []).enumerated().compactMap { plan.primaryIndices.contains($0.offset) ? $0.element : nil }
        guard line > 0, line <= 100_000,
              decisions.contains(where: { $0.source?.path == path && $0.source?.line == line }),
              let data = verifiedData(path, profile: profile), let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard line <= lines.count else { return nil }
        let start = max(0, line - 4), end = min(lines.count, line + 3)
        let excerpt = lines[start..<end].enumerated().map { index, value in
            "\(start + index + 1): \(value.prefix(200))\(value.count > 200 ? "…" : "")"
        }.joined(separator: "\n")
        return TraceRedactor.redact(excerpt, maximumCharacters: 1_600)
    }

    private static func verifiedData(_ path: String, profile: ProjectProfile) -> Data? {
        guard ProjectMemoryWidgetModel.safeLocalPath(path) == path else { return nil }
        let plan = ProjectMemoryFreshnessSelection.plan(profile)
        let decisions = (profile.memoryDecisions ?? []).enumerated().compactMap { plan.primaryIndices.contains($0.offset) ? $0.element : nil }
        let matches = decisions.filter { $0.source?.path == path }
        guard !matches.isEmpty, let digest = matches.first?.sourceDigest,
              digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              matches.allSatisfy({ $0.sourceDigest == digest }) else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        guard let canonical = realpath(parent, nil) else { return nil }
        defer { free(canonical) }
        guard parent == String(cString: canonical) else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, (attrs.st_mode & S_IFMT) == S_IFREG,
              attrs.st_size >= 0, attrs.st_size <= 4_194_304,
              let data = try? handle.read(upToCount: 4_194_305), data.count <= 4_194_304 else { return nil }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return actual == digest ? data : nil
    }
}

/// Delayed file operations may finish after parent selection changes even if
/// their local view state has not yet received its disappear callback.
enum ProjectMemorySourceCompletionPolicy {
    static func accepts(captured: ProjectProfile, active: ProjectProfile?, verified: ProjectProfile?, parentIsCurrent: Bool, ticket: UUID, currentTicket: UUID) -> Bool {
        parentIsCurrent && active == captured && verified == captured && ticket == currentTicket
    }
}

/// The timestamp is after the entire body returns, not an individual source's
/// check time. In particular, a two-source Search scan completes after both.
enum ProjectMemoryReadbackScan {
    static func capture<Value>(_ body: () -> Value, clock: () -> Date = Date.init) -> (Value, Date) {
        let value = body()
        return (value, clock())
    }
}

/// A cheap change hint, never proof that evidence is valid. Actual reads and
/// actions still validate pinned bytes. Nested inputs receive a bounded rescan.
enum ProjectMemorySourceChangeHint {
    static let pollSeconds: UInt64 = 5
    static let maxAge: TimeInterval = 300
    static func paths(_ profile: ProjectProfile) -> [String] {
        var paths = (profile.memoryDecisions ?? []).compactMap { $0.source?.path }
        paths += [profile.searchBrowserHandoff?.path, profile.searchAPISmoke?.path, profile.practiceSweepReadback?.path, profile.partnerImportEvidence?.feed.path].compactMap { $0 }
        paths += (profile.partnerImportEvidence?.ackSources ?? []).map(\.path)
        return Array(Set(paths)).sorted()
    }
    static func fingerprint(_ profile: ProjectProfile) -> [String] {
        fingerprint(paths: paths(profile))
    }
    static func fingerprint(paths: [String]) -> [String] {
        paths.map { path in
            var value = stat()
            guard lstat(path, &value) == 0 else { return "\(path):unavailable:\(errno)" }
            return "\(path):\(value.st_dev):\(value.st_ino):\(value.st_mode):\(value.st_size):\(value.st_mtimespec.tv_sec):\(value.st_mtimespec.tv_nsec):\(value.st_ctimespec.tv_sec):\(value.st_ctimespec.tv_nsec)"
        }
    }
    static func shouldRefresh(previous: [String], current: [String], elapsed: TimeInterval) -> Bool {
        previous != current || elapsed >= maxAge
    }
}

/// Keep the last same-profile observations visible while their replacement is
/// in flight; checking is explicit and is not a fresh evidence observation.
enum ProjectMemoryFreshnessDisplay {
    struct State {
        let reviews: [Int: [ProjectMemorySourceFreshness.Review]]
        let checking: Bool
        let showingPrevious: Bool
    }
    static func resolve(current: ProjectProfile, previous: ProjectProfile?, values: [Int: [ProjectMemorySourceFreshness.Review]]?, upToDate: Bool) -> State {
        let retained = previous == current ? values ?? [:] : [:]
        return State(reviews: retained, checking: !upToDate, showingPrevious: !upToDate && retained.values.contains { !$0.isEmpty })
    }
}

struct ProjectMemoryReadbackKey: Equatable, Sendable {
    var profile: ProjectProfile
    var activityRevision: UInt64
    var overviewRevision: Date
}
enum ProjectMemorySourceReadiness {
    static func canUse(path: String, key: ProjectMemoryReadbackKey, verifiedKey: ProjectMemoryReadbackKey?, verifiedPaths: Set<String>, freshnessKey: ProjectMemoryReadbackKey?, reviews: [Int: [ProjectMemorySourceFreshness.Review]]) -> Bool {
        guard verifiedKey == key, freshnessKey == key, verifiedPaths.contains(path) else { return false }
        let plan = ProjectMemoryFreshnessSelection.plan(key.profile)
        return (key.profile.memoryDecisions ?? []).enumerated().contains { index, decision in
            guard plan.primaryIndices.contains(index), decision.source?.path == path, let digest = decision.sourceDigest, let decisionKey = decision.decisionKey else { return false }
            return (reviews[index] ?? []).contains { $0.label == "Decision reference" && $0.decisionKey == decisionKey && $0.expectedDigest == digest && $0.state == .matchingBytes }
        }
    }
}
enum ProjectMemoryReadbackEvent: Sendable {
    enum Kind: Hashable, Sendable { case verified, practice, search, freshness, partner }
    case verified(Set<String>)
    case practice(PracticeReadbackDisplay?, Date)
    case search(SearchReadbackDisplay?, Date)
    case freshness([Int: [ProjectMemorySourceFreshness.Review]])
    case partner(PartnerImportDisplay?, Date)
    case incomplete(Kind, ProjectMemoryReadPool.Failure)
}

/// Main-actor-owned lifecycle. No state is mutated during View.body or onAppear.
@MainActor final class ProjectMemoryReadbackCoordinator {
    private var currentKey: ProjectMemoryReadbackKey?
    private var epoch = UUID()
    func begin(_ key: ProjectMemoryReadbackKey) -> UUID { currentKey = key; epoch = UUID(); return epoch }
    func accepts(key: ProjectMemoryReadbackKey, ticket: UUID, parentIsCurrent: Bool, taskCancelled: Bool, lifetime: UUID, currentLifetime: UUID) -> Bool {
        !taskCancelled && parentIsCurrent && currentKey == key && epoch == ticket && lifetime == currentLifetime
    }
    func invalidate() { currentKey = nil; epoch = UUID() }

    func run(key: ProjectMemoryReadbackKey, lifetime: UUID,
             currentLifetime: @escaping @MainActor () -> UUID,
             parentIsCurrent: @escaping @MainActor (ProjectMemoryReadbackKey) -> Bool,
             jobs: [@Sendable () async -> ProjectMemoryReadbackEvent],
             publish: @escaping @MainActor (ProjectMemoryReadbackEvent) -> Void) async {
        guard !Task.isCancelled, parentIsCurrent(key), currentLifetime() == lifetime else { return }
        let ticket = begin(key)
        await withTaskGroup(of: ProjectMemoryReadbackEvent.self) { group in
            for job in jobs { group.addTask { await job() } }
            for await value in group {
                guard accepts(key: key, ticket: ticket, parentIsCurrent: parentIsCurrent(key), taskCancelled: Task.isCancelled, lifetime: lifetime, currentLifetime: currentLifetime()) else { continue }
                publish(value)
            }
        }
    }
}
struct ProjectMemoryReadbackCache<Value> {
    let key: ProjectMemoryReadbackKey
    let value: Value
    let checkedAt: Date
}
struct ProjectMemoryReadbackPresentation<Value> {
    let value: Value?
    let checking: Bool
    let checkedAt: Date?
    static func resolve(current: ProjectMemoryReadbackKey, cache: ProjectMemoryReadbackCache<Value>?) -> Self {
        guard let cache, cache.key.profile == current.profile else { return Self(value: nil, checking: true, checkedAt: nil) }
        return Self(value: cache.value, checking: cache.key != current, checkedAt: cache.checkedAt)
    }
}

/// Selects only sources explicitly configured on this profile. The generic
/// observers have no pinned digest and are intentionally not promoted here.
enum ProjectMemoryFreshnessSelection {
    struct Plan: Sendable {
        var primaryIndices: Set<Int> = []
        var browserIndex: Int? = nil
        var apiIndex: Int? = nil
        var practiceIndex: Int? = nil
        var partnerIndex: Int? = nil
        var warnings: [String] = []
    }
    /// Pure binding validation; no source may be opened while planning.
    static func plan(_ profile: ProjectProfile) -> Plan {
        var result = Plan()
        let decisions = profile.memoryDecisions ?? []
        let project = profile.memoryProjectID ?? ""
        func index(_ binding: ProjectProfile.MemorySourceBinding?, kind: String? = nil) -> Int? {
            guard !project.isEmpty, project == project.trimmingCharacters(in: .whitespacesAndNewlines),
                  let binding, binding.projectID == project, !binding.decisionKey.isEmpty,
                  binding.decisionKey == binding.decisionKey.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            let found = decisions.enumerated().filter { $0.element.decisionKey == binding.decisionKey }
            guard found.count == 1, kind == nil || found[0].element.kind == kind else { return nil }
            if let kind, decisions.filter({ $0.kind == kind }).count != 1 { return nil }
            return found[0].offset
        }
        for (i, decision) in decisions.enumerated() where decision.source != nil || decision.sourceDigest != nil {
            let ambiguousDeliverable = ["searchDemo", "practiceIndependent"].contains(decision.kind) && decisions.filter { $0.kind == decision.kind }.count > 1
            if !ambiguousDeliverable, decision.source != nil, decision.sourceDigest != nil, index(decision.freshnessBinding) == i { result.primaryIndices.insert(i) }
            else if ambiguousDeliverable { result.warnings.append("Conflicting deliverable entries need review; their sources were not read.") }
            else { result.warnings.append("A decision reference has a missing, mismatched, or duplicate project/decision binding.") }
        }
        if let source = profile.searchBrowserHandoff {
            result.browserIndex = index(source.freshnessBinding, kind: "searchDemo")
            if result.browserIndex == nil { result.warnings.append("Search handoff binding needs review.") }
        }
        if let source = profile.searchAPISmoke {
            result.apiIndex = index(source.freshnessBinding, kind: "searchDemo")
            if result.apiIndex == nil { result.warnings.append("Search API smoke binding needs review.") }
        }
        if let source = profile.practiceSweepReadback {
            result.practiceIndex = index(source.freshnessBinding, kind: "practiceIndependent")
            if result.practiceIndex == nil { result.warnings.append("Practice readback binding needs review.") }
        }
        if let config = profile.partnerImportEvidence {
            func valid(_ source: ProjectProfile.PartnerImportSource) -> Bool {
                ProjectMemoryWidgetModel.safeLocalPath(source.path) == source.path && source.sourceDigest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
            }
            let expectedIndex = index(config.feed.freshnessBinding, kind: "partnerImport")
            let acknowledgements = config.ackSources ?? []
            let nonempty: (String) -> Bool = { !$0.isEmpty && $0.utf8.count <= 128 && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && !$0.contains("\n") && !$0.contains("\r") }
            if let expectedIndex, valid(config.feed), nonempty(config.expectedFeedStatus), nonempty(config.consumer), config.environment == "production",
               acknowledgements.count <= 8,
               acknowledgements.allSatisfy({ valid($0) && index($0.freshnessBinding, kind: "partnerImport") == expectedIndex }) {
                result.partnerIndex = expectedIndex
            } else { result.warnings.append("Partner feed or ACK candidate binding/configuration needs review; no partner evidence was read.") }
        }
        return result
    }
    static func sources(_ profile: ProjectProfile) -> [Int: [ProjectMemorySourceFreshness.Source]] {
        var result: [Int: [ProjectMemorySourceFreshness.Source]] = [:]
        let plan = self.plan(profile)
        let search = plan.browserIndex != nil || plan.apiIndex != nil ? SearchReadbackDisplay.read(profile) : nil
        func sourceDate(_ date: ProjectSourceObservation.ObservedDate) -> String {
            switch date {
            case .day(let year, let month, let day): return String(format: "%04d-%02d-%02d", year, month, day)
            case .timestamp(let instant):
                // Preserve exact second-level receipt times. For fractional
                // instants show only the UTC day, rather than rounding them.
                if instant.timeIntervalSince1970.rounded(.towardZero) == instant.timeIntervalSince1970 {
                    return ISO8601DateFormatter().string(from: instant)
                }
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian)
                f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd"
                return f.string(from: instant) + " UTC (date only)"
            }
        }
        for (index, decision) in (profile.memoryDecisions ?? []).enumerated() {
            guard let key = decision.decisionKey, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            var sources: [ProjectMemorySourceFreshness.Source] = []
            if plan.primaryIndices.contains(index), let reference = decision.source, let digest = decision.sourceDigest {
                sources.append(.init(decisionKey: key, label: "Decision reference", path: reference.path, expectedDigest: digest, recordedAt: decision.observedAt))
            }
            if decision.kind == "searchDemo" {
                if plan.browserIndex == index, let source = profile.searchBrowserHandoff {
                    let date = search?.browser?.state == .observed ? search?.browser?.observation.map { sourceDate($0.recordedDay) + " · " + $0.timeZone } : nil
                    sources.append(.init(decisionKey: key, label: "Search handoff", path: source.path, expectedDigest: source.sourceDigest, recordedAt: date, dateBasis: .source))
                }
                if plan.apiIndex == index, let source = profile.searchAPISmoke {
                    let date = search?.api?.state == .observed ? search?.api?.observation.map { sourceDate($0.observedAt) } : nil
                    sources.append(.init(decisionKey: key, label: "Search API smoke", path: source.path, expectedDigest: source.sourceDigest, recordedAt: date, dateBasis: .source))
                }
            }
            if plan.practiceIndex == index, decision.kind == "practiceIndependent", let source = profile.practiceSweepReadback {
                sources.append(.init(decisionKey: key, label: "Practice readback", path: source.path, expectedDigest: source.sourceDigest))
            }
            result[index] = sources
        }
        return result
    }
}

/// Only aggregates from the pinned source bytes reach the view; IDs and source
/// contents stay out of the presentation and no future schedule is inferred.
struct PracticeReadbackDisplay: Equatable, Sendable {
    enum State: Equatable, Sendable { case checking, observed, changed, missing, unreadable, incomplete }
    let state: State
    var observedAt: Date? = nil
    var sweeps: Int? = nil
    var uniqueListings: Int? = nil
    var candidates: Int? = nil
    var tasks: Int? = nil
    var holds: Int? = nil

    static func read(_ configuration: ProjectProfile.PracticeReadback, cutoff: Date? = ProjectOverviewDatedReplay.cutoff) -> Self {
        guard ProjectMemoryWidgetModel.safeLocalPath(configuration.path) == configuration.path,
              configuration.sourceDigest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { return .init(state: .unreadable) }
        let parent = (configuration.path as NSString).deletingLastPathComponent
        guard let canonical = realpath(parent, nil) else { return .init(state: errno == ENOENT ? .missing : .unreadable) }
        defer { free(canonical) }
        guard parent == String(cString: canonical) else { return .init(state: .unreadable) }
        let review = PracticeSweepReadback.review(.init(path: configuration.path))
        switch review.state {
        case .missing, .awaitingExpected, .missedExpected: return .init(state: .missing)
        case .unreadable: return .init(state: .unreadable)
        case .changed: return .init(state: .changed)
        case .observed:
            guard let candidate = review.candidate else { return .init(state: .unreadable) }
            guard candidate.digest == configuration.sourceDigest else { return .init(state: .changed) }
            if let cutoff, candidate.lastObservedAt.map({ $0 <= cutoff }) != true { return .init(state: .unreadable) }
            return .init(state: .observed, observedAt: candidate.lastObservedAt, sweeps: candidate.runs.count,
                         uniqueListings: candidate.uniqueShowCount, candidates: candidate.candidateIDs.count,
                         tasks: candidate.taskIDs.count, holds: candidate.holds)
        }
    }
}

/// Historical, separately pinned Search sources. No source text or path is
/// copied into the view; scope and requested artifact are operator supplied.
struct SearchReadbackDisplay: Equatable, Sendable {
    var checking: Bool = false
    var browser: SearchEvidenceReadback.Review<SearchEvidenceReadback.Desktop>? = nil
    var api: SearchEvidenceReadback.Review<SearchEvidenceReadback.APISmoke>? = nil

    static func read(_ profile: ProjectProfile, cutoff: Date? = ProjectOverviewDatedReplay.cutoff) -> Self {
        let plan = ProjectMemoryFreshnessSelection.plan(profile)
        func input(_ source: ProjectProfile.SearchSource) -> SearchEvidenceReadback.Source {
            .init(path: source.path, sha256: source.sourceDigest,
                  scope: .init(project: source.scopeProject, environment: source.scopeEnvironment, requestedArtifact: source.requestedArtifact))
        }
        let browser = plan.browserIndex == nil ? nil : profile.searchBrowserHandoff.map { SearchEvidenceReadback.desktop(input($0)) }
        let api = plan.apiIndex == nil ? nil : profile.searchAPISmoke.map { SearchEvidenceReadback.apiSmoke(input($0)) }
        let visibleBrowser = browser?.observation.map {
            ProjectOverviewDatedReplay.allows($0.recordedDay, zone: TimeZone(identifier: $0.timeZone) ?? profile.zone, asOf: cutoff)
        } ?? true
        let visibleAPI = api?.observation.map { ProjectOverviewDatedReplay.allows($0.observedAt, zone: profile.zone, asOf: cutoff) } ?? true
        return Self(browser: visibleBrowser ? browser : nil, api: visibleAPI ? api : nil)
    }
}

/// Sanitized projection only: never stores or renders revision IDs, source
/// paths, content digests, issuer labels, or source text in the UI.
struct PartnerImportDisplay: Equatable, Sendable {
    enum State: Equatable, Sendable { case checking, incomplete, result(PartnerImportEvidence.State) }
    let state: State
    var feedObservedAt: Date? = nil
    var sourceReportedTargetCount: Int? = nil
    var reportedAccepted: Int? = nil
    var reportedRejected: Int? = nil
    var ignoredNonTargetEntries: Int? = nil
    var ackRecordedAt: [Date] = []
    /// Cutoff captured before the scan; distinct from scan completion time.
    var asOf: Date? = nil
    static func read(_ profile: ProjectProfile, asOf: Date = ProjectOverviewDatedReplay.now) -> Self? {
        read(profile, asOf: asOf, inspect: inspect)
    }
    /// The injectable boundary keeps binding tests from opening any source.
    static func read(_ profile: ProjectProfile, asOf: Date, inspect: (ProjectProfile.PartnerImportConfiguration, Date) -> Self) -> Self? {
        guard ProjectMemoryFreshnessSelection.plan(profile).partnerIndex != nil, let config = profile.partnerImportEvidence else { return nil }
        return inspect(config, asOf)
    }
    private static func inspect(_ config: ProjectProfile.PartnerImportConfiguration, _ asOf: Date) -> Self {
        func source(_ item: ProjectProfile.PartnerImportSource) -> PartnerImportEvidence.ApprovedSource {
            .init(path: item.path, expectedDigest: item.sourceDigest)
        }
        let result = PartnerImportEvidence.review(feed: source(config.feed), expectedFeedStatus: config.expectedFeedStatus,
            consumer: config.consumer, environment: config.environment, ackSources: config.ackSources?.map(source), asOf: asOf)
        return present(result, asOf: asOf)
    }
    /// Future timestamps can help diagnose a source clock internally, but
    /// must not appear as evidence observed by this review's cutoff.
    static func present(_ result: PartnerImportEvidence.Review, asOf: Date) -> Self {
        let observed = result.feedObservedAt.flatMap { $0 <= asOf ? $0 : nil }
        return Self(state: .result(result.state), feedObservedAt: observed,
             sourceReportedTargetCount: observed != nil && result.feedDigest != nil &&
                !result.sourceReportedTargetRevisions.isEmpty ? result.sourceReportedTargetRevisions.count : nil,
             reportedAccepted: result.reportedAccepted, reportedRejected: result.reportedRejected,
             ignoredNonTargetEntries: result.ignoredNonTargetEntries,
             ackRecordedAt: result.ackRecordedAt.filter { $0 <= asOf }, asOf: asOf)
    }
}

@MainActor struct ProjectMemoryProfileSection: View {
    private struct Preview: Identifiable {
        let id = UUID()
        let text: String
    }
    private struct ContextSheet: Identifiable {
        let id = UUID()
        let packet: ProjectMemoryContextPreview.Packet
        let profile: ProjectProfile
        let decisionIndex: Int
    }
    private enum ContextActionResult: Sendable {
        case profileChanged, evidenceChanged, sourceUnavailable, copy, reveal(String)
    }
    let profile: ProjectProfile
    @Binding var presentation: ProjectOverviewPresentation
    let presentationProjectKey: String
    var activityRevision: UInt64 = 0
    var overviewRevision: Date = .distantPast
    /// Explicit profile reloads and a bounded source expiry are independent of activity polling.
    var sourceRefreshRevision: UInt64 = 0
    var jumpToChecks: (@MainActor () -> Void)? = nil
    var jumpToDeliverableEvidence: (@MainActor (String) -> Void)? = nil
    var isCurrentProfile: @MainActor (ProjectProfile) -> Bool = { _ in false }
    var isCurrentSourceRevision: @MainActor (UInt64) -> Bool = { _ in false }
    var isCurrentReadbackKey: @MainActor (ProjectMemoryReadbackKey) -> Bool = { _ in false }
    var isCurrentOverview: @MainActor (ProjectProfile, Date) -> Bool = { _, _ in false }
    var milestoneReturnKey: String? = nil
    var returnToMilestone: (@MainActor (String) -> Void)? = nil
    @State private var verified: (key: ProjectMemoryReadbackKey, paths: Set<String>)?
    @State private var error: String?
    @State private var preview: Preview?
    @State private var previewGeneration = UUID()
    @State private var revealGeneration = UUID()
    @State private var viewLifetime = UUID()
    @State private var readbackCoordinator = ProjectMemoryReadbackCoordinator()
    @State private var contextGeneration = UUID()
    @State private var activeProfile: ProjectProfile?
    @State private var contextSheet: ContextSheet?
    @State private var contextAction: UUID?
    @State private var contextActionError: String?
    @State private var contextWorking = false
    @State private var readback: ProjectMemoryReadbackCache<PracticeReadbackDisplay>?
    @State private var searchReadback: ProjectMemoryReadbackCache<SearchReadbackDisplay>?
    @State private var partnerReadback: ProjectMemoryReadbackCache<PartnerImportDisplay>?
    @State private var acceptance: ProjectMemoryReadbackCache<[String: ProjectMemoryAcceptance.Report]>?
    @State private var acceptanceAction: UUID?
    private static let acceptancePool = ProjectMemoryReadPool(capacity: 1)
    @State private var freshness: (key: ProjectMemoryReadbackKey, values: [Int: [ProjectMemorySourceFreshness.Review]])?
    @State private var readFailures: [ProjectMemoryReadbackEvent.Kind: (key: ProjectMemoryReadbackKey, reason: ProjectMemoryReadPool.Failure)] = [:]
    @State private var sourceEpoch = Date()

    private var sourceKey: ProjectMemoryReadbackKey {
        .init(profile: profile, activityRevision: sourceRefreshRevision, overviewRevision: sourceEpoch)
    }

    private func isCurrentSourceKey(_ key: ProjectMemoryReadbackKey) -> Bool {
        key == sourceKey && isCurrentProfile(key.profile) && isCurrentSourceRevision(key.activityRevision)
    }

    var body: some View {
        let bindingPlan = ProjectMemoryFreshnessSelection.plan(profile)
        let freshnessKey = sourceKey
        let overviewKey = ProjectMemoryReadbackKey(profile: profile, activityRevision: activityRevision, overviewRevision: overviewRevision)
        let paths = verified?.key == freshnessKey ? verified?.paths ?? [] : []
        let freshnessDisplay = ProjectMemoryFreshnessDisplay.resolve(current: profile, previous: freshness?.key.profile, values: freshness?.values, upToDate: freshness?.key == freshnessKey)
        let currentFreshness = freshnessDisplay.reviews
        let practicePresentation = ProjectMemoryReadbackPresentation.resolve(current: freshnessKey, cache: readback)
        let searchPresentation = ProjectMemoryReadbackPresentation.resolve(current: freshnessKey, cache: searchReadback)
        let partnerPresentation = ProjectMemoryReadbackPresentation.resolve(current: freshnessKey, cache: partnerReadback)
        func failure(_ kind: ProjectMemoryReadbackEvent.Kind) -> ProjectMemoryReadPool.Failure? {
            guard let value = readFailures[kind], value.key == freshnessKey else { return nil }
            return value.reason
        }
        return VStack(alignment: .leading, spacing: 8) {
            ProjectMemoryDecisionWidget(model: .from(profile: profile, availablePaths: paths, checking: (verified?.key != freshnessKey && failure(.verified) == nil) || (freshness?.key != freshnessKey && failure(.freshness) == nil), sourceChecks: currentFreshness, boundPrimaryIndices: bindingPlan.primaryIndices, freshnessIsCurrent: freshness?.key == freshnessKey && failure(.freshness) == nil && failure(.verified) == nil,
                                                     acceptance: Self.currentAcceptance(acceptance, key: freshnessKey)),
                                        practiceReadback: bindingPlan.practiceIndex == nil ? nil : (practicePresentation.value ?? .init(state: failure(.practice) == nil ? .checking : .incomplete)),
                                        practiceTimeZone: profile.timeZone,
                                        searchReadback: bindingPlan.browserIndex == nil && bindingPlan.apiIndex == nil ? nil : (searchPresentation.value ?? .init(checking: failure(.search) == nil)),
                                        partnerReadback: bindingPlan.partnerIndex == nil ? nil : (partnerPresentation.value ?? .init(state: failure(.partner) == nil ? .checking : .incomplete)),
                                        partnerDecisionIndex: bindingPlan.partnerIndex,
                                        practiceCheck: .init(checking: practicePresentation.checking, checkedAt: practicePresentation.checkedAt, failure: failure(.practice)),
                                        searchCheck: .init(checking: searchPresentation.checking, checkedAt: searchPresentation.checkedAt, kind: .searchScan, failure: failure(.search)),
                                        partnerCheck: .init(checking: partnerPresentation.checking, checkedAt: partnerPresentation.checkedAt, kind: .partnerScan, failure: failure(.partner)),
                                        bindingWarnings: bindingPlan.warnings,
                                        jumpToChecks: jumpToChecks,
                                        jumpToDeliverableEvidence: jumpToDeliverableEvidence,
                                        evidenceExpanded: { key in presentation.evidenceExpanded(project: presentationProjectKey, decisionKey: key) },
                                        setEvidenceExpanded: { key, expanded in presentation.setEvidenceExpanded(expanded, project: presentationProjectKey, decisionKey: key) },
                                        previewSource: { path, line in
                let captured = profile, capturedKey = freshnessKey, ticket = UUID()
                previewGeneration = ticket
                Task { @MainActor in
                    guard ProjectMemorySourceCompletionPolicy.accepts(captured: captured, active: activeProfile, verified: verified?.key.profile,
                        parentIsCurrent: isCurrentSourceKey(capturedKey), ticket: ticket, currentTicket: previewGeneration),
                          failure(.verified) == nil, failure(.freshness) == nil,
                          ProjectMemorySourceReadiness.canUse(path: path, key: capturedKey, verifiedKey: verified?.key, verifiedPaths: verified?.paths ?? [], freshnessKey: freshness?.key, reviews: freshness?.values ?? [:]) else { return }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        let text = ProjectMemorySourceAccess.excerpt(path, line: line, profile: captured)
                        return (text, text != nil || ProjectMemorySourceAccess.mayReveal(path, profile: captured))
                    }
                    guard ProjectMemorySourceCompletionPolicy.accepts(captured: captured, active: activeProfile, verified: verified?.key.profile,
                        parentIsCurrent: isCurrentSourceKey(capturedKey), ticket: ticket, currentTicket: previewGeneration),
                          failure(.verified) == nil, failure(.freshness) == nil,
                          ProjectMemorySourceReadiness.canUse(path: path, key: capturedKey, verifiedKey: verified?.key, verifiedPaths: verified?.paths ?? [], freshnessKey: freshness?.key, reviews: freshness?.values ?? [:]) else { return }
                    guard case let .success((text, stillValid)) = result else {
                        error = "Reference check incomplete; try again after current reads finish."
                        return
                    }
                    guard let text else {
                        if !stillValid { verified?.paths.remove(path) }
                        error = "Reference changed, is unavailable, or cannot be previewed as text."
                        return
                    }
                    error = nil
                    preview = Preview(text: text)
                }
            }, prepareContext: { index in
                let captured = profile, ticket = UUID()
                contextGeneration = ticket
                contextAction = nil; contextActionError = nil
                contextWorking = true
                Task { @MainActor in
                    guard activeProfile == captured, isCurrentProfile(captured), contextGeneration == ticket else {
                        if contextGeneration == ticket { contextWorking = false }
                        return
                    }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        guard ProjectMemoryContextPreview.profileIsCurrent(captured) else { return nil as ProjectMemoryContextPreview.Packet? }
                        let packet = ProjectMemoryContextPreview.make(profile: captured, index: index, now: ProjectOverviewDatedReplay.now)
                        return ProjectMemoryContextPreview.profileIsCurrent(captured) ? packet : nil
                    }
                    guard activeProfile == captured, isCurrentProfile(captured), contextGeneration == ticket else { return }
                    contextWorking = false
                    guard case let .success(packet) = result else { error = "Decision context read incomplete; try again after current reads finish."; return }
                    guard let packet else { error = "Couldn't prepare the selected decision context. Refresh the project if its profile changed."; return }
                    error = nil
                    contextSheet = ContextSheet(packet: packet, profile: captured, decisionIndex: index)
                }
            }, revealAcceptance: { decisionKey, citation in
                revealAcceptanceReceipt(citation, decisionKey: decisionKey, key: freshnessKey)
            }, savedAssumptions: { decisionKey in
                ProjectMemoryAssumptionsSection(key: overviewKey, decisionKey: decisionKey, isCurrent: isCurrentReadbackKey)
            }, promotionBaseline: { decisionKey in
                ProjectMemoryPromotionBaselineSection(profile: profile, decisionKey: decisionKey,
                    overviewRevision: overviewRevision, isCurrent: isCurrentOverview)
            }, partnerFeedEvidence: { decisionKey in
                ProjectMemoryPartnerFeedEvidenceButton(key: overviewKey, decisionKey: decisionKey, isCurrent: isCurrentOverview)
            }, milestoneReturnKey: milestoneReturnKey, returnToMilestone: returnToMilestone) { path in
                let captured = profile, capturedKey = freshnessKey, ticket = UUID()
                revealGeneration = ticket
                Task { @MainActor in
                    guard ProjectMemorySourceCompletionPolicy.accepts(captured: captured, active: activeProfile, verified: verified?.key.profile,
                        parentIsCurrent: isCurrentSourceKey(capturedKey), ticket: ticket, currentTicket: revealGeneration),
                          failure(.verified) == nil, failure(.freshness) == nil,
                          ProjectMemorySourceReadiness.canUse(path: path, key: capturedKey, verifiedKey: verified?.key, verifiedPaths: verified?.paths ?? [], freshnessKey: freshness?.key, reviews: freshness?.values ?? [:]) else { return }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        ProjectMemorySourceAccess.mayReveal(path, profile: captured)
                    }
                    guard ProjectMemorySourceCompletionPolicy.accepts(captured: captured, active: activeProfile, verified: verified?.key.profile,
                        parentIsCurrent: isCurrentSourceKey(capturedKey), ticket: ticket, currentTicket: revealGeneration),
                          failure(.verified) == nil, failure(.freshness) == nil,
                          ProjectMemorySourceReadiness.canUse(path: path, key: capturedKey, verifiedKey: verified?.key, verifiedPaths: verified?.paths ?? [], freshnessKey: freshness?.key, reviews: freshness?.values ?? [:]) else { return }
                    guard case let .success(valid) = result else { error = "Reference check incomplete; try again after current reads finish."; return }
                    guard valid else {
                        verified?.paths.remove(path)
                        error = "Source changed or is unavailable. Review its configured digest before revealing it."
                        return
                    }
                    error = nil
                    ProjectOverviewFileAction.reveal(path)
                }
            }
            if let reason = failure(.freshness) {
                Text("Source freshness incomplete (\(ProjectMemoryReadbackCheck.reason(reason))); previous checks may be stale.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
            } else if freshnessDisplay.checking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(freshnessDisplay.showingPrevious ? "Checking sources… Previous source checks remain visible until refreshed." : "Checking sources… Freshness is not yet known.")
                }
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
                .accessibilityElement(children: .combine)
            }
            if let reason = failure(.verified) { Text("Reference verification incomplete (\(ProjectMemoryReadbackCheck.reason(reason))).").font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            if contextWorking { Text("Preparing decision context…").font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary) }
            if let error { Text(error).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning) }
            if !(profile.reviewedDecisionChanges ?? []).isEmpty {
                ProjectMemoryReviewedChangesSection(key: overviewKey, isCurrent: isCurrentReadbackKey)
                    .id(presentationProjectKey)
            }
            if !ProjectMemoryDocumentSection.choices(profile).isEmpty {
                ProjectMemoryDocumentSection(profile: profile, isCurrent: isCurrentProfile)
                    .id(presentationProjectKey)
            }
        }
        .sheet(item: $preview) { item in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Local reference").font(BridgeFont.heading)
                    Spacer()
                    Button("Done") { preview = nil }.keyboardShortcut(.cancelAction)
                }
                Text("The file matched its saved fingerprint when read. Its claims are not independently verified. Secret masking is best effort.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                ScrollView {
                    Text(item.text).font(.system(.body, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(20)
             .frame(minWidth: 520, idealWidth: 640, maxWidth: 680, minHeight: 300, idealHeight: 360, maxHeight: 520)
        }
        .sheet(item: $contextSheet) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text("Decision context preview").font(BridgeFont.heading)
                Text("Review before copying. Redaction is best effort; the system clipboard may retain this text. No provider is contacted.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.packet.text).textSelection(.enabled).font(.system(.body, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !item.packet.citations.isEmpty {
                            DisclosureGroup("Local evidence links") {
                                ForEach(item.packet.citations) { citation in
                                    Button {
                                        useContext(item, citation: citation)
                                    } label: {
                                        Label("\(citation.id) · \(citation.relativePath)", systemImage: "doc")
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    .buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                                    .disabled(contextAction != nil)
                                    .accessibilityHint(ProjectOverviewFileAction.wording(live: "Rechecks the saved file fingerprint, then reveals it in Finder.", replay: "Opens the checked historical source."))
                                    .accessibilityIdentifier("bridge.project.context.evidence." + citation.id)
                                }
                            }.font(BridgeFont.caption)
                        }
                    }
                }
                if let contextActionError {
                    Text(contextActionError).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { contextSheet = nil }.keyboardShortcut(.cancelAction)
                    Button("Copy context") { useContext(item) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(contextAction != nil)
                }
            }.padding(20).frame(minWidth: 620, minHeight: 420)
        }
        .task(id: freshnessKey) { @MainActor in
            let key = freshnessKey
            guard !Task.isCancelled, isCurrentSourceKey(key) else { return }
            activeProfile = key.profile
            let lifetime = viewLifetime
            let plan = ProjectMemoryFreshnessSelection.plan(key.profile)
            let jobs: [@Sendable () async -> ProjectMemoryReadbackEvent] = [
                {
                    if plan.primaryIndices.isEmpty { return .verified([]) }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        Set((key.profile.memoryDecisions ?? []).compactMap { $0.source?.path }.filter { ProjectMemorySourceAccess.mayReveal($0, profile: key.profile) })
                    }
                    switch result { case .success(let paths): return .verified(paths); case .incomplete(let reason): return .incomplete(.verified, reason) }
                },
                {
                    if plan.practiceIndex == nil { return .practice(nil, Date()) }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        ProjectMemoryReadbackScan.capture({ plan.practiceIndex == nil ? nil : key.profile.practiceSweepReadback.map { PracticeReadbackDisplay.read($0) } })
                    }
                    switch result { case .success(let pair): return .practice(pair.0, pair.1); case .incomplete(let reason): return .incomplete(.practice, reason) }
                },
                {
                    if plan.browserIndex == nil && plan.apiIndex == nil { return .search(nil, Date()) }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        ProjectMemoryReadbackScan.capture({ plan.browserIndex == nil && plan.apiIndex == nil ? nil : SearchReadbackDisplay.read(key.profile) })
                    }
                    switch result { case .success(let pair): return .search(pair.0, pair.1); case .incomplete(let reason): return .incomplete(.search, reason) }
                },
                {
                    if plan.primaryIndices.isEmpty && plan.browserIndex == nil && plan.apiIndex == nil && plan.practiceIndex == nil { return .freshness([:]) }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        ProjectMemoryFreshnessSelection.sources(key.profile).mapValues { sources in sources.map { ProjectMemorySourceFreshness.inspect($0) } }
                    }
                    switch result { case .success(let values): return .freshness(values); case .incomplete(let reason): return .incomplete(.freshness, reason) }
                },
                {
                    if plan.partnerIndex == nil { return .partner(nil, Date()) }
                    let result = await ProjectMemoryReadPool.shared.perform {
                        ProjectMemoryReadbackScan.capture({ PartnerImportDisplay.read(key.profile) })
                    }
                    switch result { case .success(let pair): return .partner(pair.0, pair.1); case .incomplete(let reason): return .incomplete(.partner, reason) }
                }
            ]
            await readbackCoordinator.run(key: key, lifetime: lifetime, currentLifetime: { viewLifetime }, parentIsCurrent: isCurrentSourceKey, jobs: jobs) { event in
                applyReadbackEvent(event, key: key)
            }
        }
        .task(id: profile) { @MainActor in
            let captured = profile
            var previous = await Task.detached(priority: .utility) { ProjectMemorySourceChangeHint.fingerprint(captured) }.value
            var lastRefresh = Date()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: ProjectMemorySourceChangeHint.pollSeconds * 1_000_000_000) }
                catch { return }
                let current = await Task.detached(priority: .utility) { ProjectMemorySourceChangeHint.fingerprint(captured) }.value
                guard !Task.isCancelled, isCurrentProfile(captured) else { return }
                let now = Date()
                if ProjectMemorySourceChangeHint.shouldRefresh(previous: previous, current: current, elapsed: now.timeIntervalSince(lastRefresh)) {
                    previous = current; lastRefresh = now; sourceEpoch = now
                }
            }
        }
        .task(id: freshnessKey) { @MainActor in
            guard let approvals = freshnessKey.profile.decisionAcceptance, !approvals.isEmpty,
                  !Task.isCancelled, isCurrentSourceKey(freshnessKey) else { return }
            let lifetime = viewLifetime
            let captured = ProjectOverviewDatedReplay.now
            let result = await Self.acceptancePool.perform { () -> [String: ProjectMemoryAcceptance.Report]? in
                guard ProjectMemoryContextPreview.profileIsCurrent(freshnessKey.profile) else { return nil }
                var reports: [String: ProjectMemoryAcceptance.Report] = [:]
                for approval in approvals {
                    reports[approval.decisionKey] = ProjectMemoryAcceptance.inspect(
                        profile: freshnessKey.profile, decisionKey: approval.decisionKey, asOf: captured)
                }
                return ProjectMemoryContextPreview.profileIsCurrent(freshnessKey.profile) ? reports : nil
            }
            guard !Task.isCancelled, lifetime == viewLifetime, isCurrentSourceKey(freshnessKey) else { return }
            guard case let .success(reports?) = result else { acceptance = nil; return }
            acceptance = .init(key: freshnessKey, value: reports, checkedAt: captured)
            // Expire even when no telemetry arrives to trigger the next snapshot.
            if !ProjectOverviewDatedReplay.isRequested,
               let zone = freshnessKey.profile.timeZone.flatMap(TimeZone.init(identifier:)) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                if let end = calendar.dateInterval(of: .day, for: captured)?.end {
                    let seconds = max(0, end.timeIntervalSinceNow)
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    if !Task.isCancelled, lifetime == viewLifetime, acceptance?.key == freshnessKey { acceptance = nil }
                }
            }
        }
        .onChange(of: profile) { _ in
            preview = nil; previewGeneration = UUID(); revealGeneration = UUID()
            contextSheet = nil; contextGeneration = UUID(); contextWorking = false
            contextAction = nil; contextActionError = nil
            acceptanceAction = nil
        }
        .onDisappear {
            readbackCoordinator.invalidate(); viewLifetime = UUID(); activeProfile = nil; verified = nil; preview = nil; previewGeneration = UUID(); revealGeneration = UUID(); freshness = nil; readback = nil; searchReadback = nil; partnerReadback = nil; readFailures = [:]
            contextSheet = nil; contextGeneration = UUID(); contextWorking = false
            contextAction = nil; contextActionError = nil
            acceptance = nil; acceptanceAction = nil
        }
    }

    static func currentAcceptance(_ cache: ProjectMemoryReadbackCache<[String: ProjectMemoryAcceptance.Report]>?,
                                  key: ProjectMemoryReadbackKey, now: Date = Date()) -> [String: ProjectMemoryAcceptance.Report] {
        guard let cache, cache.key == key, cache.checkedAt <= now,
              let zone = key.profile.timeZone.flatMap(TimeZone.init(identifier:)) else { return [:] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.isDate(cache.checkedAt, inSameDayAs: now) ? cache.value : [:]
    }

    @MainActor private func revealAcceptanceReceipt(_ citation: ProjectMemoryAcceptance.Citation, decisionKey: String,
                                                    key: ProjectMemoryReadbackKey) {
        guard isCurrentSourceKey(key), acceptanceAction == nil,
              Self.currentAcceptance(acceptance, key: key)[decisionKey]?.evidence.contains(citation) == true else { return }
        let ticket = UUID(), lifetime = viewLifetime
        acceptanceAction = ticket
        Task { @MainActor in
            let result = await Self.acceptancePool.perform {
                ProjectMemoryContextPreview.profileIsCurrent(key.profile) &&
                ProjectMemoryAcceptance.mayReveal(citation, in: key.profile, decisionKey: decisionKey) &&
                ProjectMemoryContextPreview.profileIsCurrent(key.profile)
            }
            guard ticket == acceptanceAction else { return }
            acceptanceAction = nil
            guard lifetime == viewLifetime, isCurrentSourceKey(key),
                  Self.currentAcceptance(acceptance, key: key)[decisionKey]?.evidence.contains(citation) == true else { return }
            guard case .success(true) = result else {
                // Never keep a positive result after a failed recheck.
                acceptance = nil
                error = "Acceptance evidence changed or could not be checked. Refresh before revealing it."
                return
            }
            error = nil
            ProjectOverviewFileAction.reveal(citation.pin.path)
        }
    }

    @MainActor private func useContext(_ item: ContextSheet, citation: ProjectMemoryContextPreview.Citation? = nil) {
        guard contextSheet?.id == item.id, contextAction == nil, activeProfile == item.profile,
              isCurrentProfile(item.profile) else { return }
        let id = UUID()
        contextAction = id; contextActionError = nil
        Task { @MainActor in
            let result = await ProjectMemoryReadPool.shared.perform { () -> ContextActionResult in
                guard ProjectMemoryContextPreview.profileIsCurrent(item.profile) else { return .profileChanged }
                guard let citation else {
                    guard let fresh = ProjectMemoryContextPreview.make(profile: item.profile, index: item.decisionIndex, now: ProjectOverviewDatedReplay.now),
                          item.packet.sameReviewedContent(as: fresh) else { return .evidenceChanged }
                    return ProjectMemoryContextPreview.profileIsCurrent(item.profile) ? .copy : .profileChanged
                }
                guard let path = ProjectMemoryContextPreview.revealPath(citation, in: item.packet, profile: item.profile) else {
                    return .sourceUnavailable
                }
                return ProjectMemoryContextPreview.profileIsCurrent(item.profile) ? .reveal(path) : .profileChanged
            }
            guard contextAction == id else { return }
            contextAction = nil
            guard contextSheet?.id == item.id, activeProfile == item.profile, isCurrentProfile(item.profile) else { return }
            switch result {
            case .incomplete:
                contextActionError = "The local recheck did not finish. Please try again."
            case .success(.profileChanged):
                contextSheet = nil
                error = "The project profile changed. Refresh the project and reopen the decision context."
            case .success(.evidenceChanged):
                contextActionError = "This decision’s context changed. Reopen the preview before copying."
            case .success(.sourceUnavailable):
                contextActionError = "That reference changed or could not be verified. Reopen the decision context to refresh its links."
            case .success(.copy):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.packet.text, forType: .string)
                contextSheet = nil
            case .success(.reveal(let path)):
                ProjectOverviewFileAction.reveal(path)
            }
        }
    }

    /// Keep all @State dictionary mutation in a synchronous main-actor method;
    /// no inout access may span the async coordinator call.
    private func applyReadbackEvent(_ event: ProjectMemoryReadbackEvent, key: ProjectMemoryReadbackKey) {
        switch event {
        case .verified(let paths): readFailures.removeValue(forKey: .verified); verified = (key, paths)
        case .practice(let value, let checkedAt): readFailures.removeValue(forKey: .practice); readback = value.map { .init(key: key, value: $0, checkedAt: checkedAt) }
        case .search(let value, let checkedAt): readFailures.removeValue(forKey: .search); searchReadback = value.map { .init(key: key, value: $0, checkedAt: checkedAt) }
        case .partner(let value, let checkedAt): readFailures.removeValue(forKey: .partner); partnerReadback = value.map { .init(key: key, value: $0, checkedAt: checkedAt) }
        case .freshness(let values): readFailures.removeValue(forKey: .freshness); freshness = (key, values)
        case .incomplete(let kind, let reason):
            readFailures[kind] = (key, reason)
            if kind == .verified { verified = nil }
        }
    }
}
