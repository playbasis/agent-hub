# Outcomes, patterns and the resume brief

The Resume page answers four questions before you spend another turn on a long
goal: what changed, what was actually verified, which decisions still hold, and
what the cheapest useful check is. It judges work done in Claude Code and Codex;
it never starts or steers an agent.

Everything is read from this Mac's saved session files and your own entries.
Nothing is sent anywhere, and every figure says how much of the project it covers.

## Projects, not folders

Work reaches one project through many folders: the main checkout, Git worktrees
Codex and Claude Code create, clones. A folder is filed under a project only on
proof (the same Git common directory, read from Git's own files, or Claude
Code's `.claude/worktrees/` layout). A removed worktree or a nested non-Git
folder is only suggested; you confirm it, and you can combine related
repositories under one name (Projects page). Grouping changes the label a
session is filed under, never a count: each session keeps its own folder, a copied
receipt counts once, a genuine retry counts again, ambiguous work stays
unallocated.

## Claims and the evidence ladder

A claim is something you want to be able to say is true, with the standard that
would make it so. Evidence is recorded against one rung:

claimed, checked locally, checked independently, merged, deployed, confirmed by others.

Each rung needs its own evidence, so a check on one says nothing about the next.
The evidence stops where it stops: "Evidence stops before: confirmed by others".
Evidence is **observed** (from the agents' records), **declared** (you, or a
receipt you chose) or **assessed** (a model's reading). Only the first two can
raise a rung. Changing a claim's standard keeps earlier results and marks them
as measured against the previous standard. The ledger is append-only
(`outcome-ledger.jsonl` in the app's data folder, owner-only) and is not part of
`activity/1`.

## Patterns

Analyze sessions reads a project's recent transcripts once and reports, with the
events behind each:

- a check that passed after its own file was edited, with the numbers that
  changed (for example 8 to 16). A suite run as a command (`make check`,
  `npm test`) counts when one of its check files was edited. A pass in between
  ends the comparison, so an edit after the check already passed isn't a finding;
- the same check failing several times in a row, run the same way (the same
  filters and arguments), with no recorded edit between runs. Edits made outside
  the recorded tools (for example through git) can't be seen;
- files read again after a compaction. This is a re-read, not proof that a
  settled question was reopened; detecting that needs decisions tied to sessions
  and is not built yet.

These are observations, not verdicts. The requests, tokens and time shown are
what was recorded between the events, not the cost of the pattern, and ordinary
work produces many of them. Real sessions edit through shell commands and pipe a
check's output through `tail`, so shell edits and the output (not only the exit
status) are read. Only paths, times, counts and numeric before/after pairs are
kept; never code or output.

## Declaring a project's checks

Test runners, package scripts, make targets and scripts named like checks are
recognised on their own, and a `package.json` test script's file is picked up. A
project can declare more in `.agent-hub/verifiers.json`:

```json
{ "verifiers": [ { "name": "slalom", "match": "tools/slalom.mjs" } ] }
```

`match` is a fragment of a command (3 to 200 characters, case-insensitive).

## The brief

"Before you resume" is generated from the ledger, your decisions, the patterns
and the recorded activity, and copied as Markdown into either harness. It leads
with what is verified and how far (naming any lower step with no evidence of its
own), then evidence worth reusing (what was shown, where, when and where to find
it), commits since each claim's own last passing evidence, changes of criteria,
decisions not to reopen without new information, what is open, patterns observed
(not causes), and the cheapest useful check (a check whose last run failed, else
the fastest one that has passed).

The ledger is written to disk before anything is shown as saved. A ledger file
that can't be read is reported as such and nothing new is appended to it; entries
this version can't read are counted and left out. A forecast's range is fixed by
its first entry and it can be closed once.

## Context, helpers, forecasts and like-for-like

Four more cards on the Resume page, all from recorded events:

- **What each request read.** The context size of every request, as a line per
  session with compactions marked. It reports the share of tokens read by requests
  above a threshold and a labelled estimate of what a fresh thread carrying a
  short note would have read instead. The estimate states its assumptions and
  ignores the cost of re-establishing what a fresh thread would drop. Sessions
  with fewer than ten requests draw no curve.
- **What helpers left behind.** Each helper (sub-agent) is sorted by what its
  records show: changed files that a later commit touched at the same
  repository path, changed files with no such commit, changes whose files
  weren't recorded, only ran checks, only read, or nothing recorded. Tokens come
  from the same accounting as every other page. A
  read-only helper may still have informed its lead, so this shows where tokens
  went, not what was useful.
- **Goal forecasts.** You write down a range (days, tokens or cost). It is frozen
  when saved and never revised; closing it with the actual scores it. A sentence
  about your habit appears only after three forecasts have closed. The plan line
  shows how much of each limit remains and where an even pace leads; it does not
  convert a percentage into tokens, because the allowance's size isn't reported.
  Forecasts are ledger entries (append-only).
- **Like for like.** Only the same kind of work in the same project and the same
  role (lead sessions with lead sessions, helpers with helpers), with at least five
  sessions per side, by harness or by model: typical tokens, tokens per passing
  check run, the share of check runs that failed, the share of turns interrupted,
  and typical recorded agent time. Sessions with no dominant kind of work are left
  out. Passing check runs stand in for results because ledger outcomes aren't yet
  tied to sessions, so the outcome step isn't part of the match. Provider charges
  and waits aren't compared. It describes what was recorded and is not a ranking.

## How the command rules were calibrated

The classifier that decides whether a shell command is a check, a build, a
write or only reading is a set of fixed rules. To find where they were wrong,
about 1,800 distinct command *shapes* from real sessions were put to a second
opinion (the JEV model, two versions) as a classification question. Only shapes
were sent: paths, strings and numbers were replaced by placeholders, heredoc
bodies removed, and only well-known program and subcommand words kept. The
answers were never used as rules; they pointed to commands to look at.

The two model versions agreed on 94% of shapes. Weighted by how often each
command occurs, agreement between the rules and the second opinion rose from 77%
to 85% after the rules were revised, and commands recognised as check runs rose
from 255 to 1,033. The remaining disagreements were mostly cases the placeholder
form hides (for example `python -m <word>`), truncated commands, and genuinely
ambiguous programs. `scripts/jev_rule_calibration.py` repeats the method; it
needs your own key file and records nothing in the repository.

## Limits

- Not built yet: route changes and the golden path worked out afterwards (item 8
  of the plan), a stakeholder report from the ledger, importing receipts into
  it, and linking ledger outcomes to sessions.

- Codex sessions are analysed up to a read budget; the brief says how many.
- A token or time figure is an observation between two events, never a price or a cause.
- A prompt counts as human only when the transcript says so.
- A single turn longer than 24 hours is left out of time totals as suspect.
