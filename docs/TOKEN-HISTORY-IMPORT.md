# Importing token history

The Token History page counts the tokens your Claude Code and Codex sessions
recorded on this Mac. If you have older or outside usage the app could not
record, such as a cloud billing export or transcripts you later deleted, you can
add it as a clearly labelled series: **Settings → Token history → Import file…**

Nothing is imported automatically, and the app never looks for such a file.

## What the app does with it

- Validates the file (below) and keeps a copy in
  `~/Library/Application Support/ClaudeCodexBridge/token-history-import.json`
  (private to your account). Your original is never changed.
- Draws each series with its own label and a ring marker, marked **Imported**.
- For `claude`, `codex`, `grok` and `antigravity`, a day only
  adds the amount by which the imported number exceeds what was recorded on
  this Mac. The larger of the two is kept, never both, so an archive of the same
  sessions cannot be counted twice.
- With Azure-backed Codex history, the exact ID `azure-openai` reconciles
  against those native Azure totals by day using the larger amount. A day
  supplied only by an import still counts once. Imported totals cannot supply
  missing model labels. This daily overlap rule is not request-level proof.
- Any other outside series ID is added as is. Labels alone never establish
  overlap. Do not import the same traffic under several IDs.
- Never sent anywhere, never part of the saved activity data (`activity/1`) or
  of accounting totals elsewhere in the app.
- **Remove import** deletes the copy and returns the page to recorded data only.

**Tokens by model** uses the dated receipts behind the same provider totals.
When an archive's higher count replaces a day, that day's model allocation
is unclassified. An archive tied with native history leaves the dated native
breakdown intact. Outside imports and missing labels also stay unclassified.
Antigravity output-only receipts do not supply a combined token total.
For Codex, a turn-context model is retained as context, not treated as a
per-usage-event model. Older Codex steps did not distinguish these sources,
so their model allocation is unclassified; their token totals are unchanged.

## File format

```json
{
  "schema": "token-history-import/1",
  "source": "Azure billing export, Jan to Jul 2026",
  "series": [
    { "id": "azure-openai", "label": "Azure OpenAI",
      "days": { "2026-01-03": 41200000, "2026-01-04": 38900000 } }
  ]
}
```

| Field | Rule |
| --- | --- |
| `schema` | exactly `token-history-import/1` |
| `source` | plain text, up to 80 characters, shown beside the import |
| `series` | 1 to 8 entries |
| `series[].id` | lowercase letters, digits, hyphens; 1 to 32 characters; unique |
| `series[].label` | plain text, up to 40 characters, shown on the page |
| `series[].days` | calendar day `YYYY-MM-DD` to a whole number of tokens |

A day is a calendar date, not a moment: `2026-03-14` is March 14 wherever you
are. Counts follow the same rule as the rest of the app: fresh input + cache
reads + cache writes + output. Limits: 8 MB, 20,000 days in total, 10 trillion
tokens in one day, dates from 2015 and not later than a few days from now. A
file that breaks any rule is refused with the reason and nothing changes.

`tests/fixtures/token-history-import/example.json` is a complete example.

## Making a file from a table of days

If your numbers are a JSON list of days with one column per provider,
`scripts/token-history-import-from-days.py` does the conversion:

```sh
scripts/token-history-import-from-days.py usage.json --out import.json \
  --source "Azure billing export, Jan to Jul 2026" \
  --series azure=azure-openai:"Azure OpenAI"
```

`--series COLUMN=ID:Label` maps a column to a series; repeat it for several. It
reads only the file you name.
