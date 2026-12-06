import Foundation

/// An optional local roadmap. Its dates are targets, not scheduled releases
/// or approvals. References point to existing facts; they do not copy claims.
public struct ProjectHandover: Codable, Sendable, Equatable {
    public struct Reference: Codable, Sendable, Equatable, Hashable {
        public enum Scope: String, Codable, Sendable, CaseIterable {
            case hosted, local
        }
        public var scope: Scope
        public var factTitle: String
        public var sourcePath: String
    }

    public struct Gate: Codable, Sendable, Equatable {
        public var title: String
        public var owner: String
        public var nextProof: String
    }

    /// Recorded information for a person resuming work, never an access grant.
    public struct Resumption: Codable, Sendable, Equatable {
        public enum Disposition: String, Codable, Sendable { case recorded, revoked, superseded }
        public struct Pin: Codable, Sendable, Equatable {
            public var path: String
            public var sha256: String
            /// An opaque section label, not a path, command, or URL.
            public var section: String
        }
        public var issuer: String
        public var scope: String
        public var effectiveAt: String
        public var expiresAt: String
        public var disposition: Disposition
        public var authoritySource: Pin
        public var runbook: Pin

        public enum Status: String, Sendable, Equatable {
            case notYetEffective = "Not yet effective"
            case withinRecordedWindow = "Within recorded window"
            case expired = "Expired"
            case revoked = "Recorded as revoked"
            case superseded = "Recorded as superseded"
        }
        public enum SourceStatus: String, Sendable, Equatable {
            case verified = "Pinned bytes match"
            case missing = "Source missing"
            case changed = "Source changed"
            case unavailable = "Source unavailable or invalid"
        }

        private static func label(_ value: String) -> Bool {
            let allowed = CharacterSet.letters.union(.nonBaseCharacters).union(.decimalDigits).union(CharacterSet(charactersIn: " _-"))
            guard !value.isEmpty, value.utf8.count <= 120,
                  value.unicodeScalars.allSatisfy({ allowed.contains($0) }),
                  let first = value.unicodeScalars.first, CharacterSet.letters.union(.decimalDigits).contains(first) else { return false }
            let words = value.lowercased().split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" })
            return !words.contains(where: { ["ssh", "password", "secret", "token", "key", "credential"].contains(String($0)) })
        }

        func isValid(project: String) -> Bool {
            guard Self.label(issuer), Self.label(scope), Self.label(authoritySource.section), Self.label(runbook.section),
                  let start = ISO8601DateFormatter().date(from: effectiveAt),
                  let end = ISO8601DateFormatter().date(from: expiresAt), start < end else { return false }
            return ProjectHandover.validPin(authoritySource, project: project, allowJSON: true) && ProjectHandover.validPin(runbook, project: project, allowJSON: false)
        }

        public func status(at now: Date) -> Status {
            if disposition == .revoked { return .revoked }
            if disposition == .superseded { return .superseded }
            guard let start = ISO8601DateFormatter().date(from: effectiveAt),
                  let end = ISO8601DateFormatter().date(from: expiresAt) else { return .expired }
            if now < start { return .notYetEffective }
            return now >= end ? .expired : .withinRecordedWindow
        }

        public func sourceStatus(_ pin: Pin, project: String) -> SourceStatus {
            guard pin == authoritySource || pin == runbook else { return .unavailable }
            return ProjectHandover.checkPin(pin, project: project, allowJSON: pin == authoritySource)
        }

        /// Sanitized, explicitly copied context. Only vetted relative references are included.
        public func continuitySummary(at now: Date, project: String, authority: SourceStatus?, runbook: SourceStatus?) -> String? {
            guard isValid(project: project) else { return nil }
            let authorityRef = String(authoritySource.path.dropFirst(project.count + 1))
            let runbookRef = String(self.runbook.path.dropFirst(project.count + 1))
            return ["Recorded resumption context (not a grant of permission or proof of access)",
             "Issuer: \(issuer)", "Scope: \(scope)",
             "Recorded disposition: \(disposition.rawValue)",
             "Recorded status: \(status(at: now).rawValue)",
             "Effective: \(effectiveAt) · Expires: \(expiresAt)",
             "Authority source: \(authorityRef) · section label \(authoritySource.section) · last check: \(authority?.rawValue ?? "Not checked")",
             "Runbook: \(runbookRef) · section label \(self.runbook.section) · last check: \(runbook?.rawValue ?? "Not checked")",
             "Relative to the selected project. Pin checks do not verify section meaning or authority. Consult sources manually; independently verify current authority and access."].joined(separator: "\n")
        }
    }

    public var recordedAt: String
    public var targetDate: String
    public var summary: String
    public var documentPath: String
    public var documentSHA256: String
    public var evidence: [Reference]
    public var openGates: [Gate]
    public var resumption: Resumption? = nil

    func isValid(project: String, zone: TimeZone) -> Bool {
        func bounded(_ value: String, limit: Int) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= limit
        }
        return validDocument(project: project) && (resumption?.isValid(project: project) ?? true) &&
            ProjectProfile.date(recordedAt, in: zone) != nil &&
            date(in: zone) != nil &&
            bounded(summary, limit: 1_024) &&
            evidence.count <= 8 && Set(evidence.map { [$0.factTitle, $0.sourcePath] }).count == evidence.count &&
            evidence.allSatisfy { bounded($0.factTitle, limit: 256) && Self.safePath($0.sourcePath) } &&
            openGates.count <= 8 && Set(openGates.map(\.title)).count == openGates.count &&
            openGates.allSatisfy { bounded($0.title, limit: 128) && bounded($0.owner, limit: 160) && bounded($0.nextProof, limit: 640) }
    }

    private static func safePath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.rangeOfCharacter(from: .controlCharacters) == nil && !path.contains("://") &&
            !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
                .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }

    func date(in zone: TimeZone) -> Date? {
        guard targetDate.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#, options: .regularExpression) != nil,
              let date = ProjectProfile.date(targetDate, in: zone) else { return nil }
        let components = targetDate.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let resolved = calendar.dateComponents([.year, .month, .day], from: date)
        guard resolved.year == components[0], resolved.month == components[1], resolved.day == components[2] else { return nil }
        return date
    }

    private func validDocument(project: String) -> Bool {
        Self.safePath(project) && Self.safePath(documentPath) &&
            documentPath.hasPrefix(project + "/") &&
            ["md", "markdown", "txt"].contains(URL(fileURLWithPath: documentPath).pathExtension.lowercased()) &&
            documentSHA256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
    }

    private static func validPin(_ pin: Resumption.Pin, project: String, allowJSON: Bool) -> Bool {
        guard safePath(project), safePath(pin.path), pin.path.hasPrefix(project + "/") else { return false }
        let relative = String(pin.path.dropFirst(project.count + 1))
        return relative.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9._/-]*\z"#, options: .regularExpression) != nil &&
            (["md", "markdown", "txt"] + (allowJSON ? ["json"] : [])).contains(URL(fileURLWithPath: pin.path).pathExtension.lowercased()) &&
            pin.sha256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
    }

    private static func checkPin(_ pin: Resumption.Pin, project: String, allowJSON: Bool) -> Resumption.SourceStatus {
        guard validPin(pin, project: project, allowJSON: allowJSON) else { return .unavailable }
        guard FileManager.default.fileExists(atPath: pin.path) else { return .missing }
        guard let data = ProjectMemoryReviewedChanges.stableBytes(path: pin.path, limit: 512 * 1024) else { return .unavailable }
        guard TraceCrypto.digest(data) == pin.sha256 else { return .changed }
        guard
              let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: {
                  (0..<32).contains($0.value) && ![9, 10, 13].contains($0.value) || (127...159).contains($0.value)
              }) else { return .unavailable }
        if URL(fileURLWithPath: pin.path).pathExtension.lowercased() == "json",
           (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) == nil { return .unavailable }
        return .verified
    }

    /// Demand-read the pinned bytes. No symlink traversal, external opener,
    /// active Markdown, or unchecked replacement between validation and display.
    public func readDocument(project: String) -> String? {
        guard validDocument(project: project),
              let bytes = ProjectMemoryReviewedChanges.stableBytes(path: documentPath, limit: 512 * 1024),
              TraceCrypto.digest(bytes) == documentSHA256,
              let plainText = String(data: bytes, encoding: .utf8),
              !plainText.unicodeScalars.contains(where: {
                  (0..<32).contains($0.value) && ![9, 10, 13].contains($0.value) || (127...159).contains($0.value)
              }) else { return nil }
        return plainText
    }
}

extension ProjectOverview {
    public struct Handover: Sendable, Equatable {
        public struct Proof: Sendable, Equatable {
            public var reference: ProjectHandover.Reference
            public var fact: FactRow?
            public var state: State

            public enum State: String, Sendable, Equatable {
                case recorded = "Recorded"
                case unconfirmed = "Unconfirmed"
                case missing = "Source unavailable"
                case changed = "Source changed"
                case unlinked = "Evidence not linked"
            }
        }

        public var plan: ProjectHandover
        public var target: Date
        public var targetDatePassed: Bool
        public var documentState: SourceState
        public var proofs: [Proof]
        public var targets: [MilestoneRow]

        init(plan: ProjectHandover, target: Date, today: Date, now: Date, documentState: SourceState,
             facts: [FactRow], milestones: [MilestoneRow]) {
            self.plan = plan
            self.target = target
            self.documentState = documentState
            targetDatePassed = target < today
            targets = milestones.filter(\.isPlanningTarget).sorted { ($0.due, $0.milestone.title) < ($1.due, $1.milestone.title) }
            proofs = plan.evidence.map { reference in
                let matches = facts.filter { $0.fact.title == reference.factTitle && $0.fact.source.path == reference.sourcePath }
                guard matches.count == 1, let row = matches.first else {
                    return Proof(reference: reference, fact: nil, state: .unlinked)
                }
                let state: Proof.State
                if row.evidence.state == .missing { state = .missing }
                else if row.evidence.changedSinceObserved { state = .changed }
                else if row.fact.status != .verified || row.fact.basis == .plan || row.evidence.observed > now { state = .unconfirmed }
                else { state = .recorded }
                return Proof(reference: reference, fact: row, state: state)
            }
        }
    }
}
