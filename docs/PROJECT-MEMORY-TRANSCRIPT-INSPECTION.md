# Inspecting an approved transcript locally

Project Memory can inspect one exact Codex or Claude JSONL source selected in
a private project profile. Inspection does not update the assumption register,
allocate usage, verify a decision, or contact a model. The Hub does not scan
related sessions automatically.

An optional `transcriptApprovals` entry in the profile specifies:

- `id`: a unique local label such as `search-demo-replay`.
- `provider`: `codex` or `claude`.
- `sessionID`: the complete native session UUID, not a title or partial ID.
- `path`: the absolute local JSONL path, without symlink components.
- `firstRecordDigest`: SHA-256 of the reviewed first complete JSON record,
  excluding its terminating LF. The Codex first record must be `session_meta`
  with the exact native ID. A Claude first record must carry the exact session ID.

The project profile must have a `memoryProjectID`. Prefer an approved retained
source that begins with the native header and includes only the relevant
history. Do not add transcript paths or private profiles to Git.

In the Hub, open **Projects → your project → Workstreams → Transcript notes**.
Choose an approved source and select **Inspect transcript**. The section
displays message locations, wording labels, and original timestamps when
recorded. It reads nothing merely because the project is opened or refreshed.
Only the most recent nonempty batch is kept in view; collapsing the section or
leaving the project clears the local inspection state. The Hub rechecks the
approval before and after each action. For a resumable local cursor across
launches use the CLI.

```sh
bridge project-memory inspect-transcript --project /absolute/project --approval search-demo-replay
```

A reading contains source line and byte offsets, the provider timestamp when
present, the recorded user/assistant role, and an advisory hint. A transcript
role does not identify or authenticate a decision owner. The reading excludes
conversation text, tool payloads, internal reasoning, and receipt identity. Credential-like
text is skipped before classification, and no free-text content is returned
even when a credential shape is unfamiliar. Neither a decision-shaped
sentence nor ten quotations of the same receipt can establish an accepted fact.

Each read processes at most 128 new records in a source bounded to 8 MiB.
`moreToRead` is a page boundary, `awaitingLine` leaves the unfinished line
unconsumed, and `caughtUp` only means the reader reached the current end.
Malformed or oversized complete lines are counted, not treated as proof.
Large sources return `sourceTooLarge`; native transcript sizes are not assumed
to fit. The digest of the previously processed prefix and the file identity
are checked on resume. A replaced, truncated, or edited processed prefix
must be reviewed; do not work around it by silently dropping the cursor.
Missing, unreadable, wrong-session, and changed sources are distinct.

You can resume using a previously saved reading. Keep it owner-only: the
cursor contains a native ID, path, and local fingerprints. It is not an
export for Claude, Codex, or a shared report.

```sh
(umask 077; bridge project-memory inspect-transcript --project /absolute/project \
  --approval search-demo-replay > first-reading.json)
(umask 077; bridge project-memory inspect-transcript --project /absolute/project \
  --approval search-demo-replay --resume < first-reading.json > next-reading.json)
```

This is an inspection interface, not a background index or approval UI. The
bridge never updates the source. A source edited while being read can be
temporarily unreadable; recheck rather than inferring what happened.
