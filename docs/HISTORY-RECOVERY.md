# Antigravity history recovery

**Activity → Agents → Google Antigravity → Review recovery** opens the same review as
**Diagnostics → Review recovery**. Use **Scan history** to inspect your saved
conversations across all dates. No account, network or model is required.
A scan writes a private plan, not new activity. It can be cancelled.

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
bridge history coverage --provider antigravity
bridge history scan --provider antigravity
bridge history preview --plan PLAN_ID
bridge history apply --plan PLAN_ID --confirm
bridge history receipts
bridge history undo --receipt RECEIPT_ID --confirm
```

Substitute the ID printed by the previous step. Append `--json` for local automation.
The internal records are versioned as `history-coverage/1`, `history-recovery-plan/1`
and `history-recovery-receipt/1`. They include conversation titles or identifiers,
dates and source digests. Do not post them or your activity database in issues.
The scanner never launches an agent, reads a provider credential or rewrites
provider files. This workflow does not grant permission to publish work.
