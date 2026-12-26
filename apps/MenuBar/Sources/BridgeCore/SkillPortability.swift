import Foundation

/// Tools a skill's text expects that only one agent has, so adding the skill to
/// the other one can say what may not work there.
public enum SkillPortability {
    private static let codexOnly: [(pattern: String, label: String)] = [
        (#"\$imagegen\b|\bimagegen skill\b|\bimage_gen\b"#, "image generation"),
        (#"\bapply_patch\b"#, "apply_patch"),
        (#"\bupdate_plan\b"#, "update_plan"),
        (#"\bspawn_agent\b|\bwait_agent\b"#, "Codex sub-agent tools"),
        (#"\brequest_user_input\b"#, "request_user_input"),
        (#"\bview_image\b"#, "view_image"),
        (#"\bcodex_app\b|\bautomation_update\b"#, "Codex app tools"),
        (#"\bfunctions\.[a-z_]+"#, "Codex function tools"),
        (#"\bweb\.run\b"#, "web.run"),
        (#"\bCodex (in-app )?browser\b"#, "the Codex browser"),
    ]
    private static let claudeOnly: [(pattern: String, label: String)] = [
        (#"\bAskUserQuestion\b"#, "AskUserQuestion"),
        (#"\bTodoWrite\b"#, "TodoWrite"),
        (#"\b(Read|Edit|Write|Grep|Glob|Skill|WebFetch|WebSearch) tool\b"#, "Claude Code tools by name"),
        (#"\b(EnterPlanMode|ExitPlanMode)\b"#, "plan mode"),
        (#"\b(PreToolUse|PostToolUse)\b"#, "Claude Code hooks"),
        (#"\bmcp__(claude|ccd)[A-Za-z_-]*"#, "Claude app connectors"),
        (#"\bsubagent_type\b"#, "Claude sub-agent types"),
        (#"\$ARGUMENTS\b"#, "slash-command arguments"),
        (#"\$\{?CLAUDE_(PLUGIN_ROOT|SKILL_DIR|PROJECT_DIR)\b"#, "Claude Code folder variables"),
    ]

    /// Labels of what `text` expects and `agent` lacks, in a stable order.
    public static func unavailable(in text: String, to agent: AgentName) -> [String] {
        let rules = agent == .claude ? codexOnly : agent == .codex ? claudeOnly : []
        return rules.filter { text.range(of: $0.pattern, options: .regularExpression) != nil }.map(\.label)
    }
}
