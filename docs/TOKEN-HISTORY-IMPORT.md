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

**Which models** labels tokens that are already counted; it never changes a
total, and every token gets at most one model. Each day and provider is split
into named tokens and unclassified tokens, and the two always add up to that
day's total. A model comes from one of three places, shown as its basis:

| Basis | Where the model comes from |
| --- | --- |
| Named on each request | The provider wrote the model on every usage record (Claude Code requests, Codex usage events that carry a model, Antigravity responses with a combined total). |
| Model set for the turn | Codex writes one model for each turn (`turn_context`) and reports usage for that turn. This is the model the Models page already credits. If Codex records a reroute to another model in that turn, usage after it takes the rerouted model. |
| From your imported archive | The import's own per-day split (`series[].models`, below), used only on days the import supplied. |

Unclassified tokens carry one reason each: imported days with no model split
(or the part of an archive day above the recorded count); older Codex records
saved before the reader kept where the model came from; usage a provider
reported for a whole turn rather than per response; records with no or an
unrecognised model name; and days whose per-model detail didn't add up to the
recorded total, where none of it is used.

When an archive's higher count replaces a day, the archive's own split (if it
has one) describes that whole day. Without one, the recorded part of the day
keeps its models and only the difference the archive added is unclassified:
the larger archive day contains what was recorded here, the same assumption
that lets it replace the recorded count. Antigravity output-only receipts do
not supply a combined token total.

## File format

```json
{
  "schema": "token-history-import/1",
  "source": "Azure billing export, Jan to Jul 2026",
  "series": [
    { "id": "azure-openai", "label": "Azure OpenAI",
      "days": { "2026-01-03": 41200000, "2026-01-04": 38900000 },
      "models": { "2026-01-03": { "GPT-5.5": 40000000, "GPT Image": 1200000 } } }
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
| `series[].models` | optional; a day in `days` to its split by model, as the source recorded it: up to 40 names of 1 to 40 characters, each a whole number of tokens, together no more than that day's total |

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

## Adding a model split to an existing file

`scripts/token-history-import-add-models.py` adds `series[].models` to an
import you already have, without changing any day's total:

```sh
scripts/token-history-import-add-models.py import.json split.json --out import-with-models.json
```

`split.json` maps a series id to days to models
(`{"azure-openai": {"2026-01-03": {"GPT-5.5": 40000000}}}`). Take the split
from the source the day's total came from (billing lines, a per-model stats
cache), and only where that source's day total matches the import's. A day
whose models can only be estimated is better left out: it stays unclassified.
The script refuses a split for a missing day or series, a count that isn't a
whole number, or a day whose split exceeds its total, and it checks that no
total changed before writing. Import the new file in Settings to replace the
old one.
