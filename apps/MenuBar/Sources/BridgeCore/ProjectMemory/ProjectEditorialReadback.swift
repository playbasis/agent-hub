import Foundation

/// Narrow readbacks for the three retained editorial cohorts. It checks
/// identity, counts and denominators; it never declares a candidate approved.
public enum ProjectEditorialReadback {
    public enum State: Equatable, Sendable { case matched, differs, unavailable, unsupported }
    public enum Scope: Equatable, Sendable { case laterIntake, localAudit, partnerFeed }
    public struct Measure: Equatable, Sendable {
        public let label: String
        public let count: Int?
        public let denominator: Int?
        public func agrees(with saved: ProjectProfile.EditorialCohort.Measure) -> Bool {
            label == saved.label && count == saved.count && denominator == saved.denominator
        }
    }
    public struct Review: Equatable, Sendable {
        public let state: State
        public let scope: Scope?
        public let measures: [Measure]
        /// The operator-recorded cohort date, not when the Hub checked it.
        public let recordedDay: String
        public let pinned: Bool
    }

    static let weekly = "Weekly arrivals"
    static let later = "Later candidate/task pairs"
    static let intakeHeld = "Held in later intake"
    static let approvals = "New editorial approvals in later intake"
    static let published = "Already published"
    static let elapsed = "Elapsed"
    static let practicePass = "Passed local field checks"
    static let practiceHeld = "Held"
    static let hostedPass = "Documented current hosted source and saved-version passes"
    static let feed = "Category-free revisions read back in both feeds"
    static let imports = "Exact partner imports acknowledged"

    public static func inspect(profile: ProjectProfile, cohort: ProjectProfile.EditorialCohort, asOf: Date = Date()) -> Review {
        let kind = scope(cohort)
        func result(_ state: State, _ measures: [Measure] = [], pinned: Bool = false) -> Review {
            .init(state: state, scope: kind, measures: measures, recordedDay: cohort.observedAt, pinned: pinned)
        }
        guard let kind else { return result(.unsupported) }
        guard (profile.editorial ?? []).filter({ $0 == cohort }).count == 1,
              let zone = profile.timeZone.flatMap(TimeZone.init(identifier:)),
              let date = ProjectProfile.date(cohort.observedAt, in: zone), date <= asOf else { return result(.unavailable) }

        let measures: [Measure]
        var pinned = false
        switch kind {
        case .partnerFeed:
            guard let config = approvedFeed(profile, cohort: cohort) else { return result(.unavailable) }
            let report = PartnerImportEvidence.review(
                feed: .init(path: config.feed.path, expectedDigest: config.feed.sourceDigest),
                expectedFeedStatus: config.expectedFeedStatus, consumer: config.consumer, environment: config.environment,
                ackSources: nil, asOf: asOf)
            if report.state == .feedChanged { return result(.differs) }
            guard report.state == .noExpectedACKSource, !report.sourceReportedTargetRevisions.isEmpty,
                  let observed = report.feedObservedAt else { return result(.unavailable) }
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
            guard calendar.isDate(date, inSameDayAs: observed) else { return result(.unavailable) }
            // Do not import candidate ACK counts into this editorial cohort.
            measures = [.init(label: feed, count: report.sourceReportedTargetRevisions.count, denominator: nil),
                        .init(label: imports, count: nil, denominator: nil)]
            pinned = true
        case .laterIntake, .localAudit:
            guard let bytes = ProjectMemoryReviewedChanges.stableBytes(path: cohort.source.path) else { return result(.unavailable) }
            if let digest = cohort.sourceDigest {
                guard TraceCrypto.digest(bytes) == digest else { return result(.differs) }
                pinned = true
            }
            guard let read = structured(bytes, kind: kind, observedOn: cohort.observedAt) else {
                return result(.unavailable, pinned: pinned)
            }
            measures = read
        }
        let matches = measures.allSatisfy { reading in
            cohort.measures.first(where: { $0.label == reading.label }).map(reading.agrees) == true
        }
        return result(matches ? .matched : .differs, measures, pinned: pinned)
    }

    private static func scope(_ cohort: ProjectProfile.EditorialCohort) -> Scope? {
        let labels = cohort.measures.map(\.label)
        guard Set(labels).count == labels.count else { return nil }
        switch (cohort.environment, Set(labels)) {
        case ("Production intake", [weekly, later, intakeHeld, approvals]): return .laterIntake
        case ("Local field checks", [published, elapsed, practicePass, practiceHeld, hostedPass]): return .localAudit
        case ("Production feeds", [feed, imports]): return .partnerFeed
        default: return nil
        }
    }

    private static func approvedFeed(_ profile: ProjectProfile, cohort: ProjectProfile.EditorialCohort) -> ProjectProfile.PartnerImportConfiguration? {
        guard let project = profile.memoryProjectID, !project.isEmpty, let config = profile.partnerImportEvidence,
              config.environment == "production", config.feed.path == cohort.source.path,
              cohort.sourceDigest.map({ $0 == config.feed.sourceDigest }) ?? true,
              let binding = config.feed.freshnessBinding, binding.projectID == project, !binding.decisionKey.isEmpty else { return nil }
        let matches = (profile.memoryDecisions ?? []).filter { $0.decisionKey == binding.decisionKey }
        guard matches.count == 1, matches.first?.kind == "partnerImport" else { return nil }
        return config
    }

    private struct EditorialReceipt: Decodable {
        let schema: String
        let scope: String
        let observedOn: String
        let counts: [String: Int]
    }

    private static func structured(_ bytes: Data, kind: Scope, observedOn: String) -> [Measure]? {
        guard let receipt = try? JSONDecoder().decode(EditorialReceipt.self, from: bytes),
              ProjectRecoveryRehearsal.hasDistinctJSONKeys(bytes),
              receipt.schema == "project-editorial-readback/1", receipt.observedOn == observedOn,
              receipt.counts.values.allSatisfy({ (0...10_000_000).contains($0) }) else { return nil }
        let c = receipt.counts
        switch kind {
        case .laterIntake:
            guard receipt.scope == "production-intake",
                  let inputs = c["inputs"], let entered = c["inserted"], let existing = c["existing"],
                  let held = c["held"], let inactive = c["inactive"], let repeated = c["repeated"],
                  entered + existing + held + inactive + repeated == inputs,
                  c["newOccurrences"] == entered, c["candidatePairs"] == entered,
                  c["approvals"].map({ $0 <= entered }) ?? true else { return nil }
            return [.init(label: later, count: entered, denominator: inputs),
                    .init(label: intakeHeld, count: held, denominator: inputs),
                    .init(label: approvals, count: c["approvals"], denominator: nil)]
        case .localAudit:
            guard receipt.scope == "local-field-audit",
                  let total = c["total"], let already = c["published"], let expired = c["elapsed"],
                  let remaining = c["remaining"], let passed = c["practicePassed"], let held = c["practiceHeld"],
                  already + expired + remaining == total, passed + held == remaining,
                  c["hostedPassed"].map({ $0 <= remaining }) ?? true else { return nil }
            return [.init(label: published, count: already, denominator: total),
                    .init(label: elapsed, count: expired, denominator: total),
                    .init(label: practicePass, count: passed, denominator: remaining),
                    .init(label: practiceHeld, count: held, denominator: remaining),
                    .init(label: hostedPass, count: c["hostedPassed"], denominator: remaining)]
        case .partnerFeed: return nil
        }
    }
}
