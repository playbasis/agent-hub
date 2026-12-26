# Changelog

## Unreleased

### Skills

- A skill's detail panel can add a personal skill to Claude Code or Codex by
  linking its folder, and remove that link again. It never writes, moves or
  deletes a skill file, and it warns when the text names tools the other agent
  doesn't have (a fixed list of names).
- Searching or peeking at a `SKILL.md`, and editing it in place, no longer count
  as loading the skill. One skill read in several pieces counts once per turn.
  Edits recorded as loads by earlier versions stay in saved history.
- A linked skill now shows its supporting files.

### Less memory and CPU

- A refresh that changes only a session's details no longer reads all of its
  turns again. On one large history this took a reload from 2.8 to 0.07 seconds.
- Refreshing pauses while the report window is fully covered or the app is
  hidden. On the same Mac, CPU while hidden fell from about 11 to 1 second a
  minute. With the window on screen there was little change.
- A report is no longer worked out again when only time has passed. It can be
  up to four minutes old, and the footer says when it was worked out.
- At most two prepared views are kept, one while the window is hidden.

### Faster refresh and a token that stays home

- A Codex task that was read in full and saved, and has not changed since, is
  no longer read again. On one large history, steady-state refreshes fell from
  20-36 to 2-9 CPU seconds. The first passes after an install or update still
  read everything.
- The app and CLI sign each request instead of sending the bridge token, so
  another program that takes the port while the Hub is closed gets nothing it
  can reuse. Update the app and CLI together.
- Claude Code hooks now carry a token accepted only for hook events. Run
  `bridge install-hooks` again to replace hooks installed by earlier versions.

### Grok Build and reliability

- Grok Build is a first-class provider: activity and tokens, team member,
  sign-in, models and published API prices. It is optional.
- Claude requests copied into a resumed or forked session are counted once, so
  Claude token totals can be lower than before.
- Timed-out, cut-off and refused runs no longer read as successful, and a child
  process that outlives its parent can no longer hang a turn.
- Fewer wrong or blank labels for commands, check results, rate limits and tools.
- Security: hook backups are private and excluded from git, the Hub does not
  write through links that leave a project, and requests naming a non-local
  host are refused.
- Performance: the Codex reader caches now hold a whole refresh. On one large
  history, ten passes used about a third less CPU. Very large histories still
  cost more once they outgrow the cache.
- Stop and Pause are no longer ignored while plan limits are read, Claude and
  Grok sign-in end after 15 minutes, and the local server limits slow and
  numerous connections.

### Added

- `make audit-labels` lists any tool, model, token field or Claude record type
  in your own history that the Hub does not name yet. Tests fail for a listed
  one without a label.

- Full-width Project Overview dashboard for profiles with stages and a
  showcase or decision-first layout. Review the latest deployment, automation
  boundaries, top risk and next milestone together, with links to details.
  Narrow windows stack the same answers in reading order.

- Antigravity activity collection reads both the desktop and CLI indexes.
  Shared conversations count once; conflicting or incomplete cross-installation
  transcripts are held for review instead of combining their observations.
- The [bridge-team skill](skills/bridge-team/SKILL.md) supports opt-in
  cross-harness consultation, with invocation and task configuration guidance
  in the [README](README.md) and [Team Room guide](docs/TEAM-ROOM.md). An
  optional DECISIONS role can use `$jev` for advisory decision support.

- **Usage → Tokens** names the model for most tokens: Codex usage takes the
  model set for its turn, and an import can carry a per-day model split
  (`series[].models`, see [the import format](docs/TOKEN-HISTORY-IMPORT.md)).
  Each token gets at most one model and no total changes. The rest stays
  unclassified, with the reason shown, and History Recovery is one click away.
  The page now uses a coverage ring, source tiles, filter chips, per-model
  share bars and small trend charts instead of lines of text.

- [History recovery](docs/HISTORY-RECOVERY.md) for Codex and Claude Code.
  Preview verified gaps, apply a batch and undo it from the receipt.
  Includes archived and compressed Codex rollouts and Claude subagent history.
- **Usage → Tokens** now lists observed Antigravity models, including Gemini,
  even when only separate input, cache or output counters are available.
  Unknown models stay unclassified. No combined total is inferred.

- [Antigravity history recovery](docs/HISTORY-RECOVERY.md) in Agents, Diagnostics
  and `bridge history`. Preview local exports, apply verified additions and
  undo a batch without overwriting unrelated activity. Binary-only conversations
  are identified, not decoded. Errors are separate from completed responses.

- Select Google Antigravity in **Activity → Agents** for transcript coverage,
  dated tool requests by category, reported output tokens and the span between
  responses. The provider view can find older conversations beyond the recent
  all-provider roster. Outside-project sessions are labeled explicitly.

- [Captain’s Brief](docs/SHIP-LOG.md#on-the-bridge-page) and a worktree-aware
  ship’s log under Projects → Bridge. Review individual revisions in the
  private economic ledger. Try the [fictional example](docs/PROJECT-MEMORY-ACCEPTANCE.md).
- [Saved model history](docs/HISTORICAL-MODELS.md) in Models → All and
  `bridge metrics models`. The interactive roster stays bounded.
- Optional Gemini API model selection and explicit catalog refresh for
  Team Chat, independent of Antigravity. New keys use separate storage.
- Antigravity transcript backfill over successive passes, separate source
  counters and capacity-error records, and manual quota history with expiry.

- Read compressed Codex history directly, without a separate decoder
  installation or temporary plain-text transcript copies. The first source
  build resolves the pinned upstream Zstandard package.
- Find attached side chats and older subagents as separate relationships.
  Use `bridge codex` to check the local client, its models and feature flags.
  Added GPT-6.3 Astra to the model suggestions and dated credit estimates.
- Recount all saved sessions from **Usage → Token History**. The chart
  shows the snapshot time while newer activity is being counted.

- Optional operating handovers in Projects → Overview. Inspect a pinned
  local text document and switch between dated evidence and open sign-off
  checks. A target date is a plan, not a completed release. A local resumption
  record can preserve a dated decision and a separate runbook reference
  across chats without treating either as a live permission check.

- **Project Memory** in Projects → Overview: see the last recorded
  deployment, outstanding decisions, and the evidence behind them. Open
  verified historical sources in a read-only viewer. Use dated replays
  and the offline comparison tools to compare the Overview with original
  documents without counting rehearsals as human results.
- **Google Antigravity reporting** alongside Claude Code and Codex.
  Inspect saved sessions, recorded workspaces, observed model responses
  and requested tools. Plans & limits can display a manually recorded,
  dated quota observation.
- Try the [fictional project and receipts](docs/PROJECT-MEMORY-ACCEPTANCE.md)
  and read the [Antigravity reporting guide](docs/ANTIGRAVITY-REPORTING.md).

### Fixed

- Clarified that decision labels in the Bridge team skill are examples,
  not built-in application identifiers.

- Fix a macOS Charts crash when the 24-hour Overview includes Antigravity
  model steps. Each chart lists only its own providers; output-only records
  still do not contribute to combined token totals.
- A helper that stops reading input no longer terminates the Hub with a
  broken pipe. The command timeout covers writing a large request, too.
- Historical metrics and economics requests include older sessions and
  long turns beyond the interactive window. Estimates for superseded
  revisions no longer drive current value. External Codex backends do not
  fund ChatGPT allocations. Proximity alone cannot establish a contribution.
- Distinguish recognized shell calls from unidentified tools. Parse
  common quoted shell wrappers and Git working-folder options.

- A missing, damaged or partially projected rollout no longer authorizes
  clearing saved turns. When the live file returns, it takes precedence.
- File-local Codex turn numbers no longer mix unrelated model providers.
  Copied model checkpoints still count once. Azure and other identified
  external backends do not contribute to ChatGPT credit estimates.
- Match native Azure usage only to the exact `azure-openai` import series.
  For a matching day, keep the larger measurement rather than adding both.
- Tests use separate Hub storage. The isolated test runner verifies that
  the real Hub and provider folders cannot be read or written.

- Projects can open from a compact local summary before loading full turn
  detail. Collection-clock updates no longer rebuild unchanged workstream
  totals. Complete imports reconcile removed turns without deleting and
  reinserting every unchanged turn; partial scans retain prior history.
- The status poll reuses the last verified trace summary while the ledger
  is unchanged. Explicit verification still checks the ledger again.

- Token History now reconciles model rows to dated provider totals. A
  larger flat archive cannot assign those tokens to a guessed model;
  unmatched usage remains unclassified. Known Antigravity execution-ID
  variants are grouped without treating a selected model as execution.

- Partner evidence displays the number of revisions in the verified
  batch, rather than assuming five. Reading a feed does not confirm import.
- Historical citations refuse changed or unapproved source files rather
  than handing a different version to an external viewer.
- Live evidence links reveal files in Finder instead of launching them.
  Worktree checks read refs and ancestry without running worktree filters.

### Known limits

- Claude Code skill coverage is partial. A tool invocation, a direct file
  read and a skill listed in a catalog are different signals. Historical
  request recovery does not reconstruct missing skill metadata.

- The archive Models view supports provider selection, not project or
  text filters. Filtered views and Credits still use a bounded snapshot.
  A changed provider may require a full recount of that provider.
- Antigravity collection cannot recover unavailable logs. In-progress
  transcript staging restarts after relaunch. An API model listing does
  not establish quota, access or successful generation.

- Older history arrives over multiple refreshes. Recount reads saved
  evidence; it does not restore deleted sessions or contact a provider.
  An archive with missing fields may still leave totals partial. Daily
  overlap is not proof of request-level identity. See [history rules](docs/TOKEN-HISTORY-IMPORT.md).

- Antigravity reads bounded, local history. A trajectory step is not a
  model request, a requested tool call is not a completed action, and
  a selected model is not proof of execution. There is no live quota,
  combined token total, active-time estimate, or Git authorship attribution
  from this source. The Hub does not sign in to Antigravity or run it.
- Back up the local activity database before upgrading if you may need
  to roll back. Older builds may not read saved Antigravity rows.
- The Project Memory tooling and fictional examples are verifiable locally.
  The uncoached 30/90-second usability target has not been established.

### Fixed

- Claude Code transcripts are read in full instead of only their latest 2 MiB.
  Older ones are read once in the background, and again when the reader changes.
- Stored copies of model requests are no longer counted as prompts or replies,
  and sessions use the titles Claude Code gave them.
- Claude, Codex and Antigravity share one tool table, so connector tools are no
  longer "other". Claude thinking tokens are counted.
- Refused Codex runs say why, 30-day plan limits read as monthly, and unnamed
  runs are titled by model and time.
- More test, lint and read-only commands are recognised.
