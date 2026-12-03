# Recovery rehearsal evidence

The Overview’s **Source review** can show a retained local synthetic
PostgreSQL restore rehearsal. This is not a production restore, current
health check, estimate of recovery time, or evidence that later production
arrivals were recovered.

The adapter is selected only by an existing approved observer with
`finishedAt` and exactly these configured fields:

| Field | Saved comparison |
|---|---|
| `scope` | `local synthetic backup restore; no live access` |
| `status` | `passed` |
| `cleanupVerified` | `true` |

A matching title or filename is insufficient. The typed readback uses the
same stable bytes as the comparison and requires the known rehearsal steps,
synthetic backup metadata, protected-witness set, Practice-scoped read and
write probes, the same schema contract, and a valid prior receipt timestamp.
It rejects duplicate JSON keys and requires actual JSON booleans for the
scope-sensitive flags. If those details are missing or incompatible, it
does not show a typed passing result even when the three configured fields
still match. It does not export protected witness data or infer later-write
recovery from a local probe.

An observer may also specify `sourceDigest`, the reviewed whole-file
SHA-256. A mismatch marks the source changed and withholds the typed
readback. Without it, the UI labels a match as selected fields only, not
file authenticity. **Reveal source** rechecks the observed file digest and
current observer configuration before revealing the file in Finder.

A production recovery claim needs approved evidence for the relevant
production window and data set. Neither the local checks nor an importer's
feed GET can settle it.
