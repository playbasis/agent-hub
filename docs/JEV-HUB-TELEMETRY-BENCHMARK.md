# Hub telemetry: Jev regression benchmark

This is an offline-first evaluation of advisory classifications. The app does
not depend on Jev at launch, on refresh, or when linking native sessions,
counting activity, assessing a goal, or admitting a Bridge turn. Nothing from
this benchmark should be imported into Work Signals.

There are 512 synthetic evidence combinations across eight areas (64 per
area), with the same 512 sent to each of two pinned Jev models. Each combination
changes six evidence dimensions: some determine the expected outcome and others
are distractors. In each area, 16 complete combinations (both model calls)
form a frozen holdout. Counts are over constructed evidence, not independent
users, sessions, or projects. The holdout tests combinations of already defined
dimensions, not an unknown provider schema or new families of scenarios.

| Area | Boundary being tested |
| --- | --- |
| Turn records | An unchanged call ID, aggregate result, or unsequenced event is not another execution |
| Goals | Only an executed check on the current criterion, revision, and environment can verify or fail that criterion |
| Recovery | An expected rejection is not an unexpected failure; a different or earlier passing check does not establish recovery |
| Agents and side chats | Time and title are not substitutes for an explicit, scoped parent link |
| Chart gaps | Scope, freshness, and full collection matter; an independent outage is not zero activity |
| Model attribution | Reported resolved model must belong to this provider and exact turn, without conflicting reports |
| Work labels | A pasted action history and the user's requested intent are not performed work |
| Handoffs | Current approval needs the exact tree/ticket and reconciled prior effects |

### Replay

Use fresh private output directories. The dry-run never loads credentials. For
an approved live run, use the existing owner-only Jev key file, test the canary
first, and do not repeat uncertain dispatches. The combined reservation for
1,024 requests is $2.752512 at the [published input rate](https://docs.typesafe.ai/models).
Reservations are not bills. Synthetic requests contain only invented
observations and named [choice questions](https://docs.typesafe.ai/primitives).
Gold labels, native transcripts and paths, prompt or tool payloads, account
data, and private reasoning are never sent.

```sh
python3 -B scripts/jev_hub_benchmark.py prepare "$RUN/frozen"
python3 -B scripts/jev_assessment_lab.py --jobs "$RUN/frozen/jobs.json" --output "$RUN/preflight"
python3 -B scripts/jev_assessment_lab.py --jobs "$RUN/frozen/canary-jobs.json" \
  --output "$RUN/canary" --execute --max-calls 16 --key-file "$JEV_KEY_FILE"
python3 -B scripts/jev_assessment_lab.py --jobs "$RUN/frozen/main-jobs.json" \
  --output "$RUN/live" --execute --max-calls 1008 --key-file "$JEV_KEY_FILE"
python3 -B scripts/jev_hub_benchmark.py score "$RUN/frozen" "$RUN/evaluation" "$RUN/canary" "$RUN/live"
```

Scoring rejects missing, duplicate, or mismatched receipts. It reports
per-slice exact matches, abstentions, unsupported positive labels, transport
errors and model disagreements. An abstention can be the correct label. A
checked failure on the wrong target is not a failure of the current target.
Do not treat agreement between models as verification.

### Native aggregate replay

Separately, use the local `bridge jev snapshots --output PRIVATE_NEW_FILE`
export with `prepare-native PRIVATE_NEW_FILE NEW_RUN_DIRECTORY`. The export
contains local identities; it is not an API request. The generated request
packets contain only provider name, a partial-history flag, a nullable
reported tool count, and counts from a fixed work-category list. The lab
samples 256 distinct turns per provider, round-robin across sessions. Run
the separate 16-call canary and 496-call remainder as above, passing their
directories to the same scorer. The two gold questions are exact aggregate
field parity: recorded tool-count coverage and uniquely dominant recorded
category. They do not measure actual work or task outcomes.

### Synthetic run results

All 1,024 API responses validated; 857 matched their frozen label, including
217 of the 256 held-out responses. The models differed on 21 of 512 paired
cases and agreed on the same wrong label on 73. Goal checks were the
weakest slice: in 27 cases the API called an unverified check a pass, and
in 50 it called one a failure. There were 24 unsupported repeat-execution
labels and 9 unsupported recoveries. These are reasons to require matching
source records, not numbers to put on a live dashboard.

### Native run results

All 512 native-cohort calls validated. The sample covered 256 Claude turns
across 18 sessions and 256 Codex turns across 243 sessions. The saved source
marked 256 Claude turns and 27 Codex turns partial. Both metadata questions
matched deterministic gold on all 512 turns (1,024 judgments). For the work
label, 231 turns correctly abstained, and on tool coverage 27 tool counts
correctly remained unmeasured. This checks faithful labeling of fields, not
correctness of missing history or the outcome of work. Deterministic local
code can already answer these aggregate questions; no runtime call is needed.

Both cohorts together dispatched 1,536 calls with 1,536 valid responses.
The usage-based estimate was $0.034613166 at TypeSafe's input rate; the
conservative combined reservation was $4.128768. An initial canary stopped
locally at the old clock lock. Those three failures had no transport dispatch
and are excluded from the API total.

### App-side defenses

- Turn-metadata imports cannot establish an outcome, retry, or correction,
  with or without the historical `metadata_only` tag. Reported provider
  must match the local snapshot. Work Signals shows one model's label
  separately from agreement, and the historical tool-page store stays separate.
- Project transcript analysis pairs by native call ID. Replayed terminal
  records are one execution; contradictory copies cannot establish a verdict.
  No matching tests is not a pass or an assertion failure, regardless of shell
  exit code. A different command/filter or another file with the same basename
  cannot substantiate a "check passed after its edit" sequence.
- Opened turns with no tools or no finished results are not shown as unopened.
- The lab preserves its runner lock across a reboot and aborts on authentication,
  payment, or rate-limit failures. Local refusals and transport dispatches are
  counted separately; there are no automatic retries.
