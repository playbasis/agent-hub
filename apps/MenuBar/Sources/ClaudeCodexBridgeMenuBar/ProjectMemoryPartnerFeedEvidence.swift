import Foundation
import BridgeCore

/// A local view of one saved feed receipt, intentionally independent of ACK
/// candidates and of exact acceptance. Its visible summary never contains
/// partner record IDs, fingerprints, endpoints, or the receipt's raw JSON.
enum ProjectMemoryPartnerFeedEvidence {
    struct Request: Equatable, Sendable {
        let projectID: String
        let decisionKey: String
        fileprivate let configuration: ProjectProfile.PartnerImportConfiguration
    }
    struct Receipt: Equatable, Sendable {
        fileprivate let request: Request
        let observedAt: Date
        let reportedTargets: Int
    }

    static func request(profile: ProjectProfile, decisionKey: String) -> Request? {
        guard ProjectMemoryAssumptionReadback.validID(decisionKey), let projectID = profile.memoryProjectID,
              ProjectMemoryAssumptionReadback.validID(projectID),
              let index = ProjectMemoryFreshnessSelection.plan(profile).partnerIndex,
              profile.memoryDecisions?[index].decisionKey == decisionKey,
              let config = profile.partnerImportEvidence,
              ProjectMemoryContextPreview.safeRelativeSource(config.feed.path, project: profile.project) != nil else { return nil }
        return .init(projectID: projectID, decisionKey: decisionKey, configuration: config)
    }

    static func inspect(_ request: Request, profile: ProjectProfile, asOf: Date = Date()) -> Receipt? {
        guard self.request(profile: profile, decisionKey: request.decisionKey) == request else { return nil }
        let config = request.configuration
        let result = PartnerImportEvidence.review(feed: .init(path: config.feed.path, expectedDigest: config.feed.sourceDigest),
            expectedFeedStatus: config.expectedFeedStatus, consumer: config.consumer,
            environment: config.environment, ackSources: nil, asOf: asOf)
        guard result.state == .noExpectedACKSource, result.feedDigest == config.feed.sourceDigest,
              let at = result.feedObservedAt, at <= asOf,
              !result.sourceReportedTargetRevisions.isEmpty else { return nil }
        return .init(request: request, observedAt: at, reportedTargets: result.sourceReportedTargetRevisions.count)
    }

    static func revealPath(_ receipt: Receipt, profile: ProjectProfile, asOf: Date = Date()) -> String? {
        guard inspect(receipt.request, profile: profile, asOf: asOf) == receipt else { return nil }
        return receipt.request.configuration.feed.path
    }
}
