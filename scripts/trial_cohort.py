"""Pure, descriptive aggregation of normalized Project Memory trial attempts.

Checkpoint input is a mapping of ID to manifest checkpoint (or a list of those
rows). First visits have observed-only coverage; paired exercises use the
preassigned arm. Repeated human attempts at a checkpoint make that person's
slot ambiguous, regardless of arm, and are excluded from all measurements.
"""

from datetime import datetime
import re


ARMS = ("overview", "briefs")
KINDS = {"uncoached-human", "rehearsal", "model-assisted"}


def _require(ok):
    if not ok:
        # Deliberately do not echo potentially private input.
        raise ValueError("Invalid cohort input")


def _id(value):
    return isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", value) is not None


def aggregate(checkpoints, assignments, attempts, task_sets):
    """Return aggregate counts only; missing measurements are null, not zero.

    Contrasts require complete, strictly recorded, completed and fully judged
    human slots in both arms at the same checkpoint. They are descriptive,
    not estimates of causal effects.
    """
    _require(isinstance(assignments, dict) and isinstance(task_sets, dict))
    if isinstance(checkpoints, list):
        _require(all(isinstance(row, dict) and _id(row.get("id")) for row in checkpoints))
        rows = {row["id"]: row for row in checkpoints}
        _require(len(rows) == len(checkpoints))
    else:
        _require(isinstance(checkpoints, dict))
        rows = checkpoints
    required_exercises = {r.get("exercise") for r in rows.values() if isinstance(r, dict)} - {"first-visit"}
    for person, assignment in assignments.items():
        _require(_id(person) and isinstance(assignment, dict) and required_exercises <= set(assignment)
                 and set(assignment) <= {"production", "partner"} and all(v in ARMS for v in assignment.values()))
    for key, row in rows.items():
        _require(_id(key) and isinstance(row, dict) and row.get("id", key) == key)
        exercise, arms = row.get("exercise"), row.get("arms")
        _require(exercise in ("first-visit", "production", "partner") and exercise in task_sets)
        _require(isinstance(task_sets[exercise], dict) and bool(task_sets[exercise]))
        _require(isinstance(arms, dict) and set(arms) == ({"overview"} if exercise == "first-visit" else set(ARMS)))
        try:
            date = datetime.fromisoformat(row["as_of"].replace("Z", "+00:00"))
            _require(date.utcoffset() is not None)
        except (KeyError, TypeError, ValueError, AttributeError):
            raise ValueError("Invalid cohort input") from None
    _require(isinstance(attempts, (list, tuple)))
    grouped = {}
    for attempt in attempts:
        _require(isinstance(attempt, dict) and attempt.get("kind") in KINDS)
        if attempt["kind"] != "uncoached-human":
            continue
        person, cp, arm = attempt.get("participant"), attempt.get("checkpoint"), attempt.get("arm")
        _require(_id(person) and cp in rows and _id(attempt.get("facilitator")) and person != attempt["facilitator"])
        exercise = rows[cp]["exercise"]
        _require(exercise == "first-visit" or person in assignments)
        _require(arm == ("overview" if exercise == "first-visit" else assignments[person][exercise]))
        _require(type(attempt.get("strict")) is bool and type(attempt.get("complete_log")) is bool)
        _require(type(attempt.get("sequence_verified", True)) is bool)
        _require(attempt.get("outcome") in ("completed", "timeout", "stopped", "interrupted"))
        summary = attempt.get("summary")
        _require(isinstance(summary, dict) and summary.get("outcome") == attempt["outcome"])
        criteria = summary.get("criteria")
        _require(isinstance(criteria, dict) and set(criteria) == set(task_sets[exercise]))
        for criterion in criteria.values():
            _require(isinstance(criterion, dict) and criterion.get("result") in ("met", "missed", "unobserved"))
            _require(criterion.get("by_deadline") is None or type(criterion.get("by_deadline")) is bool)
        counts = summary.get("counts")
        _require(counts is None or isinstance(counts, dict) and set(counts) == {"unsupported", "irrelevant"})
        if counts is not None:
            _require(all(v is None or type(v) is int and v >= 0 for v in counts.values()))
        for name in ("verified_citation_ms", "facilitator_relevant_click_ms"):
            value = summary.get(name)
            _require(value is None or type(value) is int and value >= 0)
        grouped.setdefault((cp, person), []).append(attempt)

    result = {"schema": "project-memory-cohort/1", "checkpoints": [], "contrasts": []}
    for cp, row in rows.items():
        exercise = row["exercise"]
        cell_rows = {}
        for arm in row["arms"]:
            people = ([person for checkpoint, person in grouped if checkpoint == cp] if exercise == "first-visit"
                      else [p for p, a in assignments.items() if a[exercise] == arm])
            groups = [grouped.get((cp, p), []) for p in people]
            submitted = [attempt for group in groups for attempt in group]
            unique = [g[0] for g in groups if len(g) == 1]
            metric = (unique if exercise == "first-visit" else
                      [a for a in unique if a["strict"] and a.get("sequence_verified", True)])
            enrolled = None if exercise == "first-visit" else len(people)
            cell = {"arm": arm, "enrolled": enrolled, "observed": sum(bool(g) for g in groups),
                    "missing": None if enrolled is None else sum(not g for g in groups), "ambiguous_repeats": sum(len(g) > 1 for g in groups),
                    "included": len(unique), "outcomes": {k: sum(a["outcome"] == k for a in unique)
                                                             for k in ("completed", "timeout", "stopped", "interrupted")},
                    "incomplete_logs": sum(not a["complete_log"] for a in unique), "criteria": {}, "counts": {}}
            cell["order_unverified"] = sum(not a.get("sequence_verified", True) for a in unique)
            cell["all_human_attempts"] = {"count": len(submitted), "outcomes": {
                k: sum(a["outcome"] == k for a in submitted) for k in cell["outcomes"]}}
            cell["metric_eligibility"] = {"eligible": len(metric), "unique_observed_denominator": len(unique),
                                          "non_strict": sum(not a["strict"] for a in unique) if exercise != "first-visit" else 0,
                                          "order_unverified": sum(not a.get("sequence_verified", True) for a in unique) if exercise != "first-visit" else 0}
            for key in task_sets[exercise]:
                results = [a["summary"]["criteria"][key]["result"] for a in metric]
                cell["criteria"][key] = {"met": results.count("met"), "missed": results.count("missed"),
                                         "unobserved": results.count("unobserved"),
                                         "judged": sum(r != "unobserved" for r in results), "denominator": len(metric)}
                met, missed = results.count("met"), results.count("missed")
                cell["criteria"][key]["enrolled_met_fraction_bounds"] = (
                    {"lower": met / enrolled, "upper": (enrolled - missed) / enrolled} if enrolled else None)
            for key in ("unsupported", "irrelevant"):
                values = [a["summary"]["counts"][key] for a in metric if a["summary"].get("counts") is not None and a["summary"]["counts"][key] is not None]
                cell["counts"][key] = {"total": sum(values) if values else None, "reported": len(values), "denominator": len(metric)}
            times = [a["summary"].get("verified_citation_ms") for a in metric if a["strict"] and a["summary"].get("verified_citation_ms") is not None]
            if exercise == "first-visit":
                # Unlike a paired exercise, first visit uses the click scored
                # for the unresolved source, not any earlier relevant click.
                opened = [a["summary"]["criteria"]["opened_unresolved_evidence"] for a in metric]
                times = [score["elapsed_ms"] for score in opened if score["result"] == "met" and score.get("elapsed_ms") is not None]
            cell["criterion_citation_ms"] = {"mean": sum(times) / len(times) if times else None,
                                             "observed": len(times), "strict_denominator": sum(a["strict"] for a in metric),
                                             "denominator": len(metric)}
            if exercise == "first-visit":
                cell["deadlines"] = {}
                for deadline in (30, 90):
                    keys = [k for k, seconds in task_sets[exercise].items() if seconds == deadline]
                    all_within = sum(all(a["summary"]["criteria"][k].get("by_deadline") is True for k in keys) for a in unique)
                    per_criterion = {k: sum(a["summary"]["criteria"][k].get("by_deadline") is True for a in unique) for k in keys}
                    cell["deadlines"][str(deadline)] = {"criteria_met_by_deadline": per_criterion,
                        "all_criteria_met_by_same_person": all_within,
                        "each_criterion_met_by_someone": all(v > 0 for v in per_criterion.values()) if keys and unique else None,
                        "observed_included_denominator": len(unique)}
                timed = [k for k, seconds in task_sets[exercise].items() if seconds is not None]
                fully_logged = [a for a in unique if a["complete_log"] and a["outcome"] == "completed"]
                cell["all_first_visit_requirements"] = {
                    "met_by_same_person": sum(all(a["summary"]["criteria"][k].get("by_deadline") is True for k in timed)
                                              and a["summary"]["criteria"]["monday_choice"]["result"] == "met"
                                              for a in fully_logged),
                    "completed_fully_logged_denominator": len(fully_logged),
                    "unique_observed_denominator": len(unique)}
            cell_rows[arm] = (cell, unique)
        result["checkpoints"].append({"checkpoint": cp, "exercise": exercise, "as_of": row["as_of"],
                                      "arms": [cell_rows[arm][0] for arm in row["arms"]]})
        if exercise == "first-visit":
            continue
        def eligible(cell, unique):
            return (cell["enrolled"] > 0 and cell["missing"] == 0 and cell["ambiguous_repeats"] == 0
                    and all(a["strict"] and a["complete_log"] and a.get("sequence_verified", True) and a["outcome"] == "completed"
                            and all(c["result"] != "unobserved" for c in a["summary"]["criteria"].values())
                            and a["summary"]["counts"] is not None
                            and all(v is not None for v in a["summary"]["counts"].values()) for a in unique))
        if all(eligible(*cell_rows[arm]) for arm in ARMS):
            left, right = (cell_rows[a][0] for a in ARMS)
            differences = {key: left["criteria"][key]["met"] / left["enrolled"] - right["criteria"][key]["met"] / right["enrolled"]
                           for key in task_sets[exercise]}
            count_differences = {key: left["counts"][key]["total"] / left["enrolled"] - right["counts"][key]["total"] / right["enrolled"]
                                 for key in ("unsupported", "irrelevant")}
            left_time, right_time = left["criterion_citation_ms"], right["criterion_citation_ms"]
            time_difference = (left_time["mean"] - right_time["mean"] if left_time["observed"] == left["enrolled"]
                               and right_time["observed"] == right["enrolled"] else None)
            result["contrasts"].append({"checkpoint": cp, "as_of": row["as_of"], "comparison": "overview minus briefs",
                                        "interpretation": "pilot, non-confirmatory descriptive comparison; not causal",
                                        "criterion_met_rate_difference": differences,
                                        "mean_count_difference_per_participant": count_differences,
                                        "mean_criterion_citation_ms_difference": time_difference})
    return result
