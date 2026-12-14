import Foundation

public struct AntigravityCounters: Codable, Equatable, Sendable {
    public let reportedInput: Int?
    public let reportedOutput: Int?
    public let reportedCacheRead: Int?
}

/// Observed error records are not necessarily unique attempts or incidents.
/// There is no request or retry join key in the native error rows.
public struct AntigravityTranscriptDiagnostics: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case capacity, rateOrQuota, authentication, uncertainTimeout, other
    }
    public struct Event: Codable, Equatable, Sendable {
        public let stepIndex: Int
        public let observedAt: Date
        public let kind: Kind
    }
    public var errorRows: Int = 0
    public var capacityErrorRows: Int = 0
    /// Bounded tail for display. Counts include errors outside this tail.
    public var recent: [Event] = []
}

/// Metadata-only parser. An incremental projection never stores prompt text,
/// reasoning, tool arguments/results, or the raw diagnostic error message.
enum AntigravityTranscript {
    static let maximumLineBytes = 256 * 1024
    static let maximumRows = 50_000
    static let source = "antigravity-transcript/2"
    static func isTranscriptSource(_ value: String) -> Bool { value == source || value == "antigravity-transcript/1" }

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
        let error: String?
        struct Call: Decodable { let name: String }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            step_index = try fields.decode(Int.self, forKey: .step_index)
            created_at = try fields.decode(String.self, forKey: .created_at)
            type = try fields.decode(String.self, forKey: .type)
            status = try fields.decode(String.self, forKey: .status)
            source = try fields.decode(String.self, forKey: .source)
            model = try? fields.decode(String.self, forKey: .model)
            input_tokens = try? fields.decode(Int.self, forKey: .input_tokens)
            output_tokens = try? fields.decode(Int.self, forKey: .output_tokens)
            cache_read_tokens = try? fields.decode(Int.self, forKey: .cache_read_tokens)
            tool_calls = try? fields.decode([Call].self, forKey: .tool_calls)
            error = type == "ERROR_MESSAGE" && source == "SYSTEM" ? try? fields.decode(String.self, forKey: .error) : nil
        }
        enum CodingKeys: String, CodingKey {
            case step_index, created_at, type, status, source, model, input_tokens, output_tokens, cache_read_tokens, tool_calls, error
        }
    }

    struct Projection {
        private(set) var rows = 0
        private let nativeID: String
        private var turns: [ActivityTurn] = []
        private var current: ActivityTurn?
        private var requests = 0
        private var inputSamples = 0, outputSamples = 0, cacheSamples = 0
        private var rawInput = 0, rawOutput = 0, rawCache = 0
        private var observedStart: Date?, newest: Date?
        private var firstIndex: Int?
        private var previousIndex = -1
        private var diagnostics = AntigravityTranscriptDiagnostics()
        private let decoder = JSONDecoder()

        init(nativeID: String) { self.nativeID = nativeID }

        private func counter(_ value: Int?) -> Int? { value.flatMap { (0...100_000_000).contains($0) ? $0 : nil } }

        // Preserve v1 IDs so existing local turn links survive a replay.
        private func identity(_ kind: String, index: Int, at: Date) -> String {
            "antigravity:\(nativeID):\(kind):\(index):\(Int64(at.timeIntervalSince1970 * 1_000_000))"
        }

        private func anchor(_ index: Int, at: Date, prompt: Int?) -> ActivityTurn {
            .init(id: identity("start", index: index, at: at), startedAt: at, status: "observed",
                  promptCount: prompt, usageIsPartial: true, modelSteps: [], modelStepsComplete: false)
        }

        mutating func ingest(_ bytes: Data.SubSequence, now: Date) -> Bool {
            guard bytes.count <= maximumLineBytes, rows < maximumRows,
                  let row = try? decoder.decode(Row.self, from: Data(bytes)),
                  (0...10_000_000).contains(row.step_index), row.step_index > previousIndex,
                  let at = ISO8601.date(row.created_at), at <= now,
                  at.timeIntervalSince1970.isFinite, abs(at.timeIntervalSince1970) < 1_000_000_000_000 else { return false }
            rows += 1
            if firstIndex == nil { firstIndex = row.step_index }
            previousIndex = row.step_index
            newest = newest.map { max(at, $0) } ?? at
            if row.step_index == 0 { observedStart = at }
            if row.type == "ERROR_MESSAGE", row.source == "SYSTEM" {
                let kind = AntigravityTranscript.classify(row.error)
                diagnostics.errorRows += 1
                if kind == .capacity { diagnostics.capacityErrorRows += 1 }
                if diagnostics.recent.count >= 128 { diagnostics.recent.removeFirst() }
                diagnostics.recent.append(.init(stepIndex: row.step_index, observedAt: at, kind: kind))
            }
            if row.type == "USER_INPUT", row.source == "USER_EXPLICIT" {
                if let current { turns.append(current) }
                current = anchor(row.step_index, at: at, prompt: 1)
            }
            guard row.type == "PLANNER_RESPONSE", row.source == "MODEL", row.status == "DONE" else { return true }
            // Without a user boundary we cannot attribute a human turn, but
            // the response itself is still observed.
            if current == nil { current = anchor(row.step_index, at: at, prompt: nil) }
            let model = row.model.flatMap { $0.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,100}\z"#, options: .regularExpression) == nil ? nil : $0 }
            let effort = RecordedModelIdentity.antigravityEffort(model)
            let input = counter(row.input_tokens), output = counter(row.output_tokens), cache = counter(row.cache_read_tokens)
            let usage = TokenUsage(output: output, provenance: output == nil ? .unavailable : .providerReported)
            var step = ActivityModelStep(id: identity("step", index: row.step_index, at: at), timestamp: at,
                model: model, effort: effort, usage: usage, evidence: "antigravity-planner-response/1", usageIsPartial: true)
            if input != nil || output != nil || cache != nil {
                step.antigravityCounters = .init(reportedInput: input, reportedOutput: output, reportedCacheRead: cache)
            }
            if let calls = row.tool_calls, calls.count <= 100 {
                var categories: [String: Int] = [:]
                for call in calls { categories[category(call.name), default: 0] += 1 }
                step.antigravityToolRequests = categories
                let prior = current?.toolCount ?? 0
                current?.toolCount = prior + calls.count
                current?.categories.merge(categories, uniquingKeysWith: +)
            }
            current?.modelSteps?.append(step)
            requests += 1
            if let input { rawInput += input; inputSamples += 1 }
            if let output { rawOutput += output; outputSamples += 1 }
            if let cache { rawCache += cache; cacheSamples += 1 }
            return true
        }

        func apply(to session: inout ActivitySession) {
            guard rows > 0 else { return }
            var projected = turns
            if let current { projected.append(current) }
            session.turns = projected
            if let observedStart { session.createdAt = observedStart }
            if let newest { session.updatedAt = max(session.updatedAt, newest) }
            let steps = projected.lazy.flatMap { $0.modelSteps ?? [] }
            session.models = Set(steps.compactMap(\.model)).sorted()
            session.efforts = Set(steps.compactMap(\.effort)).sorted()
            session.runtimeState = "history-observed"
            session.source = AntigravityTranscript.source
            session.antigravityFirstTranscriptStep = firstIndex
            session.antigravityLastTranscriptStep = previousIndex
            session.antigravityDiagnostics = diagnostics.errorRows == 0 ? nil : diagnostics
            if requests > 0 {
                session.antigravityCounters = .init(reportedInput: inputSamples == requests ? rawInput : nil,
                    reportedOutput: outputSamples == requests ? rawOutput : nil,
                    reportedCacheRead: cacheSamples == requests ? rawCache : nil)
            }
            // A complete read of an export is not the whole native history.
            session.warnings = ["Local transcript metadata; native history may be partial. Input and cache overlap is unverified. Tool requests do not prove execution."]
            if let firstIndex, firstIndex > 0 {
                session.warnings.append("The available transcript begins at native step \(firstIndex); earlier history was not observed.")
            }
        }
    }

    static func hydrate(_ session: inout ActivitySession, bytes: Data, now: Date) {
        guard bytes.last == 10 else { return }
        var projection = Projection(nativeID: session.nativeID)
        for line in bytes.split(separator: 10, omittingEmptySubsequences: false).dropLast() {
            guard projection.ingest(line, now: now) else { return }
        }
        projection.apply(to: &session)
    }

    private static func classify(_ value: String?) -> AntigravityTranscriptDiagnostics.Kind {
        let text = value?.prefix(4_096).lowercased() ?? ""
        if text.contains("no capacity available"), text.range(of: #"\b503\b"#, options: .regularExpression) != nil { return .capacity }
        if text.range(of: #"\bhttp 429\b"#, options: .regularExpression) != nil { return .rateOrQuota }
        if text.range(of: #"\bhttp (401|403)\b"#, options: .regularExpression) != nil { return .authentication }
        if text.contains("transport error"), text.contains("timed out") { return .uncertainTimeout }
        return .other
    }

    private static func category(_ name: String) -> String {
        switch name.lowercased() {
        case "manage_task", "update_focus", "task_boundary": "coordination"
        case "read_file", "list_directory", "list_dir", "view_file", "view_file_outline", "view_code_item", "grep_search", "find_by_name": "inspection"
        case "edit_file", "write_file", "replace_file_content", "multi_replace_file_content": "implementation"
        case "run_command", "command_status": "execution"
        case "search_web", "read_url_content", "view_content_chunk": "research"
        default: "other"
        }
    }
}
