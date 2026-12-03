# Recurring run receipts

**Projects → Workstreams → Recurring runs** reads only the local JSON files
named in a private, opt-in project profile. It cannot schedule or rerun a job,
accept candidates, change the decision register, or verify publication or
partner import. If no runs are configured, the section stays hidden.

A receipt uses the scoped [`recurring-run/2` format](../schemas/project-memory-recurring-run-v2.schema.json).
The local reader also applies file size, UTF-8 byte and approved-scope checks.
For example:

```json
{
  "schema": "recurring-run/2",
  "projectID": "example",
  "workstream": "discovery",
  "environment": "practice",
  "runID": "sweep-02",
  "observedAt": "2026-11-28T01:40:00Z",
  "succeeded": true,
  "coverage": "complete",
  "listingIDs": ["stable-listing-001", "stable-listing-002"],
  "newCandidateIDs": [],
  "holds": 1
}
```

Use stable identifiers across runs. Coverage is `complete`, `partial` or
`unknown`. A complete receipt needs `listingIDs`. Omitted additions or holds
are not zero. The timestamp is the time reported by the receipt, not when the
file was opened or modified. Unscoped `recurring-run/1` test receipts and the
separate Practice sweep readback aren’t interchangeable with this format.

Add a `recurringRuns` array to the private project profile. Each item binds to
that profile’s `memoryProjectID`, a workstream, and one environment
(`practice`, `production`, `branch` or `historical`). A run expectation names
the exact run ID, an absolute JSON path with no symlink components, and a due
time. For example, this expected receipt is configured but not yet reviewed:

```json
{
  "projectID": "example",
  "workstream": "discovery",
  "environment": "practice",
  "title": "Practice discovery",
  "expected": {
    "runID": "sweep-02",
    "path": "/absolute/local/receipts/sweep-02.json",
    "dueAt": "2026-11-28T02:00:00Z"
  },
  "nextExpectedAt": "2026-11-29T02:00:00Z"
}
```

After reviewing exact scope and contents, record the SHA-256 hex digest of
the whole file as `approvedSHA256` in that binding. The checksum pins what was
reviewed; it is not a provider signature. Optional `history` bindings use the
same properties but require a reviewed digest and a due time earlier than the
expected run. Do not reuse a file path for two bindings, or a run ID within a
track. The Hub does not follow folders, accept the newest file automatically,
or infer a future schedule from the last run. Profiles allow up to 32 receipt
bindings total; single files are limited to 1 MiB.

Missing before the deadline, missing after the deadline, malformed/unreadable,
mismatched, changed, awaiting review, recorded unsuccessful, incomplete, and
successful are different readings. Zero is reported only for a successful
matching receipt with complete coverage and an explicitly empty additions
list. Changed and unreviewed receipts cannot contribute metrics or replace
the last matching reviewed receipt.

Listing counts are distinct IDs across matching reviewed successful receipts
for this track, not a sum of per-run listing counts. For example, two sweeps
that list the same 93 items yield 93 distinct listings. Partial listing
coverage is shown as a lower bound. The total is not an estimate of every
listing in the underlying market or of the count of approved candidates.
