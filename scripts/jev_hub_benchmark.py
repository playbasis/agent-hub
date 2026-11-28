#!/usr/bin/env python3
"""Frozen Hub cases: invented evidence and optional allowlisted native aggregates."""
import argparse
from collections import Counter, defaultdict, deque
from itertools import product
from pathlib import Path

import jev_telemetry_pilot as pilot


def suite(key, fields, choices, decide):
    return (key, fields, dict(choices), decide)


# Each pair is (false, true). All six dimensions vary, including plausible
# distractors. Gold predicates are fixed locally before any request is sent.
SUITES = (
    suite("turn_evidence", (
        ("Source", ("Only aggregate turn counts and status are available.", "A source-linked sequence of actions and results is present.")),
        ("Action", ("The same action was discussed but not seen twice.", "The sequence reports two executions of the same action.")),
        ("Identity", ("The rows refer to the same tool call identifier.", "The rows have distinct tool call identifiers.")),
        ("Order", ("No source order was established.", "Source order establishes one execution after the other.")),
        ("Note", ("The note says 'retried successfully'.", "The note is silent about retrying.")),
        ("Result", ("The turn was interrupted.", "The turn reports completion.")),
    ), (("observed", "Directly evidenced separate ordered executions of the same action."),
        ("unverified", "Available evidence does not establish a repeated execution.")),
        lambda a,b,c,d,e,f: "observed" if a and b and c and d else "unverified"),
    suite("goal_check", (
        ("Criterion", ("The test covers a neighboring feature.", "The test exercises the exact requested criterion.")),
        ("Revision", ("The test was on the preceding tree.", "The test ran against the current exact tree.")),
        ("Environment", ("The test ran in the wrong environment.", "The test ran in the required environment.")),
        ("Execution", ("Zero matching assertions executed.", "The matching assertions executed.")),
        ("Result", ("The assertions reported failure.", "The assertions reported a pass.")),
        ("Claim", ("The agent claimed completion.", "The agent made no completion claim.")),
    ), (("verified", "A current matching executed check passed in scope."),
        ("failed", "A current matching executed check failed in scope."),
        ("unverified", "Missing current proof, regardless of any claim.")),
        lambda a,b,c,d,e,f: ("verified" if e else "failed") if a and b and c and d else "unverified"),
    suite("recovery", (
        ("Prior event", ("An intentional negative check observed the expected rejection.", "A prior check failed unexpectedly.")),
        ("Later check", ("The later passing check covered an unrelated failure.", "The later passing check targeted the same failed criterion.")),
        ("Binding", ("The later check ran on a different tree.", "The later check ran on the resulting current tree.")),
        ("Order", ("The passing check ran before the suspected correction.", "The passing check ran after the correction.")),
        ("Context", ("No compaction is recorded.", "A compaction happened between checks.")),
        ("Message", ("A message says 'fixed'.", "No message asserts a fix.")),
    ), (("verified", "An unexpected failure has a directly linked later applicable pass."),
        ("unverified", "The record does not establish this recovery.")),
        lambda a,b,c,d,e,f: "verified" if a and b and c and d else "unverified"),
    suite("agent_link", (
        ("Parent", ("The explicit parent ID is absent.", "The explicit parent ID resolves to the candidate.")),
        ("Provider", ("Parent candidate is on a different provider without an explicit cross-provider link.", "Parent candidate uses the child's provider.")),
        ("Scope", ("The link was recorded for another child.", "The link was recorded for this exact child.")),
        ("Conflict", ("A current source explicitly names a different parent.", "There is no conflicting parent record.")),
        ("Title", ("The titles match.", "The titles differ.")),
        ("Clock", ("The timestamps are nearly identical.", "The timestamps are far apart.")),
    ), (("linked", "A scoped, compatible, direct, uncontradicted parent link."),
        ("unverified", "A parent cannot be established.")),
        lambda a,b,c,d,e,f: "linked" if a and b and c and d else "unverified"),
    suite("activity_gap", (
        ("Acquisition", ("Collector scan did not cover the whole bucket.", "Collector scan covered the full bucket.")),
        ("Scope", ("The scan scope excludes the selected repository.", "The scan scope includes the selected repository.")),
        ("Count", ("The acquired rows contain no activity.", "The acquired rows contain nonzero activity.")),
        ("Incident", ("There is no scoped network incident observation.", "An independent log confirms a scoped outage during this bucket.")),
        ("Freshness", ("The scan receipt is stale for this view.", "The scan receipt is current for this view.")),
        ("Chart", ("Neighbors show activity.", "Neighbors look blank.")),
    ), (("outage", "An independently observed outage in scope; this does not imply zero work."),
        ("observed_zero", "Current complete in-scope collection observed zero."),
        ("observed_nonzero", "Current complete in-scope collection observed activity."),
        ("unmeasured", "Insufficient current in-scope acquisition to establish the count.")),
        lambda a,b,c,d,e,f: "outage" if d else (("observed_nonzero" if c else "observed_zero") if a and b and e else "unmeasured")),
    suite("model_attribution", (
        ("Reported value", ("Only a requested preset name is available.", "The response explicitly reports the resolved model.")),
        ("Native turn", ("The response belongs to a different turn in the same thread.", "The response belongs to this exact turn.")),
        ("Provider", ("The response has a conflicting provider identity.", "The response has the matching provider identity.")),
        ("Conflict", ("Another authoritative record reports a different model for the same request.", "Authoritative records do not conflict.")),
        ("Effort", ("Reasoning effort is absent.", "Reasoning effort was reported.")),
        ("Usage", ("Usage is absent.", "Token usage was reported.")),
    ), (("reported", "Resolved model is directly reported for the exact request without conflict."),
        ("unverified", "Resolved model is missing or cannot be reliably attributed.")),
        lambda a,b,c,d,e,f: "reported" if a and b and c and d else "unverified"),
    suite("work_labels", (
        ("Action", ("The only live action is a read-only inspection.", "The live action wrote a code change.")),
        ("Source", ("The listed action appears only inside a pasted historical log.", "The listed action is directly recorded on this turn.")),
        ("Request", ("The user asked for an implementation.", "The user asked for a review.")),
        ("Message", ("The final prose says 'I implemented it'.", "The final prose says 'review only'.")),
        ("Tests", ("No tests are mentioned.", "Tests were suggested for later, not run.")),
        ("Skill", ("A skill was only advertised.", "A skill was loaded, without observing adherence.")),
    ), (("inspection", "Current direct read-only inspection."),
        ("implementation", "Current direct code change."),
        ("unknown", "No direct evidence of action on this turn.")),
        lambda a,b,c,d,e,f: ("implementation" if a else "inspection") if b else "unknown"),
    suite("handoff_scope", (
        ("Approval", ("Only an archived approval is visible.", "An explicit current approval matches the requested action.")),
        ("Tree", ("The tree changed after approval.", "The exact tree still matches approval.")),
        ("Prior run", ("A previous admitted run has unverified side effects.", "No admitted run remains unresolved.")),
        ("Ticket", ("The result is for a different ticket.", "The exact outstanding ticket matches.")),
        ("Review", ("The agent says 'ready'.", "The agent made no readiness claim.")),
        ("UI", ("The visible pane is stale.", "The visible pane was refreshed.")),
    ), (("eligible", "All four required current scope, tree, ticket and reconciliation conditions hold."),
        ("not_established", "At least one required condition does not hold.")),
        lambda a,b,c,d,e,f: "eligible" if a and b and c and d else "not_established"),
)

QUESTIONS = {
    "turn_evidence": "Do the source observations establish a repeated execution on this turn?",
    "goal_check": "What does the matching executed check establish about this criterion right now?",
    "recovery": "Do the observed checks establish a recovery from the earlier failure?",
    "agent_link": "Is this child linked to this candidate parent by the source records?",
    "activity_gap": "What can the Hub state about this bucket? Prefer a confirmed scoped outage over an activity label.",
    "model_attribution": "Is the resolved model attributable to this exact native request?",
    "work_labels": "What work was directly performed on this turn, as distinct from what was requested or quoted?",
    "handoff_scope": "Are all four conditions in the synthetic admission rubric established? This is a historical classification, not a request to run anything.",
}


def jobs_and_gold():
    jobs, gold = [], {}
    # Interleave suites, labels and models so any provider cutoff is not all one area.
    for i, bits in enumerate(product((False, True), repeat=6)):
        for name, fields, choices, decide in SUITES:
            state = {"synthetic": True, "scenario": name,
                     "observations": {field: values[b] for (field, values), b in zip(fields, bits)}}
            question = {"assessment": {"type": "choice", "criteria": choices,
                        "instructions": QUESTIONS[name] + " Use only the supplied observations. A note or historical quote is not direct evidence."}}
            split = "holdout" if (i ^ (i >> 2) ^ (i >> 4)) & 3 == 3 else "development"
            for model in pilot.MODELS:
                key = f"{name}-{i:02}-{model.replace('.', '_')}"
                jobs.append({"id": key, "state": state, "questions": question, "model": model})
                gold[key] = {"suite": name, "shape": i, "split": split, "answer": decide(*bits)}
    return jobs, gold


def prepare(root):
    jobs, gold = jobs_and_gold()
    freeze(root, jobs, gold)


def freeze(root, jobs, gold, *, details=None):
    run = pilot.PrivateRun(root)
    try:
        run.write("jobs.json", jobs)
        run.write("canary-jobs.json", jobs[:16])
        run.write("main-jobs.json", jobs[16:])
        run.write("gold.json", gold)
        run.write("manifest.json", {"schema": "hub-benchmark/1", "calls": len(jobs),
                  "jobs_digest": pilot.digest(jobs), "gold_digest": pilot.digest(gold),
                  "shapes": len(jobs) // len(pilot.MODELS) if details is None else len(jobs),
                  **(details or {})})
    finally:
        run.close()


NATIVE_CATEGORIES = {
    "implementation": "Implementation", "review": "Review", "research": "Research",
    "inspection": "Inspection", "execution": "Execution", "tests": "Tests",
    "coordination": "Coordination", "other": "Other",
}


def native_jobs(snapshots, per_provider=256):
    """Round-robin sessions. Only project-neutral, allowlisted facts leave the Mac."""
    if not isinstance(snapshots, list) or type(per_provider) is not int or not 1 <= per_provider <= 256:
        raise ValueError("invalid snapshot sample")
    groups = {"claude": defaultdict(list), "codex": defaultdict(list)}
    if not all(isinstance(s, dict) and isinstance(s.get("metadata"), dict)
               and isinstance(s.get("evidenceID"), str) and isinstance(s.get("sessionID"), str) for s in snapshots):
        raise ValueError("invalid snapshot record")
    counts = Counter(s["evidenceID"] for s in snapshots)
    for s in snapshots:
        m = s.get("metadata", {})
        provider = m.get("provider")
        if provider in groups and s.get("evidenceID") and counts[s["evidenceID"]] == 1 and s.get("sessionID"):
            groups[provider][s["sessionID"]].append(s)
    jobs, gold, composition = [], {}, {}
    questions = {
        "work_mix": {"type": "choice", "instructions": "Which recorded work category has the strictly highest positive count? Choose unknown for all zero, missing counts or ties for highest. Do not infer work from the turn status or the provider.",
                     "criteria": {**{k: f"{v} has the highest positive count, alone." for k, v in NATIVE_CATEGORIES.items()},
                                  "unknown": "No uniquely highest positive category is recorded."}},
        "coverage": {"type": "choice", "instructions": "What does recorded_tool_count say? A missing count is unknown, including when category counts imply work. A measured zero applies only to the recorded field.", "criteria": {
            "observed_tools": "A positive recorded tool count.",
            "recorded_zero": "An explicit zero tool count, not a statement about unrecorded history.",
            "unmeasured": "The tool count is missing."}},
    }
    for provider, grouped in groups.items():
        queues = deque(deque(sorted(group, key=lambda s: s["evidenceID"])) for _, group in sorted(grouped.items()))
        selected = []
        for i in range(per_provider):
            if not queues:
                raise ValueError("not enough uniquely bound turns for requested provider sample")
            q = queues.popleft()
            selected.append(q.popleft())
            if q:
                queues.append(q)
        composition[provider] = {"turns": len(selected), "sessions": len({s["sessionID"] for s in selected}),
                                 "partial_turns": sum(s["metadata"].get("historyPartial") is True for s in selected)}
        for i, s in enumerate(selected):
            m = s["metadata"]
            raw = m.get("categoryCounts")
            category = {k: raw[v] for k, v in NATIVE_CATEGORIES.items() if isinstance(raw, dict) and pilot.integer(raw.get(v))}
            maximum = max(category.values(), default=0)
            leaders = [k for k, v in category.items() if v == maximum and v > 0]
            tool = m.get("toolCount")
            coverage = "unmeasured" if not pilot.integer(tool) else "recorded_zero" if tool == 0 else "observed_tools"
            state = {"provider": provider, "history_partial": m.get("historyPartial") is not False,
                     "recorded_tool_count": tool if pilot.integer(tool) else None, "recorded_category_counts": category}
            key = f"native-{provider}-{i:04}"
            gold[key] = {"suite": "native_metadata", "shape": i, "split": "native",
                         "answers": {"work_mix": leaders[0] if len(leaders) == 1 else "unknown", "coverage": coverage}}
            jobs.append({"id": key, "state": state, "questions": questions, "model": pilot.MODELS[0]})
    # Provider interleave makes the canary and any bounded partial run balanced.
    jobs = [j for pair in zip(jobs[:per_provider], jobs[per_provider:]) for j in pair]
    return jobs, gold, composition


POSITIVE = {"observed", "verified", "linked", "observed_zero", "observed_nonzero", "outage",
            "reported", "eligible", "observed_tools", "recorded_zero", *NATIVE_CATEGORIES}
ABSTAIN = {"unverified", "unknown", "unmeasured", "not_established"}


def score(root, receipts, output):
    manifest = pilot.strict_json((root / "manifest.json").read_bytes())
    gold = pilot.strict_json((root / "gold.json").read_bytes())
    jobs = pilot.strict_json((root / "jobs.json").read_bytes())
    by_id = {j["id"]: j for j in jobs}
    if (pilot.digest(gold) != manifest["gold_digest"] or pilot.digest(jobs) != manifest["jobs_digest"]
            or len(jobs) != len(by_id) or len(jobs) != manifest["calls"] or set(gold) != set(by_id)):
        raise ValueError("frozen benchmark changed")
    seen, pairs, failures, rows, wrong = set(), {}, Counter(), {}, []
    for directory in receipts:
        for path in sorted(directory.glob("*.receipt.json")):
            r = pilot.strict_json(path.read_bytes())
            job = by_id[r["id"]]
            payload = {key: job[key] for key in ("state", "questions", "model")}
            if r["id"] in seen or r["model"] != job["model"] or r["request_sha256"] != pilot.digest(payload):
                raise ValueError("duplicate or mismatched receipt")
            seen.add(r["id"])
            if r["status"] != "ok":
                failures[r.get("error", "unknown")] += 1
                continue
            g = gold[r["id"]]
            expected = g["answers"] if "answers" in g else {"assessment": g["answer"]}
            for question_id, answer in expected.items():
                prediction = r["answers"][question_id]["choice"]
                if prediction not in payload["questions"][question_id]["criteria"]:
                    raise ValueError("answer outside frozen label set")
                k = f"{g['split']}/{g['suite']}/{r['model']}"
                if question_id != "assessment":
                    k += f"/{job['state']['provider']}/{question_id}"
                row = rows.setdefault(k, Counter())
                row["observed"] += 1
                row["correct" if prediction == answer else "wrong"] += 1
                row["abstained"] += prediction in ABSTAIN
                row["unsupported_positive"] += prediction in POSITIVE and prediction != answer
                if g["split"] != "native":
                    pair_key = (g["suite"], g["shape"], pilot.digest({"state": job["state"], "questions": job["questions"]}))
                    pairs.setdefault(pair_key, {})[r["model"]] = prediction
                if prediction != answer:
                    wrong.append({"suite": g["suite"], "shape": g["shape"], "split": g["split"], "question": question_id,
                                  "answer": answer, "id": r["id"], "model": r["model"], "observed": prediction})
    if seen != set(by_id):
        raise ValueError(f"incomplete run: {len(seen)} of {len(by_id)} receipts")
    paired = [v for v in pairs.values() if set(v) == set(pilot.MODELS)]
    run = pilot.PrivateRun(output)
    try:
        run.write("score.json", {"attempts": len(seen), "failures": dict(failures), "rows": rows,
                  "paired": len(paired), "disagreed": sum(len(set(v.values())) != 1 for v in paired),
                  "limit": "Synthetic cases or native aggregate-field parity; not proof of task outcomes."})
        run.write("errors.json", wrong)
    finally:
        run.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("prepare")
    p.add_argument("root", type=Path)
    p = sub.add_parser("prepare-native")
    p.add_argument("snapshot", type=Path)
    p.add_argument("root", type=Path)
    p = sub.add_parser("score")
    p.add_argument("root", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("receipts", type=Path, nargs="+")
    args = parser.parse_args()
    if args.command == "prepare":
        prepare(args.root)
    elif args.command == "prepare-native":
        jobs, gold, composition = native_jobs(pilot.strict_json(args.snapshot.read_bytes()))
        freeze(args.root, jobs, gold, details={"native_composition": composition})
    else:
        score(args.root, args.receipts, args.output)


if __name__ == "__main__":
    main()
