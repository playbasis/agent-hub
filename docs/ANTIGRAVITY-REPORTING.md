# Google Antigravity reporting

Use [History Recovery](HISTORY-RECOVERY.md) to inspect missing segments,
preview verified additions and undo a recovery without replacing the ledger.

Activity lists Google Antigravity as a host alongside Claude Code and Codex.

## Agents

Select Antigravity under **Activity → Agents**. The Hub reads up to 512 saved
Antigravity conversations independently of the recent all-provider window.
The coverage line separates transcript-backed conversations from index-only
entries. Open **Other in view** for sessions without dated work in this
period. A stale or unavailable ledger falls back to the existing snapshot.

Cards count requests on the responses that fall in the selected period.
Commands are execution *requests*; focus and task updates are coordination.
No tool list means unknown, not zero. Older exports without response-level
detail need a successful re-read before they can show that breakdown.
Output tokens are shown separately from input and cache counts. **Response
span** is elapsed time from the first to the last observed response, including
pauses. Its tooltip also estimates activity by summing gaps capped at one
minute each. Neither number enters active time, costs or combined token totals.

An explicit outside-project marker or a shortened project UUID can explain
a missing workspace. Neither assigns a repository. Multiple conflicting or
invalid workspace entries remain unknown.

## Collection
The local App summary index is read-only and optional. An exact conversation
UUID and one unique local workspace URI establish the displayed session and
project path. No project is inferred from titles, model names, contents or
nearby commits. Parent IDs are native and remain inside the same harness.

The adapter reads a bounded, checkpointed SQLite summary; this is an observed
local storage format, not a public compatibility guarantee. Missing, changed
or uncheckpointed sources don't erase previously observed activity. Only titles,
IDs, source timestamps, unique local workspace paths and native step counts
enter the normal local ledger from this index. The reader inspects up to
512 indexed conversations, checks recent logs and rotates through older
eligible logs. When the index is busy it can use previously validated
conversation IDs. It projects dated completed planner responses, explicit submissions,
model labels and tool-call names from the matching local transcript JSONL.
It ignores prompt text, arguments, results and private reasoning, and
does not read the trajectory database, search text, credentials or browser
profile. Reading uses 2 MiB per file per pass, 8 MiB per collection.
The app stages larger files in memory across collection passes, up to
32 MiB, 50,000 rows and 256 KiB per line. A restart discards in-progress
staging, not the last accepted evidence. A single CLI inspection is one pass.
Child conversations stay index-only because copied step ownership is not
verified. No saved transcript is treated as proof of live execution.

A native index step is **not** a model request. Observed planner responses
enter the same model accounting as other providers; tool calls are requests,
not proof that a command ran or succeeded. Transcript input and cache-read
counters stay separate until their overlap is verified, so there is no
reconciled total. Reported output can be shown on its own. It does not
infer active duration, credits or a Git contribution. On a clean checkout,
`bridge activity antigravity` inspects just this source without contacting
the runtime or writing its ledger. There is no
Antigravity authentication, execution, live-tail or subscription API in this
integration. Google describes the interactive quota panel in its
[/usage documentation](https://antigravity.google/docs/cli/commands/usage/).

Usage → Plans & limits can show a local, manually recorded observation from
`antigravity-quota-observation.json` in the Hub's Application Support folder.
The reading is never live or a routing quota, and a selected model never
becomes an executed model in the accounting ledger. Example:

```json
{"schema":"antigravity-quota-observation/1","observedAt":"2026-01-12T13:00:00Z","plan":"Example plan","modelGroup":"Example group","remainingPercent":12,"period":"weekly","resetShown":"2d 4h","selectedModel":"Example model","selectedEffort":"High"}
```

Use **Record reading** or **Update reading** to append a private reading.
The original single-file observation is preserved. The app labels expired
or stale snapshots. Error counts describe observed rows, not distinct
requests or quota exhaustion. The optional [Gemini API](TEAM-ROOM.md) has
its own credentials and is not needed for Antigravity reporting. Do not
commit snapshots, screenshots or profile data. Quota is not token volume
or subscription credits. No automatic quota refresh is implied.

Older Hub builds might not read activity saved by a build that knows the
Antigravity provider. Keep a backup of the Hub's local activity database
before upgrading if you may need to roll back. Use that backup with the
older build; keep the newer database separately.

`scripts/jev_antigravity_attribution.py` (and its `--quota` option) exercises
fixed, invented cases against Jev. It accepts no native telemetry inputs and
does not run in the Hub. JEV is advisory only; it cannot set an identity,
assign a project, or turn a menu selection into an execution receipt.
