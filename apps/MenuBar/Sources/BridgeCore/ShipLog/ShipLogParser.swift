import Foundation
import WorkspaceContracts

extension ShipLogEntry {
    public struct Parsed: Equatable, Sendable {
        public var entry: ShipLogEntry
        public var warnings: [ShipLogWarning]
    }

    /// Reads one entry file. `fileName` is checked against the id when given.
    ///
    /// The default is a tolerant reader: a property the format doesn't define
    /// becomes a warning and the entry is kept, so one stray field never hides
    /// a hand-off. A strict reader (the `check` command) rejects it instead.
    /// Checks run in a fixed order and the first failure is reported: size,
    /// JSON, schema, time, id against file name, time and agent, then the
    /// decision rules. `code` is shared with `scripts/check-ship-log.py`.
    public static func parse(_ data: Data, fileName: String? = nil, strict: Bool = false) throws -> Parsed {
        guard data.count <= maximumFileBytes else { throw ShipLogProblem("too-large", "is larger than \(maximumFileBytes / 1024) KiB") }
        guard String(data: data, encoding: .utf8) != nil else { throw ShipLogProblem("not-json", "isn't UTF-8 text") }
        let document: ContractJSONValue
        do { document = try ContractJSONValue.parse(data) } catch let error as ContractError {
            throw ShipLogProblem("not-json", error.reason)
        } catch { throw ShipLogProblem("not-json", "isn't JSON") }
        var checker = ShipLogChecker(strict: strict)
        let entry = try checker.entry(document)
        try ShipLogChecker.semantics(of: entry, fileName: fileName)
        return Parsed(entry: entry, warnings: checker.warnings.sorted { $0.detail < $1.detail })
    }

    /// `YYYYMMDDTHHMMSSZ-agent`: a time that sorts, then who wrote it.
    public static func isID(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count >= 18, bytes.count <= 57, bytes[8] == 84, bytes[15] == 90, bytes[16] == 45 else { return false }
        return (0 ..< 8).allSatisfy { ShipLogChecker.isDigit(bytes[$0]) } && (9 ..< 15).allSatisfy { ShipLogChecker.isDigit(bytes[$0]) }
            && ShipLogChecker.isSlug(bytes[17...], maximum: 40)
    }

    public static func isAgentSlug(_ text: String) -> Bool { ShipLogChecker.isSlug(Array(text.utf8)[...], maximum: 32) }
}

struct ShipLogChecker {
    let strict: Bool
    var warnings: [ShipLogWarning] = []

    private struct Object {
        let path: String
        let fields: [String: ContractJSONValue]
        func at(_ key: String) -> String { "\(path).\(key)" }
    }

    static func isDigit(_ byte: UInt8) -> Bool { byte >= 48 && byte <= 57 }
    private static func isLowerAlphanumeric(_ byte: UInt8) -> Bool { isDigit(byte) || (byte >= 97 && byte <= 122) }

    static func isSlug(_ bytes: ArraySlice<UInt8>, maximum: Int) -> Bool {
        guard let first = bytes.first, bytes.count <= maximum, isLowerAlphanumeric(first) else { return false }
        return bytes.allSatisfy { isLowerAlphanumeric($0) || $0 == 45 }
    }

    private static func isRevision(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return bytes.count >= 7 && bytes.count <= 64 && bytes.allSatisfy { isDigit($0) || ($0 >= 97 && $0 <= 102) }
    }

    /// `YYYY-MM-DDTHH:MM:SSZ`, nothing else.
    private static func isTimestampShape(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 20, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58, bytes[19] == 90 else { return false }
        return [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18].allSatisfy { isDigit(bytes[$0]) }
    }

    /// A real calendar time: month 1-12, a day the month has, hour 0-23,
    /// minute and second 0-59 (no leap second).
    private static func isRealTime(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        func number(_ range: Range<Int>) -> Int { bytes[range].reduce(0) { $0 * 10 + Int($1 - 48) } }
        let year = number(0 ..< 4), month = number(5 ..< 7), day = number(8 ..< 10)
        guard (1 ... 12).contains(month), number(11 ..< 13) < 24, number(14 ..< 16) < 60, number(17 ..< 19) < 60 else { return false }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        return day >= 1 && day <= days
    }

    // MARK: Schema rules (schemas/ship-log-entry-v1.schema.json)

    private func schema(_ path: String, _ message: String) -> ShipLogProblem { ShipLogProblem("schema", "\(path) \(message)") }

    private mutating func expectObject(_ value: ContractJSONValue?, path: String, known: Set<String>) throws -> Object {
        guard case .object(let fields)? = value else { throw schema(path, "must be an object") }
        for key in fields.keys.sorted() where !known.contains(key) && !key.hasPrefix("x-") {
            if strict { throw schema("\(path).\(key)", "isn't a property the format defines") }
            warnings.append(ShipLogWarning(code: "unknown-property", detail: "\(path).\(key)"))
        }
        return Object(path: path, fields: fields)
    }

    private func value(_ object: Object, _ key: String) throws -> ContractJSONValue {
        guard let value = object.fields[key] else { throw schema(object.path, "is missing \"\(key)\"") }
        return value
    }

    private func text(_ value: ContractJSONValue, path: String, maximum: Int) throws -> String {
        guard case .string(let text) = value else { throw schema(path, "must be a string") }
        let count = text.unicodeScalars.count
        guard count >= 1, count <= maximum, text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else {
            throw schema(path, "must be 1 to \(maximum) characters and not blank")
        }
        return text
    }

    private func text(_ object: Object, _ key: String, maximum: Int) throws -> String {
        try text(value(object, key), path: object.at(key), maximum: maximum)
    }

    private func optionalText(_ object: Object, _ key: String, maximum: Int) throws -> String? {
        try object.fields[key].map { try text($0, path: object.at(key), maximum: maximum) }
    }

    private func pattern(_ object: Object, _ key: String, _ description: String, matches: (String) -> Bool) throws -> String {
        guard case .string(let text) = try value(object, key), matches(text) else { throw schema(object.at(key), "must be \(description)") }
        return text
    }

    private func optionalPattern(_ object: Object, _ key: String, _ description: String, matches: (String) -> Bool) throws -> String? {
        guard object.fields[key] != nil else { return nil }
        return try pattern(object, key, description, matches: matches)
    }

    private func notes(_ object: Object, _ key: String, required: Bool) throws -> [String] {
        guard let value = object.fields[key] else {
            if required { throw schema(object.path, "is missing \"\(key)\"") }
            return []
        }
        guard case .array(let items) = value else { throw schema(object.at(key), "must be a list") }
        guard items.count <= 20 else { throw schema(object.at(key), "has more than 20 items") }
        return try items.enumerated().map { try text($0.element, path: "\(object.at(key))[\($0.offset)]", maximum: 400) }
    }

    private func wholeNumber(_ value: ContractJSONValue, path: String) throws -> Int {
        guard case .number(let text) = value, !text.contains("."), !text.lowercased().contains("e") else { throw schema(path, "must be a whole number") }
        let digits = text.drop { $0 == "-" }
        if text.hasPrefix("-"), digits.contains(where: { $0 != "0" }) { throw schema(path, "can't be negative") }
        return Int(digits) ?? Int.max
    }

    private func choice<T: RawRepresentable>(_ object: Object, _ key: String, _ type: T.Type) throws -> T where T.RawValue == String {
        guard case .string(let raw) = try value(object, key), let result = T(rawValue: raw) else { throw schema(object.at(key), "isn't one of the allowed values") }
        return result
    }

    mutating func entry(_ document: ContractJSONValue) throws -> ShipLogEntry {
        guard case .object(let top) = document else { throw schema("$", "must be an object") }
        guard top["schema"] == ContractJSONValue.string(ShipLogEntry.schemaName) else { throw schema("$.schema", "must be \"\(ShipLogEntry.schemaName)\"") }
        guard case .string(let typeName)? = top["type"], let kind = ShipLogEntry.Kind(rawValue: typeName) else {
            throw schema("$.type", "must be \"end-of-watch\" or \"decision\"")
        }
        let common: Set<String> = ["schema", "id", "type", "at", "author", "summary"]
        let own: Set<String> = kind == .endOfWatch
            ? ["state", "done", "verified", "half_done", "next", "unsure", "learned"]
            : ["status", "decided_by", "options", "choice", "reasoning", "reversible", "undo", "resolves", "supersedes"]
        let root = try expectObject(document, path: "$", known: common.union(own))
        let id = try pattern(root, "id", "an id like 20261208T143005Z-claude-code", matches: ShipLogEntry.isID)
        let at = try pattern(root, "at", "a UTC time like 2026-12-08T14:30:05Z", matches: Self.isTimestampShape)
        let author = try readAuthor(root)
        let summary = try text(root, "summary", maximum: 280)
        let body: ShipLogEntry.Body = kind == .endOfWatch ? .endOfWatch(try readWatch(root)) : .decision(try readDecision(root))
        return ShipLogEntry(id: id, at: at, author: author, summary: summary, body: body, document: document)
    }

    private mutating func readAuthor(_ root: Object) throws -> ShipLogEntry.Author {
        let object = try expectObject(try value(root, "author"), path: root.at("author"), known: ["agent", "model", "session"])
        let agent = try pattern(object, "agent", "a lowercase slug like claude-code", matches: ShipLogEntry.isAgentSlug)
        return ShipLogEntry.Author(agent: agent, model: try optionalText(object, "model", maximum: 80), session: try optionalText(object, "session", maximum: 120))
    }

    private mutating func readWatch(_ root: Object) throws -> ShipLogEntry.Watch {
        var state: ShipLogEntry.State?
        if let raw = root.fields["state"] {
            let object = try expectObject(raw, path: root.at("state"), known: ["revision", "branch", "uncommitted"])
            state = ShipLogEntry.State(
                revision: try optionalPattern(object, "revision", "a lowercase hex revision of 7 to 64 characters", matches: Self.isRevision),
                branch: try optionalText(object, "branch", maximum: 200),
                uncommitted: try object.fields["uncommitted"].map { try wholeNumber($0, path: object.at("uncommitted")) })
        }
        guard case .array(let items) = try value(root, "verified") else { throw schema(root.at("verified"), "must be a list") }
        guard items.count <= 20 else { throw schema(root.at("verified"), "has more than 20 items") }
        var verified: [ShipLogEntry.Verified] = []
        for (index, item) in items.enumerated() {
            let object = try expectObject(item, path: "\(root.at("verified"))[\(index)]", known: ["what", "how", "revision"])
            verified.append(ShipLogEntry.Verified(
                what: try text(object, "what", maximum: 300), how: try text(object, "how", maximum: 300),
                revision: try optionalPattern(object, "revision", "a lowercase hex revision of 7 to 64 characters", matches: Self.isRevision)))
        }
        return ShipLogEntry.Watch(
            state: state, done: try notes(root, "done", required: true), verified: verified,
            halfDone: try notes(root, "half_done", required: true), next: try notes(root, "next", required: true),
            unsure: try notes(root, "unsure", required: true), learned: try notes(root, "learned", required: false))
    }

    private mutating func readDecision(_ root: Object) throws -> ShipLogEntry.Decision {
        let status = try choice(root, "status", ShipLogEntry.Decision.Status.self)
        let decidedBy = try root.fields["decided_by"] == nil ? nil : choice(root, "decided_by", ShipLogEntry.Decision.Decider.self)
        if status == .made, decidedBy == nil { throw schema(root.path, "is missing \"decided_by\"") }
        guard case .array(let items) = try value(root, "options") else { throw schema(root.at("options"), "must be a list") }
        guard (2 ... 8).contains(items.count) else { throw schema(root.at("options"), "needs 2 to 8 options") }
        var options: [ShipLogEntry.Option] = []
        for (index, item) in items.enumerated() {
            let object = try expectObject(item, path: "\(root.at("options"))[\(index)]", known: ["name", "note"])
            options.append(ShipLogEntry.Option(name: try text(object, "name", maximum: 100), note: try optionalText(object, "note", maximum: 300)))
        }
        guard case .bool(let reversible) = try value(root, "reversible") else { throw schema(root.at("reversible"), "must be true or false") }
        return ShipLogEntry.Decision(
            status: status, decidedBy: decidedBy, options: options, choice: try text(root, "choice", maximum: 100),
            reasoning: try text(root, "reasoning", maximum: 800), reversible: reversible, undo: try optionalText(root, "undo", maximum: 300),
            resolves: try optionalPattern(root, "resolves", "an id like 20261208T143005Z-claude-code", matches: ShipLogEntry.isID),
            supersedes: try optionalPattern(root, "supersedes", "an id like 20261208T143005Z-claude-code", matches: ShipLogEntry.isID))
    }

    // MARK: Rules the schema can't express (docs/SHIP-LOG.md)

    static func semantics(of entry: ShipLogEntry, fileName: String?) throws {
        guard isRealTime(entry.at) else { throw ShipLogProblem("time-invalid", "\(entry.at) isn't a real UTC time") }
        if let fileName, !fileName.utf8.elementsEqual((entry.id + ".json").utf8) {
            throw ShipLogProblem("id-mismatch", "the id \(entry.id) doesn't match the file name \(fileName)")
        }
        let compact = entry.at.filter { $0 != "-" && $0 != ":" }
        guard entry.id.hasPrefix(compact + "-") else { throw ShipLogProblem("id-time-mismatch", "the id doesn't spell the time \(entry.at)") }
        let slug = String(entry.id.dropFirst(17))
        guard slug == entry.author.agent || slug.hasPrefix(entry.author.agent + "-") else {
            throw ShipLogProblem("id-agent-mismatch", "the id doesn't end with the author \(entry.author.agent)")
        }
        guard let decision = entry.decision else { return }
        var names = Set<[UInt8]>()
        for option in decision.options where !names.insert(Array(option.name.utf8)).inserted {
            throw ShipLogProblem("duplicate-option", "two options are named \(option.name)")
        }
        guard names.contains(Array(decision.choice.utf8)) else { throw ShipLogProblem("choice-not-an-option", "the choice \(decision.choice) isn't one of the options") }
        if decision.status == .proposed, decision.decidedBy != nil || decision.resolves != nil || decision.supersedes != nil {
            throw ShipLogProblem("proposal-fields", "a proposal says who decided and what it settles only once it is ruled on")
        }
        if decision.resolves != nil, decision.decidedBy != .captain {
            throw ShipLogProblem("ruling-not-captain", "only the captain's ruling can resolve a proposal")
        }
        for target in [decision.resolves, decision.supersedes].compactMap({ $0 }) where !(target < entry.id) {
            throw ShipLogProblem("reference-not-earlier", "\(target) isn't an earlier entry")
        }
    }
}
