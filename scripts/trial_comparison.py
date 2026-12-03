"""Offline inter-checkpoint validation. Reads only the study's private files."""

import os
from pathlib import Path
import stat


def previous(checkpoints, checkpoint_id):
    """Manifest validation already enforces strictly increasing time per exercise."""
    stream = checkpoints[checkpoint_id]["exercise"]
    keys = [key for key, row in checkpoints.items() if row["exercise"] == stream]
    i = keys.index(checkpoint_id)
    return keys[i - 1] if i else None


def same_exposure(row, person, arm, kind, expected_checkpoint):
    return (expected_checkpoint is not None and row["participant"] == person and row["arm"] == arm
            and row["kind"] == kind and row["checkpoint"] == expected_checkpoint
            and row["strict"] and row["complete_log"])


def validate_order(checkpoints, rows):
    """A digest proves a recorded prerequisite, not what a person privately knew.

    A copied, omitted, interrupted, wrong-workstream or ambiguous prior attempt
    must not legitimize a later comparison. Other unaffected cells remain usable.
    """
    index = {}
    for row in rows:
        slot = row["participant"], row["arm"], row["kind"], row["checkpoint"]
        index.setdefault(slot, []).append(row)
    # Validation of a chain is never dependent on file enumeration order.
    for cp in checkpoints:
        prior = previous(checkpoints, cp)
        for row in (r for r in rows if r["checkpoint"] == cp):
            slot = row["participant"], row["arm"], row["kind"], prior
            candidates = index.get(slot, ())
            row["sequence_verified"] = (
                row["previous_attempt_sha256"] is None if prior is None else
                len(candidates) == 1 and candidates[0]["sequence_verified"] and
                same_exposure(candidates[0], *slot) and row["previous_attempt_sha256"] == candidates[0]["digest"]
            )
    # A later exposure not tied to the earlier run could have occurred first.
    # In that case the ostensibly cold earlier result is not a clean control.
    uncertain = {(row["participant"], row["kind"], checkpoints[row["checkpoint"]]["exercise"])
                 for row in rows if not row["sequence_verified"]}
    for row in rows:
        if (row["participant"], row["kind"], checkpoints[row["checkpoint"]]["exercise"]) in uncertain:
            row["sequence_verified"] = False


def inventory(trial, directory):
    # No recursive home scan, log concatenation, last-run election or writes.
    root = Path(directory).absolute()
    meta = root.lstat()
    trial.require(stat.S_ISDIR(meta.st_mode) and root.resolve() == root and
                  meta.st_uid == os.getuid() and not meta.st_mode & 0o077,
                  "Supply a dedicated owner-only results directory.")
    snapshots = {}
    with os.scandir(root) as entries:
        for entry in entries:
            if not entry.name.endswith(".jsonl"):
                continue
            info = entry.stat(follow_symlinks=False)
            trial.require(len(snapshots) < 512 and stat.S_ISREG(info.st_mode) and
                          info.st_uid == os.getuid() and not info.st_mode & 0o077,
                          "Results must be a bounded set of private regular JSONL files.")
            snapshots[root / entry.name] = (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)
    return (meta.st_dev, meta.st_ino), snapshots


def compare(trial, manifest, expected, directory):
    digest, inputs, checkpoints, zone = trial.frozen_details(manifest)
    trial.require(digest == expected, "Manifest fingerprint mismatch.")
    # Past observations are evaluated against the frozen declaration. They
    # don't become invalid simply because a later local app build replaced
    # the binary. This is not a current-state build or source preflight.
    rubric_pin = next(item for item in inputs.values() if item["kind"] == "rubric")
    actual, raw = trial.file_bytes(rubric_pin["path"], keep=True)
    trial.require(actual == rubric_pin["sha256"], "Rubric bytes differ from the frozen study.")
    paired = {key: cp for key, cp in checkpoints.items() if cp["exercise"] != "first-visit"}
    rubric = trial.decode(raw) if paired else {}
    policy = trial.sibling("trial_scoring_rubric").scoring_policy
    def policy_for(person, key, arm):
        cp = checkpoints[key]
        return policy(rubric, checkpoints, person, key, arm, trial.TASKS[cp["exercise"]], trial.SOURCE_TASKS)
    if paired:
        trial.require(isinstance(rubric, dict) and isinstance(rubric.get("assignments"), dict)
                      and bool(rubric["assignments"]), "Missing frozen enrollment.")
        trial.require(len(rubric["assignments"]) <= 512, "Enrollment exceeds the supported pilot size.")
        for key, cp in paired.items():
            trial.document_chain(inputs, cp, zone)
            exercise = cp["exercise"]
            # Validate even when the results are empty. Do not require that
            # both arms are enrolled merely to report that an arm is empty.
            enrolled = rubric["assignments"]
            trial.require(all(isinstance(a, dict) for a in enrolled.values()), "Invalid frozen enrollment.")
            pick = next(((p, a[exercise]) for p, a in enrolled.items() if exercise in a), None)
            trial.require(pick is not None, "No assignment for this workstream.")
            policy_for(pick[0], key, pick[1])
    before = inventory(trial, directory)
    read = trial.sibling("trial_result_reader").read_attempt
    rows = [read(trial, path, digest, checkpoints, policy_for) for path in sorted(before[1])]
    trial.require(before == inventory(trial, directory), "Results changed while being read. Run the report again.")
    validate_order(checkpoints, rows)
    result = trial.sibling("trial_cohort").aggregate(checkpoints, rubric.get("assignments", {}), rows, trial.TASKS)
    kinds = {kind: sum(row["kind"] == kind for row in rows) for kind in sorted(trial.RUN_TYPES)}
    return {**result, "schema": "project-memory-trial-comparison/1", "manifest_sha256": digest,
            "receipt_count": len(rows), "inventory": "all .jsonl files in the supplied directory only",
            "receipt_kinds": kinds,
            "evidence_limit": "Observer-entered, not an independent attestation; associations are not causal."}
