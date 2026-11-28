#!/usr/bin/env python3
"""A synthetic check for the verification demo: "Project A finishes after Project B opens".

It models two project timelines, runs three real assertions against them and writes a
verification-result/1 document on stdout. It touches no network, no ledger and no
credentials; the Hub never runs it. You run it, then import its output yourself.

  verification-demo-check.py --schedule broken|fixed --artifact KIND:VALUE --environment NAME \
      --target-id vt-... --criterion-version N --criterion-digest sha256:... [--ran-at ISO8601]
"""
import argparse
import datetime
import json
import sys

SCHEDULES = {
    "broken": {"a_finishes": 7.0, "b_opens": 8.0},  # A finishes before B opens: the bug.
    "fixed": {"a_finishes": 9.0, "b_opens": 8.0},
}

CHECK = {"name": "Project A finishes after B opens", "identity": "ProjectOrderTests/testAFinishesAfterBOpens"}


def run(schedule):
    assertions = 0
    failed = False
    for ok in (
        schedule["a_finishes"] > schedule["b_opens"],
        schedule["b_opens"] >= 0,
        schedule["a_finishes"] == schedule["a_finishes"],
    ):
        assertions += 1
        failed = failed or not ok
    return (not failed), assertions


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--schedule", choices=sorted(SCHEDULES), required=True)
    parser.add_argument("--artifact", required=True)
    parser.add_argument("--environment", required=True)
    parser.add_argument("--target-id", required=True, help="the vt-... ID the Hub printed for the target this run is for")
    parser.add_argument("--criterion-version", type=int, required=True)
    parser.add_argument("--criterion-digest", required=True)
    parser.add_argument("--ran-at", help="ISO 8601 UTC; defaults to now")
    args = parser.parse_args()

    passed, assertions = run(SCHEDULES[args.schedule])
    ran_at = args.ran_at or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
    json.dump(
        {
            "schema": "verification-result/1",
            "target_id": args.target_id,
            "check": CHECK,
            "artifact": args.artifact,
            "environment": args.environment,
            "criterion": {"version": args.criterion_version, "digest": args.criterion_digest},
            "result": "passed" if passed else "failed",
            "assertions_executed": assertions,
            "exit_code": 0 if passed else 1,
            "ran_at": ran_at,
        },
        sys.stdout,
        indent=2,
        sort_keys=True,
    )
    sys.stdout.write("\n")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
