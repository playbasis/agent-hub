import Foundation

public struct AntigravityCounters: Codable, Equatable, Sendable {
    public let reportedInput: Int?
    public let reportedOutput: Int?
    public let reportedCacheRead: Int?
}

/// Projection of the App's observed local JSONL format. Codable skips text,
/// thinking, tool arguments and outputs; none are persisted or sent anywhere.
enum AntigravityTranscript {
    private struct Row: Decodable {
        let step_index: Int
        let created_at: String
        let type: String
        let status: String
        let source: String
        let model: String?
        let input_tokens: Int?
        let output_tokens: Int?
        let cache_read_tokens: Int?
        let tool_calls: [Call]?
        struct Call: Decodable { let name: String }
    }

    static func hydrate(_ session: inout ActivitySession, bytes: Data, now: Date) {
        guard bytes.count <= 2 * 1024 * 1024, bytes.last == 10 else { return }
        let lines = bytes.split(separator: 10, omittingEmptySubsequences: true)
        guard (1...5_000).contains(lines.count) else { return }
        let decoder = JSONDecoder()
        var ids = Set<Int>()
        var turns: [ActivityTurn] = []
        var current: ActivityTurn?
        var requests = 0, inputSamples = 0, outputSamples = 0, cacheSamples = 0
        var rawInput = 0, rawOutput = 0, rawCache = 0
        var observedStart: Date?, previousIndex = -1
        let nativeID = session.nativeID
        func counter(_ value: Int?) -> Int? { value.flatMap { (0...100_000_000).contains($0) ? $0 : nil } }
        func identity(_ kind: String, index: Int, at: Date) -> String {
            "antigravity:\(nativeID):\(kind):\(index):\(Int64(at.timeIntervalSince1970 * 1_000_000))"
        }
        func anchor(_ index: Int, at: Date, prompt: Int?) -> ActivityTurn {
            .init(id: identity("start", index: index, at: at), startedAt: at, status: "observed",
                  promptCount: prompt, usageIsPartial: true, modelSteps: [], modelStepsComplete: false)
        }
        for bytes in lines {
            guard bytes.count <= 256 * 1024, let row = try? decoder.decode(Row.self, from: Data(bytes)),
                  (0...10_000_000).contains(row.step_index), row.step_index > previousIndex,
                  ids.insert(row.step_index).inserted, let at = ISO8601.date(row.created_at), at <= now else { return }
            previousIndex = row.step_index
            if row.step_index == 0 { observedStart = at }
            if row.type == "USER_INPUT", row.source == "USER_EXPLICIT" {
                if let current { turns.append(current) }
                current = anchor(row.step_index, at: at, prompt: 1)
            }
            guard row.type == "PLANNER_RESPONSE", row.source == "MODEL", row.status == "DONE" else { continue }
            // Without a user boundary we cannot attribute a turn, but the
            // step is still observed. Stable index keeps repeat scans idempotent.
            if current == nil { current = anchor(row.step_index, at: at, prompt: nil) }
            let model = row.model.flatMap { $0.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,100}\z"#, options: .regularExpression) == nil ? nil : $0 }
            let effort = model?.split(separator: "-").last.map(String.init).flatMap {
                ["minimal", "low", "medium", "high", "xhigh", "ultra"].contains($0) ? $0 : nil
            }
            let output = counter(row.output_tokens)
            let usage = TokenUsage(output: output, provenance: output == nil ? .unavailable : .providerReported)
            current?.modelSteps?.append(.init(id: identity("step", index: row.step_index, at: at), timestamp: at,
                model: model, effort: effort, usage: usage, evidence: "antigravity-planner-response/1", usageIsPartial: true))
            if let calls = row.tool_calls, calls.count <= 100 {
                let prior = current?.toolCount ?? 0
                current?.toolCount = prior + calls.count
                for call in calls {
                    current?.categories[category(call.name), default: 0] += 1
                }
            }
            requests += 1
            if let count = counter(row.input_tokens) { rawInput += count; inputSamples += 1 }
            if let output { rawOutput += output; outputSamples += 1 }
            if let count = counter(row.cache_read_tokens) { rawCache += count; cacheSamples += 1 }
        }
        if let current { turns.append(current) }
        guard !turns.isEmpty else { return }
        session.turns = turns
        if let observedStart { session.createdAt = observedStart }
        let steps = turns.flatMap { $0.modelSteps ?? [] }
        session.models = Set(steps.compactMap(\.model)).sorted()
        session.efforts = Set(steps.compactMap(\.effort)).sorted()
        session.runtimeState = "history-observed"
        session.source = "antigravity-transcript/1"
        if requests > 0 {
            session.antigravityCounters = .init(reportedInput: inputSamples == requests ? rawInput : nil,
                reportedOutput: outputSamples == requests ? rawOutput : nil,
                reportedCacheRead: cacheSamples == requests ? rawCache : nil)
        }
        session.warnings = ["Bounded local transcript. Output is reported; input and cache counters are shown separately because overlap is not verified. Tool calls are requests, not completed results."]
    }

    private static func category(_ name: String) -> String {
        switch name.lowercased() {
        case "read_file", "list_directory", "grep_search", "find_by_name": "inspection"
        case "edit_file", "write_file", "replace_file_content", "multi_replace_file_content": "implementation"
        case "run_command", "command_status": "execution"
        case "search_web", "read_url_content": "research"
        default: "other"
        }
    }
}
