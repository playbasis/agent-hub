import Darwin
import Foundation
import WorkspaceContracts

/// `bridge shiplog …` (docs/SHIP-LOG.md). `show` and `check` only read. `init`
/// and `add` write inside `.agent-hub/log/` of a worktree you name, never
/// overwrite and never follow a link; the app never runs them. Lives in
/// BridgeCore, like the other commands, so `main.swift` stays a dispatcher.
public enum ShipLogCommand {
    public static let usage = """
    bridge shiplog show [--worktree PATH ...] [--project PATH [--profiles DIR]] [--json]
    bridge shiplog check PATH...
    bridge shiplog init [--worktree PATH] [--print-snippet]
    bridge shiplog add --agent SLUG [--type end-of-watch|decision] [--worktree PATH] [--file BODY.json]   (JSON on stdin otherwise)
    """

    private struct Options {
        var worktrees: [String] = []
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var positional: [String] = []

        init(_ arguments: [String]) throws {
            var index = 0
            while index < arguments.count {
                let argument = arguments[index]
                switch argument {
                case "--worktree", "--project", "--profiles", "--agent", "--type", "--file":
                    guard index + 1 < arguments.count else { throw BridgeError.invalidRequest("\(argument) needs a value") }
                    if argument == "--worktree" { worktrees.append(arguments[index + 1]) } else { values[argument] = arguments[index + 1] }
                    index += 2
                case "--json", "--print-snippet":
                    flags.insert(argument)
                    index += 1
                default:
                    if argument.hasPrefix("--") { throw BridgeError.invalidRequest("Unknown option \(argument)\n\(usage)") }
                    positional.append(argument)
                    index += 1
                }
            }
        }
    }

    public static func runIncludingLinked(_ arguments: [String]) async throws {
        guard arguments.first == "show" else { return try run(arguments) }
        let options = try Options(Array(arguments.dropFirst()))
        guard let project = options.values["--project"] else { return try show(options) }
        let profile = try projectProfile(project, options)
        let scope = await ProjectLogScope.resolve(project: project, profile: profile)
        if scope.incomplete {
            FileHandle.standardError.write(Data("Some linked worktrees could not be checked.\n".utf8))
        }
        try show(options, resolved: scope.worktrees)
    }

    public static func run(_ arguments: [String]) throws {
        guard let verb = arguments.first else {
            print(usage)
            return
        }
        let options = try Options(Array(arguments.dropFirst()))
        switch verb {
        case "show": try show(options)
        case "check": try check(options)
        case "init": try initialize(options)
        case "add": try add(options)
        default: throw BridgeError.invalidRequest("Unknown shiplog command \"\(verb)\"\n\(usage)")
        }
    }

    // MARK: show

    private static func absolute(_ path: String) -> String {
        URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.path
    }

    private static func projectProfile(_ project: String, _ options: Options) throws -> ProjectProfile {
        let directory = options.values["--profiles"].map { URL(fileURLWithPath: $0) } ?? ProjectProfileStore.directory
        guard let profile = ProjectProfileStore.load(from: directory).profiles[ProjectProfileStore.canonical(project)] else {
            throw BridgeError.invalidRequest("No project profile for \(project) in \(directory.path)")
        }
        return profile
    }

    private static func show(_ options: Options, resolved: [ShipLogWorktree]? = nil) throws {
        var worktrees = options.worktrees.map { ShipLogWorktree(label: URL(fileURLWithPath: absolute($0)).lastPathComponent, path: absolute($0)) }
        if let resolved { worktrees += resolved }
        else if let project = options.values["--project"] {
            let profile = try projectProfile(project, options)
            worktrees += (profile.worktrees ?? []).map { ShipLogWorktree(label: $0.name, path: $0.path) }
            worktrees.append(ShipLogWorktree(label: profile.name, path: profile.project))
        }
        if worktrees.isEmpty {
            let here = FileManager.default.currentDirectoryPath
            worktrees = [ShipLogWorktree(label: URL(fileURLWithPath: here).lastPathComponent, path: here)]
        }
        // One folder is read once, and labels stay unique so entries say where they live.
        var seenPaths = Set<String>(), seenLabels = Set<String>(), unique: [ShipLogWorktree] = []
        for worktree in worktrees where seenPaths.insert(worktree.path).inserted {
            let label = seenLabels.insert(worktree.label).inserted ? worktree.label : worktree.path
            seenLabels.insert(label)
            unique.append(ShipLogWorktree(label: label, path: worktree.path))
        }
        let log = ShipLogReader.read(unique)
        if options.flags.contains("--json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(log.report), as: UTF8.self))
        } else {
            print(log.text)
        }
    }

    // MARK: check

    private static func check(_ options: Options) throws {
        guard !options.positional.isEmpty else { throw BridgeError.invalidRequest("Name the files or folders to check\n\(usage)") }
        let manager = FileManager.default
        var checked = 0, refused = 0
        func report(_ problem: String, _ path: String) {
            refused += 1
            print("\(path): \(problem)")
        }
        for argument in options.positional {
            let path = absolute(argument)
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: path, isDirectory: &isDirectory) else {
                checked += 1
                report("not found", argument)
                continue
            }
            var files = [URL(fileURLWithPath: path)]
            if isDirectory.boolValue {
                files = ((try? manager.contentsOfDirectory(atPath: path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
                    .map { URL(fileURLWithPath: path).appendingPathComponent($0) }
            }
            for file in files {
                checked += 1
                let attributes = try? manager.attributesOfItem(atPath: file.path)
                if isDirectory.boolValue, attributes?[.type] as? FileAttributeType != .typeRegular {
                    report("isn't a regular file, so it was not read", file.path)
                } else if let size = (attributes?[.size] as? NSNumber)?.intValue, size > ShipLogEntry.maximumFileBytes {
                    report("too-large: is larger than \(ShipLogEntry.maximumFileBytes / 1024) KiB", file.path)
                } else if let data = try? Data(contentsOf: file) {
                    do {
                        _ = try ShipLogEntry.parse(data, fileName: file.lastPathComponent, strict: true)
                        print("ok \(file.path)")
                    } catch let problem as ShipLogProblem {
                        report(problem.description, file.path)
                    } catch {
                        report("couldn't be read", file.path)
                    }
                } else {
                    report("couldn't be read", file.path)
                }
            }
        }
        if refused > 0 { throw BridgeError.invalidRequest("\(refused) of \(checked) refused") }
    }

    // MARK: init

    /// The log folder of a worktree, created if it's missing. Refuses to write
    /// through a link.
    private static func logFolder(_ options: Options) throws -> URL {
        let manager = FileManager.default
        var folder = URL(fileURLWithPath: absolute(options.worktrees.first ?? manager.currentDirectoryPath))
        for component in [".agent-hub", "log"] {
            folder.appendPathComponent(component)
            switch (try? manager.attributesOfItem(atPath: folder.path))?[.type] as? FileAttributeType {
            case nil: try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            case .typeDirectory?: break
            default: throw BridgeError.invalidRequest("\(folder.path) isn't a plain folder; the ship's log won't be written through a link")
            }
        }
        return folder
    }

    private static func initialize(_ options: Options) throws {
        if !options.flags.contains("--print-snippet") {
            let readme = try logFolder(options).appendingPathComponent("README.md")
            if FileManager.default.fileExists(atPath: readme.path) {
                FileHandle.standardError.write(Data("\(readme.path) already exists and was left as it is\n".utf8))
            } else {
                try Data((ShipLogGuide.directoryReadme + "\n").utf8).write(to: readme, options: .withoutOverwriting)
                FileHandle.standardError.write(Data("Wrote \(readme.path)\nAdd this to AGENTS.md (it isn't edited for you):\n\n".utf8))
            }
        }
        print(ShipLogGuide.instructionSnippet)
    }

    // MARK: add

    private static let keyOrder = ["schema", "id", "type", "at", "author", "summary", "state", "status", "decided_by", "options", "choice", "reasoning",
                                   "reversible", "undo", "resolves", "supersedes", "done", "verified", "half_done", "next", "unsure", "learned"]

    /// Two-space JSON with the usual key order first, then extensions.
    private static func render(_ value: ContractJSONValue, indent: String = "") -> String {
        let next = indent + "  "
        switch value {
        case .null: return "null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let text): return text
        case .string(let text):
            let data = (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8)
            return String(decoding: data, as: UTF8.self)
        case .array(let items):
            return items.isEmpty ? "[]" : "[\n" + items.map { next + render($0, indent: next) }.joined(separator: ",\n") + "\n\(indent)]"
        case .object(let fields):
            let keys = fields.keys.sorted { lhs, rhs in
                let (a, b) = (keyOrder.firstIndex(of: lhs) ?? keyOrder.count, keyOrder.firstIndex(of: rhs) ?? keyOrder.count)
                return a == b ? lhs < rhs : a < b
            }
            return keys.isEmpty ? "{}" : "{\n" + keys.map { "\(next)\(render(.string($0))): \(render(fields[$0]!, indent: next))" }.joined(separator: ",\n") + "\n\(indent)}"
        }
    }

    private static func add(_ options: Options) throws {
        let agent = try { () throws -> String in
            guard let agent = options.values["--agent"], ShipLogEntry.isAgentSlug(agent) else {
                throw BridgeError.invalidRequest("--agent needs a lowercase slug such as claude-code, codex or human")
            }
            return agent
        }()
        let input: Data
        if let file = options.values["--file"] {
            input = try Data(contentsOf: URL(fileURLWithPath: absolute(file)))
        } else if isatty(0) != 0 {
            throw BridgeError.invalidRequest("Pipe the entry's JSON in, or name it with --file")
        } else {
            input = FileHandle.standardInput.readDataToEndOfFile()
        }
        guard input.count <= ShipLogEntry.maximumFileBytes else { throw BridgeError.invalidRequest("An entry is at most \(ShipLogEntry.maximumFileBytes / 1024) KiB") }
        guard case .object(var fields) = try ContractJSONValue.parse(input) else { throw BridgeError.invalidRequest("The entry must be a JSON object") }

        // Fill in what the writer would otherwise have to get exactly right.
        fields["schema"] = fields["schema"] ?? .string(ShipLogEntry.schemaName)
        if let type = options.values["--type"] {
            guard fields["type"] == nil || fields["type"] == ContractJSONValue.string(type) else { throw BridgeError.invalidRequest("--type \(type) disagrees with the entry's own type") }
            fields["type"] = .string(type)
        }
        var author = fields["author"]?.objectValue ?? [:]
        guard author["agent"] == nil || author["agent"] == ContractJSONValue.string(agent) else { throw BridgeError.invalidRequest("--agent \(agent) disagrees with the entry's author") }
        author["agent"] = .string(agent)
        fields["author"] = .object(author)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        let at = fields["at"]?.stringValue ?? formatter.string(from: Date())
        fields["at"] = .string(at)
        let explicit = fields["id"]?.stringValue
        let base = explicit ?? at.filter { $0 != "-" && $0 != ":" } + "-" + agent

        let folder = try logFolder(options)
        for attempt in 1 ... 20 {
            let id = attempt == 1 ? base : "\(base)-\(attempt)"
            fields["id"] = .string(id)
            let text = render(.object(fields)) + "\n"
            do {
                _ = try ShipLogEntry.parse(Data(text.utf8), fileName: id + ".json", strict: true)
            } catch let problem as ShipLogProblem {
                throw BridgeError.invalidRequest("Nothing was written: \(problem)")
            }
            let path = folder.appendingPathComponent(id + ".json").path
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
            if descriptor < 0 {
                if errno == EEXIST, explicit == nil { continue }
                throw BridgeError.invalidRequest(errno == EEXIST ? "\(path) already exists; entries are never overwritten" : "Couldn't create \(path): \(String(cString: strerror(errno)))")
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: Data(text.utf8))
            print(path)
            return
        }
        throw BridgeError.invalidRequest("Couldn't find a free id near \(base)")
    }
}
