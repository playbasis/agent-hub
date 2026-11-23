#!/usr/bin/env python3
"""Turn a JSON file of per-day token counts into a Token History import file
(token-history-import/1, see docs/TOKEN-HISTORY-IMPORT.md).

The input must hold a list of day objects, each with a calendar date and one
number per column, for example:

    {"days": [{"date": "2026-01-03", "azure": 41200000, "claude": 0}, ...]}

Each --series maps one column to one imported series:

    --series COLUMN=ID:Label        e.g.  --series azure=azure-openai:"Azure OpenAI"

Nothing is read except the input file you name, and nothing is sent anywhere.
Days with no tokens are left out.

usage:
    token-history-import-from-days.py INPUT.json --out OUT.json --source "Where these came from" \\
        --series azure=azure-openai:"Azure OpenAI" [--series ...] [--days-key days] [--date-key date]
"""
import argparse
import os
import json
import re
import sys

ID = re.compile(r"^[a-z0-9-]{1,32}$")
DAY = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def fail(message):
    print(f"token-history-import-from-days: {message}", file=sys.stderr)
    sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("input")
    parser.add_argument("--out", required=True)
    parser.add_argument("--source", required=True, help="where the numbers came from, in your words (80 characters)")
    parser.add_argument("--series", action="append", required=True, metavar="COLUMN=ID:Label")
    parser.add_argument("--days-key", default="days")
    parser.add_argument("--date-key", default="date")
    args = parser.parse_args()

    try:
        with open(args.input, encoding="utf-8") as handle:
            root = json.load(handle)
    except (OSError, ValueError) as error:
        fail(f"cannot read {args.input}: {error}")
    rows = root.get(args.days_key) if isinstance(root, dict) else None
    if not isinstance(rows, list):
        fail(f"{args.input} has no list called \"{args.days_key}\"")

    series = []
    for spec in args.series:
        match = re.match(r"^([^=]+)=([^:]+):(.+)$", spec)
        if not match:
            fail(f"--series {spec!r} should look like COLUMN=ID:Label")
        column, series_id, label = match.groups()
        if not ID.match(series_id):
            fail(f"series id {series_id!r} must be lowercase letters, digits and hyphens (up to 32)")
        days = {}
        for row in rows:
            day, value = row.get(args.date_key), row.get(column)
            if not isinstance(day, str) or not DAY.match(day):
                fail(f"a row has no calendar date like 2026-03-14 under \"{args.date_key}\": {day!r}")
            if value is None:
                continue
            if isinstance(value, bool) or not isinstance(value, (int, float)) or value < 0 or int(value) != value:
                fail(f"{column} on {day} is not a whole, non-negative token count: {value!r}")
            if value > 0:
                days[day] = int(value)
        series.append({"id": series_id, "label": label.strip(), "days": days})

    out = {"schema": "token-history-import/1", "source": args.source.strip()[:80], "series": series}
    with open(args.out, "x", encoding="utf-8", opener=lambda path, flags: os.open(path, flags, 0o600)) as handle:
        json.dump(out, handle, indent=1, sort_keys=True)
        handle.write("\n")
    for entry in series:
        print(f"{entry['label']}: {len(entry['days'])} days, {sum(entry['days'].values()):,} tokens")
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
