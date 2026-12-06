# Outcomes, patterns and the project brief

The project brief (Projects → Brief; it was the Resume page) answers four
questions before you spend another turn on a long goal: what changed, what was
actually verified, which decisions still hold, and what the cheapest useful
check is. It judges work done in Claude Code and Codex;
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

A claim can also name a **verification target** (build, environment and named
check) and take imported results as receipts. Once it does, only a matching,
assertion-bearing result moves the local-check step; your earlier declarations
and acceptance stay visible as context. See `docs/VERIFICATION-RECEIPTS.md`.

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

## What became true

A proof diff: each claim now, set against the same claim at the start of a window
(24 hours, 3, 7 or 30 days). The earlier picture is rebuilt from the ledger's own
history (only the evidence and criterion changes dated by then), so nothing recorded
later leaks into it and an earlier call is never made to look obvious by what came
after. It lists what is newly verified, what is no longer verified (a later failure,
or a standard that moved so earlier results no longer cover it), standards that
changed, checks whose bar moved, new claims and decisions, and, apart, what is still
unknown. A pass after the standard changed is a pass of the new standard, never of
the old one. A model's opinion never counts as newly verified. A project whose
sessions haven't been analysed says so instead of reporting a quiet window.

## How we got here

The route, worked out afterwards from the evidence and always labelled as such; it
is not the plan that was followed.

- **Golden path.** Starting from a revision your passing evidence names (record the
  revision when adding evidence; only evidence that still stands counts, meaning
  against today's standard and not above a later failure), it keeps the turns that
  made the last change to each of that revision's files, working back from the
  latest. Earlier turns that touched the same files are treated as superseded by a
  later one and counted separately. This is not a proven minimum: an earlier turn
  may still have shaped a later one. Revisions named by different claims are traced
  together. It reports what
  share of the turns recorded before the verification are on the path, which
  locates effort; it doesn't say the rest was waste, because the rest may have read,
  checked or ruled out routes. File changes come from the analysed transcripts
  (editor tools, shell edits, patches), because the activity records name changed
  files for only a few tools; a path a shell edit records as `../x` can't be placed
  and is left out.
- **Where the route bent**, each a signal with the record behind it, never a cause:
  a standard that changed; a decision replaced by another; a check whose bar moved;
  the same file changed in many turns (a count, not a verdict on rework);
  a check that failed and later passed against the same standard; a revert commit;
  changes no later commit touched (uncommitted, discarded or kept elsewhere; it
  doesn't say which), judged only inside what the commit scan covers: from the start
  of its 30-day window until the time it was read; one thread carrying several kinds of work (shown as a mix, not
  a fault); long pauses with the cause not recorded; turns interrupted; the same
  failure repeated; files re-read after a compaction.
- **Still counts from before the route changed:** passing evidence dated before a
  decision was replaced that was measured against today's standard.

It can't tell abandoned branches from merged work (a commit's record doesn't say
which branch it reached), it doesn't know why work paused, and corrections appear
only as turns a person interrupted. With no commits read, no passing evidence naming
a revision, or a revision outside the commits read, it says so rather than drawing a
path, and it says how many of the project's sessions the file changes were read from
and when the commits were last read. The card has a **Read commits** button; the
read is an explicit local Git read, never run in the background.

### Reading commits

Commit history comes from an explicit scan of the project folders (the Projects
page's "Scan projects", or Read commits on Resume). It reads each project through
its own folder (the main checkout), projects with the most sessions first, so a
project that ran in many worktrees isn't crowded out by newer scratch folders. A
folder that isn't a Git repository is reported as "Not a Git repository", not as a
failure, and "retained evidence" is claimed only when an earlier read had commits
to retain.

## Context, helpers, forecasts and like-for-like

Four more cards on the project brief, all from recorded events:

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

- Not built yet: a stakeholder report from the ledger, importing receipts from
  other tools' formats (only `verification-result/1` is read), linking ledger outcomes to sessions, detecting a settled question reopened, and
  telling abandoned branches from merged work or naming the cause of a pause (the
  records don't carry either).
- The golden path needs a scanned commit history. On one Mac's saved snapshot the
  repository scan had failed for 8 of 14 repositories, so only the projects with
  commits could be traced.

- Codex sessions are analysed up to a read budget; the brief says how many.
- A token or time figure is an observation between two events, never a price or a cause.
- A prompt counts as human only when the transcript says so.
- A single turn longer than 24 hours is left out of time totals as suspect.

## One project, one explanation, one click to the evidence

- **One project selection.** The brief's project is the same filter Activity and
  Usage use, so choosing Acme in the brief and opening Sessions shows Acme's
  sessions. With no project chosen, the brief lists projects to pick from.
  Today stays account-wide.
- **Results kept per project.** An analysis is stored under the project, the
  project grouping, a fingerprint of that project's own session records and the
  analysis window (`ProjectBriefKey`). A slow run for one project can't land on
  another, an older run can't replace a newer one, and leaving the page or a
  refresh doesn't lose it. A result from earlier records is labelled as such
  until it is analysed again; one from another grouping or window isn't shown.
- **A starting state instead of empty cards.** Before anything is analysed or
  recorded, the brief shows one line (records, whether Git history is
  available, what hasn't been done) and the first actions: Analyze recent
  sessions, Review or Read commits, Add a claim. Once evidence exists the same
  space becomes the brief; parts with nothing in them are left out and what
  isn't recorded yet is one line.
- **Findings open to their evidence.** A change, bend or pattern that came from
  a finding opens to the numbers that moved and each event behind it (the edit,
  the rerun, the result); each opens the exact turn, scrolled to that tool
  call, with its measured usage (`FindingLocator`). Golden-path steps open
  their turns too. An event whose turn isn't in the records shown is listed but
  not linked.
- **Today** compares each project's claims now with the same claims at your
  last visit (the first visit compares with the last 24 hours), lists failed
  evidence, standards changed with nothing checked against them, and decisions
  with a reopen condition, and warns about plan capacity only when a limit is
  on pace to run out or under 15%. The menu bar's Activity tab previews it.
- **Saved briefs.** Save to journal keeps a dated copy of the brief exactly as
  it reads (`BriefJournal`, `brief-journal.jsonl` beside the ledger: append-only,
  owner-only, 64 KB a brief, 8 MB in all). Projects → Journal lists the chosen
  project's saved briefs above the daily summaries (the day-by-day records,
  formerly also called briefs), to read or copy again. Save and Copy wait until
  what changed has been worked out, so a saved copy is never missing it.
- **The copy matches the page.** Copy brief and Save to journal use the same
  order as the page (what changed, what still holds, the route, what's open,
  the next check), leave empty sections out, and put what isn't recorded in one
  line. They use the comparison and route only once those are rebuilt for the
  current project, analysis, window and ledger, so a copy made just after an
  analysis can't carry the earlier, unanalysed version.
- **Checking the journey without clicking.** In a preview build,
  `BRIDGE_RESUME_PROJECT=<path> BRIDGE_RESUME_JOURNEY=analyze,copy,open-finding`
  analyses that project's real records, presses Copy brief and opens the first
  finding's turn, so the snapshot and the pasteboard can be checked.
- **Scope is said, not assumed.** Tokens and Plans and limits are account-wide;
  with a project chosen they carry a line saying so. Credits' local estimate
  names the project, period and that it is estimated.
- **Today.** "Needs a decision" lists failed evidence and standards changed with
  nothing checked against them; decisions with a reopen condition are listed
  apart as conditions to watch. Opening one project from Today doesn't mark the
  others as seen.

## Project overview

The optional `sourceObservers` profile field names operator-selected local
JSON receipts, each receipt's date field, and explicit top-level scalar fields
with curated reference values. On refresh, the Hub compares each source with
the reference and offers changed or unavailable sources for review. It never
updates a profile, infers deployment or acknowledgement, or sends source
content to a provider. Observation timestamps come from the receipt; a match is
not a fresh live health check. See the synthetic example profile.

[Recovery rehearsal evidence](PROJECT-MEMORY-RECOVERY-EVIDENCE.md) shows what
the retained synthetic restore tested without inferring production recovery.
[Editorial readback](PROJECT-MEMORY-EDITORIAL-EVIDENCE.md) checks retained cohort counts without combining them or inferring approvals.

The **Project overview** page (Projects, first tab) answers three questions: what
can people use today, what moved or is in development, and what needs attention
before the next milestone. It is read-only and reads a private profile file that
you write; nothing is inferred from activity.

- **Where profiles live.** One `*.json` file per project in
  `~/Library/Application Support/ClaudeCodexBridge/project-profiles/` (the empty
  state shows the exact path; its "Reveal folder" button creates the folder
  owner-only, mode 0700, if it is missing). Files that don't validate are listed with the reason,
  never silently skipped. Profiles are read on this Mac and never sent anywhere.
- **Format** (`schema: "project-profile/1"`): `project` (absolute path),
  `name`, optional `timeZone` and `migrations` (a folder, relative to each
  worktree, whose files start with a migration number), then `production`,
  `facts`, `worktrees`, `milestones` and `risks`. Every statement carries a
  `source` (`path` absolute, optional `line`) and a date: `observedAt` for
  releases, facts and risks, `due` for milestones. Dates are `2026-11-24` (that
  day in the profile's time zone) or ISO 8601. See
  `docs/examples/project-profile.example.json`.
- **Optional operating handover.** A `handover` has a recorded date, conditional
  target date, summary, a project-local text document and its SHA-256. Evidence
  references select existing facts by exact title and path and identify hosted
  or local scope. Missing, changed or ambiguous evidence is not confirmed.
  Open gates name an owner and the next proof. Milestones citing the document
  are planning targets, not approvals or scheduled releases. The native reader
  checks pinned bytes on every open, displays selectable plain text without
  executing links, and closes with Escape or Done. The sign-off switcher
  shows outstanding checks without approving them. Generate a fictional,
  runnable example with `scripts/prepare-project-memory-example.py`.
- **Optional resumption record.** A handover may include `resumption` with
  short non-sensitive `issuer` and `scope` labels, full ISO-8601 `effectiveAt`
  and `expiresAt` timestamps, and `disposition` (`recorded`, `revoked`, or
  `superseded`). `authoritySource` and `runbook` each contain `path`, `sha256`,
  and a non-sensitive `section` label. Both must be pinned local UTF-8 files
  beneath the exact project, without symlink traversal. The authority source
  may also be valid JSON; a runbook must be plain text or Markdown. The card reports
  each source check independently and describes the recorded time window; it
  never establishes present permission, current access, or authorizes action.
  The person resuming must consult the pinned sources manually and
  independently verify authority and access. Source contents and absolute paths are
  not displayed by this aid. Do not put commands, addresses, keys, passwords,
  tokens, or other sensitive details in the labels. Source checks can be
  refreshed; a prior check is not a guarantee of present file state. The user
  may copy a sanitized continuity summary with vetted project-relative source
  references and paste it into another session; no harness receives it
  automatically. A matching digest does not establish that a named section
  exists or that the document establishes authority.
- **Production only comes from `production` releases.** A newer worktree, a
  passing local check or a refresh never changes it. Worktrees are compared
  against the recorded revisions with read-only Git (`merge-base --is-ancestor`)
  and are labelled "Built on the production commit", "Not built on the production
  commit (<services>)" or "Can't compare with production yet". These are Git
  ancestry statements: a branch may carry the same changes without descending
  from the release. A worktree whose newest migration is behind production's
  is flagged.
- **What each `basis` proves.** `deploy-receipt`: what was deployed, from the
  deploy record. `feed-readback`: that a published feed returned the expected
  content. `partner-ack`: that the partner confirmed receipt or import.
  `practice-run`: that a procedure worked on a copy, not in production.
  `local-check`: that a check passed on a developer machine. `git`: ancestry
  only. `report` and `plan`: someone's statement, not an observation.
  A fact's `status` is `verified`, `unconfirmed`, `contradicted` or `held`; the
  page always shows the word, not only a colour.
- **Dates are when each statement was observed**, not when the page refreshed.
  A source file that has been edited after its observed date shows "Source edited
  since"; a missing one shows "Source file missing" and can't be opened.
  Evidence lines reveal the source in Finder. Dated replay opens the
  admitted bytes in a read-only viewer in the Hub.
- **Refresh worktrees** re-reads the profile file and runs read-only Git
  (refs and ancestry only; no worktree filters or dirty count). Results are kept per project, so switching projects
  during a read never shows another project's rows.
- **Historical workstream folders:** optional `historyAliases` map an
  explicitly confirmed absolute folder path to a workstream and may include a
  short evidence `note`. They match saved session folder paths (including
  descendants) even after a checkout is removed, but do not create current
  worktree cards, establish Git ancestry or prove that every task in the
  folder contributed to a particular outcome. Conflicting mappings or
  contradictory session-folder observations stay ambiguous and excluded.
- **Related sessions:** optional `sessionAliases` name an exact
  provider-prefixed session ID and a locally reviewed source file plus its
  SHA-256 digest. The Hub checks those bytes and the ID when refreshing and
  again before opening. This checks neither the source's interpretation nor
  the scope of individual turns: related links **do not allocate usage** and
  are not frozen into workstream-accounting snapshots. Changed or missing
  sources and unavailable sessions remain visible but cannot be opened.
- **Approved transcript inspection** is an explicit action under **Workstreams
  → Transcript notes**, or in the CLI, on a separate profile opt-in. It shows
  local message locations and advisory labels only; it cannot change what the
  overview says was deployed, accepted, or imported. See
  [the inspection guide](PROJECT-MEMORY-TRANSCRIPT-INSPECTION.md).
- **Recurring runs** can be observed under **Workstreams** using opt-in local,
  reviewed receipts. Genuine zero, silence, changed bytes and unreadable files
  are different readings. See [the receipt guide](PROJECT-MEMORY-RECURRING-RUNS.md).

For dated pilot comparisons and the uncoached first-visit test, see the
[Project Memory acceptance replay protocol](PROJECT-MEMORY-ACCEPTANCE.md).
See [exact decision acceptance receipts](PROJECT-MEMORY-ACCEPTANCE-RECEIPTS.md) for optional local proof of one scoped decision.
An opted-in project can also show
[reviewed decision changes and exact-resolution evidence](PROJECT-MEMORY-REVIEWED-CHANGES.md).
Milestone rows can [open exact or explicitly related saved work](PROJECT-MEMORY-MILESTONE-EVIDENCE.md).
The decision preview can [copy scoped context and project-relative evidence links](PROJECT-MEMORY-CONTEXT.md).
[Document wording](PROJECT-MEMORY-DOCUMENT-WORDING.md) inspects exact approved decision references without treating them as proof.

### Autonomy by stage and how we got here

`stages` lists the work pipeline in order (for example discovery, ranking,
verification, editorial decision, publication, partner acknowledgement). Each
has a `state` — `demonstrated`, `partial`, `human-owned` or
`not-demonstrated` — with what was shown, the person's boundary and the next
missing proof. There is no overall "percent autonomous": a stage a person owns
by design is a decision, not unfinished automation.

`events` (release, backout, decision, verification, incident, milestone) form
"How we got here": one time axis with the Hub's own agent sessions per day
underneath. Sessions near an event are labelled *nearby work*; being close in
time doesn't mean they caused it.

"What changed" filters releases, facts, events and risks by their own observed
dates: since the last saved brief, today, or this week (Monday start) in the
profile's time zone. Later evidence appears as a change; nothing earlier is
rewritten.
