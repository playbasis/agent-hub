# Reviewed decision changes

The Overview can explain changes from an explicitly approved decision
bundle. An open finding shows its related decision, exact input references,
effective and learned dates, and next check. Exact resolutions remain
available under **Resolved at this cutoff**, not in the open findings.
Each result shows when the saved inputs were evaluated, not live status.
Use **Recheck change evidence** for a new cutoff. An incomplete review
never means there is no problem. The section cannot release, publish, update
the register, or set a decision to Ready; the existing curated checks remain
separate.

## Saved promotion baseline

The Overview's production-promotion check can show the exact scoped
`production.schema.manifest` record from the existing register even when
no reviewed change bundle is configured. It uses only the unique typed
promotion decision, its approved scope, and an unchanged pinned
`maintenance-baseline` source within the project. The note shows the
recorded day and can reveal the source after rechecking it. The details
disclosure shows the learned time and the condition that calls for a new
check. Ambiguous records and changed or missing files cannot supply a
comparison.

This is the retained baseline, not a live comparison, a demo requirement,
or a release decision. A currently accepted promotion can omit the
baseline from the top rechecks; saved assumptions still retain the record.

## Review the input first

In the private project profile, `reviewedDecisionChanges` is an optional
array of references. Each reference must name the exact `projectID` matching
`memoryProjectID`, an existing unique `decisionKey`, an absolute bundle
`path`, its SHA-256 (`sha256`), and a `sources` array. One entry in `sources`
must approve each event ID:

```json
{"evidenceID":"example-owner-deferral","path":"/absolute/retained/deferral.json","sha256":"<64 lowercase hex characters>","role":"owner","label":"Approved deferral record"}
```

The private profile approval binds that role to the event inside the pinned
bundle and to the exact retained source bytes. Only put `owner` or `receipt`
in the approval after checking the actual source, scope, signer or authority,
and extraction. Neither a matching digest nor an asserted role in the input
authenticates the author. An advisory source may be approved as
`unverified`. A pasted conversation, model label, or historical GET is not
sufficient to approve an authority.

## Bundle format

`project-memory-reviewed-changes/1` is the encoded shape of the
`ProjectMemoryReviewedChanges.Bundle` type. Its header is `schema`,
`projectID` and `decisionKey`. Optional lists are `claims`, `supersessions`,
`comparisons`, `proofRequirements` and `resolutions`. The lists use the
matching `ProjectMemoryChangeEvaluator` record types. Every object uses exact
event IDs and a `sourceDigest` and `authority` that match its separate profile
approval. Dates use ISO 8601 instants for `learnedAt`, and Gregorian days for
`period.from` and optional exclusive `period.until`. A missing observation end
does not establish an ongoing condition.

Scopes include `project`, `decision`, `key`, `component` and `environment`,
and explicitly identify the target when known. An example target encoding is
`{"artifactSHA256":{"_0":"<exact artifact digest>"}}`. Revision bindings use
the complete lowercase native UUID, consumer and revision. A production
manifest comparison needs the two exact artifact bindings and two complete
canonical manifest digests, not only migration suffixes. Keep the local demo
and production promotion in different decision scopes.

Only inputs learned on or before the review cutoff are opened. Broken or
changed pins make the selected review unavailable; a broken input is not
silently discarded while other inputs are treated as conclusive. To inspect
a citation, the Hub checks the profile and rechecks the bundle and file pins
before revealing the file in Finder. This doesn't attest to any bytes opened
by another program later.

An owner resolution must identify the evaluator's exact issue fingerprint
and exact normalized target evidence IDs. The evaluator can retain a prior
resolution while a genuinely new conflict returns as open. Keep reviewed
bundles immutable and retain their earlier versions and supporting receipts.

If the profile points to a private v4 SQLite register, the app uses its saved
resolve and reopen events for this decision instead of the bundle's
`resolutions` list. To close a finding, the saved target IDs, normalized
content and source digests must match the current finding. Owner evidence
for both resolve and reopen is checked against its pinned bytes. A reopen
revokes only the named resolution from its effective day; both records stay
visible for that exact finding. A missing or unverifiable record does not
hide the finding. If a configured register can't be read, the app does not
fall back to an older bundle resolution. With no configured register, or
with a readable v3 register that has no ledger, bundle resolutions are
shown instead.

The overview does not append or migrate SQLite records, recreate indexes,
or open an interrupted register that would need recovery. The selected
decision’s [context preview](PROJECT-MEMORY-CONTEXT.md) can summarize open
reviewed findings, but not resolved history or owner records.
