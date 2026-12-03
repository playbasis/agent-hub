// Local OCR smoke check for native dated-replay screenshots. This verifies
// only visible wording and reports no recognized source text.
import Foundation
import Vision

private struct Rule: Decodable {
    let image: String
    let required: [String]
    let forbidden: [String]
}

private func normal(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { !$0.isEmpty }.joined(separator: " ")
}

private func run() throws -> Bool {
    let arguments = CommandLine.arguments
    guard arguments.count == 3 else { throw CocoaError(.fileReadUnknown) }
    let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let input = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
    guard input.count <= 65_536 else { throw CocoaError(.fileReadTooLarge) }
    let rules = try JSONDecoder().decode([Rule].self, from: input)
    guard (1...50).contains(rules.count), Set(rules.map(\.image)).count == rules.count else {
        throw CocoaError(.fileReadCorruptFile)
    }
    var valid = true
    for rule in rules {
        guard rule.image.range(of: #"\A[A-Za-z0-9_-]{1,80}\.png\z"#, options: .regularExpression) != nil,
              !rule.required.isEmpty, (rule.required + rule.forbidden).allSatisfy({ !normal($0).isEmpty }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let url = directory.appendingPathComponent(rule.image)
        guard let meta = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true, let size = meta.fileSize,
              (1...24_000_000).contains(size) else {
            valid = false
            print("failed \(rule.image): missing or unsupported image")
            continue
        }
        let recognizer = VNRecognizeTextRequest()
        recognizer.recognitionLevel = .accurate
        do {
            try VNImageRequestHandler(url: url).perform([recognizer])
        } catch {
            valid = false
            print("failed \(rule.image): image could not be read")
            continue
        }
        let visible = normal((recognizer.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " "))
        let missed = rule.required.enumerated().filter { !visible.contains(normal($0.element)) }.map(\.offset)
        let leaked = rule.forbidden.enumerated().filter { visible.contains(normal($0.element)) }.map(\.offset)
        if missed.isEmpty, leaked.isEmpty {
            print("ok \(rule.image)")
        } else {
            valid = false
            print("failed \(rule.image): missing rule indexes \(missed), forbidden rule indexes \(leaked)")
        }
    }
    return valid
}

do {
    exit(try run() ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("Could not check captures. Usage: swift check-dated-replay-captures.swift IMAGE_DIR RULES_JSON\n".utf8))
    exit(2)
}
