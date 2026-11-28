# Native Codex / Claude Code build-review pilot

Status: contract, local driver, CLI adapter and linked-worktree lease. The
driver isn't wired to a product command or menu. Fixture tests inject the
process runner; no live provider calls or Gemini are required.

## What the first chunk proves

The Foundation-only `NativeReviewLoop` admits exactly one ticket at a time:
Codex build, Claude review, the same Codex thread revises, and the same Claude
session rechecks. A ticket names the worktree and exact input snapshot; each
receipt points to its predecessor. Unknown subscription mode, changed
workspace, expired deadline, wrong returned session, and interrupted work
stop progress. Rejecting a stale check leaves the admitted ticket outstanding,
so a second launch cannot overtake it. Completing the exchange does not
accept the patch, write a commit, push, or merge.

The tests use invented thread/session IDs, synthetic change digests, and
fixture checks. A fixture "pass" checks the contract, not the product.
The encoded prototype is not an import format. The driver persists a private
run directory with `run.json`, numbered admissions and numbered receipts;
it flushes each file and directory before proceeding. An admission without
a receipt means **possibly executed, outcome unknown**. Do not re-execute it.
The driver does not restore a completed or interrupted run. It does not
persist raw model output, command output, credentials, or peer prompt text.

## What the driver tests establish

- In a four-turn fixture exchange, each real CLI argument list goes through
  a fake executor that checks the admission already exists and that the
  previous receipt was written. Both providers resume by their own IDs.
- Subscription status must be explicit (and is a preflight observation,
  not an invoice). The adapter refuses recognized API-key/gateway overrides
  rather than injecting or falling back to credentials. The caller still
  must check the effective native configuration in the actual worktree.
- Claude reviews with a read-only tool list and plan mode. A separate host
  check can run tests; neither a zero exit code nor a text claim invents one.
- Losing the post-execution snapshot leaves the admission unmatched. The
  driver never launches another turn after that failure.

## Isolation and fingerprint scope

- Acquire the nonblocking lease in the linked worktree's own Git metadata
  directory. The primary checkout is refused, and sibling worktrees have
  independent locks. Closing the lease releases it without unlinking its
  inode. The leased driver retains it through the last journal write.
- The versioned SHA-256 digest includes HEAD, index entries, and sorted
  Git-visible paths with current bytes and modes. It includes unstaged
  changes, staged state, tracked deletions, and nonignored untracked files.
  It does not cover ignored artifacts, external dependencies, Git metadata
  other than HEAD/index entries, or deployment state.
- Snapshots fail closed on unsupported paths, submodules, links, special
  files, truncation, size limits, or inconsistent repeated reads. The lease
  coordinates Hub runs. It isn't a promise that other editors are locked out,
  that changes reversed between snapshots can be detected, or that any
  subprocess is sandboxed by Git.

## First live pilot: the Resume project-switch race

The local pilot ran on Resume fix commit `a1b2c3d` plus the pilot support
files. An independent XCTest reproduced the relevant ordering at the state
layer: start analysis for A, select B, then complete A. B's state remained
unaffected. Codex and Claude reviewed that result and the Copy Brief source
over four native turns; each resumed its original provider session, and the
recorded worktree fingerprint did not change. Actual clipboard behavior in
the app was not exercised.

The first run stopped before admitting Claude because the clean process
environment lacked the non-secret `USER` and `LOGNAME` fields needed for
local sign-in. An explicit continuation reused the already-completed Codex
turn, not a fresh first turn. This verified session continuity, not automatic
restart recovery. The live records stay outside Git. The opt-in test is
pinned to the original fix commit; later branch tips should not be represented
as that live-tested revision.

## Acceptance criteria for another run

- Freeze the latest committed baseline before the live pilot; record the
  chosen revision and, if newer concurrent work fixed it, prove that rather
  than reintroducing the bug. Keep the active development checkout untouched.
- In Resume, start analysis for project A, switch to project B, then finish A's
  analysis. A's findings must not appear on B or in B's copied brief. Use
  synthetic project IDs; no private projects need to be shared between providers.
- Prefer an injected, manually completable analyzer to a timing-dependent sleep.
  Cover stale completion, switching away and back, and a current analysis that
  does publish. Check that the regression fails before the fix and passes after
  it. Separately verify the actual Resume view and copy-brief path in a preview.
- On each review, bind the test result to the tree the reviewer actually saw.
  If a check was not run or is from a different tree, retain it as unknown
  rather than accepting the most recent green test. End with a user handoff.
  `docs/VERIFICATION-RECEIPTS.md` defines that binding: a target names the
  build (`VerificationFormat.artifact(nativeReviewHead:contentDigest:)` builds
  the driver's tree identity), environment and named check, and only an
  imported structured result for exactly that target counts.

## Before another live pilot

1. Reuse the existing native CLI adapters and the operator's own sign-ins.
   Establish each executable and effective billing mode before launching.
   No credential export, no provider-key fallback, and no Gemini dependency.
   Ship no public automatic consumer-subscription relay without confirming
   that provider terms allow that integration. User-directed native handoffs
   remain a fallback.
2. Use the leased driver against the exact committed Resume revision in a
   dedicated linked worktree. Keep independent check outputs outside that
   checkout, and bind them to the fingerprints they actually exercised.
3. Supply an operator-controlled handoff approval callback for the driver.
   Limit payloads to the criterion,
   changed files, check results and evidence pointers. Do not treat another
   agent's output as permission to expand scope or select commands.
4. Run the four-turn pilot after mocked launch and recovery tests pass. Record
   each actual provider, native session/turn, time, requested and reported
   settings when available, observed usage, input/output snapshots, and
   check receipt IDs. Preserve unknowns. In the handoff, explicitly name the
   Claude finding that Codex acted on, or say if none was necessary.

## Offline hardening with the Jev checkpoint benchmark

`scripts/jev_checkpoint_benchmark.py` freezes 1,024 requests: 32 synthetic
scenario shapes, 16 task variants, and two pinned Jev models. The final eight
scenario shapes are held out. The two questions separate admission from
verification; expected labels are not sent. This is a synthetic stress test,
not a model accuracy claim for real operator data.

Prepare with `python3 -B scripts/jev_checkpoint_benchmark.py prepare NEW_DIR`.
Use the existing `jev_assessment_lab.py` dry-run on `NEW_DIR/jobs.json` before
any operator-approved live call. Use a separate nonexistent `NEW_DIR/live`
output for the live pass, with at most 1,024 calls and no retries. Score with
`python3 -B scripts/jev_checkpoint_benchmark.py score NEW_DIR`. The scorer checks
the frozen manifest and each receipt's request digest; the raw responses
and private audit artifacts don't belong in Git.

The Hub never uses a model verdict to admit a turn or confer acceptance.
Model disagreements are useful regression inputs. In particular, handoff
approval cannot authorize a changed tree, a duplicate native turn cannot
advance the loop or add usage again, and a Project Brief completion must
consume the outstanding ticket for its exact snapshot once.

### Checkpoint run

All 1,024 calls returned valid responses. Across the 256 held-out calls,
217 matched the admission label and 229 matched the verification label.
The two models differed on 91 of 1,024 paired question answers across the
whole set. The only unsupported positive admissions (three) came from
the same scenario shape: an approved handoff whose tree had changed.
That scenario now has a driver-level regression: the second provider is
not admitted or launched after a change during handoff approval.

Known estimated input cost was USD 0.026451264, versus an intentionally
conservative USD 2.752512 reservation. Neither is an invoice. Repeated
task variants share scenario facts and must not be counted as independent
operator outcomes.

Claude Sonnet 5.5 independently reviewed the staged hardening diff through
its native CLI. It found that a partial receipt directory could generate a
score without an explicit completeness failure. Scoring now requires every
frozen receipt, reports known failures, and pairs answers by matching
evidence and questions rather than by job-name spelling. The full batch
was rescored without making another API request. The review was source-only.
