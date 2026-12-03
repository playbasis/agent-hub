"""Offline validation and event replay for a single private trial receipt."""


def _same(left, right):
    """Equality without Python's bool/int or int/float coercions."""
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return left.keys() == right.keys() and all(_same(left[k], right[k]) for k in left)
    if isinstance(left, list):
        return len(left) == len(right) and all(_same(a, b) for a, b in zip(left, right))
    return left == right


def read_attempt(trial, path, manifest_id, checkpoints, policy_for):
    """Return replayed, redacted results; never trust a stored summary.

    A summary from an older recorder can omit the pair flag and diagnostic
    click time. Such receipts are validated but cannot be comparative.
    """
    require = trial.require
    try:
        digest, raw = trial.file_bytes(path, private=True, keep=True)
    except (OSError, ValueError):
        raise trial.InvalidTrial("Receipt unavailable or not private.") from None
    require(raw.endswith(b"\n"), "Incomplete JSONL record.")
    lines = raw.splitlines()
    require(1 <= len(lines) <= 202 and all(lines), "Invalid receipt length.")
    rows = [trial.decode(line) for line in lines]
    header = rows[0]
    base = {"schema", "manifest_sha256", "kind", "arm", "checkpoint", "participant", "facilitator",
            "cold_start_attested", "unfamiliar_attested"}
    require(isinstance(header, dict) and base <= set(header) and
            set(header) <= base | {"preregistered_pair", "previous_attempt_sha256"},
            "Invalid receipt header.")
    previous = header.get("previous_attempt_sha256")
    require(previous is None or (isinstance(previous, str) and len(previous) == 64 and
            all(c in "0123456789abcdef" for c in previous)), "Invalid previous receipt digest.")
    require(header["schema"] == trial.LOG and isinstance(manifest_id, str) and
            header["manifest_sha256"] == manifest_id, "Receipt version or manifest mismatch.")
    participant, facilitator = header["participant"], header["facilitator"]
    checkpoint_id, arm, kind = header["checkpoint"], header["arm"], header["kind"]
    require(trial.slug(participant) and trial.slug(facilitator) and participant != facilitator and
            trial.slug(checkpoint_id) and checkpoint_id in checkpoints and isinstance(arm, str) and
            arm in checkpoints[checkpoint_id]["arms"] and isinstance(kind, str) and kind in trial.RUN_TYPES,
            "Invalid receipt scope or roles.")
    require(type(header["cold_start_attested"]) is bool and type(header["unfamiliar_attested"]) is bool and
            (kind != "uncoached-human" or (header["cold_start_attested"] and header["unfamiliar_attested"])),
            "Invalid attestation.")
    pair_present = "preregistered_pair" in header
    strict = header.get("preregistered_pair", False)
    require(type(strict) is bool and (not strict or checkpoints[checkpoint_id]["exercise"] != "first-visit"),
            "Invalid comparison flag.")
    require(not pair_present or kind != "uncoached-human" or
            checkpoints[checkpoint_id]["exercise"] == "first-visit" or strict,
            "Paired human attempt must use the preregistered policy.")
    policy = policy_for(participant, checkpoint_id, arm) if strict else None
    require(not strict or policy is not None, "Missing preregistered scoring policy.")
    attempt = trial.Attempt(checkpoints[checkpoint_id], policy)
    supplied = None
    finish_outcome = None
    events = 0
    for row in rows[1:]:
        require(isinstance(row, dict), "Invalid receipt record.")
        if row.get("event") == "summary":
            require(supplied is None, "Repeated summary.")
            supplied = row
            continue
        require(supplied is None and finish_outcome is None, "Event after terminal record.")
        events += 1
        require(events <= 200 and type(row.get("elapsed_ms")) is int and row["elapsed_ms"] >= 0,
                "Invalid event count or time.")
        event = {k: v for k, v in row.items() if k != "elapsed_ms"}
        attempt.apply(event, row["elapsed_ms"])
        if attempt.ended:
            finish_outcome = event["outcome"]
    diagnostic_present = True
    if supplied is not None:
        recorded_outcome = finish_outcome if finish_outcome is not None else "stopped"
        expected = {"event": "summary", "kind": kind, "arm": arm, "checkpoint": checkpoint_id,
                    "preregistered_pair": strict, **attempt.summary(recorded_outcome)}
        if "preregistered_pair" not in supplied:
            require(not pair_present, "Inconsistent comparison flag.")
            expected.pop("preregistered_pair")
        diagnostic_present = "facilitator_relevant_click_ms" in supplied
        if not diagnostic_present:
            expected.pop("facilitator_relevant_click_ms")
        require(_same(supplied, expected), "Summary does not match event replay.")
    complete = supplied is not None and finish_outcome is not None
    outcome = finish_outcome if complete else "interrupted"
    summary = attempt.summary(outcome)
    return {"participant": participant, "facilitator": facilitator, "checkpoint": checkpoint_id,
            "arm": arm, "kind": kind, "strict": bool(strict and pair_present and diagnostic_present),
            "outcome": outcome, "summary": summary, "complete_log": complete,
            "digest": digest, "previous_attempt_sha256": previous}
