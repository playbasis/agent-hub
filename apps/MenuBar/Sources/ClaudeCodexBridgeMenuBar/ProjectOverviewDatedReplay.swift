import Foundation
import BridgeCore

/// A local fixture boundary for the dated comparison, not a way to time
/// travel the live profile. The recorder and facilitator freeze both arms.
enum ProjectOverviewDatedReplay {
    struct Pin: Codable, Equatable, Sendable {
        let path: String
        let sha256: String
    }
    struct Input: Codable, Sendable {
        let schema: String
        let cutoff: String
        let profile: Pin
        let activity: Pin
        let sources: [Pin]
        let register: Pin?
    }
    struct Checkpoint: Sendable {
        let cutoff: Date
        let manifest: Input

        /// Recheck the inputs that give a citation its meaning. A post-launch
        /// replacement of the register/profile is not the frozen checkpoint.
        func contextInputsMatch() -> Bool {
            ([manifest.profile, manifest.activity] + [manifest.register].compactMap { $0 })
                .allSatisfy(ProjectOverviewDatedReplay.matchesPin)
        }

        /// A profile must already have been curated for the checkpoint.
        /// Refuse later dated assertions or out-of-scope dynamic feeds
        /// instead of rendering just the parts that happen to parse.
        func accepts(_ profile: ProjectProfile) -> Bool {
            let sources = Set(manifest.sources.map(\.path))
            func known(_ source: ProjectProfile.Source?) -> Bool { source.map { sources.contains($0.path) } ?? false }
            func observed(_ date: String) -> Bool {
                ProjectProfile.date(date, in: profile.zone).map { $0 <= cutoff } ?? false
            }
            // These sections depend on active work, non-bitemporal aliases,
            // or scopes not included in the production/feed pilot replay.
            guard (profile.worktrees ?? []).isEmpty, (profile.editorial ?? []).isEmpty,
                  (profile.costContext ?? []).isEmpty, (profile.historyAliases ?? []).isEmpty,
                  (profile.sessionAliases ?? []).isEmpty, (profile.recurringRuns ?? []).isEmpty,
                  (profile.transcriptApprovals ?? []).isEmpty, (profile.documentApprovals ?? []).isEmpty,
                  (profile.reviewedDecisionChanges ?? []).isEmpty, (profile.decisionAcceptance ?? []).isEmpty,
                  (profile.milestoneEvidenceLinks ?? []).isEmpty, profile.showcase == nil, profile.handover == nil,
                  profile.memoryRegisterPath == manifest.register?.path,
                  profile.timeZone.flatMap(TimeZone.init(identifier:)) != nil,
                  profile.production.allSatisfy({ known($0.source) && observed($0.observedAt) }),
                  (profile.facts ?? []).allSatisfy({ known($0.source) && observed($0.observedAt) }),
                  (profile.risks ?? []).allSatisfy({ known($0.source) && observed($0.observedAt) }),
                  (profile.events ?? []).allSatisfy({ known($0.source) && observed($0.date) }),
                  (profile.stages ?? []).allSatisfy({ known($0.source) && $0.observedAt.map(observed) == true }),
                  (profile.milestones ?? []).allSatisfy({ known($0.source) }),
                  (profile.memoryDecisions ?? []).allSatisfy({ known($0.source) && observed($0.observedAt) }),
                  (profile.sourceObservers ?? []).allSatisfy({ sources.contains($0.path) }),
                  [profile.practiceSweepReadback?.path, profile.searchBrowserHandoff?.path, profile.searchAPISmoke?.path]
                    .compactMap({ $0 }).allSatisfy(sources.contains) else { return false }
            if let partner = profile.partnerImportEvidence {
                guard sources.contains(partner.feed.path),
                      (partner.ackSources ?? []).allSatisfy({ sources.contains($0.path) }) else { return false }
            }
            return true
        }

        func verifiedProfile() -> ProjectProfile? {
            guard let bytes = ProjectOverviewDatedReplay.readManifest(manifest.profile.path),
                  TraceCrypto.digest(bytes) == manifest.profile.sha256,
                  let profile = try? JSONDecoder().decode(ProjectProfile.self, from: bytes),
                  (try? profile.validate()) != nil, accepts(profile) else { return nil }
            return profile
        }
    }
    enum Mode: Sendable { case live, invalid, fixture(Checkpoint) }

    private static let environment = ProcessInfo.processInfo.environment
    static let mode = load(environment)
    static var isRequested: Bool { requested(environment) }
    static var cutoff: Date? {
        if case let .fixture(checkpoint) = mode { return checkpoint.cutoff }
        return nil
    }
    static var now: Date { cutoff ?? Date() }

    static func overviewText(_ text: String, asOf: Date?, zone: TimeZone) -> String {
        guard let asOf else { return text }
        let format = ISO8601DateFormatter()
        format.timeZone = zone
        return "Dated replay · \(format.string(from: asOf)) · not live\n\n" + text
    }

    static func allows(_ observation: ProjectSourceObservation.ObservedDate, zone: TimeZone, asOf: Date?) -> Bool {
        guard let asOf else { return true }
        switch observation {
        case .timestamp(let at): return at <= asOf
        case let .day(year, month, day):
            let raw = String(format: "%04d-%02d-%02d", year, month, day)
            return ProjectProfile.date(raw, in: zone).map { $0 <= asOf } ?? false
        }
    }

    static func requested(_ env: [String: String]) -> Bool {
        env["BRIDGE_UI_PREVIEW"] == "1" && env["BRIDGE_GOAL_REPLAY_PREVIEW"] == "1" &&
        env["BRIDGE_PROJECT_DATED_REPLAY"] != nil
    }

    static func keepsSnapshotMounted(_ env: [String: String]) -> Bool {
        requested(env) && env["BRIDGE_REPORTS_SECTION"] == "Project Overview" &&
            ProjectMemoryWidgetModel.safeLocalPath(env["BRIDGE_REPORTS_SNAPSHOT"]) != nil
    }

    static func load(_ env: [String: String], read: (String) -> Data? = readManifest,
                     matches: (Pin) -> Bool = matchesPin) -> Mode {
        guard requested(env) else { return .live }
        guard let path = ProjectMemoryWidgetModel.safeLocalPath(env["BRIDGE_PROJECT_DATED_REPLAY"]),
              let profiles = ProjectMemoryWidgetModel.safeLocalPath(env["BRIDGE_PROJECT_PROFILES"]),
              let activity = ProjectMemoryWidgetModel.safeLocalPath(env["BRIDGE_REFRESH_FIXTURE"]),
              let bytes = read(path), bytes.count <= 131_072,
              env["BRIDGE_PROJECT_DATED_REPLAY_SHA256"] == TraceCrypto.digest(bytes),
              let manifest = try? JSONDecoder().decode(Input.self, from: bytes),
              manifest.schema == "project-overview-dated-replay/1",
              manifest.cutoff.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,6})?(?:Z|[+-][0-9]{2}:[0-9]{2})\z"#, options: .regularExpression) != nil,
              let cutoff = ProjectProfile.date(manifest.cutoff, in: TimeZone(secondsFromGMT: 0)!),
              (manifest.profile.path as NSString).deletingLastPathComponent == profiles,
              manifest.activity.path == activity, manifest.sources.count <= 60,
              let savedActivity = read(activity), savedActivity.count <= 131_072,
              let activityObject = try? JSONSerialization.jsonObject(with: savedActivity) as? [String: Any],
              ["sessions", "repositories", "sources"].allSatisfy({ (activityObject[$0] as? [Any])?.isEmpty == true }) else { return .invalid }
        let pins = [manifest.profile, manifest.activity] + manifest.sources + [manifest.register].compactMap { $0 }
        guard Set(pins.map(\.path)).count == pins.count, pins.allSatisfy({
            ProjectMemoryWidgetModel.safeLocalPath($0.path) == $0.path &&
            $0.sha256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil && matches($0)
        }) else { return .invalid }
        return .fixture(.init(cutoff: cutoff, manifest: manifest))
    }

    private static func readManifest(_ path: String) -> Data? {
        ProjectMemoryReviewedChanges.stableBytes(path: path, limit: 131_072)
    }

    static func matchesPin(_ pin: Pin) -> Bool {
        ProjectMemorySourceFreshness.inspect(.init(decisionKey: "dated-replay", label: "Frozen checkpoint input",
            path: pin.path, expectedDigest: pin.sha256)).state == .matchingBytes
    }
}
