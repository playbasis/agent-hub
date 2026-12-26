import Foundation

/// What a shell command did to files and to a check's result, read from its text
/// and its output while a record is parsed. Real sessions edit through
/// `python3 - <<EOF … s.replace("old","new")`, `sed -i` and `cat > file`, and run
/// checks through pipes that hide the exit code, so neither the Edit tool nor an
/// exit status is enough. Nothing here keeps text: only paths, numbers and a verdict.
public enum ShellEdits {
    /// The command with here-document bodies removed, and the bodies themselves.
    /// A README that mentions `npm run test:gearbox` inside a heredoc did not run it.
    public static func splitHeredocs(_ command: String) -> (script: String, bodies: [String]) {
        guard command.contains("<<") else { return (command, []) }
        var script: [Substring] = []
        var bodies: [String] = []
        var terminator: String?
        var body: [Substring] = []
        for line in command.split(separator: "\n", omittingEmptySubsequences: false) {
            if let end = terminator {
                if line.trimmingCharacters(in: .whitespaces) == end { bodies.append(body.joined(separator: "\n")); body = []; terminator = nil } else { body.append(line) }
                continue
            }
            script.append(line)
            if let marker = heredocMarker(String(line)) { terminator = marker }
        }
        if terminator != nil { bodies.append(body.joined(separator: "\n")) }
        return (script.joined(separator: "\n"), bodies)
    }

    private static func heredocMarker(_ line: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<<-?\s*['"]?([A-Za-z_][A-Za-z0-9_]*)['"]?"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[range])
    }

    public struct Edit: Equatable, Sendable {
        /// Paths the command writes, as written in it.
        public var files: [String]
        public var numberChanges: [SessionFinding.NumberChange]
    }

    private static let sourceExtensions = "mjs|cjs|js|jsx|ts|tsx|py|sh|rb|swift|rs|go|java|kt|json|md|html|css|yml|yaml|toml|sql|txt"

    /// The files a command writes and any numbers it changes, or nil when it
    /// doesn't look like it edits anything.
    public static func edit(in command: String) -> Edit? {
        let (script, bodies) = splitHeredocs(command)
        let all = script + "\n" + bodies.joined(separator: "\n")
        var files: [String] = []
        func add(_ path: String) {
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "'\"`;)")).replacingOccurrences(of: "~/", with: "")
            guard clean.count >= 3, clean.count <= 300, !clean.hasPrefix("-"), !clean.contains("$("), !clean.contains("*"), !files.contains(clean) else { return }
            files.append(clean)
        }
        // Redirections and tee: cat > file, echo x >> file.
        let unquoted = script.replacingOccurrences(of: #""[^"\n]*>[^"\n]*"|'[^'\n]*>[^'\n]*'"#, with: "''", options: .regularExpression)
        for match in matches(#"(?:^|[^>0-9&=\-])>>?\s*["']?([\w./~@-]+\.[A-Za-z0-9]{1,6})\b"#, in: unquoted) { add(match) }
        for match in matches(#"\btee\s+(?:-a\s+)?([\w./~@-]+)"#, in: script) { add(match) }
        // sed -i and perl -pi edit their last file arguments in place.
        for words in CommandClassifier.split(script.prefix(4_000)) {
            guard let first = words.first, ["sed", "gsed", "perl"].contains((first as NSString).lastPathComponent),
                  words.dropFirst().contains(where: { $0.range(of: #"^-[A-Za-z]*i"#, options: .regularExpression) != nil }) else { continue }
            for word in words.dropFirst() where word.range(of: #"^[\w./~@-]+\.(?:\#(sourceExtensions))$"#, options: .regularExpression) != nil { add(word) }
        }
        // A script run from a here-document or -c that opens a file for writing.
        let writes = all.range(of: #"open\([^)]*['"]w['"]|\.write_text\(|writeFileSync\(|File\.write\(|(?<!stdout)(?<!stderr)\.write\("#, options: .regularExpression) != nil
        if writes {
            for match in matches(#"['"]([\w./~@-]+\.(?:\#(sourceExtensions)))['"]"#, in: all) { add(match) }
        }
        guard !files.isEmpty else { return nil }
        var changes = sedNumberChanges(script) + literalPairChanges(all)
        changes = Array(changes.prefix(8))
        return Edit(files: files, numberChanges: changes)
    }

    /// `s/maxHits = 8/maxHits = 16/`: the same text with different numbers.
    static func sedNumberChanges(_ text: String) -> [SessionFinding.NumberChange] {
        var result: [SessionFinding.NumberChange] = []
        guard let regex = try? NSRegularExpression(pattern: #"\bs/((?:[^/\\]|\\.)+)/((?:[^/\\]|\\.)*)/"#) else { return [] }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) else { continue }
            result += TranscriptFindings.numberChanges(old: String(text[a]), new: String(text[b]))
        }
        return result
    }

    /// Adjacent quoted strings that differ only in numbers: `s.replace("max = 8", "max = 16")`.
    static func literalPairChanges(_ text: String) -> [SessionFinding.NumberChange] {
        guard let regex = try? NSRegularExpression(pattern: #"(?:"([^"\n]{1,400})"|'([^'\n]{1,400})')"#) else { return [] }
        let literals = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> String? in
            for group in 1 ... 2 { if let range = Range(match.range(at: group), in: text) { return String(text[range]) } }
            return nil
        }
        var result: [SessionFinding.NumberChange] = []
        for index in literals.indices.dropLast() {
            result += TranscriptFindings.numberChanges(old: literals[index], new: literals[index + 1])
            if result.count >= 8 { break }
        }
        return result
    }

    private static func matches(_ pattern: String, group: Int = 1, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    /// Files a command reads to look at them (Codex has no Read tool): `cat f`, `sed -n 1,80p f`, `head f`, `nl -ba f`.
    public static func readFiles(in command: String) -> [String] {
        var files: [String] = []
        for words in CommandClassifier.split(ShellEdits.splitHeredocs(command).script.prefix(4_000)) {
            guard let first = words.first else { continue }
            let program = (first as NSString).lastPathComponent.lowercased()
            guard ["cat", "sed", "head", "tail", "nl", "bat", "less", "more"].contains(program) else { continue }
            if program == "sed", words.contains(where: { $0.hasPrefix("-") && $0.contains("i") && !$0.contains("n") }) { continue }
            for word in words.dropFirst() where !word.hasPrefix("-") && word.range(of: #"^[\w./~@-]+\.[A-Za-z0-9]{1,6}$"#, options: .regularExpression) != nil {
                if !files.contains(word) { files.append(word) }
            }
        }
        return Array(files.prefix(8))
    }

    // MARK: Check results

    /// Whether a check's output says it failed, passed, or says nothing. Pipes like
    /// `| tail` make the exit status the pipe's, so the output is read too. Only
    /// the verdict survives.
    public enum Verdict: Equatable, Sendable { case failed, passed, unknown }

    public static func verdict(output: String, isError: Bool) -> Verdict {
        // Colour codes split words, and a passing test's own name can say "fail".
        let plain = String(output.suffix(8_000))
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
        let tail = plain.replacingOccurrences(of: #"(?m)^\s*[✓✔](?![^\n]*(?:Test run|Suite))[^\n]*$"#, with: "", options: .regularExpression)
        // A call the person or harness turned down never ran.
        if tail.range(of: #"(?i)doesn['’]t want to proceed|tool use was rejected|Permission to use \w+ has been denied"#, options: .regularExpression) != nil { return .unknown }
        // An empty selection can exit zero and print a green suite banner,
        // or exit nonzero because no tests matched. Neither is a check result.
        let empty = [
            #"(?i)\bno (?:matching )?(?:tests?|test files) (?:found|ran|were (?:found|run|executed|collected|selected)|to run|matched|executed)\b"#,
            #"(?i)\[no test files\]"#,
            #"(?i)\b(?:executed|ran|collected|selected)\s+0\s+(?:tests?|checks?|specs?)\b"#,
            #"(?i)\b0\s+(?:tests?|checks?|specs?)\s+(?:executed|ran|collected|selected)\b"#,
            #"(?im)^\s*(?:#\s*)?tests?\s*:?\s*0\s*$"#,
        ].contains { tail.range(of: $0, options: .regularExpression) != nil }
        let failed = [#"(?m)^\s*(?:--- )?(?:FAIL|FAILED|not ok|ERROR)\b"#, #"(?m)^\s*[✗✘✖]"#,
                      #"\b[1-9]\d*\s+(?:\w+\s+){0,2}(?:check|test|spec)s?(?:\(s\))?\s+failed\b"#, #"(?im)^\s*(?:tests?|checks?)\s+failed\b"#,
                      #"(?i)\bfail(?:ures?|ed)?:\s*[1-9]"#, #"(?i)\b[1-9]\d*\s+(?:failed|failing|failures?)\b"#, #"(?m)^\s*[1-9]\d*\s+fail\s*$"#,
                      #"(?m)^\s*Test Suite .* failed"#, #"(?m)^# fail [1-9]"#, #"(?i)\bAssertionError\b"#,
                      #"\*\* (?:TEST|BUILD) FAILED \*\*"#, #"(?m)^(?:\[\w+\] )?BUILD FAIL(?:ED|URE)\b"#,
                      #"(?m)\berror(?:\[E\d+\])?: could not compile\b"#, #"\berror TS\d+:"#,
                      #"(?i)\bfound [1-9]\d* (?:errors?|violations?)\b"#, #"(?m)^\s*[1-9]\d* errors?, \d+ warnings?"#,
                      #"(?i)\b[1-9]\d* problems? \([1-9]"#, #"(?i)\b\d+ passed, [1-9]\d* errors?\b"#,
                      #"(?i)\brecorded an issue\b"#, #"\bSome tests failed\b"#,
                      #"(?i)\b[1-9]\d* errors? found\b"#, #"\bTest failed\."#].contains { tail.range(of: $0, options: .regularExpression) != nil }
        let passed = [#"(?i)\b(?:checks?|tests?|specs?)\s+passed\b"#, #"(?i)\b(?:executed|ran)\s+[1-9]\d*\s+tests?[^\r\n]*\b0\s+failures?\b"#,
                      #"(?m)^\s*Test Suite 'All tests' passed"#, #"(?i)\b[1-9]\d*\s+(?:passed|passing)\b"#,
                      #"\*\* (?:TEST|BUILD) SUCCEEDED \*\*"#, #"(?m)^(?:\[\w+\] )?BUILD SUCCESS(?:FUL)?\b"#,
                      #"(?m)^ok\s+\S+\s+(?:[\d.]+s|\(cached\))"#, #"(?m)^\s*[1-9]\d*\s+pass\s*$"#, #"(?m)^# pass [1-9]"#,
                      #"(?i)\bsuccess: no issues found\b"#, #"(?i)\bno problems found\b"#, #"(?i)\bfound 0 (?:errors|violations)\b"#,
                      #"(?m)^\s*0 errors, 0 warnings"#, #"\b[1-9]\d* (?:examples?|tests?), 0 failures\b"#,
                      #"\bAll tests passed\b"#, #"(?m)^OK \([1-9]\d* tests?"#, #"(?m)^Passed!"#, #"(?m)^Ran [1-9]\d* tests? in [^\n]*\n(?:[ \t]*\n)*OK\b"#].contains { plain.range(of: $0, options: .regularExpression) != nil }
        // "0 tests" from one framework says nothing when another one ran some.
        let ran = tail.range(of: #"(?i)\b[1-9]\d*\s+(?:(?:tests?|checks?|specs?)\s+)?(?:passed|passing)\b|\b(?:executed|ran)\s+[1-9]\d*\s+tests?\b|(?m)^\s*[1-9]\d*\s+pass\s*$"#, options: .regularExpression) != nil
        if empty, !ran, !failed { return .unknown }
        if isError || failed { return .failed }
        if tail.range(of: #"(?i)\b0\s+(?:tests?|checks?|specs?)\s+passed\b"#, options: .regularExpression) != nil { return .unknown }
        return passed ? .passed : .unknown
    }
}
