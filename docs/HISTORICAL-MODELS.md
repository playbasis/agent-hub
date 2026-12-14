# Saved model history

Usage → Models → **All**, with no project or text filter, reads the saved
archive. The provider filter applies to that result. Date, project and search
filters still use the bounded activity snapshot. Agents keeps its existing
fast roster: **Sessions shown** counts the view; **Saved on this Mac**
counts the archive across all projects, filters and dates.

A saved model report uses a single read snapshot and the existing canonical
model reducer. Copied model steps are resolved before they are counted;
unrecorded models and unavailable tokens stay distinguishable from measured
zero. Provider-specific receipt identities do not merge across harnesses.
Imported daily token totals do not supply model evidence to this report.

## Incremental cache

The database records a random revision per harness on session or turn
insert, update or deletion in the same SQLite transaction as the evidence.
On a request, the reporting index recomputes only invalidated harness
partitions. A cutoff that can admit a new timestamp also invalidates a
partition. A source-health poll alone need not recalculate old evidence.
A cross-harness parent conflict falls back to the labeled recent snapshot
instead of changing ownership. The full canonical metrics path remains
available for diagnosis.

The compact sidecar `historical-models.json` in private Application Support
contains model row aggregates and revision stamps, not transcript or session
IDs. It is owner-only, atomically replaced, versioned and rebuildable from
the original ledger. A new or restored database cannot accidentally reuse
summaries of different evidence. The app keeps a dated previous report
while loading and discloses failed refreshes. A cold build for a changed
provider still has to replay that provider's saved history; this is not
yet a per-day materialized accounting index for every screen.

Read the same projection locally with
`bridge metrics models [--provider codex|claude|grok|antigravity] [--rebuild]`.
This doesn't start an agent or contact a provider.
The authenticated local GET is `/activity/models?provider=codex`. Its
`historical-models/1` response is a compact projection, not the full
`accounting/1` receipt payload.

## Tool categories

A historically generic Codex shell call is shown as **Shell commands**, not
treated as evidence of a specific type of work. Newly collected Codex commands
can be recognized inside a bounded, known shell wrapper; a Git working-folder
option does not obscure a diff or status check. Shell content is examined
during collection and not retained by the Hub. There is no retroactive guess
of a command's purpose from older generic counts. Truly unidentified tools
can still appear as **Other**.
