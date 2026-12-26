# Playbasis AI Agent Hub

**See what your coding agents did and what still needs proof.**

Follow Claude Code, Codex, Grok Build and Google Antigravity sessions across
projects on your Mac. See which models ran, where the tokens went and what to check
before you pick up the work again.

[Install from source](#install) · [Try a fictional project](docs/PROJECT-MEMORY-ACCEPTANCE.md) · [What’s new](CHANGELOG.md) · [Privacy](#your-keys-and-your-data)

![A Codex session delegates two tasks while Claude Code works on checkout. The timeline shows added steps, tool calls and handoffs.](docs/screenshots/live.png)

*Fictional workspace. The refund task grew from five steps to seven. Its two
helpers and the separate checkout task are visible on one timeline.*

**macOS 13+ · Public preview 0.1 · Apache 2.0.** Core reporting runs locally
without a Hub account, extra subscription or API key. Keep using your own
tools and plans. Antigravity support is read-only.

## Install

You’ll need Swift 5.9 or newer from Xcode or the Xcode Command Line Tools
(`xcode-select --install`). This is a source build, ad-hoc signed and **not notarized**.

```sh
git clone https://github.com/playbasis/agent-hub.git
cd agent-hub
make doctor
make install
make open
```

Open **Playbasis AI Agent Hub** from the menu bar or Applications. The first
build fetches the pinned Zstandard dependency. The installer verifies the
new app and keeps a backup of the previous bundle. If you may need to go
back, [back up your local activity database too](docs/ANTIGRAVITY-REPORTING.md).

On first launch the Hub reads your existing Claude Code history in the
background, about 100 MB per refresh, so older sessions and totals fill in over
several minutes. If a tool or model from your own setup shows as unnamed,
`make audit-labels` lists it (Python 3.14 is needed to include compressed Codex
history).

**No session history yet?** [Try the Field Notes example](docs/PROJECT-MEMORY-ACCEPTANCE.md).
It creates a fictional project, handover and receipts without needing a
provider account. All screenshots here use invented data.

## First five minutes

**Missing older activity?** Open **Diagnostics → [Review recovery](docs/HISTORY-RECOVERY.md)**.
Select Codex, Claude Code or Antigravity, review the evidence, then apply
verified changes. Each batch has its own local receipt and Undo action.

1. **Activity → Sessions.** Find an existing session. Expand a handoff, then
   open a turn to inspect the recorded model, tools and results.
2. **Usage → Plans & limits.** Link Claude Code or ChatGPT through its own
   CLI. Antigravity readings are optional, dated and entered manually.
3. **Projects → Bridge.** Choose a project. With a [ship’s log](docs/SHIP-LOG.md)
   or project profile, compare the last checkpoint with recent commits and
   open decisions. Switch to **Brief** to see what needs rechecking.

## What changed while you were away?

A test that failed yesterday passes today. Was the code fixed, or did the
test change? In the example below, the same payout retries passed after the
limit moved from eight to sixteen. The brief keeps both decisions visible.

![Project brief for a fictional payments service showing a revised retry limit, the earlier failing result and a missing independent check](docs/screenshots/brief.png)

**What Agent Hub won't claim**

- A selected model is not proof it answered. Look for a recorded response.
- A session near a commit is not proof of authorship. Check the link before assigning credit.
- A passing local test is not a production deployment. [Verification receipts](docs/VERIFICATION-RECEIPTS.md) must match the target, environment and acceptance criterion.
- A saved quota reading is not a live balance. A missing value is not zero.

## Where did the work go?

**Projects → Overview** brings the latest recorded deployment, automation,
top blocker and next milestone into one view. Use **Details** to jump to
the evidence. These are dated observations, not live health checks.
Profiles with stages and a showcase or decision-first layout get the dashboard.

![Fictional Field Notes pilot: 12 libraries, nightly indexing, two blocked sites and an expansion decision](docs/screenshots/project-dashboard.png)

[See the single-column layout](docs/screenshots/project-dashboard-narrow.png)

**Activity → Overview** puts parallel activity beside token use and commits.
In this example, six agents worked at once. That doesn't turn an hour on
the clock into six hours of elapsed time.

![Weekly activity with peak concurrency, active time, daily token consumption by provider and a strip of commits](docs/screenshots/overview.png)

**Usage → Tokens** shows cumulative reported usage across saved history.
Open **Models → All** without a project or text filter to inspect the
[saved model breakdown](docs/HISTORICAL-MODELS.md). Some history has a token
count but no reliable model ID.
Google Antigravity models such as Gemini appear with their reported input,
cache reads and output. The chart never adds overlapping counters together.

![Fictional cumulative token history with separate Claude Code and Codex contributions and the date Codex activity began](docs/screenshots/tokens.png)

### How numbers are counted

The activity views use a [shared accounting contract](docs/WORKSPACE-RECEIPT-CONTRACT.md).
Copied parent work counts once; a real retry counts again. **—** means no
measurement, **≥** a lower bound. Open a card’s ⓘ for its scope. The
interactive roster is bounded; [Token History](docs/TOKEN-HISTORY-IMPORT.md)
can recount the archive. Provider credits, API price estimates and
[estimated labor value](docs/ECONOMIC-REPORTING.md) are different measures.

## What each harness reports

Agent Hub uses the Claude Code and Codex CLIs for sign-in and reads saved
Antigravity data directly. It does not read provider credential files.

| | Claude Code (`claude`) | Codex (`codex`) | Google Antigravity |
| --- | --- | --- | --- |
| **Session history** | Local transcripts in `~/.claude/projects` | Threads and goals via `codex app-server`, plus local history | Local conversation index and a bounded set of recent transcripts |
| **Recorded work** | Models, effort, tokens, tools, skills and sub-agents where recorded | Models, effort, tokens, tools, skills and sub-agents where recorded | Observed model responses, reported output, and tool requests; input and cache counts stay separate |
| **Skills and instructions** | Skill loads, `CLAUDE.md`, rules, imports and memory | `SKILL.md` reads and the `AGENTS.md` chain | Not imported |
| **Plan limits** | Claude Code's own `/usage` | `codex app-server` rate limits and credits | Manual, dated observation only |
| **Sign-in and live events** | Claude's own CLI; optional hooks | Codex's own sign-in and CLI events | No sign-in, live-tail, launch, or routing through the Hub |

Grok Build is optional. When installed, the Hub reads its saved sessions and
tokens, shows plan usage, signs in through `grok login` and can add it to a team
room. A headless Grok run cannot ask for approval, so a refused tool call is
reported as unfinished work.

Use any supported harness on its own. Antigravity support is reporting-only;
an index step is not a model request, and a selected model is not proof it ran.

See [Codex history recovery](docs/CODEX-COMPATIBILITY.md) and
[Antigravity reporting](docs/ANTIGRAVITY-REPORTING.md) for source limits.

<details>
<summary>More ways to inspect your work</summary>

- **Today** shows recent activity and decisions to revisit. **Activity → Agents**
  compares work by role and tool mix. **Goals** replays the sequence of turns.
- **Projects → Shipped code** connects Git history to sessions. The
  [project brief](docs/OUTCOMES.md) can group related worktrees, track
  changed criteria and save dated comparisons to the journal.
- **Usage → Skills** separates available instructions from recorded loads.
  Check **Credits** for observed balances and labeled estimates.
- The local API and [CLI](#for-power-users-the-bridge-command) expose the
  same records for scripts. Experimental [Team Chat](docs/TEAM-ROOM.md)
  is optional and separate from reporting.
- For a coordinated task, say “Bridge team: …”. When the
  [bridge-team skill](skills/bridge-team/SKILL.md) is installed, invoke it as
  `$bridge-team` in Codex or `/bridge-team` in Claude Code. See the
  [team roles and task configuration](docs/TEAM-ROOM.md#roles-models-and-playbooks).
  An optional DECISIONS role can use `$jev` when available and appropriate;
  it advises the owner rather than making decisions for them.
- For running controlled missions and evaluating an agent change, see
  [Playbasis Agent OS](https://github.com/playbasis/agent-os), a separate research project.

</details>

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

Claude, Claude Code, Codex, ChatGPT, Gemini, Grok and the provider logos in this
repository belong to their owners and are used only to identify those services.
The Playbasis name and marks belong to Playbasis.
