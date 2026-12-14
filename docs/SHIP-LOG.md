# Ship's log

A ship's log is a folder of small JSON files in your repository that say where work stands and why it went that way. Agents and people write it with their ordinary file tools; the Hub only reads it. It answers the questions a hand-off note usually leaves open: what did the last session leave half done, what is it unsure of, which choices were made and who made them, and what is waiting for you.

An entry is its author's assertion, never a verified outcome. The Hub shows it as "the agent said", beside the evidence it can check on its own (Git, deploy receipts, test runs).

## What goes in it

- **End of watch.** Written when a session stops, finished or not: a summary, where the tree stood, what was done, what was verified and how, what is half done, what comes next, what the author is unsure of, what they learned.
- **Decision.** Written when someone chooses between real options: the options, the choice, why, and whether it can be undone. A choice that is hard to undo is only *proposed* until the captain rules on it; the ruling is a new entry that names the proposal.

Entries live in `.agent-hub/log/<id>.json`, one per file, and are never edited afterwards. A correction is a new entry. Because they are ordinary files, they travel with the branch, show up in review and merge like code.

## Teaching your agents

Add this to `AGENTS.md`. Claude Code reads `CLAUDE.md`; if that file says `@AGENTS.md`, both agents get it.

```markdown
## Ship's log

This project keeps a log of where work stands and why, in `.agent-hub/log/`: one small JSON file per entry. Read `.agent-hub/log/README.md` before you write your first entry.

- **End of watch.** The last thing you do before your final answer on any task that changed something is to write an end of watch entry: what you did and verified, what is half done, what comes next, what you are unsure of. Do it even for a small finished task: the next session reads your latest entry, and an out-of-date one misleads it.
- **Decision.** When you choose between real options, write a decision entry. Skip trivial choices.
- **Hard to undo.** Such a choice is only proposed: write the entry, then stop and ask the user. Their answer becomes a new entry that resolves it.
- Never edit or delete an entry; write a new one. Never put secrets, tokens, customer data or personal paths in one. The log is committed with the code.
```

`bridge shiplog init` writes the folder's README (below) and prints this snippet. It doesn't edit your instruction files.

### The folder's README

Agents read this before their first entry, so it carries the format and one example of each kind.

````markdown
# Ship's log

Entries here say where work stands and why it went that way. Each is one JSON file named `<id>.json`. Write a new file; never edit or delete an old one. Anyone with this repository can read them, so leave out secrets, tokens, customer data and personal paths.

Check what you wrote with `bridge shiplog check .agent-hub/log` or, from a checkout of the Agent Hub repository, `python3 scripts/check-ship-log.py .agent-hub/log`.

## Naming

Get the time from `date -u +%Y-%m-%dT%H:%M:%SZ`. If it prints `2026-12-08T14:30:05Z`, then `at` is that text, the id is `20261208T143005Z-claude-code` (the time without dashes and colons, then your tool's name: `claude-code`, `codex`, `antigravity` or `human`) and the file is `20261208T143005Z-claude-code.json`. For a second entry in the same second, end the id with `-2`.

## End of watch

Write one when you stop, finished or not. A list may be empty: that says there is nothing to report. Put something in `verified` only if you saw it happen, and say how.

```json
{
  "schema": "ship-log/1",
  "id": "20261208T143005Z-claude-code",
  "type": "end-of-watch",
  "at": "2026-12-08T14:30:05Z",
  "author": {"agent": "claude-code", "model": "claude-sonnet-5-5"},
  "summary": "Reader and tests are done; the command is half wired.",
  "state": {"revision": "5423ed2", "branch": "work/ship-log", "uncommitted": 3},
  "done": ["Added the entry parser"],
  "verified": [{"what": "Parser tests pass", "how": "swift test --filter ShipLogTests, exit 0", "revision": "5423ed2"}],
  "half_done": ["The show command prints entries but not findings"],
  "next": ["Wire findings into show", "Run make check"],
  "unsure": ["Whether findings belong on stderr"],
  "learned": ["Release builds hold the SwiftPM lock"]
}
```

## Decision

Write one when you choose between real options. `choice` is one of the option names, spelled the same. `reversible` says whether the choice can be undone cheaply and `undo` says how.

```json
{
  "schema": "ship-log/1",
  "id": "20261208T150000Z-claude-code",
  "type": "decision",
  "at": "2026-12-08T15:00:00Z",
  "author": {"agent": "claude-code"},
  "summary": "Store each entry as its own file.",
  "status": "made",
  "decided_by": "agent",
  "options": [{"name": "One file per entry"}, {"name": "One file per day", "note": "Two writers on one day would collide"}],
  "choice": "One file per entry",
  "reasoning": "Separate files never collide and merge cleanly.",
  "reversible": true,
  "undo": "Concatenate the files into one per day."
}
```

You don't decide alone when a choice is hard to undo. Write it with `"status": "proposed"` and no `decided_by`, put your recommendation in `choice`, then stop and ask the user. When they answer, write a new decision with `"status": "made"`, `"decided_by": "captain"` and `"resolves"` set to the proposal's id. A decision that replaces an earlier one names it in `"supersedes"`.
````

## The format

`schemas/ship-log-entry-v1.schema.json` is normative. The Swift reader (`BridgeCore/ShipLog`) and `scripts/check-ship-log.py` (Python standard library only) both implement it and the rules below, and must agree on `tests/fixtures/ship-log/v1`. Anyone can write a third reader by passing the same fixtures.

- Timestamps are UTC to the second, `YYYY-MM-DDTHH:MM:SSZ`, so file names sort in time order.
- Text fields have length limits (the schema lists them), counted in Unicode code points, and are never blank.
- Writers use only the properties the schema defines. Extensions are allowed anywhere as properties starting with `x-`.
- The format is versioned in `schema`. `ship-log/1` changes only by adding optional properties; anything else becomes `ship-log/2`.

### Rules a schema can't say

A reader applies these in order and reports the first that fails. `code` is the stable name tools print.

| Code | Rule |
| --- | --- |
| `too-large` | A file is at most 64 KiB. |
| `not-json` | The file is UTF-8 JSON with no repeated keys, nested at most 64 levels. |
| `schema` | It matches the schema. A strict reader also refuses properties the format doesn't define. |
| `time-invalid` | `at` is a real calendar time (second 00 to 59). |
| `id-mismatch` | The id is the file name without `.json`. |
| `id-time-mismatch` | The id starts with `at` written without dashes and colons. |
| `id-agent-mismatch` | After the time, the id is the author's agent slug, or the slug followed by `-` and more (`-2`). |
| `duplicate-option` | Option names are unique, compared exactly. |
| `choice-not-an-option` | `choice` equals one option name exactly. |
| `proposal-fields` | A proposed decision has no `decided_by`, `resolves` or `supersedes`. |
| `ruling-not-captain` | A decision that `resolves` another is decided by the captain. |
| `reference-not-earlier` | `resolves` and `supersedes` name an entry whose id sorts earlier than this one. |

### Reading a project

A project has one folder per worktree, and a decision made in one branch is often ruled on in another, so the Hub reads every worktree and joins them by id.

- Only `*.json` files directly inside `.agent-hub/log/` are read, newest names first, up to 2,000 per worktree. Symbolic links, here or on the folder itself, are never followed. Anything else in the folder (the README) is ignored.
- The same id with the same content in two worktrees is one entry, as after a merge. The same id with different content is a `conflict`: a record was edited or two writers collided. Neither copy is used until it is sorted out.
- `resolves` must name a proposed decision and `supersedes` a decision that was made. A target no worktree holds is a `dangling-reference`; one of the wrong kind is a `reference-mismatch`. The entry itself stays valid.
- A reader that isn't strict keeps an entry that carries a property the format doesn't define and reports `unknown-property`, so one stray field never hides a hand-off.

What the Hub derives from the entries it kept:

- The latest end of watch for each agent.
- Open proposals: proposed decisions no ruling has resolved.
- Which decisions a later decision replaced, and which proposals a ruling resolved.
- Decisions an agent made alone that can't be undone. The convention is to propose those and wait, so these are listed as needing a look.

Everything else a reading reports is a finding with one of the codes above, or `skipped-symlink`, `too-many-files` or `unreadable`.

## On the Bridge page

Projects → Bridge reads one project's log, read-only Git and, when the project has a profile, its plan. It includes the selected project root even if the profile lists no worktrees. It also looks for log folders in Git-registered sibling worktrees of that root. The checkout's top level and Git common directory must match; a sibling with a changed identity is skipped. Discovery is bounded (512 registered paths, 32 candidate checks). Separate clones are not discovered this way. No parent folder is crawled.

**Captain’s Brief** leads with the most recent day of recorded facts in the project time zone, plus the latest dated risk. Expand a row to inspect the original scope, source and age. A local test is not deployment; a service read is not a client's receipt. If there are no dated facts, the latest recorded deployment or undated showcase highlights provide context instead. These are not estimates of present health.

**Review local commits** reads up to ten recent non-merge commits reachable from this checkout. A person can accept or reject one exact commit in the [private economics ledger](ECONOMIC-REPORTING.md); Later dismisses without writing. Optional session links and hands-on minutes are explicit. This never updates the ship's log, changes Git, or proves uncommitted changes, customer acceptance or deployment. Review rewritten history carefully: the same patch with a new hash may be a different suggestion.

| Card | Comes from |
| --- | --- |
| What needs you | Open proposals and unreviewed irreversible choices from the log, and the plan's open gates |
| Where the work stands | The position fix ([OUTCOMES.md](OUTCOMES.md)); needs a profile |
| Where it's heading | The plan's target date and milestones, and each agent's latest `next`, grouped by agent |
| What changed | The last 7 days of entries, newest first, up to eight listed |
| Who last worked here | Each agent's latest end of watch, and sessions the Hub last collected in the project's folders within 30 minutes |
| When it arrives | "Not forecast yet", always |
| How this was read | Entries read, folders read and every finding, behind a disclosure |

Three rules keep it honest.

- **An entry is its author's account.** The page says "wrote", "says" and "said it checked". It never says "verified" and never colours a note as confirmed.
- **A note shows how far the work has moved.** For each agent's latest end of watch the Hub counts the commits after the revision the note records (`git rev-list --count REVISION..HEAD`). Any commits mark the note "may be out of date". When Git can't say (no usable revision, a revision this repository doesn't have, a note from another branch, no answer from Git) the page says that, and does not call the note current.
- **Nothing is guessed.** The target is "a date someone chose, not a forecast", and a forecast needs a size for the work left, which the log doesn't record. Answering a proposal means an agent writes a decision that resolves it; the Hub only reads.

Code: `BridgeCore/Outcomes/ProjectBridge.swift` (the model and the Git reader) and `ClaudeCodexBridgeMenuBar/ProjectBridgeView.swift`.

## Commands

```bash
bridge shiplog show --worktree PATH [--worktree PATH ...] [--json]
bridge shiplog show --project PATH      # profile, selected root and eligible linked worktrees
bridge shiplog check PATH...            # strict; files or folders; exit 1 when anything is refused
bridge shiplog init [--worktree PATH]   # README into .agent-hub/log, snippet on screen
bridge shiplog add --agent SLUG --type end-of-watch|decision [--worktree PATH] < body.json
```

`add` fills in `schema`, `at`, `id` and `author.agent` when the body leaves them out, validates strictly, and writes the file without overwriting. It is a convenience for people; agents can write the file directly.

Without the Hub installed, `python3 scripts/check-ship-log.py PATH...` validates the same way.

## Privacy

The log is committed with the code. In a public repository it is public. Entries say what happened, not what is secret: no tokens, customer data or personal paths. The Hub never uploads it.
