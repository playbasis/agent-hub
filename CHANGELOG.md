# Changelog

## Unreleased

### Added

- Optional operating handovers in Projects → Overview. Inspect a pinned
  local text document and switch between dated evidence and open sign-off
  checks. A target date is a plan, not a completed release. A local resumption
  record can preserve a dated decision and a separate runbook reference
  across chats without treating either as a live permission check.

- **Project Memory** in Projects → Overview: see the last recorded
  deployment, outstanding decisions, and the evidence behind them. Open
  verified historical sources in a read-only viewer. Use dated replays
  and the offline comparison tools to compare the Overview with original
  documents without counting rehearsals as human results.
- **Google Antigravity reporting** alongside Claude Code and Codex.
  Inspect saved sessions, recorded workspaces, observed model responses
  and requested tools. Plans & limits can display a manually recorded,
  dated quota observation.
- Try the [fictional project and receipts](docs/PROJECT-MEMORY-ACCEPTANCE.md)
  and read the [Antigravity reporting guide](docs/ANTIGRAVITY-REPORTING.md).

### Fixed

- Projects can open from a compact local summary before loading full turn
  detail. Collection-clock updates no longer rebuild unchanged workstream
  totals. Complete imports reconcile removed turns without deleting and
  reinserting every unchanged turn; partial scans retain prior history.
- The status poll reuses the last verified trace summary while the ledger
  is unchanged. Explicit verification still checks the ledger again.

- Token History now reconciles model rows to dated provider totals. A
  larger flat archive cannot assign those tokens to a guessed model;
  unmatched usage remains unclassified. Known Antigravity execution-ID
  variants are grouped without treating a selected model as execution.

- Partner evidence displays the number of revisions in the verified
  batch, rather than assuming five. Reading a feed does not confirm import.
- Historical citations refuse changed or unapproved source files rather
  than handing a different version to an external viewer.
- Live evidence links reveal files in Finder instead of launching them.
  Worktree checks read refs and ancestry without running worktree filters.

### Known limits

- Antigravity reads bounded, local history. A trajectory step is not a
  model request, a requested tool call is not a completed action, and
  a selected model is not proof of execution. There is no live quota,
  combined token total, active-time estimate, or Git authorship attribution
  from this source. The Hub does not sign in to Antigravity or run it.
- Back up the local activity database before upgrading if you may need
  to roll back. Older builds may not read saved Antigravity rows.
- The Project Memory tooling and fictional examples are verifiable locally.
  The uncoached 30/90-second usability target has not been established.
