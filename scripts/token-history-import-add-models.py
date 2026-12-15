#!/usr/bin/env python3
"""Add a per-day model split to an existing Token History import, without
changing any day's total (token-history-import/1, docs/TOKEN-HISTORY-IMPORT.md).

The split file names, per series and day, how that day's tokens divide by
model, as the original source recorded it (billing lines, a per-model stats
cache):

    {"azure-openai": {"2026-03-14": {"GPT-5.5": 41000000, "GPT-5.4": 1200000}}}

A day's split may name less than the day's total (the rest stays
unclassified) but never more. A split for a day or series the import doesn't
have is refused, as is any count that isn't a whole, non-negative number.
Totals are copied unchanged and checked again before writing, so adding a
split can never add or remove a token.

Nothing is read except the two files you name, and nothing is sent anywhere.

usage:
    token-history-import-add-models.py IMPORT.json SPLIT.json --out OUT.json [--replace]
"""
import argparse
import copy
import json
import os
import sys

MAX_LABEL = 40
MAX_MODELS_PER_DAY = 40


def fail(message):
    print(f"token-history-import-add-models: {message}", file=sys.stderr)
    sys.exit(1)


def load(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError) as error:
        fail(f"cannot read {path}: {error}")


def whole(value):
    return not isinstance(value, bool) and isinstance(value, int) and value >= 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("imported")
    parser.add_argument("split")
    parser.add_argument("--out", required=True)
    parser.add_argument("--replace", action="store_true",
                        help="replace a split already in the import instead of refusing")
    args = parser.parse_args()

    root = load(args.imported)
    if not isinstance(root, dict) or root.get("schema") != "token-history-import/1":
        fail(f"{args.imported} is not a token-history-import/1 file")
    split = load(args.split)
    if not isinstance(split, dict):
        fail(f"{args.split} must map series ids to days")

    out = copy.deepcopy(root)
    by_id = {entry.get("id"): entry for entry in out.get("series", []) if isinstance(entry, dict)}
    for series_id, days in split.items():
        entry = by_id.get(series_id)
        if entry is None:
            fail(f"the import has no series {series_id!r}")
        if not isinstance(days, dict):
            fail(f"{series_id}: the split must map days to models")
        if entry.get("models") and not args.replace:
            fail(f"{series_id} already has a model split; pass --replace to change it")
        totals = entry.get("days") or {}
        models = {}
        for day, labels in sorted(days.items()):
            if day not in totals:
                fail(f"{series_id}: {day} has a split but no total in the import")
            if not isinstance(labels, dict) or len(labels) > MAX_MODELS_PER_DAY:
                fail(f"{series_id} {day}: the split must name at most {MAX_MODELS_PER_DAY} models")
            kept = {}
            for label, count in labels.items():
                if not isinstance(label, str) or not label.strip() or label != label.strip() or len(label) > MAX_LABEL \
                        or any(ord(c) < 32 for c in label):
                    fail(f"{series_id} {day}: {label!r} isn't a short model name")
                if not whole(count):
                    fail(f"{series_id} {day} {label}: {count!r} isn't a whole, non-negative token count")
                if count:
                    kept[label] = count
            if sum(kept.values()) > totals[day]:
                fail(f"{series_id} {day}: the split names {sum(kept.values()):,} tokens but the day has {totals[day]:,}")
            if kept:
                models[day] = kept
        if models:
            entry["models"] = models
        else:
            entry.pop("models", None)

    # The totals must be exactly the ones we read.
    before = {e["id"]: e["days"] for e in root["series"]}
    after = {e["id"]: e["days"] for e in out["series"]}
    if before != after:
        fail("internal check failed: a day total changed")

    with open(args.out, "x", encoding="utf-8", opener=lambda path, flags: os.open(path, flags, 0o600)) as handle:
        json.dump(out, handle, indent=1, sort_keys=True)
        handle.write("\n")
    for entry in out["series"]:
        total = sum(entry["days"].values())
        named = sum(sum(day.values()) for day in (entry.get("models") or {}).values())
        print(f"{entry['label']}: {total:,} tokens, {named:,} with a model ({named / total:.1%})" if total else entry["label"])
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
