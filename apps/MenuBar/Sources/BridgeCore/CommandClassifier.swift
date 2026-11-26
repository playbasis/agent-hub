import Foundation

/// The checks a project says verify its work. Some come from the project's own
/// files (a package.json script that runs `node tools/physics-test.mjs`), some
/// from a file the operator writes (`.agent-hub/verifiers.json`), so a project
/// whose checks aren't called "test" is still recognised by what it uses.
public struct ProjectVerifiers: Equatable, Sendable {
    public struct Verifier: Equatable, Sendable {
        public var name: String
        /// A lowercase fragment of a command, e.g. "tools/slalom.mjs".
        public var match: String
        public var declaredByOperator: Bool
    }
    public var verifiers: [Verifier]
    public static let none = ProjectVerifiers(verifiers: [])

    public func matches(_ command: String) -> Verifier? {
        let lower = command.lowercased()
        return verifiers.first { lower.contains($0.match) }
    }

    // MARK: Loading

    private static let lock = NSLock()
    private static var cache: [String: (at: Date, value: ProjectVerifiers)] = [:]

    /// The checks of several folders together (a worktree and its main checkout), first declaration wins.
    public static func merged(_ projects: [String]) -> ProjectVerifiers {
        var list: [Verifier] = []
        var seen = Set<String>()
        for project in projects where seen.insert(project).inserted {
            for verifier in load(project: project).verifiers {
                if let index = list.firstIndex(where: { $0.match == verifier.match }) {
                    // An operator's declaration wins over one inferred from package.json.
                    if verifier.declaredByOperator, !list[index].declaredByOperator { list[index] = verifier }
                } else { list.append(verifier) }
            }
        }
        return ProjectVerifiers(verifiers: list)
    }

    /// Reads small files in the project folder (package.json and the optional
    /// declaration). Cached briefly: collection looks at many sessions of one
    /// project. Nothing outside the project is read.
    public static func load(project: String?, now: Date = Date()) -> ProjectVerifiers {
        guard let project, project.hasPrefix("/") else { return .none }
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[project], now.timeIntervalSince(hit.at) < 60 { return hit.value }
        var found: [Verifier] = []
        // Declared by the operator.
        if let data = readSmall(project + "/.agent-hub/verifiers.json"),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let list = root["verifiers"] as? [[String: Any]] {
            for entry in list.prefix(100) {
                guard let match = (entry["match"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), (3 ... 200).contains(match.count) else { continue }
                let name = (entry["name"] as? String).map { String($0.prefix(60)) } ?? match
                found.append(Verifier(name: name, match: match, declaredByOperator: true))
            }
        }
        // The project's own scripts.
        if let data = readSmall(project + "/package.json"),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let scripts = root["scripts"] as? [String: String] {
            for (key, body) in scripts.sorted(by: { $0.key < $1.key }).prefix(200) where isCheckName(key) {
                for file in scriptFiles(in: body) where !found.contains(where: { $0.match == file }) {
                    found.append(Verifier(name: key, match: file, declaredByOperator: false))
                }
            }
        }
        let value = ProjectVerifiers(verifiers: found)
        cache[project] = (now, value)
        return value
    }

    static func isCheckName(_ key: String) -> Bool {
        let lower = key.lowercased()
        return ["test", "check", "verify", "validate", "e2e"].contains { lower == $0 || lower.hasPrefix($0 + ":") || lower.hasPrefix($0 + "-") || lower.hasPrefix($0 + "_") }
    }

    /// File paths a script body runs, lowercased: `node tools/physics-test.mjs` → `tools/physics-test.mjs`.
    static func scriptFiles(in body: String) -> [String] {
        let pattern = #"[\w./@-]+\.(?:mjs|cjs|js|ts|py|sh|rb)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(body.startIndex..., in: body)
        return regex.matches(in: body, range: range).compactMap { Range($0.range, in: body).map { String(body[$0]).lowercased() } }
            .filter { !$0.hasPrefix("node_modules/") && $0.count >= 3 }
    }

    private static func readSmall(_ path: String) -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 262_144 else { return nil }
        return FileManager.default.contents(atPath: path)
    }
}

/// Decides, from a shell command's text, whether it ran a check, a review of
/// changes, or a read-only look. The text is examined while a record is parsed
/// and never kept: only the category survives.
public enum CommandClassifier {
    public static let testsCategory = "tests"

    /// "tests", "review", "research", or nil when the command says nothing about
    /// what it was for (the caller's default applies).
    public static func category(command: String, verifiers: ProjectVerifiers = .none) -> String? {
        // Here-document bodies are text being written, not commands being run.
        let script = ShellEdits.splitHeredocs(String(command.prefix(40_000))).script
        let segments = split(script.prefix(4_000))
        if verifiers.matches(command) != nil || segments.contains(where: runsACheck) { return testsCategory }
        if segments.contains(where: { reviewsChanges($0) }) { return "review" }
        // Research means the whole command only looks: a script run, a here-document
        // write or a redirect to a file anywhere in it makes it something else, even
        // when its output is piped through head or tail.
        let writes = script.contains("<<") || script.range(of: #"(?:^|[^>0-9&|])>>?\s*[\w./~@-]"#, options: .regularExpression) != nil
        if !writes, !segments.isEmpty, segments.allSatisfy({ readsOnly($0) || isHarmlessHelper($0) }), segments.contains(where: { readsOnly($0) }) { return "research" }
        return nil
    }

    /// The command with its separators broken apart: `cd x && node a.mjs | tee` → three simple commands.
    static func split(_ command: Substring) -> [[String]] {
        var segments: [[String]] = []
        var current: [String] = []
        var token = ""
        var quote: Character?
        func flushToken() { if !token.isEmpty { current.append(token); token = "" } }
        func flushSegment() { flushToken(); if !current.isEmpty { segments.append(current); current = [] } }
        for character in command {
            if let open = quote {
                if character == open { quote = nil } else { token.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "&" || character == ";" || character == "|" || character == "\n" || character == "(" || character == ")" || character == "`" {
                flushSegment()
            } else if character == " " || character == "\t" {
                flushToken()
            } else { token.append(character) }
        }
        flushSegment()
        return segments.map(skipPrefix)
    }

    /// Drops `VAR=value` assignments, `sudo`, `time`, `env` and `cd`/`export`-style commands' arguments.
    private static func skipPrefix(_ words: [String]) -> [String] {
        var index = 0
        while index < words.count {
            let word = words[index]
            if word.contains("="), !word.hasPrefix("-"), word.firstIndex(of: "=").map({ word[..<$0].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } }) == true { index += 1; continue }
            if ["sudo", "time", "env", "nice", "nohup", "exec", "command"].contains(word) { index += 1; continue }
            break
        }
        return Array(words[index...])
    }

    private static let testPrograms: Set<String> = ["pytest", "py.test", "xctest", "jest", "vitest", "ctest", "mocha", "tox", "nox", "phpunit", "rspec", "bats", "ava", "tap"]
    private static let verbPrograms: Set<String> = ["swift", "cargo", "go", "dotnet", "flutter", "deno", "bun", "mix", "rake", "gradle", "gradlew", "mvn", "mvnw", "xcodebuild", "ruby", "php", "elixir", "dart"]
    private static let scriptRunners: Set<String> = ["node", "nodejs", "python", "python3", "ruby", "bash", "sh", "zsh", "deno", "bun", "tsx", "ts-node", "npx", "php", "perl"]
    private static let packageManagers: Set<String> = ["npm", "yarn", "pnpm", "bun", "npx", "pnpx"]
    private static let checkTargets: Set<String> = ["test", "tests", "check", "verify", "ci", "e2e", "spec", "specs", "validate"]

    private static func program(_ word: String) -> String { (word as NSString).lastPathComponent.lowercased() }

    /// Flags of package managers that take a value, so the value isn't mistaken for the subcommand.
    private static let valueFlags: Set<String> = ["--filter", "-F", "--dir", "-C", "--cwd", "--prefix", "--workspace", "-w", "--project", "--config", "-c", "--cache"]

    static func runsACheck(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        // A wrapper that runs another command after `--`: `tool run -- node --test x`.
        if let dashes = words.firstIndex(of: "--"), dashes > 0, dashes + 1 < words.count, runsACheck(Array(words[(dashes + 1)...])) { return true }
        let name = program(first)
        let rest = Array(words.dropFirst())
        if testPrograms.contains(name) { return true }
        if name == "playwright" || name == "cypress" { return rest.contains { ["test", "run"].contains($0) } }
        if verbPrograms.contains(name) { return rest.prefix(3).contains { checkTargets.contains($0.lowercased()) && $0.lowercased() != "ci" } || (name == "xcodebuild" && rest.contains("test")) }
        if name == "make" || name == "just" || name == "task" { return rest.contains { checkTargets.contains($0.lowercased()) } }
        if packageManagers.contains(name) {
            // Positional words only: `--filter pkg` and the like consume their value.
            var args: [String] = []
            var skipNext = false
            for word in rest {
                if skipNext { skipNext = false; continue }
                if word.hasPrefix("-") { skipNext = valueFlags.contains(word) && !word.contains("="); continue }
                args.append(word)
            }
            // pnpm exec vitest run x, yarn dlx jest: the program after exec is what ran.
            if let runner = args.first, ["exec", "dlx", "x"].contains(runner), let at = rest.firstIndex(of: runner), at + 1 < rest.count { return runsACheck(Array(rest[(at + 1)...])) }
            if name == "npx" || name == "pnpx" { return args.first.map { testPrograms.contains(program($0)) || program($0) == "playwright" } ?? false }
            if args.first == "run" || args.first == "run-script" { args.removeFirst() }
            guard let target = args.first?.lowercased() else { return false }
            return ProjectVerifiers.isCheckName(target) || checkTargets.contains(target)
        }
        // node --test / --check, python -m unittest | pytest | tox.
        if ["node", "nodejs"].contains(name), rest.contains(where: { $0 == "--test" || $0.hasPrefix("--test-") || $0 == "--check" || $0 == "-c" && false }) { return true }
        if name.hasPrefix("python"), let m = rest.firstIndex(of: "-m"), m + 1 < rest.count, ["unittest", "pytest", "doctest", "tox", "nox", "nose", "nose2", "coverage"].contains(rest[m + 1]) { return true }
        if scriptRunners.contains(name), let file = rest.first(where: { !$0.hasPrefix("-") }) {
            if looksLikeACheckFile(file) { return true }
            // A script run with a check-like subcommand: `python3 tool.py validate`.
            if let at = rest.firstIndex(of: file), at + 1 < rest.count, ["check", "verify", "validate", "test", "tests"].contains(rest[at + 1].lowercased()) { return true }
            return false
        }
        // A script run directly: ./scripts/check.sh, tools/feel-test.mjs
        return looksLikeACheckFile(first) && (first.hasPrefix("./") || first.hasPrefix("/") || first.contains("/"))
    }

    /// `physics-test.mjs`, `test_models.py`, `models.test.ts`, `check.sh`, `verify-release.sh`.
    static func looksLikeACheckFile(_ path: String) -> Bool {
        let file = (path as NSString).lastPathComponent.lowercased()
        let stem = (file as NSString).deletingPathExtension
        // A glob or a bare suffix (".test.ts", "*.spec.js") names no file.
        guard !file.hasPrefix("."), !file.contains("*"), !stem.isEmpty else { return false }
        guard ["mjs", "cjs", "js", "ts", "tsx", "py", "sh", "rb", "pl", "php"].contains((file as NSString).pathExtension) else { return false }
        if stem.hasPrefix("test") || stem.hasPrefix("check") || stem.hasPrefix("verify") || stem.hasPrefix("validate") { return true }
        return ["-test", "_test", ".test", "-tests", "_tests", ".spec", "-spec", "_spec", "-check", "_check", "-verify", "_verify", "-validate", "_validate", "-e2e", "_e2e", ".e2e"].contains { stem.hasSuffix($0) }
    }

    private static func reviewsChanges(_ words: [String]) -> Bool {
        guard let first = words.first, program(first) == "git" else { return false }
        return words.dropFirst().first { !$0.hasPrefix("-") }.map { ["diff", "show", "log", "status", "blame", "shortlog"].contains($0) } ?? false
    }

    private static func readsOnly(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        if program(first) == "sed", words.contains(where: { $0.hasPrefix("-") && $0.contains("i") && !$0.contains("n") }) { return false }
        return ["rg", "grep", "egrep", "fgrep", "cat", "sed", "find", "head", "tail", "ls", "wc", "awk", "fd", "bat", "tree", "stat", "file", "less", "date", "df", "du", "uname", "whoami", "hostname", "which", "whereis", "sort", "uniq", "cut", "tr", "jq", "nl", "ps", "lsof", "pgrep", "readlink", "realpath", "basename", "dirname", "xxd", "od", "shasum"].contains(program(first))
    }

    /// Words that change nothing and say nothing about purpose.
    private static func isHarmlessHelper(_ words: [String]) -> Bool {
        guard let first = words.first else { return true }
        return ["cd", "echo", "printf", "pwd", "true", "false", "set", "export", "sleep", "test", "["].contains(program(first)) || first.hasSuffix("=") || first.contains("=") && !first.hasPrefix("-")
    }
}
