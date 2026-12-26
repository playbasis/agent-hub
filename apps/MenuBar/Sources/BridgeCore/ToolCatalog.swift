import Foundation

/// The one table that says what each agent tool is for. Claude, Codex and
/// Antigravity all read it, so a tool can't be labelled for one and lost for
/// another. `tests/fixtures/observed-labels.json` lists names seen in real
/// histories and every one must resolve here (`scripts/label_inventory.py`
/// finds new ones). A nil answer is an unlabelled tool, never a guess.
public enum ToolCatalog {
    private static let groups: [(String, String)] = [
        ("inspection", """
            read glob grep ls listagents monitor readnotifications taskoutput taskget tasklist toolsearch read_file list_dir list_directory
            view_file view_file_outline view_code_item view_image grep_search find_by_name list_permissions list_agents list_agent_models
            list_threads read_thread list_artifacts list_attachments get_worktree_creation_status load_workspace_dependencies clock__curr_time
            get_goal get_usage list_events list_sessions search_session_transcripts session_connectors_status get_storage_usage get_status
            get_layout get_artifact list_connected_browsers tabs_context tabs_context_mcp preview_list preview_logs preview_console_logs
            preview_inspect preview_snapshot preview_screenshot read_console_messages read_network_requests read_terminal read_me
            check_account_status describe_capabilities github_compare_commits github.compare_commits compare_commits
            video_understanding.video_view video_understanding.get_metadata video_understanding.video_tool_info video_view video_tool_info
            get_metadata inspect_codex_security_setup get_codex_security_skill_instructions get_codex_security_daybreak_access
            discover getaccessibleatlassianresources find_pages read_page fetch fetch_file fetch_workflow_job_logs fetch_workflow_run_jobs
            get_repo search_branches search_commits search_installed_repositories_v2 search_installed_repositories_streaming search_issues
            search_prs search_repositories _search_repositories _search_installed_reposito_be740b6e4965 get_libraries get_screenshot
            search_design_system search_plugins get_site list_sites list_site_versions read_database_overview read_database_table_rows
            get_environment_variables get_tac_status get_codex_security_scan_context get_codex_security_completed_scan
            list_codex_security_candidates list_codex_security_review_items list_api_endpoints list_archived_threads list_projects
            list_mcp_resources list_mcp_resource_templates get_usage_limits inspect_ssh_profile read_thread_terminal artifact_manifest file_search codebase_search read_many_files search_file_content memory_search get_internal_docs todo_read cronlist background_process_status view_x_video
            """),
        ("implementation", """
            write edit multiedit notebookedit apply_patch edit_file write_file write_to_file replace_file_content multi_replace_file_content
            imagegen image_gen__imagegen artifact upload_file publish_files create update batch mkdir
            attach_artifact create_page edit_page write_page_reference generate_figma_design upload_assets create_site save_site_version
            update_environment_variables create_source_repository_write_credential save_codex_security_artifact
            record_candidate_attack_paths record_codex_security_candidate_validations record_codex_security_discovery_candidates
            record_codex_security_scan_draft prepare_codex_security_review_items search_replace delete_file replace image_gen video_gen move_file delete_directory
            """),
        ("execution", """
            bash bashoutput bash_placeholder exec exec_command write_stdin run run_command command_status js js_reset computer javascript_tool
            browser_batch navigate form_input resize_window preview_start preview_stop preview_click preview_eval preview_resize
            tabs_create tabs_close tabs_select request_access run_in_terminal control run_model submit_jobs change_directory
            create_worktree attach_worktree archive_worktree find read_page scroll_to_top_placeholder screenshot_placeholder
            start_codex_security_prompt_only_scan start_codex_security_deep_scan complete_codex_security_scan executeur_command
            use_figma deploy_site_version save_version_and_deploy_private restore_worktree js_add_node_module_dir
            open_in_codex navigate_to_codex_page move_thread_to_project run_terminal_command run_shell_command shell local_shell unified_exec get_command_output kill_command killshell
            """),
        ("research", """
            websearch webfetch web__run search_web read_url_content view_content_chunk search_openai_docs fetch_openai_doc search_docs
            get_doc get_page_text search_mcp_registry searchskills recommend_model get_openapi_spec download_assets download_workflow_artifact fetch_workflow_run_artifacts web_search x_search google_web_search web_fetch search_tool_bm25 searchplugins
            """),
        ("delegation", "task agent spawn_agent spawn_task start_session workflow followup_task subagenthandback create_thread handoff_thread send_input resume_agent invoke_agent run_subagent spawn_subagent hand_off_to_session"),
        ("coordination", """
            skill update_plan taskcreate taskupdate taskstop enterplanmode exitplanmode schedulewakeup mark_chapter dismiss_task wrap_up
            create_goal update_goal goals__create_goal goals__get_goal goals__update_goal wait wait_agent wait_threads wait_for_jobs
            interrupt_agent send_message sendmessage send_message_to_thread manage_task schedule update_focus task_boundary update_steps
            update_up_next update_running_summary attach_pull_request sleep guide declare_capabilities close_agent automation_update update_codex_security_scan_progress todo_write write_todos exit_plan_mode enter_plan_mode croncreate crondelete enterworktree exitworktree
            """),
        ("interaction", """
            mcp__claude-code-remote__delete_trigger mcp__claude-code-remote__send_later mcp__easel__chart askuserquestion request_user_input request_user_input_async message_user__request_user_input send_message_to_user_async
            senduserfile show_widget show_pane reportfindings structuredoutput ask_permission request_permissions ask_user pushnotification
            """),
    ]

    private static let table: [String: String] = Dictionary(groups.flatMap { category, names in
        names.split(whereSeparator: \.isWhitespace).map { (String($0), category) }
    }, uniquingKeysWith: { first, _ in first })

    /// Connectors put their own name before the tool: `github.search_prs`, `codex_apps__figma_get_metadata`.
    private static let connectors = ["github_", "figma_", "sites_", "chatgpt_space_", "atlassian_", "plugin_management_",
                                     "codex_security_access_", "video_understanding_"]

    /// `mcp__server__tool` and Codex's `codex_app__tool` resolve by the tool's own name.
    public static func category(_ name: String) -> String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let found = table[value] { return found }
        var leaf = value.components(separatedBy: "__").last ?? value
        leaf = leaf.split(separator: ".").last.map(String.init) ?? leaf
        if let connector = connectors.first(where: leaf.hasPrefix) { leaf = String(leaf.dropFirst(connector.count)) }
        guard leaf != value else { return nil }
        if let found = table[leaf] { return found }
        // MCP servers name their tools verb first; only unambiguous verbs.
        if ["get_", "list_", "read_", "search_"].contains(where: leaf.hasPrefix) { return "inspection" }
        return nil
    }

    /// What one `exec` wrapper script did: the most consequential tool it calls.
    public static func wrapperCategory(_ script: String) -> String {
        let text = String(script.prefix(20_000))
        let range = NSRange(text.startIndex..., in: text)
        var found = Set<String>()
        for match in Self.wrappedTool.matches(in: text, range: range) {
            guard let name = Range(match.range(at: 1), in: text).map({ String(text[$0]) }) else { continue }
            if name != "exec_command" { if let category = category(name) { found.insert(category) } }
        }
        if text.contains("tools.exec_command") {
            // The command is read only to say what it was for, then dropped.
            let command = Self.literalCommand.firstMatch(in: text, range: range)
                .flatMap { Range($0.range(at: 1), in: text) }.map { String(text[$0]) }
            found.insert(command.flatMap { CommandClassifier.category(command: $0) } ?? "other tools")
        }
        return ["implementation", "delegation", "tests", "review", "research", "other tools", "execution", "interaction",
                "inspection", "coordination"].first(where: found.contains) ?? "other tools"
    }

    private static let wrappedTool = try! NSRegularExpression(pattern: #"\btools\.([A-Za-z_][A-Za-z0-9_]*)\s*\("#)
    private static let literalCommand = try! NSRegularExpression(pattern: #"exec_command\(\s*\{\s*"?cmd"?\s*:\s*"((?:[^"\\]|\\.)*)""#)
}
