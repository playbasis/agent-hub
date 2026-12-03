import Foundation
import BridgeCore

/// Opens the historical source for the build shown in the headline. The
/// operator's scoped register approval is the authority for selecting it;
/// nearby notes, reader environment, and Git ancestry are not substitutes.
enum ProjectMemoryDeploymentEvidence {
    private static let authorityKey = "production.database.authority"

    struct Request: Equatable, Sendable {
        let decisionKey: String
        let revision: String
        let recordedAt: Date
        let receiptPath: String
    }

    struct Receipt: Equatable, Sendable {
        let request: Request
        let revision: String
        let recordedAt: Date
        let learnedAt: Date
        let authority: String
        let moveWasDeferred: Bool
        fileprivate let digest: String
    }

    static func request(profile: ProjectProfile, displayed: [ProjectProfile.Release]) -> Request? {
        let candidates = (profile.memoryDecisions ?? []).filter { $0.kind == "searchPromotion" }
        guard candidates.count == 1, let key = candidates.first?.decisionKey,
              let selected = ProjectMemoryAssumptionReadback.selection(profile, decisionKey: key),
              let release = displayed.first, let recorded = ProjectProfile.date(release.observedAt, in: selected.zone),
              release.observedAt.range(of: #"[Tt].*(?:Z|[+-][0-9]{2}:[0-9]{2})\z"#, options: .regularExpression) != nil,
              let path = ProjectMemoryWidgetModel.safeLocalPath(release.source.path),
              ProjectMemoryContextPreview.safeRelativeSource(path, project: profile.project) != nil,
              release.revision.range(of: #"\A[0-9a-f]{8,40}\z"#, options: .regularExpression) != nil,
              displayed.allSatisfy({ row in
                  profile.production.contains(row) && row.environment == "production" && row.basis == .deployReceipt &&
                    row.source.path == path && row.revision == release.revision && row.observedAt == release.observedAt
              }) else { return nil }
        return .init(decisionKey: key, revision: release.revision, recordedAt: recorded, receiptPath: path)
    }

    static func inspect(_ request: Request, profile: ProjectProfile, displayed: [ProjectProfile.Release], knownAt: Date = Date()) -> Receipt? {
        guard self.request(profile: profile, displayed: displayed) == request, knownAt >= request.recordedAt,
              let selection = ProjectMemoryAssumptionReadback.selection(profile, decisionKey: request.decisionKey) else { return nil }
        let day = ProjectMemoryAssumptionReadback.day(request.recordedAt, zone: selection.zone)
        guard case .available(let snapshot) = ProjectMemorySnapshotReader.read(url: selection.register, project: selection.projectID,
            decisionKey: selection.decisionKey, validAt: day, knownAt: knownAt),
              let approved = ProjectMemoryAssumptionReadback.project(snapshot, scopes: selection.scopes)
                .dependencies.first(where: { $0.key == authorityKey }),
              !approved.conflicts, approved.current.count == 1, let item = approved.current.first,
              item.evidence.locator == request.receiptPath, item.evidence.kind == "production-deployment-receipt" else { return nil }
        let source = ProjectMemorySourceFreshness.Source(decisionKey: request.decisionKey, label: "Deployment receipt",
            path: request.receiptPath, expectedDigest: item.evidence.digest)
        guard ProjectMemorySourceFreshness.inspect(source).state == .matchingBytes,
              let receipt = try? ProjectSourceObservation.read(path: request.receiptPath, dateField: "observedAtBangkok", fields: ["release", "consolidation"]),
              receipt.sourceDigest == item.evidence.digest,
              case .timestamp(let recordedAt) = receipt.observed, recordedAt <= knownAt,
              floor(recordedAt.timeIntervalSince1970) == floor(request.recordedAt.timeIntervalSince1970),
              let revision = receipt.values["release"], revision.hasPrefix(request.revision),
              revision.range(of: #"\A[0-9a-f]{40}\z"#, options: .regularExpression) != nil,
              ProjectMemorySourceFreshness.inspect(source).state == .matchingBytes else { return nil }
        let flattened = item.assumption.value.components(separatedBy: .controlCharacters).joined(separator: " ")
        let value = ProjectMemoryContextPreview.stripPaths(TraceRedactor.redact(flattened, maximumCharacters: 540))
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .init(request: request, revision: revision, recordedAt: recordedAt, learnedAt: item.assumption.learnedAt,
                     authority: value, moveWasDeferred: receipt.values["consolidation"] == "deferred", digest: receipt.sourceDigest)
    }

    static func revealPath(_ receipt: Receipt, profile: ProjectProfile, displayed: [ProjectProfile.Release], knownAt: Date = Date()) -> String? {
        guard inspect(receipt.request, profile: profile, displayed: displayed, knownAt: knownAt) == receipt else { return nil }
        return receipt.request.receiptPath
    }
}
