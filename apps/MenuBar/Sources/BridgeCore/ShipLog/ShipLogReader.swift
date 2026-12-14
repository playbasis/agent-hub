import Foundation
import WorkspaceContracts

/// A checkout whose `.agent-hub/log/` folder is read. Labels are unique within
/// one reading; a Git worktree's folder name is the usual label.
public struct ShipLogWorktree: Equatable, Sendable {
    public var label: String
    public var path: String
    public init(label: String, path: String) { self.label = label; self.path = path }
}

/// Something worth knowing about a reading that isn't an entry: a file that
/// couldn't be read, a field the format doesn't define, a reference that points
/// nowhere. `code` is stable and shared with `scripts/check-ship-log.py`.
public struct ShipLogFinding: Equatable, Comparable, Sendable {
    public var code: String
    public var worktree: String?
    public var file: String?
    public var id: String?
    public var detail: String?
    /// For people; not part of the contract.
    public var message: String?

    public init(code: String, worktree: String? = nil, file: String? = nil, id: String? = nil, detail: String? = nil, message: String? = nil) {
        self.code = code; self.worktree = worktree; self.file = file; self.id = id; self.detail = detail; self.message = message
    }

    private var key: [String] { [code, worktree ?? "", file ?? "", id ?? "", detail ?? ""] }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.key.lexicographicallyPrecedes(rhs.key) }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.worktree == rhs.worktree && lhs.file == rhs.file && lhs.id == rhs.id && lhs.detail == rhs.detail
    }
}

/// Every entry found across a project's worktrees, joined by id.
///
/// The same id in two worktrees with the same content is one entry (a merge
/// carries a file into another branch). The same id with different content
/// means a record was edited or two writers collided: it is reported as a
/// conflict and kept out of every view, never silently resolved.
public struct ShipLog: Equatable, Sendable {
    public struct Placed: Equatable, Sendable {
        public var entry: ShipLogEntry
        /// Labels of the worktrees that hold a copy, in reading order.
        public var worktrees: [String]
    }

    public var worktrees: [ShipLogWorktree]
    /// Oldest first; ids start with the time.
    public var entries: [Placed]
    public var findings: [ShipLogFinding]
    /// Agent slug → id of that agent's latest end-of-watch.
    public var latestWatchByAgent: [String: String]
    /// Proposed decisions no captain's ruling has resolved.
    public var openProposals: [String]
    /// Proposal id → id of the latest ruling that resolves it.
    public var resolvedBy: [String: String]
    /// Decision id → id of the latest decision that replaces it.
    public var supersededBy: [String: String]
    /// Decisions an agent made alone that can't be undone: the convention is
    /// to propose those and wait for the captain.
    public var irreversibleWithoutRuling: [String]

    public func placed(_ id: String) -> Placed? { entries.first { $0.entry.id == id } }
}

public enum ShipLogReader {
    public static let directory = ".agent-hub/log"
    public static let defaultMaximumFiles = 2_000

    /// Reads each worktree's log folder, newest files first up to
    /// `maximumFiles`, without following symbolic links. The reads are
    /// synchronous: call it off the main thread.
    public static func read(_ worktrees: [ShipLogWorktree], maximumFiles: Int = defaultMaximumFiles) -> ShipLog {
        var findings: [ShipLogFinding] = []
        var copies: [String: [(label: String, entry: ShipLogEntry)]] = [:]
        for worktree in worktrees {
            for file in files(in: worktree, maximumFiles: maximumFiles, findings: &findings) {
                do {
                    let parsed = try ShipLogEntry.parse(file.data, fileName: file.name)
                    for warning in parsed.warnings {
                        findings.append(ShipLogFinding(code: warning.code, worktree: worktree.label, file: file.name, id: parsed.entry.id, detail: warning.detail,
                                                       message: "\(warning.detail) isn't a property the format defines"))
                    }
                    copies[parsed.entry.id, default: []].append((worktree.label, parsed.entry))
                } catch let problem as ShipLogProblem {
                    findings.append(ShipLogFinding(code: problem.code, worktree: worktree.label, file: file.name, message: problem.message))
                } catch {
                    findings.append(ShipLogFinding(code: "unreadable", worktree: worktree.label, file: file.name))
                }
            }
        }

        var placed: [ShipLog.Placed] = []
        for id in copies.keys.sorted() {
            let versions = copies[id]!
            if versions.contains(where: { $0.entry.document != versions[0].entry.document }) {
                findings.append(ShipLogFinding(code: "conflict", id: id, detail: versions.map(\.label).joined(separator: ","),
                                               message: "\(id) has different content in different worktrees, so neither copy is used"))
                continue
            }
            placed.append(ShipLog.Placed(entry: versions[0].entry, worktrees: versions.map(\.label)))
        }

        let byID = Dictionary(uniqueKeysWithValues: placed.map { ($0.entry.id, $0.entry) })
        var latest: [String: String] = [:], resolvedBy: [String: String] = [:], supersededBy: [String: String] = [:], irreversible: [String] = []
        for item in placed {
            let entry = item.entry
            switch entry.body {
            case .endOfWatch:
                latest[entry.author.agent] = entry.id
            case .decision(let decision):
                if decision.status == .made, decision.decidedBy == .agent, !decision.reversible { irreversible.append(entry.id) }
                let references: [(String?, ShipLogEntry.Decision.Status, String)] = [(decision.resolves, .proposed, "resolves"), (decision.supersedes, .made, "supersedes")]
                for (target, wanted, field) in references {
                    guard let target else { continue }
                    if let found = byID[target] {
                        if found.decision?.status == wanted {
                            if field == "resolves" { resolvedBy[target] = entry.id } else { supersededBy[target] = entry.id }
                        } else {
                            findings.append(ShipLogFinding(code: "reference-mismatch", id: entry.id, detail: target,
                                                           message: "\(entry.id) \(field) \(target), which isn't a \(wanted.rawValue) decision"))
                        }
                    } else {
                        findings.append(ShipLogFinding(code: "dangling-reference", id: entry.id, detail: target,
                                                       message: "\(entry.id) \(field) \(target), which isn't in any worktree read"))
                    }
                }
            }
        }
        let open = placed.compactMap { item -> String? in
            guard item.entry.decision?.status == .proposed, resolvedBy[item.entry.id] == nil else { return nil }
            return item.entry.id
        }
        return ShipLog(worktrees: worktrees, entries: placed, findings: findings.sorted(), latestWatchByAgent: latest, openProposals: open,
                       resolvedBy: resolvedBy, supersededBy: supersededBy, irreversibleWithoutRuling: irreversible)
    }

    private static func files(in worktree: ShipLogWorktree, maximumFiles: Int, findings: inout [ShipLogFinding]) -> [(name: String, data: Data)] {
        let manager = FileManager.default
        func kindOf(_ url: URL) -> FileAttributeType? { (try? manager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType }
        var folder = URL(fileURLWithPath: worktree.path)
        var relative = ""
        for component in [".agent-hub", "log"] {
            folder.appendPathComponent(component)
            relative += (relative.isEmpty ? "" : "/") + component
            switch kindOf(folder) {
            case nil: return []
            case .typeDirectory?: continue
            case .typeSymbolicLink?:
                findings.append(ShipLogFinding(code: "skipped-symlink", worktree: worktree.label, file: relative, message: "\(relative) is a symbolic link and was not followed"))
                return []
            default: return []
            }
        }
        let names = ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted(by: >)
        if names.count > maximumFiles {
            findings.append(ShipLogFinding(code: "too-many-files", worktree: worktree.label, detail: String(names.count - maximumFiles),
                                           message: "\(names.count - maximumFiles) older files were not read"))
        }
        var result: [(String, Data)] = []
        for name in names.prefix(maximumFiles) {
            let url = folder.appendingPathComponent(name)
            guard let attributes = try? manager.attributesOfItem(atPath: url.path), let kind = attributes[.type] as? FileAttributeType else {
                findings.append(ShipLogFinding(code: "unreadable", worktree: worktree.label, file: name))
                continue
            }
            if kind == .typeSymbolicLink {
                findings.append(ShipLogFinding(code: "skipped-symlink", worktree: worktree.label, file: name, message: "\(name) is a symbolic link and was not followed"))
                continue
            }
            guard kind == .typeRegular else { continue }
            if let size = (attributes[.size] as? NSNumber)?.intValue, size > ShipLogEntry.maximumFileBytes {
                findings.append(ShipLogFinding(code: "too-large", worktree: worktree.label, file: name, message: "\(name) is larger than \(ShipLogEntry.maximumFileBytes / 1024) KiB"))
                continue
            }
            guard let data = try? Data(contentsOf: url) else {
                findings.append(ShipLogFinding(code: "unreadable", worktree: worktree.label, file: name))
                continue
            }
            result.append((name, data))
        }
        return result
    }
}
