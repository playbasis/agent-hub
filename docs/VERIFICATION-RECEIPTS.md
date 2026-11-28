# Verification targets and receipts (the local evidence gate)

A check result proves one thing: that a named check, on one build, in one
environment, against one version of the standard, reported a result. Nothing
else. The Hub never runs a check, never trusts a model's or a note's "it
passes", and never lets a pass for one build stand in for another.

Everything lives in the existing outcome ledger (`outcome-ledger.jsonl`). Two
new entry kinds, `verification_target` and `verification_receipt`, are
appended. A ledger without them reads exactly as before and no line is ever
rewritten.

## The two records

**Target** (what a claim is to be proven against, frozen when set):
the standard's version and the SHA-256 of its exact words, the build
(`kind:value`, such as `commit:a1b2c3d` or `tree:sha256:…`; words like
"latest" are refused), the environment, and the check's name plus its stable
test identity. Two checks with the same name but different identities are
different checks.

The target's ID (`vt-…`) is a durable scope ID: a hash of the claim and the
whole subject. Choosing the same subject again is the same scope, so earlier
results for it count again: returning to a build can't wash out a failure
recorded on it. A different subject is a different scope and inherits nothing.
Each selection is its own dated entry; the latest is in force. Re-selecting the
target already in force writes nothing.

**Receipt** (one imported result): what the producer says it ran against (the
same five fields), `passed` or `failed`, how many assertions executed, the
exit code (kept for reading, never used to decide), when the check finished
(`ranAt`, the producer's structured timestamp), when the ledger recorded it
(`recordedAt`), the importing action, the input file's name, SHA-256 and path.
Its ID (`vr-…`) is a hash of its contents, so importing the same file twice is
one receipt and a hand-edited line no longer matches its ID. It is a pointer
to a file you chose, not a signature.

## What counts

A receipt decides the local-check step only if all of these hold, in this
order of checking:

| Reason shown | Meaning |
| --- | --- |
| Binding incomplete | Missing or malformed build, environment, check, standard, or an ID that no longer matches its contents. |
| Older standard | Measured against another version or wording of the standard. |
| Other build | Ran on a different build than the target. |
| Other environment | Ran somewhere else. |
| Other check | Different name or different test identity. |
| Other target | The receipt names a different target than the one in force. |
| Ran before the target | Its finish time precedes the first selection of this scope. Evidence can't be retroactive. |
| No assertions ran | Absent or zero assertions, even with exit code 0. |
| Conflicting check results | Matching receipts disagree. Neither counts. |
| Duplicate result | Same outcome as a receipt that already counts. |
| Counts | Everything matches. |

Only counted receipts move the claim. A pass elsewhere is neither green nor a
failure for this target; an earlier failure on this target stays failed when a
later pass was on another build. Without any counted receipt the state is
"Needs a matching check", with a next-check hint naming the build,
environment and check to run.

Dates come from structured fields only, never import order. A finish time that
isn't finite or is outside 1970 to 2100 is refused before hashing. A finish time
more than five minutes after the ledger's own clock is refused.

## What stays separate

- **Manual declarations and human acceptance** are context. Once a target
  governs the claim, earlier unbound local-check entries and acceptances are
  shown, labelled "Set aside · …" in History and as old/unbound in the proof
  panel, never deleted and never counted as proof. A claim with no target
  behaves exactly as before.
- **Readiness, delivery and acceptance** remain their own steps: only the
  local-check step is affected. Merged, deployed and confirmed evidence is
  untouched.
- **As-of views** place targets by when they were selected and receipts by
  when they were recorded, never by `ranAt` or file order.

## The result file: `verification-result/1`

```json
{
  "schema": "verification-result/1",
  "target_id": "vt-…",
  "check": {"name": "Project A finishes after B opens", "identity": "ProjectOrderTests/testAFinishesAfterBOpens"},
  "artifact": "tree:sha256:…",
  "environment": "local",
  "criterion": {"version": 1, "digest": "sha256:…"},
  "result": "passed",
  "assertions_executed": 3,
  "exit_code": 0,
  "ran_at": "2027-01-15T08:02:00.000Z"
}
```

`target_id` is required and is written by whoever runs the check, copied from
the target the result is for. At import it must equal the ID of the target in
force for the claim you import into; the Hub compares it and never fills it in
or rewrites it. The ID includes the claim, so a result produced for one claim
can't be imported into another even when the standard, build, environment and
check are byte-identical. A result whose `target_id` is missing, malformed or
for another target is refused with the reason and nothing is recorded.

A result that names the right target but says it ran on another build,
environment or test is different: it is recorded as stated and shown as "Other
build", "Other environment" or "Other check", and it doesn't count.

Unknown fields, a wrong schema, a wrong type, a file over 64 KB or a
non-regular file are also refused with the reason, not repaired. Examples are
in `tests/fixtures/verification/v1/`; their `target_id` is a fixed example
value (`vt-0123456789abcdef01234567`), not a real hash, so use them to see the
shape rather than to import into a real ledger.

## Using it

**In the app:** Resume → open a claim → **Set target**. The proof panel then
shows the target ID and the start of the standard's digest; **Copy target
details** puts the target ID, standard version and digest, build, environment
and check, plus a JSON skeleton of the result file, on the clipboard for
whoever writes the check's runner. Run your check yourself so it writes that
file with `result`, `assertions_executed` and `ran_at` added, then choose
**Import result**. The import is in-process, so the app
is the only writer. The proof panel shows the target, each receipt with its
reason, the next check, and a receipt ID that leads to the ledger entry
(`verification:vr-…` is also the evidence reference in History and the brief).

**From the command line** (explicit, local, never run by the app; `--ledger`
is required so it can't touch your real ledger by accident):

```sh
bridge verify claim  --ledger L --project P --title T --criterion C
bridge verify target --ledger L --claim ID --artifact commit:a1b2c3d --environment local --check NAME --identity SUITE/test
bridge verify import --ledger L --claim ID --input result.json
bridge verify show   --ledger L --claim ID
```

Ledger writes take an exclusive file lock and read what other writers added
first; a running app calls `refreshFromDisk()` when it appears and when it
becomes active. The remaining risk is a writer from an older build that
doesn't lock.

## Runnable demo

`sh scripts/verification-demo.sh` builds `bridge`, makes a temporary ledger and
walks the synthetic "Project A finishes after B opens" case: a broken build
that fails; a result for the right target that ran on another build, kept as
"Other build" and not rescuing it; a result exported for a second, identical
claim, which is refused when imported into the wrong one (the script stops if it
is accepted); a fixed build that needs its own run; a pass for another
environment that doesn't count; and a return to the broken build whose failure
stands again. The check itself is `scripts/verification-demo-check.py`, which
takes the target ID the Hub printed (`--target-id`), runs three real assertions
and writes `verification-result/1`. Nothing touches your real ledger, the
network or any credential.
