# History recovery

Open **Diagnostics → Review recovery**, select **Codex**, **Claude Code** or
**Antigravity**, then choose **Scan history**. A scan reads local evidence
and saves a private preview, not new activity. It never launches a provider
or requires an account, API key or network connection.

## Codex and Claude Code

The preview separates saved gaps, proposed changes and records held for
review. Review the provider and counts before confirming **Apply verified
changes**. The Hub checks the evidence again. If the proposal changed, scan
again. Large archives can take several minutes per pass.

- **Codex** compares plain and compressed rollouts, including archives,
  against the local turn and item index. Only completed, uniquely owned
  turns with matching times qualify. The ID and type of every completed
  tool must agree before an empty count can be filled. A missing model
  and usage record needs a complete dated checkpoint chain. Turn-context
  labels stay distinct from event labels. The Hub never replaces known
  zeroes, partial totals or existing model labels.
- **Claude Code** joins response fragments by request ID across local
  conversations, subagents and workflows. Repeated usage snapshots are
  not additional consumption. New rows require unique dated requests,
  model evidence and measured usage. A child needs a saved or eligible
  parent. A prompt awaiting a response is not a missing model request.
- Shared identities, conflicting records and recently modified files are
  held. The cutoff is 15 minutes before the saved ledger timestamp. An
  incomplete inventory blocks the batch. Refresh Activity and rescan when
  files have settled. The on-demand pass is bounded to 64 GiB decoded,
  1 GiB per file, 64 MiB per line, 500,000 observations and 20 minutes
  of file reading. Routine refresh remains separate.
- **Receipts → Undo** reverses just that batch. The local SQLite transaction
  stores original row bytes for repairs and fingerprints for additions.
  If affected records changed or a new session has acquired other work,
  undo stops instead of erasing it. A repeat apply or undo returns the
  original receipt. An undone plan cannot be applied again.
- Candidate counters are not a promise of complete lifetime accounting.
  Use **Usage → Tokens → Recount** after recovery. Antigravity model
  responses, including Gemini, show input, cache reads and output separately.
  Overlapping or unknown counters are never added to the combined chart.

## Antigravity

**Activity → Agents → Google Antigravity → Review recovery** also opens
the recovery sheet. Select Antigravity for export comparison.

## Read the preview

- **Index only** means a conversation is known, but no usable responses are saved.
- **Archive only** means a local binary archive exists. The Hub checks its presence,
  not its contents. Opening a chat is not proof that structured events are available.
- **Errors only** records failures, not completed work or billable model calls.
- **Partial transcript** has limited events without response or error evidence.
- **Response records** identifies dated model steps without measured output.
- **Measured output** means at least one response has an output counter. Inspect
  the measured count against the response count. It is not a combined token total.

The review compares the saved ledger with the provider index and bounded local
`transcript.jsonl` and structured `overview.txt` files. It examines up to 512 saved
conversations per scan, with a 32 MiB limit per file and 256 MiB per scan. A later
scan can be useful after a file has finished writing. Unsupported archives, copied
child histories, conflicting IDs, unsafe paths and ambiguous resets are never
automatically converted. Only strictly separated error-only attempts can restart
their numbering. A gap between exports stays a gap.

## Apply and reverse

Review each proposed change. Filters narrow the list for inspection; **Apply all
verified** covers every eligible item, not just the visible rows. Confirm only
after reviewing the scope. A changed source or affected saved record requires
a new scan. Existing turns are not replaced by the recovery operation.

Before adding records, the Hub stores the affected metadata and added identities
in a private transactional rollback snapshot in its activity database. A failed
write rolls back the whole operation. Repeating a successful apply returns the
existing receipt. **Receipts → Undo** reverses only that batch. If the recovered
history has changed, undo refuses rather than discarding newer work. A reversal
adds its own receipt and does not remove the audit trail. Keep your own backups
for upgrades; never replace a newer working ledger just to reverse a batch.

## Terminal

Use the installed `bridge` helper or the one from `make build`.

```sh
bridge history coverage --provider codex
bridge history scan --provider codex
bridge history scan --provider claude
bridge history scan --provider antigravity
bridge history preview --plan PLAN_ID
bridge history apply --plan PLAN_ID --confirm
bridge history receipts
bridge history undo --receipt RECEIPT_ID --confirm
```

Substitute the ID printed by the previous step. Append `--json` for local automation.
For Codex and Claude Code the records are `native-history-audit/1`,
`native-recovery-plan/1` and `native-recovery-receipt/1`.
The Antigravity records are versioned as `history-coverage/1`, `history-recovery-plan/1`
and `history-recovery-receipt/1`. They include conversation titles or identifiers,
dates and source digests. Do not post them or your activity database in issues.
The scanner never launches an agent, reads a provider credential or rewrites
provider files. This workflow does not grant permission to publish work.
