# Playbasis AI Agent Hub

**See what your coding agents actually get done.**

Agent Hub is a native macOS companion for developers who code with
Anthropic's Claude Code, OpenAI's Codex, or Google Antigravity. It turns
local session evidence into a dashboard for model activity, token use,
project progress, and the decisions that still need proof. Coverage varies
by harness. The core reports stay on your Mac and need no Agent Hub account,
hosted service, or API key.

> **Status: public preview (0.1).** Built from source, ad-hoc signed, not yet
> notarized. Open source under the [Apache License 2.0](LICENSE).

See the [changelog](CHANGELOG.md) for the latest source changes and limits.

### New in this checkpoint

- **Projects → Bridge:** read the [Captain’s Brief](docs/SHIP-LOG.md#on-the-bridge-page)
  to compare the last recorded checkpoint with recent Git work and open
  decisions. Review a commit, link contributing sessions and record your
  hands-on time privately. A local acceptance is not a deployment receipt.
- **Usage → Models → All:** clear project and text filters to see
  [all saved model history](docs/HISTORICAL-MODELS.md). The first count
  can take time. Later reads reuse unchanged provider summaries. Agents
  distinguishes sessions shown from the size of the archive.
- **Google:** larger local Antigravity transcripts load over multiple
  refreshes. Review reported output, capacity errors and dated manual
  quota readings. The optional Gemini API for Team Chat is separate.

- **Codex history recovery:** Read plain and compressed rollouts, discover
  attached conversations and older agent trees, and inspect the local
  client and model catalog with `bridge codex`. See [Codex compatibility](docs/CODEX-COMPATIBILITY.md).
- **Lifetime totals:** Usage → Token History now reads all saved sessions,
  not just the recent dashboard window. Use **Recount** after a backfill.
  Azure-backed work is kept out of Codex subscription estimates.

- **Lighter project refreshes:** Projects can display a private startup
  summary before full activity is requested. Older facts and milestone
  details expand on demand; a newer poll isn't itself new agent work.

- **Operating handover:** A project can show its conditional handover date,
  the difference between hosted and local evidence, and the checks still
  needed for sign-off. **Read handover** opens the pinned local document
  without leaving the Overview. An optional resumption record carries the
  issuer, scope, expiry, and pinned procedure into a user-copied handoff.
  It neither grants access nor sends instructions to another harness.
  Try the [fictional example](docs/PROJECT-MEMORY-ACCEPTANCE.md).

- **Token History by model:** Inspect the dated evidence behind each
  provider total, including the unclassified share. See the
  [history import rules](docs/TOKEN-HISTORY-IMPORT.md) for overlapping days.

- **Project Memory:** Open **Projects → Overview** to see the last recorded
  deployment, decisions that need rechecking, and the evidence behind them.
  Dated replays let you inspect a past checkpoint without confusing it with
  current state. Try the [fictional project](docs/PROJECT-MEMORY-ACCEPTANCE.md).
- **Google Antigravity:** Open **Activity → Sessions** to see saved
  conversations, recorded workspaces, observed model responses, and requested
  tools. **Usage → Plans & limits** can show a manually saved reading, always
  labeled **Not live**. See [Antigravity reporting](docs/ANTIGRAVITY-REPORTING.md).

![The Overview page: what stands out this week, key figures, agents at work and tokens per day, and what shipped](docs/screenshots/overview.png)

<sub>Every screenshot in this README is rendered from invented demo data, never a real history. Regenerate them with `make screenshots`.</sub>

## What you see

The sidebar has four jobs: **Today** (live work, what changed since you last
looked, what needs a decision, and a plan-capacity warning when one matters),
**Projects** (Project Memory, the project brief, shipped code and the journal), **Activity**
(overview, sessions, agents and goals down to each turn) and **Usage** (models,
skills, tokens, plan limits and credits). Team Chat and GLM Chat sit under
optional tools; Settings and Diagnostics at the bottom.

| Page | What it answers |
| --- | --- |
| **Today** | The first page: what is live now, what changed in each project since you last looked, what needs a decision, and a plan-capacity warning when one matters. Account-wide. |
| **Overview** | How much got done today, this week or this month: active time, sessions, model steps and tokens, agents at work by day and by hour, where the tokens went (context re-read versus text written), what shipped, and highlights for anything surprising, such as a weekly limit on pace to run out before it resets. |
| **Sessions** | Claude Code and Codex work alongside saved Antigravity conversations. Inspect models, effort, tokens, tools, skills, and sub-agents where the source provides them. |
| **Goals** | Each goal replayed as swimlanes across the sessions that worked on it, with the evidence of what it produced. |
| **Project Memory** (Projects → Overview) | Last recorded deployment, current decisions, and the sources that support them. Historical evidence opens against its saved checkpoint; missing evidence remains unknown. |
| **Project brief** (Projects) | Pick a project (worktrees and clones of one repository are one project; the choice carries to Activity and Usage), then read what to check before you return to a long goal: what changed, what was verified and how far (from claimed to confirmed by others), which decisions still hold, and the cheapest useful check. It also shows patterns worth a look (a check that passed after its own threshold moved, the same failure repeated on unchanged inputs, files re-read after a compaction), what each request read, what helper agents left behind, frozen goal forecasts scored against what happened, and like-for-like comparisons. Worktrees of one repository are one project. Briefs can be saved to the journal and compared over time. See [docs/OUTCOMES.md](docs/OUTCOMES.md). |
| **Verification receipts** | Imported check results shown as evidence only when they match the claim's exact standard, build and environment; the Hub never runs a check or accepts a bare "it passes". See [docs/VERIFICATION-RECEIPTS.md](docs/VERIFICATION-RECEIPTS.md). |
| **Agents** | Every agent and sub-agent that worked, as a team roster. |
| **Projects** | Trends per project, and **shipped code**: commits, related sessions, evidence strength, lines changed, and tokens per line where supported. |
| **Models** | Each model's share of the work, how it works (context sent and text written per step), and the effort levels you used. |
| **Skills** | Which skills each agent can load and actually loads, at what context cost, plus the instruction files every session started with (`AGENTS.md`, `CLAUDE.md`, rules and memory), with their history so you can see when they changed. |
| **Accounts and Credits** | Claude and ChatGPT plan limits, Codex credit history, and separately labeled, manually saved Antigravity quota observations. |
| **Token History** | Dated token counts from Claude Code and Codex, plus optional [local history imports](docs/TOKEN-HISTORY-IMPORT.md). Imports never count twice toward a provider's daily total. |
| **Journal** | A daily brief of what your agents did, written from the day's records. |
| **Verification and Logs** | Per-request receipts (model, effort, tokens, tools), hash-chained so a later edit shows, and a searchable live log. |

The menu-bar panel keeps the essentials one click away: plan limits and
credits, with a warning when one is on pace to run out, your pinned goal,
today's totals and the agents at work.

### A closer look

**When your agents work, and what the work involved.** A weekday-by-hour heatmap, the mix of tools used, and each model's share of the steps.

![When agents work, what the work involved, and the share of work by model](docs/screenshots/activity.png)

**Which model did the work, and how each one behaves.** Share of the work, context sent and text written per step, effort levels and how much was re-read context.

![The Models page: share of the work, context sent and written per step, and a table per model](docs/screenshots/models.png)

**What shipped.** See commits, recorded co-authorship, and related sessions.
Shared files or nearby timing can suggest a link; they don't prove authorship.

![The Projects page: shipped code with commits linked to agent sessions, and per-project activity](docs/screenshots/projects.png)

**Goals, replayed.** Each goal as swimlanes across the agents that worked on it, with every turn behind it.

![A goal replayed as swimlanes, with the turns that made it up](docs/screenshots/goals.png)

**Every agent and sub-agent.** Who did what, in which project, with which model and effort.

![The Agents page: a card per agent with its role, model, tool mix and time](docs/screenshots/agents.png)

## Numbers you can trust

- **Measured, not guessed.** Shared activity totals use one versioned
  accounting pass. Source counters and saved quota are labeled separately.
  Missing measurements show as "—", and partial totals are marked "≥".
- **The same definitions, separate coverage.** Observed model responses use
  the same accounting definitions. No Antigravity combined token total, active
  duration, live quota, or Git authorship is inferred.
- **The method is one click away.** Each card leads with the figure; how it
  was measured sits behind an ⓘ.
- **Fast on large histories.** Built and measured against hundreds of
  sessions and more than a hundred thousand model steps. Reports are prepared
  off the main thread, and the app sits near zero CPU when idle.

## What each harness reports

GPT-6.2 Sol and Astra are available as presets alongside manual model IDs.
Local credit estimates use [OpenAI’s Standard Codex rates](https://learn.chatgpt.com/docs/pricing#token-rates),
not the amount charged to your account. The turn inspector shows speed when
Codex reports it; reasoning effort is not used to guess it.

Agent Hub uses the Claude Code and Codex CLIs for sign-in and reads saved
Antigravity data directly. It does not read provider credential files.

| | Claude Code (`claude`) | Codex (`codex`) | Google Antigravity |
| --- | --- | --- | --- |
| **Session history** | Local transcripts in `~/.claude/projects` | Threads and goals via `codex app-server`, plus local history | Local conversation index and a bounded set of recent transcripts |
| **Recorded work** | Models, effort, tokens, tools, skills and sub-agents where recorded | Models, effort, tokens, tools, skills and sub-agents where recorded | Observed model responses, reported output, and tool requests; input and cache counts stay separate |
| **Skills and instructions** | Skill loads, `CLAUDE.md`, rules, imports and memory | `SKILL.md` reads and the `AGENTS.md` chain | Not imported |
| **Plan limits** | Claude Code's own `/usage` | `codex app-server` rate limits and credits | Manual, dated observation only |
| **Sign-in and live events** | Claude's own CLI; optional hooks | Codex's own sign-in and CLI events | No sign-in, live-tail, launch, or routing through the Hub |

Use any supported harness on its own. Antigravity support is reporting-only;
an index step is not a model request, and a selected model is not proof it ran.

## Also included

- **Team Room (experimental).** Hand a goal to a lead (Claude, Codex or
  Gemini), let Claude and Codex build it together, and keep every hand-off on
  record. See [Team Room](docs/TEAM-ROOM.md).
- **Economic reports** from the `bridge economics` command: what you spent,
  what work landed and the comparable human effort for a day, week, month or
  year, with every figure linked to its evidence and unknowns left unknown.
  See [Economic reporting](docs/ECONOMIC-REPORTING.md).
- **A local API and CLI**, so scripts can read the same reports as the app.
- **Optional extras**, off until you add them: a Gemini API teammate, a local
  Ollama router, and GLM Chat through your own DigitalOcean inference key.

## Who it is for

- **Developers using Claude Code, Codex, or Antigravity** who want to
  see how their agents turn tokens and plan allowance into working code.
- **Founders and small teams** who want to know what their agents actually
  shipped and what it cost in time and plan usage, without a hosted dashboard.
- **Anyone careful about privacy.** Claude Code and Codex keep their own
  credentials, Antigravity reporting needs no Hub sign-in, and the Hub keeps
  its records local.

It is not a hosted service and it does not run on Windows or Linux. It
reports on your agents; it doesn't replace them.

## What you need

- A Mac on **macOS 13** or newer.
- **Xcode** or the **Xcode Command Line Tools** with Swift 5.9 or newer
  (`xcode-select --install`).
- At least one supported harness for real activity: **[Claude Code](https://code.claude.com/docs/en/overview)**,
  **[Codex CLI](https://github.com/openai/codex)**, or the **[Google Antigravity app](https://antigravity.google/)**.
  The fictional example needs none of them.

## Install

```bash
git clone https://github.com/playbasis/agent-hub.git
cd agent-hub
make doctor                           # checks the list above; changes nothing
make install                          # builds the app and installs it in ~/Applications
make open
```

Its icon appears in the menu bar. Afterwards you can also open
**Playbasis AI Agent Hub** from Launchpad or Spotlight.

`make install` replaces an older copy only after checking the new one, and keeps
the old app bundle as a backup. Source builds are ad-hoc signed, not notarized.

If you may roll back after enabling Antigravity reporting, back up the local
activity database first. An older app may not read saved Antigravity rows;
see the [rollback note](docs/ANTIGRAVITY-REPORTING.md).

## First five minutes

1. **Activity → Sessions:** find existing Claude Code and Codex work and any
   saved Antigravity history. Antigravity rows are not a live activity check.
2. **Usage → Plans & limits:** link Claude or ChatGPT to see their provider
   limits. Antigravity quota is a separate saved reading, not a sign-in flow.
3. **Projects → Overview:** open a project profile to see its last recorded
   deployment, decisions, and sources. Start with the
   [fictional profile and receipts](docs/PROJECT-MEMORY-ACCEPTANCE.md) to try
   this without sharing your own project data.
4. **Skills:** check which skills and instruction files each agent is
   really using.

## Your keys and your data

- **No API keys are shipped or required for core reporting.** Claude and
  ChatGPT sign-in is handled by each provider's own CLI.
- **Optional keys** (Gemini, GLM, an OpenAI-compatible router) are saved in an
  owner-only file in Agent Hub's Application Support folder, or read from an
  environment variable you name. They are never written to `config.json`.
- **What it reads.** An activity refresh can read Claude Code transcripts,
  ask Codex for its session list, and read local Antigravity metadata if present.
  **Scan projects** is a separate action for inspecting repository history.
  Project Memory's worktree summary checks saved refs and ancestry without
  inspecting modified file contents.
- **What it keeps.** Everything stays in
  `~/Library/Application Support/ClaudeCodexBridge`, readable only by you.
  The activity ledger keeps metadata such as session titles, timings, models,
  token counts and project associations, not full Antigravity prompts,
  reasoning, tool arguments, or tool results. Keep your profiles, activity
  snapshots, and evidence files out of public bug reports.
- **The local control service listens on this Mac only** (it refuses to start
  on any other address), and everything except a health check needs a token the
  app generates.
- **Agents keep their safety settings.** Agent Hub never adds either CLI's
  permission-bypass flags. Sessions it starts itself run Claude Code in safe
  mode and Codex with a workspace-write sandbox; Team Room uses the permission
  and sandbox settings you already chose for each CLI. Every run has a deadline
  and a timeout.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| "Claude Code (or Codex CLI) is not installed or not on PATH" | Apps opened from Finder don't see your shell's PATH. Agent Hub looks in `~/.local/bin`, Homebrew, nvm, Volta, asdf, mise and Bun. For anywhere else, set the full path as `agents.claude_command` or `agents.codex_command` in `~/Library/Application Support/ClaudeCodexBridge/config.json` and reopen the app. |
| A Codex model isn't available on your plan | Change the Codex model in **Settings**, or per room in **Team setup**. |
| Port 8742 is already in use | Quit the other program, or change `server.port` in `config.json`. |
| Nothing happens when you open a second copy | Only one Agent Hub runs at a time. Quit the menu-bar copy first. |
| Anything else | Run `make doctor`, and look in **Logs** or `~/Library/Logs/ClaudeCodexBridge`. |

## Uninstall

```bash
make uninstall            # moves the app to the Trash; keeps your history and keys
make uninstall PURGE=1    # also moves history, keys, logs and preferences to the Trash
```

Claude Code, Codex and their sign-ins are left alone.

## For power users: the `bridge` command

The app ships a command-line helper at
`~/Applications/ClaudeCodexBridge.app/Contents/Helpers/bridge` (or
`apps/MenuBar/.build/debug/bridge` after `make build`).

```bash
bridge status                                   # what is running
bridge metrics view --window 24h                # saved activity, without the app
bridge install-hooks --project /path/to/project # send Claude Code hook events to the Hub
bridge start --project /path/to/project --goal "Build it, test it, stop when verified"
```

## Develop

```bash
make help      # every target
make check     # build + tests + the repository hygiene check
make preview PAGE=Models   # one Hub page in a window beside the installed app
make screenshots           # re-render docs/screenshots from invented demo data
make hooks     # run the hygiene check and gitleaks before every push
```

Read [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) before
changing behaviour. More detail:

- [Architecture](docs/ARCHITECTURE.md) and [why native Swift](docs/ADR-001-swift-native-core.md)
- [Team Room](docs/TEAM-ROOM.md)
- [Operations](docs/OPERATIONS.md) and [build recovery](docs/BUILD-RECOVERY.md)
- [Security model](docs/SECURITY.md); to report a problem, see [SECURITY.md](SECURITY.md)
- [Economic reporting](docs/ECONOMIC-REPORTING.md),
  [workspace receipt contract](docs/WORKSPACE-RECEIPT-CONTRACT.md) and
  [token allocation](docs/TOKEN-ALLOCATION-STRATEGY.md)

## Licence

Agent Hub is released under the [Apache License 2.0](LICENSE). The Playbasis
marks, the agent persona portraits and the provider logos are not covered; see
[NOTICE](NOTICE).

## Names

The product is **Playbasis AI Agent Hub**. Inside the code you will see its
codename, `ClaudeCodexBridge`. It is kept for the bundle identifier, data
folder and file names so existing installs upgrade in place.

Claude, Claude Code, Codex, ChatGPT, Gemini and the provider logos in this
repository belong to their owners and are used only to identify those services.
The Playbasis name and marks belong to Playbasis.
