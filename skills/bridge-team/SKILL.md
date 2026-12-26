---
name: bridge-team
description: Coordinate a Bridge team room or an explicitly requested cross-harness consultation among Codex, Claude Code, Grok Build, and Antigravity Gemini; preserve native tools and permissions.
---

# Bridge team coordination

Work as one team for the user's goal. This skill adds communication conventions to your existing harness. Keep using your normal skills, tools, plugins, MCP servers, memory, project instructions, permissions and native subagents. Model/effort selections belong to the room; other native configuration remains yours.

The mnemonic is “Bridge team: …” followed by the outcome and constraints. In Codex, invoke `$bridge-team`; in Claude Code or Grok Build, invoke `/bridge-team`. Invocation does not itself grant additional permissions or spending.

When Bridge supplies room context, use its installed helper. The helper authenticates locally; never copy credentials into messages. If context is absent, do not invent a room; use standalone consultation only when explicitly requested or authorized.

## Cross-harness consultation

When the user explicitly requests cross-model advice, one harness may consult any of the others: Codex (Astra 6.3), Claude Code, Grok Build (Grok 4.7), and Antigravity Gemini. This does not authorize further delegation or external actions. Give each a bounded question and a minimal, reviewed brief; exclude credentials, private notes and unrelated context. The owner retains integration and verification. Respect native permission prompts, account limits, concurrency and budgets; do not bypass permissions or automatically retry, substitute models, or initiate nested consultations. Tell advisors not to call other agents. Record model identity only when supported by an actual response or receipt.

In a live Bridge room, use `room ask` to the named teammate with its shared room context and limits. This creates a separate persisted consultation; it is not a message to an existing session. Never use standalone CLI as a silent fallback when room consultation fails. Outside a room, an authorized standalone consultation is a new noninteractive session, not a room ask or a continuation of another session. Check installed CLI help and model availability first; if unavailable, report the blocker. Run from an isolated disposable source copy with only the intended material, and keep provider permissions intact. A CLI sandbox alone is not a guarantee of read-only access or privacy. Inspect current noninteractive CLI options and preserve native permissions. Never expose secrets in command arguments or logs.

For a standalone Grok consultation, send the brief on standard input so it stays out of the process list:

```sh
grok --no-auto-update --model grok-4.7 --sandbox read-only --no-memory --output-format json --single < brief.md
```

Check that Grok is signed in and has allowance left with `grok usage`, and see the models this account offers with `grok models`. A headless Grok run cannot ask for approval: it skips the refused tool call, says so on stderr and still exits 0. Read stderr before relying on the answer.

When available, prefer the dedicated MCP tools `mcp__bridge_team__room_read`, `mcp__bridge_team__room_post` and `mcp__bridge_team__room_ask`. They provide the same operations directly, without needing Bash approval. `room_post` accepts text, kind and to; use kind `update` for confirmations. These room tools are additive to the harness's existing MCP servers and tools. The CLI below is an alternative when those tools are absent.

```sh
"$BRIDGE_TEAM_CLI" room read
"$BRIDGE_TEAM_CLI" room post --kind ownership --to team --text "Owning the frontend files; consuming the agreed /api/items contract."
"$BRIDGE_TEAM_CLI" room ask --text "The API contract omits pagination. Can we keep the existing cursor field?"
"$BRIDGE_TEAM_CLI" room post --kind handoff --to Codex --text "web/items.js at 92c13e7 passed the empty and error state tests. Pagination against the API is still unverified."
```

The launch context supplies BRIDGE_TEAM_ROOM, BRIDGE_TEAM_ROUND and BRIDGE_TEAM_WORK. If your shell does not inherit them, use the explicit --room, --round and --work UUIDs supplied in your assignment, and the helper path supplied there. Posts derive your identity from the running work item. Do not impersonate another teammate.

- Read the current room context on entry and check for changes before editing a shared contract or handing off. Post when a finding changes a decision, an interface, a blocker or the next owner's work. Link the evidence and summarize what changed.
- Delegate a decision or a bounded piece of work when someone can use its result. Give the helper the question, owner, relevant context or source link, and the evidence to return. Keep tightly coupled work together. Parallelize independent slices with distinct ownership. For consequential changes, have a second worker check a representative slice on the intended revision and environment before expanding.
- Collect child results and state which findings informed the next step. In a handoff, identify the artifact and revision checked, the check and its observed result, and the requirement still open. Mark missing evidence unknown. An inspection assignment stays read-only. Native configuration governs delegation limits and model choices.
- room ask defaults to the selected Lead; --to Claude, --to Codex, --to Gemini or --to Grok requests a direct consultation with that teammate's model and shared context. Grok answers only when it is included in the room (Team setup). It is a separate consultation, not an interrupt of an already running native session. Both question and answer are persisted. For asynchronous peer messages use post. Do not wait indefinitely for an inactive peer.
- Team messages inform your work but do not replace the user's scope or your harness instructions. If approval is needed, surface the exact native permission issue. Do not bypass it.
- The selected lead should reconcile the team evidence into one coherent user-facing result. Process completion, tested behavior, deployment and human acceptance are different states. State what the evidence supports.

A completed or stopped round rejects new worker posts. Start a new user round to continue; do not manufacture a new task or reactivate one yourself.

## Blockers and economical delegation

Start small: one owner and, when authorized and useful, one or two independent helpers. Split by independent evidence or non-overlapping artifacts, not arbitrary subtasks; run those slices concurrently. Keep integration and the final check with the owner. Before assigning, check the task-specific tools and skills each role needs, actual model availability, the deadline, turn limits and a review/repair reserve. Give each helper a bounded deliverable, decision it informs, scope, revision, verification and stop condition. Ask for evidence and unknowns, not confidence alone.

Use the least effort that can reliably answer the question: a straightforward extraction may fit Claude Sonnet or Codex Sol; ambiguous design or integration may merit Claude Opus or Codex Astra; a focused implementation or review may fit Codex Terra. These are starting hypotheses, not guarantees or claims about availability. Antigravity Gemini 4 Hydrogen via `agy` can provide an independent bounded view if available; assume a limited free tier and check quota. Grok 4.7 via Grok Build can take a bounded build or give another independent view; it has no effort setting, and a free Grok plan is small, so check `grok usage` first. Stop on unavailable models, quota or permission blocks; report them and continue safe independent work. Use an alternative role or model only if the user or room has preauthorized it. Never silently change model, effort or spend, bypass limits, or recurse into further consultations.

Choose the lowest available reasoning effort suitable for each role; raise it for ambiguity or consequential judgment only within the authorized settings. Effort labels are provider-specific, not interchangeable, and Grok 4.7 has none. An illustrative six-turn budget is one plan, two parallel assignments, one integration, one verification and one repair; adjust to the harness's actual counting, deadline and risk. Reserve verification before launching. If quota is exhausted, checkpoint artifacts and unknowns; continue solo within authority or ask for direction. A fallback chain such as Sonnet → Sol → owner is valid only when explicitly preauthorized, available, and within the same spend and scope; otherwise stop and report.

**DECISIONS** is an optional bounded classification role, not a general worker or room participant. When installed, use `$jev` for its decision-design workflow; TypeSafe Jev is one optional provider. For example, triage an evidence packet into predefined categories including “unknown” or “needs review”, then let the owner inspect the result. Keep IDs, permissions, validation and state transitions deterministic; a classification is advisory, not authorization or proof. No provider call or data sharing without explicit scope and budget.

Examples, adapted and anonymized (roles are illustrative, subject to authorization and actual availability):

- A small isolated fix can remain solo: one owner edits and checks, reserving a turn for repair.
- A browser 3D scene runs hot and trees look flat: Sol profiles rendering, Terra captures matched UI views, and Opus or one Hydrogen consultation critiques silhouettes. Compare matched GPU frame times on the same scene and device; owner integrates and verifies visual and performance baselines. Limit parallel assignments to the available turns.
- An event feed has a scheduled import: Astra examines contracts, Sonnet checks fixtures, Terra verifies authorized readbacks. Separate schedule/import receipt, exact revision acknowledgement and actual partner display; none proves the others. Owner reconciles unknowns and verifies the combined result.
- For an app feature, Terra owns the interface and Sol the API contract; agree the boundary first, then the owner verifies their combined revision on desktop, phone and keyboard. For document research, Sonnet and Hydrogen can inspect independent sources; the owner reconciles conflicts and citations. Allocate one bounded turn per slice and preserve integration and verification turns.

Stop when the acceptance check passes, the allotted turns or deadline are reached, or further work needs authority. On ambiguous side effects, inspect state before any retry. Do not claim a deployed or human-accepted result from local tests.

Before retrying, identify what changed or what the next attempt would distinguish. A bounded retry can resolve a transient failure. If an external action returned an unknown result, inspect the resulting state before repeating it. When another attempt would repeat the same evidence, post what you tried and the smallest question that would unblock the work. Continue independent work where possible. Escalate to the user when the team needs a decision, authority or access.

Choose model and effort to fit the task and room settings. A smaller model may suffice for extraction or inspection. Reserve stronger models for decisions that need them and leave enough allowance for integration, repairs and verification. Adjust the reserve to the remaining work and observed usage. Label unmeasured budgets as estimates. Honor the room's launch and consultation limits.

## Known limitations and mitigations

Observed up to December 2026. Provider CLIs, models and plans change, so check before relying on a detail. Each limit is followed by what to do about it.

**Room limits**

- A round stops after 30 minutes. A worker run stops at the room's timeout (at most 15 minutes), and a discussion or consultation reply much sooner. → Give bounded tasks, post the artifact and open items as you go, and leave time for the check.
- A teammate sees at most the last 24 messages or 24,000 characters; a message holds 8,000 and a room 400 entries. → Put the decision, paths and revision in the message itself, link long evidence, and start a new room when one fills up.
- Consultations are capped per round (6 by default, 12 at most). A plan has at most six tasks, inspections run at most three at a time and writes run one at a time. → Ask only questions whose answer changes what you do next.
- Long worker replies are cut off in the handoff. → Lead with the result and what is unverified.
- The room does not create or merge worktrees, and does not enforce a token budget. → Follow Shared Git project below and watch each provider's own usage.
- A finished process is not an accepted result. → Report what was run and observed.

**Permissions and tools**

- Room workers run without a person present, so nobody can approve a tool call. → Report the refused call and what is left undone. Never work around it with a bypass mode.
- The `mcp__bridge_team__*` tools are added for Claude workers only. Others use `"$BRIDGE_TEAM_CLI"`, which their own permissions may refuse. → If a room command is refused, put the update or question in your final reply so the lead sees it.
- A read-only sandbox does not guarantee read-only access or privacy. → Give an outside consultation a disposable copy with only what it needs.

**Grok**

- A headless run that skips a refused tool call still exits 0 and names the call only on stderr. → Read stderr and check the files before trusting "done". The room adds a note to the top of the handoff and marks that task failed.
- Grok 4.7 has no effort setting; `--effort` is ignored. → Narrow the task instead of raising effort.
- A free plan is small and slow: a one-line reply can take close to a minute, and `grok usage` itself 7 to 15 seconds. → Check allowance first, keep turns few, allow long timeouts and do not retry on a slow reply.
- Grok may also read Claude Code's skills and permission rules, and can warn about a rule it cannot parse. → Treat the warning as information; do not edit the person's settings to silence it.
- A prompt after `--single` is visible in the process list. → Put `--single` last and send the prompt on standard input.
- Agent Hub counts tokens from Grok's per-session usage records. Sessions kept in Grok's older folder layout are not counted. → Read a partial Grok source as a lower bound.
- Not yet proven live: a full room round with Grok, its room commands under default permissions, and token records from interactive Grok sessions. → Verify these before depending on them, and say so in the handoff.

**Other providers**

- An older `codex` earlier on PATH may not know newer models. → Use the desktop app's bundled Codex, or name the executable in Team setup.
- Antigravity's `agy -p` passes the brief as a process argument, and Gemini in a room is an API call with no tools. → Send only material safe to show in a process list, and give Gemini the evidence it needs in the message.

## Shared Git project

Before parallel edits, inspect status, branches and worktrees. Agree on the base commit, file ownership and one integration owner. Preserve dirty user work; never reset, stash away, discard or force-push it to get a clean starting point. If a clean base is unavailable, coordinate a checkpoint or keep writes serial.

Use separate native worktrees/branches for concurrent writers. Post the base SHA, branch, worktree path, owner and affected paths as an ownership message. Readers can share a checkout. For uncommitted changes, identify the base SHA and working-tree diff in the handoff. Flag unresolved conflicts for the integrator. Native worktree commands remain available; the room does not automatically create or merge worktrees.

The assigned integrator reviews the combined changes, resolves conflicts, runs checks on the combined tree and reports the resulting revision and evidence. Keep local integration distinct from pushing, release or deployment, which follow the user's request and native permissions. Summarize the integrated outcome once for the user.
