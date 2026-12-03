import Foundation
import BridgeCore

/// Shared, scope-first projection for the in-app register readback and context
/// export. No key, value, dates, source, or per-key conflict is disclosed until
/// a record itself matches an explicitly approved scope.
enum ProjectMemoryAssumptionReadback {
    typealias Reader = ProjectMemorySnapshotReader

    struct Selection {
        let projectID: String
        let decisionKey: String
        let register: URL
        let zone: TimeZone
        let scopes: Set<String>
        let deadline: String?
    }
    struct Dependency {
        let key: String
        let current: [Reader.Item]
        let historical: [Reader.Item]
        let conflictingValues: Bool
        let conflictingDates: Bool
        var conflicts: Bool { conflictingValues || conflictingDates }
    }
    struct Projection {
        let dependencies: [Dependency]
        let incompleteCoverage: Bool
    }
    private struct ValueIdentity: Hashable { let type: String; let value: String; let scope: String }

    enum State: Equatable, Sendable { case unavailable, noScopedRecords, reviewed }
    struct Citation: Equatable, Sendable {
        let relativePath: String
        let digest: String
    }
    struct Row: Equatable, Identifiable, Sendable {
        enum Basis: Equatable, Sendable { case recorded, historical, conflicting }
        let id: Int
        let key: String
        let value: String
        let scope: String
        let effective: String
        let learned: Date
        let basis: Basis
        let recheck: String
        let sourceKind: String
        let citation: Citation?
    }
    struct Period: Equatable, Sendable {
        let state: State
        let day: String
        let rows: [Row]
        let incompleteCoverage: Bool
    }
    struct Report: Equatable, Sendable {
        let knownAt: Date
        let current: Period
        let planned: Period?
    }

    static func validID(_ value: String) -> Bool {
        value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._:-]{0,119}\z"#, options: .regularExpression) != nil
    }
    static func allowedScopes(_ item: ProjectProfile.MemoryDecision) -> Set<String> {
        Set((item.allowedMemoryScopes ?? []).filter {
            !$0.isEmpty && $0.utf8.count <= 300 && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
        })
    }
    static func selection(_ profile: ProjectProfile, decisionKey: String) -> Selection? {
        guard let project = profile.memoryProjectID, validID(project), validID(decisionKey),
              let decisions = profile.memoryDecisions?.filter({ $0.decisionKey == decisionKey }),
              decisions.count == 1, let decision = decisions.first,
              let path = ProjectMemoryWidgetModel.safeLocalPath(profile.memoryRegisterPath),
              let zone = profile.timeZone.flatMap(TimeZone.init(identifier:)) else { return nil }
        let scopes = allowedScopes(decision)
        guard !scopes.isEmpty else { return nil }
        return .init(projectID: project, decisionKey: decisionKey, register: URL(fileURLWithPath: path),
                     zone: zone, scopes: scopes, deadline: decision.deadline)
    }

    static func project(_ snapshot: Reader.Snapshot, scopes: Set<String>) -> Projection {
        var gaps = snapshot.dependencies.isEmpty
        let rows: [Dependency] = snapshot.dependencies.compactMap { dependency in
            let current = dependency.applicable.filter { scopes.contains($0.assumption.scope) }
            let historical = dependency.historical.filter { scopes.contains($0.assumption.scope) }
            if current.count != dependency.applicable.count ||
                historical.count != dependency.historical.count || (current.isEmpty && historical.isEmpty) { gaps = true }
            guard !current.isEmpty || !historical.isEmpty else { return nil }
            let values = Set(current.map { ValueIdentity(type: $0.assumption.valueType, value: $0.assumption.value, scope: $0.assumption.scope) })
            return Dependency(key: dependency.key, current: current, historical: historical,
                              conflictingValues: values.count > 1,
                              conflictingDates: current.contains { $0.closureDates.count > 1 })
        }
        return .init(dependencies: rows, incompleteCoverage: gaps)
    }

    static func day(_ date: Date, zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func effective(_ item: Reader.Item) -> String {
        let ends = [item.assumption.validUntil, item.closureDates.count == 1 ? item.closureDates.first : nil].compactMap { $0 }
        return item.assumption.validFrom + (ends.min().map { " to \($0) (exclusive)" } ?? " onward")
    }

    static func inspect(_ profile: ProjectProfile, decisionKey: String, knownAt: Date) -> Report? {
        guard let selection = selection(profile, decisionKey: decisionKey), knownAt.timeIntervalSince1970.isFinite else { return nil }
        let date = day(knownAt, zone: selection.zone)
        let current = period(profile, selection: selection, date: date, knownAt: knownAt)
        let plannedDay = selection.deadline.flatMap { ProjectProfile.date($0, in: selection.zone) }.map { day($0, zone: selection.zone) }
        let planned = plannedDay.flatMap { target in
            target > date ? period(profile, selection: selection, date: target, knownAt: knownAt) : nil
        }
        return .init(knownAt: knownAt, current: current, planned: planned)
    }

    private static func period(_ profile: ProjectProfile, selection: Selection, date: String, knownAt: Date) -> Period {
        guard case .available(let snapshot) = Reader.read(url: selection.register, project: selection.projectID,
            decisionKey: selection.decisionKey, validAt: date, knownAt: knownAt) else {
            return .init(state: .unavailable, day: date, rows: [], incompleteCoverage: true)
        }
        let projection = project(snapshot, scopes: selection.scopes)
        let grouped: [(Row.Basis, [Reader.Item])] = [
            (.conflicting, projection.dependencies.filter(\.conflicts).flatMap(\.current)),
            (.recorded, projection.dependencies.filter { !$0.conflicts }.flatMap(\.current)),
            (.historical, projection.dependencies.flatMap(\.historical))
        ]
        let entries = grouped.flatMap { basis, items in
            items.map { ($0, basis) }
        }
        let rows = entries.prefix(16).enumerated().map { index, entry in
            let (item, basis) = entry
            return Row(id: index, key: text(item.assumption.key, limit: 120), value: text(item.assumption.value, limit: 380),
                scope: text(item.assumption.scope, limit: 160), effective: effective(item), learned: item.assumption.learnedAt,
                basis: basis, recheck: text(item.assumption.recheckCondition, limit: 220), sourceKind: text(item.evidence.kind, limit: 90),
                citation: citation(item.evidence, profile: profile))
        }
        return .init(state: rows.isEmpty ? .noScopedRecords : .reviewed, day: date, rows: rows,
                     incompleteCoverage: projection.incompleteCoverage || entries.count > rows.count)
    }

    static func text(_ value: String, limit: Int) -> String {
        let flattened = value.components(separatedBy: .controlCharacters).joined(separator: " ")
        return ProjectMemoryContextPreview.stripPaths(TraceRedactor.redact(flattened, maximumCharacters: limit))
    }

    private static func citation(_ evidence: ProjectMemoryStore.Evidence, profile: ProjectProfile) -> Citation? {
        guard let relative = ProjectMemoryContextPreview.safeRelativeSource(evidence.locator, project: profile.project) else { return nil }
        let input = ProjectMemorySourceFreshness.Source(decisionKey: "register-readback", label: "Saved assumption",
            path: evidence.locator, expectedDigest: evidence.digest)
        guard ProjectMemorySourceFreshness.inspect(input).state == .matchingBytes else { return nil }
        return .init(relativePath: relative, digest: evidence.digest)
    }

    static func revealPath(_ target: Citation, for decisionKey: String, profile: ProjectProfile, displayed: Report, now: Date = Date()) -> String? {
        func contains(_ report: Report) -> Bool {
            report.current.rows.contains { $0.citation == target }
                || report.planned?.rows.contains { $0.citation == target } == true
        }
        guard contains(displayed),
              let current = inspect(profile, decisionKey: decisionKey, knownAt: now),
              current.current == displayed.current, current.planned == displayed.planned,
              contains(current) else { return nil }
        return profile.project + "/" + target.relativePath
    }
}
