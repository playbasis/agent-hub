import Foundation
import WorkspaceContracts

/// One entry of a project's ship's log: a small JSON file at
/// `.agent-hub/log/<id>.json`, written by an agent or a person and never edited
/// afterwards (ship-log/1). `schemas/ship-log-entry-v1.schema.json` is
/// normative and `docs/SHIP-LOG.md` lists the rules a schema can't express;
/// this reader and `scripts/check-ship-log.py` agree on
/// `tests/fixtures/ship-log/v1`. An entry is its author's assertion, never a
/// verified outcome.
public struct ShipLogEntry: Equatable, Sendable {
    public static let schemaName = "ship-log/1"
    public static let maximumFileBytes = 64 * 1024

    public enum Kind: String, Sendable { case endOfWatch = "end-of-watch", decision }

    public struct Author: Equatable, Sendable {
        public var agent: String
        public var model: String?
        public var session: String?
    }

    public struct State: Equatable, Sendable {
        public var revision: String?
        public var branch: String?
        public var uncommitted: Int?
    }

    /// Something the author observed, with how: a command and its result, a
    /// receipt, a page. A belief that was not checked doesn't belong here.
    public struct Verified: Equatable, Sendable {
        public var what: String
        public var how: String
        public var revision: String?
    }

    public struct Watch: Equatable, Sendable {
        public var state: State?
        public var done: [String]
        public var verified: [Verified]
        public var halfDone: [String]
        public var next: [String]
        public var unsure: [String]
        public var learned: [String]
    }

    public struct Option: Equatable, Sendable {
        public var name: String
        public var note: String?
    }

    public struct Decision: Equatable, Sendable {
        public enum Status: String, Sendable { case made, proposed }
        public enum Decider: String, Sendable { case agent, captain }
        public var status: Status
        public var decidedBy: Decider?
        public var options: [Option]
        public var choice: String
        public var reasoning: String
        public var reversible: Bool
        public var undo: String?
        public var resolves: String?
        public var supersedes: String?
    }

    public enum Body: Equatable, Sendable {
        case endOfWatch(Watch)
        case decision(Decision)
    }

    public var id: String
    /// UTC to the second: `2026-12-08T14:30:05Z`.
    public var at: String
    public var author: Author
    public var summary: String
    public var body: Body
    /// The parsed document, kept so two copies of one id compare exactly.
    public var document: ContractJSONValue

    public var kind: Kind {
        switch body {
        case .endOfWatch: return .endOfWatch
        case .decision: return .decision
        }
    }

    public var watch: Watch? { if case .endOfWatch(let watch) = body { return watch }; return nil }
    public var decision: Decision? { if case .decision(let decision) = body { return decision }; return nil }
    public var date: Date? { ContractTime.date(at) }
}

/// Why a file isn't an entry. `code` is stable and shared with
/// `scripts/check-ship-log.py`; `message` is for people.
public struct ShipLogProblem: Error, Equatable, Sendable, CustomStringConvertible {
    public var code: String
    public var message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
    public var description: String { "\(code): \(message)" }
}

/// An entry that was kept but carries something the format doesn't define.
public struct ShipLogWarning: Equatable, Sendable {
    public var code: String
    public var detail: String
}
