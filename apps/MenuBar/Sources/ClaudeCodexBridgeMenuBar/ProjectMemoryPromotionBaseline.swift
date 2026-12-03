import Foundation
import BridgeCore

/// A narrow projection of the promotion decision's saved baseline. The
/// retained comparison is an observation, not a live manifest diff, an
/// acceptance receipt, a demo prerequisite, or release authorization.
enum ProjectMemoryPromotionBaseline {
    private static let dependencyKey = "production.schema.manifest"

    enum State: Equatable, Sendable { case unavailable, notRecorded, ambiguous, unverifiedSource, observed(Observation) }

    struct Observation: Equatable, Sendable {
        let decisionKey: String
        let effectiveDay: String
        let learnedAt: Date
        let scope: String
        let comparison: String
        let recheck: String
        let historical: Bool
        fileprivate let path: String
        fileprivate let digest: String
    }

    static func applies(profile: ProjectProfile, decisionKey: String) -> Bool {
        // The typed promotion kind identifies this scope. The environment
        // string in the overview profile is display prose, not a scope ID.
        let matches = (profile.memoryDecisions ?? []).filter { $0.kind == "searchPromotion" }
        return matches.count == 1 && matches.first?.decisionKey == decisionKey &&
            ProjectMemoryAssumptionReadback.selection(profile, decisionKey: decisionKey) != nil
    }

    static func read(profile: ProjectProfile, decisionKey: String, knownAt: Date = Date()) -> State {
        guard applies(profile: profile, decisionKey: decisionKey), knownAt.timeIntervalSince1970.isFinite,
              let selection = ProjectMemoryAssumptionReadback.selection(profile, decisionKey: decisionKey) else { return .notRecorded }
        let validAt = ProjectMemoryAssumptionReadback.day(knownAt, zone: selection.zone)
        guard case .available(let snapshot) = ProjectMemorySnapshotReader.read(url: selection.register,
            project: selection.projectID, decisionKey: selection.decisionKey, validAt: validAt, knownAt: knownAt) else { return .unavailable }
        guard let record = ProjectMemoryAssumptionReadback.project(snapshot, scopes: selection.scopes)
            .dependencies.first(where: { $0.key == dependencyKey }) else { return .notRecorded }
        let historical = record.current.isEmpty
        let items = historical ? record.historical : record.current
        guard !record.conflicts, items.count == 1, let item = items.first,
              item.closureDates.count <= 1 else { return .ambiguous }
        // The operator approved a baseline document, not arbitrary text or a
        // present-day manifest. Reject changed and off-project bytes.
        guard item.evidence.kind == "maintenance-baseline",
              ProjectMemoryContextPreview.safeRelativeSource(item.evidence.locator, project: profile.project) != nil else { return .unverifiedSource }
        let source = ProjectMemorySourceFreshness.Source(decisionKey: decisionKey, label: "Recorded schema baseline",
            path: item.evidence.locator, expectedDigest: item.evidence.digest)
        guard ProjectMemorySourceFreshness.inspect(source).state == .matchingBytes else { return .unverifiedSource }
        let recordText = ProjectMemoryAssumptionReadback.text(item.assumption.value, limit: 480)
        guard !recordText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unverifiedSource }
        return .observed(.init(decisionKey: decisionKey, effectiveDay: item.assumption.validFrom,
                              learnedAt: item.assumption.learnedAt, scope: ProjectMemoryAssumptionReadback.text(item.assumption.scope, limit: 160),
                              comparison: recordText, recheck: ProjectMemoryAssumptionReadback.text(item.assumption.recheckCondition, limit: 240),
                              historical: historical, path: item.evidence.locator, digest: item.evidence.digest))
    }

    static func revealPath(_ value: Observation, profile: ProjectProfile, decisionKey: String, knownAt: Date = Date()) -> String? {
        guard value.decisionKey == decisionKey, read(profile: profile, decisionKey: decisionKey, knownAt: knownAt) == .observed(value) else { return nil }
        return value.path
    }
}
