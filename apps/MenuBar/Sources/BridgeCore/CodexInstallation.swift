import Darwin
import Foundation

/// What the installed Codex says about itself: the models it offers and the feature flags it has.
/// Both are read, never changed. The point is to notice a model or a flag the Hub has not reviewed
/// instead of silently ignoring it: a model with no credit rate stays unpriced (never borrowing a
/// neighbour's rate), and a new flag that touches what the Hub reads or records is named.
public enum CodexModelCatalog {
    public struct Model: Equatable, Sendable {
        public let slug: String
        public let displayName: String
        /// Whether Codex offers it in its own picker; hidden models stay readable in history.
        public let isListed: Bool
        public let contextWindow: Int?
        public let priority: Int?

        /// An exact credit rate exists for this ID in this build. False means usage on it is shown as unpriced.
        public var hasCreditRate: Bool { CodexCreditEstimates.catalog.rates.contains { $0.model == slug } }
    }

    /// The local list is a suggestion source, not proof of availability.
    public static func cacheURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".codex/models_cache.json")
    }

    /// Codex's order (its `priority`, lowest first); entries without a slug are skipped, unknown fields ignored.
    public static func parse(_ data: Data) -> [Model] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["models"] as? [[String: Any]] else { return [] }
        let models = list.compactMap { entry -> Model? in
            guard let slug = (entry["slug"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !slug.isEmpty, slug.utf8.count <= 200,
                  slug.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            let name = (entry["display_name"] as? String).flatMap {
                $0.isEmpty || $0.utf8.count > 256 || $0.rangeOfCharacter(from: .controlCharacters) != nil ? nil : $0
            } ?? ModelNaming.display(slug)
            return Model(slug: slug, displayName: name, isListed: (entry["visibility"] as? String) == "list",
                         contextWindow: entry["context_window"] as? Int, priority: entry["priority"] as? Int)
        }
        return models.enumerated().sorted { a, b in
            switch (a.element.priority, b.element.priority) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Model] {
        if TestIsolation.isRunning, home == FileManager.default.homeDirectoryForCurrentUser { return [] }
        // Foundation can collapse the physical /private/var temp directory
        // to /var. Resolve just the chosen home; do not follow links within it.
        guard let physical = realpath(home.path, nil) else { return [] }
        defer { free(physical) }
        let path = String(cString: physical) + "/.codex/models_cache.json"
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_size > 0, info.st_size <= 4_194_304 else { return [] }
        return cache.value(path: path, stamp: CodexRollout.Stamp(info)) {
            ProjectMemoryReviewedChanges.stableBytes(path: path, limit: 4_194_304).map(parse) ?? []
        }
    }

    /// For a model picker: what Codex lists, in its order, then the Hub's presets and any extras; no repeats.
    /// A suggestion, not an entitlement check: any ID may still be typed.
    public static func suggestions(models: [Model] = load(), extra: [String] = []) -> [String] {
        var seen = Set<String>()
        return (models.filter(\.isListed).map(\.slug) + CodexModelPresets.recommended + extra).filter { seen.insert($0).inserted }
    }

    /// Models whose latest recorded outcome on this Mac was a refusal. Evidence,
    /// not an entitlement rule: a later successful run of the model clears it.
    public static func refused(in sessions: [ActivitySession], now: Date = Date(),
                               within window: TimeInterval = 30 * 86_400) -> Set<String> {
        var latest: [String: (at: Date, refused: Bool)] = [:]
        for session in sessions where session.provider == .codex && (session.codexBackend ?? .openai) == .openai {
            for turn in session.turns {
                guard let at = turn.completedAt ?? turn.startedAt, now.timeIntervalSince(at) <= window,
                      let model = turn.model else { continue }
                let refused = turn.failure == .modelUnavailable
                guard refused || turn.status == "completed" || turn.modelSteps?.isEmpty == false else { continue }
                if latest[model].map({ $0.at < at }) ?? true { latest[model] = (at, refused) }
            }
        }
        return Set(latest.filter(\.value.refused).keys)
    }

    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entry: (path: String, stamp: CodexRollout.Stamp, models: [Model])?

        func value(path: String, stamp: CodexRollout.Stamp, make: () -> [Model]) -> [Model] {
            lock.lock(); defer { lock.unlock() }
            if let entry, entry.path == path, entry.stamp == stamp { return entry.models }
            let models = make()
            entry = (path, stamp, models)
            return models
        }
    }
}

public enum CodexFeatureFlags {
    public struct Flag: Equatable, Sendable {
        public let name: String
        /// As `codex features list` prints it: stable, experimental, under development, deprecated or removed.
        public let stage: String
        public let enabled: Bool
    }

    /// Parses `codex features list`: a name, a stage that may be two words, then true or false. Other lines are ignored.
    public static func parse(_ output: String) -> [Flag] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard words.count >= 3, let last = words.last, last == "true" || last == "false" else { return nil }
            return Flag(name: words[0], stage: words[1..<(words.count - 1)].joined(separator: " "), enabled: last == "true")
        }
    }

    /// The client these names were reviewed against. A flag outside the list is "new since the last review".
    public static let reviewedVersion = "0.177.4"
    public static let reviewedOn = "2026-12-13"

    public static func unreviewed(in flags: [Flag]) -> [Flag] { flags.filter { !reviewed.contains($0.name) } }

    /// Flags that touch something the Hub reads, records or launches. The note says what the Hub does there,
    /// not what Codex does with the flag: when one turns on, re-check that reading.
    public struct Watched: Equatable, Sendable {
        public let name: String
        public let area: String
        public let note: String
    }

    public static let watched: [Watched] = [
        Watched(name: "fast_mode", area: "Speed", note: "The Hub reads the recorded speed and still prices every receipt at the Standard rate."),
        Watched(name: "ultrafast_mode", area: "Speed", note: "Ultrafast is a recognised recorded speed; it is shown, not priced differently."),
        Watched(name: "step_model_switching", area: "Models", note: "A turn may change model. Its context is not proof that a specific model answered a usage event."),
        Watched(name: "model_catalog_lookup", area: "Models", note: "The Hub reads the model Codex recorded, not the one it was asked for."),
        Watched(name: "reasoning_effort_override", area: "Models", note: "The Hub reads the effort Codex recorded, not the one it was asked for."),
        Watched(name: "multi_agent", area: "Subagents", note: "Subagent threads link to their parent by recorded IDs; the Hub follows those links."),
        Watched(name: "multi_agent_v2", area: "Subagents", note: "A second subagent format; its records carry a format version the Hub does not read yet. Re-check subagent lineage when it turns on."),
        Watched(name: "multi_agent_v2_dynamic_tools", area: "Subagents", note: "Changes what subagents can call; re-check subagent lineage when it turns on."),
        Watched(name: "runtime_agent_instances", area: "Subagents", note: "Changes how subagents are created; re-check subagent lineage when it turns on."),
        Watched(name: "transcript_v2", area: "History", note: "Could change how saved history is written, which the Hub reads for activity and token counts."),
        Watched(name: "output_token_replay", area: "History", note: "Could change recorded token counts; re-check measured usage when it turns on."),
        Watched(name: "background_paginated_rollout_migration", area: "History", note: "Codex migrates its saved history in the background; the Hub only reads it, in place."),
        Watched(name: "token_budget", area: "Budgets", note: "Codex's own spend limits; the Hub does not read them yet."),
        Watched(name: "rollout_budget", area: "Budgets", note: "Codex's own spend limits; the Hub does not read them yet."),
        Watched(name: "guardian_approval", area: "Approvals", note: "Reviews may run as their own model (codex-auto-review), which has no credit rate in this build."),
        Watched(name: "guardianv3", area: "Approvals", note: "A newer review path; reviews may appear as their own model with no credit rate."),
        Watched(name: "goals", area: "Goals", note: "Codex goals; the Hub reads goal state and never changes it."),
        Watched(name: "worktrees", area: "Worktrees", note: "Codex worktrees are folded into their project when Git or Codex's own record proves it."),
    ]

    /// Names reviewed against `reviewedVersion`, one per flag, including removed ones.
    private static let reviewed: Set<String> = Set("""
        agent_message_board agent_message_board_mcp analytics_plan_history api_key_cyber_access_programs
        api_key_model_discovery app_server_websocket_compression apply_patch_freeform
        apply_patch_preserve_line_endings apply_patch_streaming_events apps apps_early_resource_discovery
        apps_mcp_path_override artifact async_compaction async_compaction_root_only auth_elicitation
        background_paginated_rollout_migration bedrock_setup_wizard browser_annotation_api browser_use
        browser_use_external browser_use_full_cdp_access catalog_apps_instructions chronicle cli_daybreak
        cli_resume_account_check code_mode code_mode_all_tools_schema code_mode_buffered_exec code_mode_host
        code_mode_host_grpc code_mode_host_output_truncation code_mode_interrupt code_mode_mcp_result_dedup
        code_mode_only code_mode_only_strict_3p_tools code_mode_prewarm code_mode_schema_composition
        code_mode_tool_description_first code_mode_tool_search codex_apps_mcp_2026_07_28 codex_git_commit
        collaboration_modes command_sessions_world_state compact_filesystem_context compaction_image_budget
        compress_skill_paths computer_use concurrent_reasoning_summaries config_tools
        connector_tool_result_passthrough content_item_kinds context_management credential_masking
        critical_path_timing current_time_reminder cwd_relative_turn_diffs daemon_auto_start daemon_updates
        daybreak_program_propagation default_mode_request_user_input defer_async_user_messaging
        defer_current_time_tool defer_environment_context defer_goal_tools defer_image_generation
        defer_mailbox_preemption deferred_executor deferred_tool_world_state elevated_windows_sandbox
        enable_fanout enable_mcp_apps enable_request_compression exec_permission_approvals
        executed_tool_call_metadata executor_capability_discovery executor_capability_discovery_v2
        experimental_windows_sandbox external_agent_memory_import external_migration fast_mode
        file_backed_tool_audio gateway_setup_wizard gcp_setup_wizard goals guardian_approval
        guardian_audio_transcription guardian_conversation_history_tools guardian_denial_reconsideration
        guardian_enhanced_node_repl_transcripts guardian_ext guardian_include_additional_context
        guardian_native_action_framing guardian_native_multi_agent_history guardian_nested_approval_context
        guardian_node_repl_transcript_images guardian_recorded_items guardian_reuse_parent_compaction
        guardian_root_handoff_context guardian_trust_orchestrator_connectors guardianv2
        guardianv2.thread_context guardianv2_decisions_comparison guardianv3 guardianv3.shadow_enabled
        hide_model_catalog_in_context hooks image_detail_original image_generation
        image_generation_animation image_resize_notice in_app_browser in_app_chat in_app_dictation
        in_app_local_automation in_app_updates in_app_voice incremental_exec_tools incremental_tools
        incremental_tools_legacy incremental_tools_legacy_gcp instant_interrupt interrupt_on_cancel item_ids
        js_repl js_repl_tools_only local_thread_store_compression local_thread_store_shared_compression
        login_shell_package_path mcp_2026_07_28 mcp_connection_sharing mcp_lazy_stdio_startup
        mcp_oauth_refresh_coordination mcp_refresh_reason_telemetry mcp_shared_repl_cwd
        mcp_tool_list_changed memories mentions_v2 model_catalog_in_context model_catalog_lookup multi_agent
        multi_agent_mode multi_agent_v2 multi_agent_v2_dynamic_tools multi_env_copy_file
        multi_environment_mcp network_proxy non_prefixed_mcp_tool_names nonfatal_clock_read_errors
        omit_app_server_notification_media omit_skill_descriptions omit_tool_namespace_descriptions
        output_token_replay per_environment_context personality pets pets_creation plugin_discovery_prefetch
        plugin_hooks plugin_sharing plugins powershell_shell_version prediction_preserve_parent_tools
        prefer_mxc prevent_idle_sleep psp realtime_conversation realtime_frames_local
        reasoning_effort_override recommended_plugins remote_compaction_v2 remote_control remote_models
        remote_plugin request_permissions_tool request_rule resize_all_images respect_system_proxy
        responses_websockets responses_websockets_v2 restored_history_prewarm
        retain_client_developer_messages retain_client_tool_outputs rollout_budget runtime_agent_instances
        runtime_metrics safe_image_decoder search_tool secret_auth_storage send_async_message
        send_message_to_user_async shell_snapshot shell_snapshot_v2 shell_tool shell_zsh_fork
        simplified_selection_hints skill_catalog_deltas skill_env_var_dependency_prompt
        skill_mcp_dependency_install skill_search skip_host_skill_discovery sleep_tool sqlite
        stable_environment_tools standalone_web_search statsig_gates steer step_model_switching
        subagent_default_context_limits subagent_thread_environments suppress_model_change_announcements
        system_proxy_fallback terminal_resize_reflow terminal_visualization_instructions token_budget
        tool_call_mcp_elicitation tool_search tool_search_always_defer_mcp_tools tool_suggest transcript_v2
        tui_app_server tui_dots tui_extensions_statusline tui_multi_backend tui_workspace ultrafast_mode
        unavailable_dummy_tools unbounded_connection_retries undo unified_exec unified_exec_tty
        unified_exec_zsh_fork unified_image_budget untrusted_as_tool_output use_agent_identity
        use_legacy_landlock use_linux_sandbox_bwrap use_xaa utc_environment_date view_image
        wake_on_agent_messages web_search_cached web_search_indexed_default web_search_request
        windows_sandbox_service workspace_dependencies workspace_owner_usage_nudge worktrees
        write_stdin_approval
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}

/// Read-only look at the Codex the Hub launches: version, models and flags. Runs `--version` and
/// `features list`, which start no session and send nothing.
public struct CodexInstallation: Sendable {
    public var executable: String?
    public var version: String?
    /// The Codex on PATH, when it is not the one above (the npm client lags the desktop one).
    public var pathVersion: String?
    public var models: [CodexModelCatalog.Model]
    public var flags: [CodexFeatureFlags.Flag]
    public var problem: String?

    public static func inspect(configuration: AgentConfiguration, home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> CodexInstallation {
        var result = CodexInstallation(executable: nil, version: nil, pathVersion: nil, models: CodexModelCatalog.load(home: home), flags: [], problem: nil)
        do {
            let url = try CodexActivityCollector.reportingExecutable(configuration.codexCommand)
            result.executable = url.path
            result.version = try await run(url.path, ["--version"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            result.flags = CodexFeatureFlags.parse(try await run(url.path, ["features", "list"]) ?? "")
            if let onPath = try? ExecutableLocator.resolve(configuration.codexCommand), onPath.path != url.path {
                result.pathVersion = try? await run(onPath.path, ["--version"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch {
            result.problem = error.localizedDescription
        }
        return result
    }

    private static func run(_ executable: String, _ arguments: [String]) async throws -> String? {
        let output = try await ProcessRunner.run(executable: executable, arguments: arguments,
                                                 currentDirectory: FileManager.default.homeDirectoryForCurrentUser,
                                                 stdin: "", timeoutSeconds: 20, maximumOutputCharacters: 200_000)
        return output.status == 0 ? output.stdout : nil
    }

    public func text() -> String {
        var lines: [String] = []
        if let problem { return "Codex could not be inspected: \(problem)" }
        lines.append("Codex \(version ?? "version unknown") at \(executable ?? "unknown path")")
        if let pathVersion, pathVersion != version {
            lines.append("The Codex on your PATH is \(pathVersion). GPT-6 and later models are launched with the client above.")
        }
        lines.append("")
        lines.append(models.isEmpty ? "Models: Codex has not written its model list yet." : "Models Codex offers, in its order")
        for model in models {
            let window = model.contextWindow.map { "\($0.formatted()) tokens" } ?? "context unknown"
            let rate = model.hasCreditRate ? "credit rate known" : "no credit rate in this build"
            lines.append("  \(model.slug)  \(model.displayName)  \(window)  \(rate)\(model.isListed ? "" : "  (hidden)")")
        }
        let unpriced = models.filter { !$0.hasCreditRate && $0.isListed }.map(\.slug)
        if !unpriced.isEmpty {
            lines.append("Listed models with no credit rate: \(unpriced.joined(separator: ", ")). Their usage is shown as unpriced, never guessed from a neighbour.")
        }
        lines.append("")
        let stages = Dictionary(grouping: flags, by: \.stage).map { ($0.key, $0.value.count) }.sorted { $0.0 < $1.0 }
        lines.append("Feature flags: \(flags.count) (\(stages.map { "\($0.1) \($0.0)" }.joined(separator: ", ")))")
        let fresh = CodexFeatureFlags.unreviewed(in: flags)
        if fresh.isEmpty {
            lines.append("New since the Hub's review of \(CodexFeatureFlags.reviewedVersion) (\(CodexFeatureFlags.reviewedOn)): none")
        } else {
            lines.append("New since the Hub's review of \(CodexFeatureFlags.reviewedVersion) (\(CodexFeatureFlags.reviewedOn)): \(fresh.count)")
            for flag in fresh.prefix(40) { lines.append("  \(flag.name)  \(flag.stage)  \(flag.enabled ? "on" : "off")") }
            if fresh.count > 40 { lines.append("  and \(fresh.count - 40) more") }
        }
        lines.append("Flags that touch what the Hub reads or records")
        let byName = Dictionary(flags.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for item in CodexFeatureFlags.watched {
            let state = byName[item.name].map { $0.enabled ? "on " : "off" } ?? "n/a"
            lines.append("  \(item.name)  \(state)  \(item.area): \(item.note)")
        }
        return lines.joined(separator: "\n")
    }
}
