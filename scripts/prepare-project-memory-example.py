#!/usr/bin/env python3
"""Materialize a fictional Project Memory profile and its local receipts."""

import argparse
import hashlib
import json
from pathlib import Path


def write(path, doc):
    raw = (json.dumps(doc, indent=2, sort_keys=True) + "\n").encode()
    with path.open("xb") as handle:
        path.chmod(0o600)
        handle.write(raw)
    return {"path": str(path), "sourceDigest": hashlib.sha256(raw).hexdigest()}


def prepare(root):
    root = root.absolute()
    root.mkdir(mode=0o700)  # Exclusive; never overwrite a project or receipt.
    root = root.resolve()
    profiles, repo = [root / name for name in ("profiles", "project")]
    receipts = repo / "receipts"
    for directory in (profiles, repo, receipts):
        directory.mkdir(mode=0o700)
    day = "2026-01-12"
    at = day + "T13:00:00Z"
    project = "example-field-notes"
    revision = "cafe2048" + "0" * 32
    release = write(receipts / "deploy.json", {"observedAt": at, "revision": revision, "status": "recorded"})
    plan = write(receipts / "plan.json", {"observedAt": at, "scope": "local-only", "phoneCheck": "missing"})
    ids = [f"00000000-0000-4000-8000-{i:012}" for i in (1, 2, 3)]
    page = {"status": 200, "matchingSyncIds": ids}
    feed = write(receipts / "feed.json", {"status": "recorded", "hostedReview": {"data": "live"},
        "partnerWireReceipt": {"observedAtUtc": at, "methods": ["GET"], "exactPublishedRevisions": len(ids),
                               "pending": page, "catalog": page},
        "publishedVerifiedRevisions": [{"sync_id": i, "revision": 1, "current_revision": 1,
                                         "record_fingerprint": hashlib.sha256(i.encode()).hexdigest()} for i in ids]})
    sweep = write(receipts / "sweep.json", {"schema": "recurring-run/2", "projectID": project, "workstream": "discovery",
        "environment": "practice", "runID": "sweep-example", "observedAt": at, "succeeded": True,
        "coverage": "complete", "listingIDs": ["listed-1", "listed-2"], "newCandidateIDs": [], "holds": 0})
    def loc(src):
        return {"path": src["path"]}
    def decision(kind, key, title, summary, next_check, env, src, rank=None):
        row = {"kind": kind, "decisionKey": key, "title": title, "outcome": summary, "owner": "Example operator",
               "environment": env, "observedAt": day, "nextProof": next_check, "source": loc(src),
               "sourceDigest": src["sourceDigest"], "freshnessBinding": {"projectID": project, "decisionKey": key}}
        if rank is not None:
            row["recheckRank"] = rank
        return row
    profile = {"schema": "project-profile/1", "project": str(repo), "name": "Field Notes (fictional)",
        "memoryProjectID": project, "timeZone": "UTC",
        "production": [{"service": "Catalog viewer", "revision": revision, "environment": "production", "observedAt": at,
            "summary": "Fictional deployment of the catalog viewer.", "basis": "deploy-receipt", "source": loc(release)}],
        "memoryDecisions": [
            decision("searchDemo", "search-demo", "Search walkthrough", "Desktop result recorded only.",
                     "Check phone width.", "local", plan, 1),
            decision("searchPromotion", "search-promotion", "Search release", "Release not qualified.",
                     "Check the release artifact on a representative restore.", "production", release, 2),
            decision("practiceIndependent", "practice-check", "Practice sweep", "Recorded sweep; no independent verdict.",
                     "Have an independent reviewer check the exact draft.", "practice", sweep),
            decision("partnerImport", "partner-import", "Example partner imports", "Three published records; no importer acknowledgement.",
                     "Obtain the exact acknowledgements.", "production", feed, 3)],
        "partnerImportEvidence": {"feed": {**feed, "freshnessBinding": {"projectID": project, "decisionKey": "partner-import"}},
            "expectedFeedStatus": "recorded", "consumer": "example-reader", "environment": "production"},
        "recurringRuns": [{"projectID": project, "workstream": "discovery", "environment": "practice", "title": "Discovery sweep",
            "expected": {"runID": "sweep-example", "path": sweep["path"], "approvedSHA256": sweep["sourceDigest"], "dueAt": at}}],
        "sourceObservers": [{"name": "Recorded example deployment", "dateField": "observedAt", **release,
                             "fields": [{"key": "revision", "label": "Recorded revision", "expected": revision}]}]}
    write(profiles / "field-notes.json", profile)
    return str(profiles), str(repo)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("new_directory", type=Path)
    args = parser.parse_args()
    profiles, project = prepare(args.new_directory)
    print(json.dumps({"profiles": profiles, "project": project}))
