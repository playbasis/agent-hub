#!/usr/bin/env python3
"""Offline Project Memory trial manifest and facilitator event recorder."""

import argparse
from datetime import date, datetime
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
from types import SimpleNamespace
import re
import stat
import sys
import time
import zipfile
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

# The documented -I invocation intentionally excludes cwd and the scripts
# directory. Load repository helpers from beside this file only.
import importlib.util


@lru_cache(maxsize=8)
def sibling(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).resolve().with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class InvalidTrial(ValueError):
    pass


SPEC = "project-memory-trial-spec/1"
FREEZE = "project-memory-trial-freeze/1"
LOG = "project-memory-trial-log/1"
OVERVIEW_INPUT = "project-overview-dated-replay/1"
KINDS = {"binary", "profile", "activity", "register", "brief", "rubric", "evidence"}
TASKS = {
    "first-visit": {
        "usable_now": 30, "delivered_or_demonstrated": 30, "next_check": 30,
        "production_build": 90, "december_boundary": 90, "unattended_stage": 90,
        "opened_unresolved_evidence": 90, "monday_choice": None,
    },
    "production": {"authority_premise": None, "recorded_build": None, "demo_boundary": None, "unresolved_check": None},
    "partner": {"published_vs_imported": None, "exact_scope": None, "next_verification": None},
}
SOURCE_TASKS = {"opened_unresolved_evidence", "monday_choice", "unresolved_check", "next_verification"}
RUN_TYPES = {"uncoached-human", "rehearsal", "model-assisted"}


def require(condition, message):
    if not condition:
        raise InvalidTrial(message)


def fields(value, exact, message):
    require(isinstance(value, dict) and set(value) == set(exact.split()), message)


def slug(value):
    return isinstance(value, str) and bool(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}", value))


def instant(value):
    require(isinstance(value, str) and re.fullmatch(
        r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,6})?(?:Z|[+-][0-9]{2}:[0-9]{2})", value
    ), "Expected an ISO-8601 timestamp with an explicit offset.")
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise InvalidTrial("Invalid timestamp.") from None


def calendar_day(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value), "Expected an effective calendar day.")
    try:
        return date.fromisoformat(value)
    except ValueError:
        raise InvalidTrial("Invalid effective calendar day.") from None


def decode(raw):
    def decode_object(pairs):
        obj = dict(pairs)
        require(len(obj) == len(pairs), "Duplicate JSON field.")
        return obj
    try:
        return json.loads(raw, object_pairs_hook=decode_object)
    except (UnicodeError, json.JSONDecodeError, RecursionError):
        raise InvalidTrial("Invalid JSON.") from None


def encoded(value):
    return json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(",", ":"), allow_nan=False).encode() + b"\n"


def file_bytes(path, *, private=False, keep=False):
    """Hash only bounded, stable, explicitly named regular files."""
    path = os.fspath(path)
    require(os.path.isabs(path) and os.path.normpath(path) == path and "\x00" not in path,
            "Inputs need normalized absolute file paths.")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        before = os.fstat(fd)
        limit = 2 * 1024**2 if keep else 512 * 1024**2
        require(stat.S_ISREG(before.st_mode) and 0 < before.st_size <= limit, "Input is not a bounded regular file.")
        if private:
            require(before.st_uid == os.getuid() and before.st_mode & 0o077 == 0,
                    "The frozen manifest must be private to the current user.")
        buf, digest, read = bytearray(), hashlib.sha256(), 0
        while block := stream.read(1024**2):
            read += len(block)
            require(read <= limit, "Input exceeded its read limit.")
            digest.update(block)
            if keep:
                buf.extend(block)
        def signature(item):
            return item.st_dev, item.st_ino, item.st_size, item.st_mtime_ns, item.st_ctime_ns
        require(read == before.st_size and signature(before) == signature(os.fstat(fd)) ==
                signature(os.stat(path, follow_symlinks=False)), "Input changed during the read.")
    return digest.hexdigest(), bytes(buf)


def validate(spec, *, frozen=False):
    fields(spec, "schema fixture timezone files checkpoints", "Unexpected manifest fields.")
    require(spec["schema"] == (FREEZE if frozen else SPEC) and slug(spec["fixture"]), "Invalid study manifest or fixture identifier.")
    try:
        zone = ZoneInfo(spec["timezone"])
    except (TypeError, ValueError, ZoneInfoNotFoundError):
        raise InvalidTrial("Unknown project time zone.") from None
    require(isinstance(spec["files"], list) and 1 <= len(spec["files"]) <= 80, "Expected 1–80 named inputs.")
    inputs = {}
    for item in spec["files"]:
        require(isinstance(item, dict) and isinstance(item.get("kind"), str) and item["kind"] in KINDS, "Unknown input kind.")
        common = "id kind path" + (" sha256" if frozen else "")
        fields(item, common + (" basis effective_on available_at scope" if item["kind"] == "evidence" else ""), "Unexpected input fields.")
        key = item["id"]
        require(slug(key) and key not in inputs and isinstance(item["path"], str), "Invalid or repeated input identity.")
        if frozen:
            require(isinstance(item["sha256"], str) and re.fullmatch(r"[0-9a-f]{64}", item["sha256"]), "Invalid input fingerprint.")
        if item["kind"] == "evidence":
            available = instant(item["available_at"])
            effective = calendar_day(item["effective_on"])
            require(item["basis"] in ("observation", "plan") and slug(item["scope"]) and
                    (item["basis"] == "plan" or effective <= available.astimezone(zone).date()),
                    "Evidence must name its dated scope; a plan isn't a future observation.")
        inputs[key] = item
    require(sum(item["kind"] == "binary" for item in inputs.values()) == 1 and
            sum(item["kind"] == "rubric" for item in inputs.values()) == 1, "Pin one exact app binary and one facilitator rubric.")
    require(isinstance(spec["checkpoints"], list) and 1 <= len(spec["checkpoints"]) <= 25, "Expected 1–25 dated checkpoints.")

    def ids(value):
        require(isinstance(value, list) and value and all(slug(i) and i in inputs for i in value)
                and len(set(value)) == len(value), "Missing, unknown, or repeated checkpoint input.")
        return [inputs[key] for key in value]

    checkpoints, previous = {}, {}
    for row in spec["checkpoints"]:
        fields(row, "id exercise as_of evidence arms", "Unexpected checkpoint fields.")
        key, exercise = row["id"], row["exercise"]
        require(slug(key) and key not in checkpoints and isinstance(exercise, str) and exercise in TASKS, "Invalid checkpoint identity.")
        at = instant(row["as_of"])
        require(exercise not in previous or previous[exercise] < at, "A workstream's checkpoints must be in strict date order.")
        previous[exercise] = at
        require(all(item["kind"] == "evidence" and instant(item["available_at"]) <= at for item in ids(row["evidence"])),
                "Checkpoint includes future or non-evidence inputs.")
        fields(row["arms"], "overview" if exercise == "first-visit" else "overview briefs", "Missing or unexpected study arms.")
        overview_kinds = sorted(item["kind"] for item in ids(row["arms"]["overview"]))
        require(overview_kinds in (["activity", "profile"], ["activity", "profile", "register"]),
                "Overview requires an exact profile and activity fixture, with an optional register.")
        if "briefs" in row["arms"]:
            require(all(item["kind"] == "brief" for item in ids(row["arms"]["briefs"])), "The briefs arm only permits its approved dated documents.")
        checkpoints[key] = row
    return inputs, checkpoints


def check_inputs(inputs):
    for key, item in inputs.items():
        try:
            digest, _ = file_bytes(item["path"])
        except (InvalidTrial, OSError):
            raise InvalidTrial(f"{key}: pinned input unavailable.") from None
        require(digest == item["sha256"], f"{key}: pinned input changed.")


def output_file(path):
    """Never overwrite a prior study artifact, even if its name is reused."""
    return os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600), "wb")


def freeze(spec_path, output):
    _, raw = file_bytes(os.path.abspath(spec_path), keep=True)
    spec = decode(raw)
    inputs, _ = validate(spec)
    for key, item in inputs.items():
        try:
            digest, _ = file_bytes(item["path"])
        except (InvalidTrial, OSError):
            raise InvalidTrial(f"{key}: input unavailable; nothing frozen.") from None
        item["sha256"] = digest
    spec["schema"] = FREEZE
    validate(spec, frozen=True)
    contents = encoded(spec)
    with output_file(output) as out:
        append(out, contents)
    return hashlib.sha256(contents).hexdigest()


def frozen_details(path):
    digest, raw = file_bytes(os.path.abspath(path), private=True, keep=True)
    manifest = decode(raw)
    return digest, *validate(manifest, frozen=True), ZoneInfo(manifest["timezone"])


def frozen(path):
    return frozen_details(path)[:3]


def document_chain(inputs, checkpoint, zone):
    try:
        return sibling("trial_source_chain").original_chain(inputs, checkpoint, zone)
    except ValueError as err:
        raise InvalidTrial(f"Original-document baseline rejected: {err}") from None


def audit_briefs(path, expected_digest, checkpoint_id):
    digest, inputs, checkpoints, zone = frozen_details(path)
    require(digest == expected_digest, "Manifest no longer matches the expected fingerprint.")
    require(checkpoint_id in checkpoints and "briefs" in checkpoints[checkpoint_id]["arms"],
            "Expected a paired checkpoint with a document arm.")
    check_inputs(inputs)
    chain = document_chain(inputs, checkpoints[checkpoint_id], zone)
    return {"schema": "project-memory-document-chain/1", "manifest_sha256": digest, "checkpoint": checkpoint_id,
            "as_of": checkpoints[checkpoint_id]["as_of"], "documents": chain,
            "verification": "exact_admitted_bytes_only"}


def briefs_packet(path, expected_digest, checkpoint_id, output):
    """Prepare an operator-private packet; never expose the rubric or other checkpoints."""
    digest, inputs, checkpoints, zone = frozen_details(path)
    require(digest == expected_digest, "Manifest no longer matches the expected fingerprint.")
    require(checkpoint_id in checkpoints and "briefs" in checkpoints[checkpoint_id]["arms"], "Expected a paired checkpoint.")
    parent = Path(output).parent.stat()
    require(parent.st_uid == os.getuid() and parent.st_mode & 0o077 == 0,
            "Prepare the document packet inside an owner-only directory.")
    check_inputs(inputs)
    chain = document_chain(inputs, checkpoints[checkpoint_id], zone)
    entries, index, total = [], [], 0
    for n, row in enumerate(chain, 1):
        sha, raw = file_bytes(inputs[row["document_id"]]["path"], keep=True)
        require(sha == row["sha256"], "Document changed while preparing packet.")
        try:
            original = raw.decode("utf-8")
        except UnicodeError:
            raise InvalidTrial("Only reviewed UTF-8 source documents may be packaged.") from None
        total += len(raw)
        require(total <= 8 * 1024**2 and not any(ord(c) < 32 and c not in "\t\n\r" for c in original),
                "Document packet exceeded its text or size bounds.")
        member = f"document-{n:02d}.txt"
        entries.append((member, raw))
        # The facilitator gets the crosswalk via audit-briefs. Logical IDs,
        # scope labels and criterion names can otherwise prime the reader.
        index.append({"file": member, "sha256": sha})
    with output_file(output) as out:
        with zipfile.ZipFile(out, "w") as archive:
            for member, raw in entries:
                archive.writestr(member, raw)
            archive.writestr("index.json", encoded({"as_of": checkpoints[checkpoint_id]["as_of"], "documents": index}))
        out.flush()
        os.fsync(out.fileno())
    return {"checkpoint": checkpoint_id, "document_count": len(entries), "manifest_sha256": digest}


def overview_input(manifest_path, expected_digest, checkpoint_id, output):
    """Bind the native replay to the same admitted evidence as the briefs."""
    digest, inputs, checkpoints = frozen(manifest_path)
    require(digest == expected_digest, "Manifest no longer matches the expected fingerprint.")
    require(checkpoint_id in checkpoints, "Unknown replay checkpoint.")
    check_inputs(inputs)
    checkpoint = checkpoints[checkpoint_id]
    def pin(key):
        item = inputs[key]
        return {"path": item["path"], "sha256": item["sha256"]}
    overview = {inputs[key]["kind"]: pin(key) for key in checkpoint["arms"]["overview"]}
    require(Path(output).absolute().parent != Path(overview["profile"]["path"]).parent,
            "Store the replay input outside the single-profile directory.")
    overview.update(schema=OVERVIEW_INPUT, cutoff=checkpoint["as_of"], sources=[pin(key) for key in checkpoint["evidence"]])
    paths = [item["path"] for item in overview["sources"]] + [overview[key]["path"] for key in ("profile", "activity", "register") if key in overview]
    require(len(paths) == len(set(paths)) and len(overview["sources"]) <= 60, "The Overview inputs must be distinct and bounded.")
    with output_file(output) as out:
        append(out, encoded(overview))


def append(out, contents):
    out.write(contents)
    out.flush()
    os.fsync(out.fileno())


def observer_event(raw):
    """Fast typed events for the facilitator; logs still use the same JSON."""
    if raw.lstrip().startswith("{"):
        return decode(raw)
    tokens = raw.split()
    command = tokens[0] if tokens else ""
    tail = tokens[1:]
    if command == "click" and len(tail) == 2:
        return {"event": "click", "id": tail[0], "source": None if tail[1] == "-" else tail[1]}
    if command == "verify" and len(tail) == 2 and tail[1] in ("yes", "no"):
        return {"event": "verify", "click": tail[0], "relevant": tail[1] == "yes"}
    if command in ("met", "missed", "unobserved") and len(tail) in (1, 2):
        return {"event": "task", "id": tail[0], "result": command, "citation": tail[1] if len(tail) == 2 else None, "note": ""}
    if command == "counts" and len(tail) == 2 and all(value == "-" or re.fullmatch(r"[0-9]{1,4}", value) for value in tail):
        return {"event": "counts", **dict(zip(("unsupported", "irrelevant"), (None if value == "-" else int(value) for value in tail)))}
    if command == "finish" and len(tail) == 1:
        return {"event": "finish", "outcome": tail[0]}
    raise InvalidTrial("Unknown observer command or invalid arguments.")


class Attempt:
    """A facilitator supplies judgements. The recorder measures timing only."""

    def __init__(self, checkpoint, citation_policy=None):
        self.tasks = TASKS[checkpoint["exercise"]]
        self.evidence = set(checkpoint["evidence"])
        self.citation_policy = citation_policy
        self.clicks = {}
        self.verified = {}
        self.criterion_clicks = set()
        self.scores = {}
        self.counts = None
        self.ended = False
        self.last_ms = 0

    def apply(self, event, ms):
        require(not self.ended and isinstance(event, dict) and isinstance(ms, int) and ms >= self.last_ms,
                "Closed attempt, invalid event or out-of-order time.")
        operation = event.get("event")
        if operation == "click":
            fields(event, "event id source", "Click needs an ID and a source ID (or null).")
            key, source = event["id"], event["source"]
            require(slug(key) and key not in self.clicks and
                    (source is None or (isinstance(source, str) and source in self.evidence)), "Invalid click or source outside this cutoff.")
            self.clicks[key] = (source, ms)
        elif operation == "verify":
            fields(event, "event click relevant", "Verification needs a click ID and true/false relevance.")
            key = event["click"]
            require(slug(key) and key in self.clicks and key not in self.verified and isinstance(event["relevant"], bool) and
                    (not event["relevant"] or self.clicks[key][0] is not None), "Invalid or unscoped citation verification.")
            self.verified[key] = event["relevant"]
        elif operation == "task":
            fields(event, "event id result citation note", "Task needs an ID, result, citation (or null) and redacted note.")
            key, result, cite, note = event["id"], event["result"], event["citation"], event["note"]
            require(slug(key) and key in self.tasks and key not in self.scores and result in ("met", "missed", "unobserved"),
                    "Invalid or repeated criterion.")
            require(isinstance(note, str) and len(note) <= 512 and all(c.isprintable() for c in note), "Keep notes short, redacted and single-line.")
            require(cite is None or (slug(cite) and self.verified.get(cite) is True), "Expected a facilitator-verified relevant citation.")
            require(result != "met" or key not in SOURCE_TASKS or cite is not None, "This criterion needs a verified relevant citation.")
            if result == "met" and self.citation_policy is not None and self.citation_policy[key]:
                require(cite is not None and self.clicks[cite][0] in self.citation_policy[key],
                        "The citation is not an approved source for this criterion.")
                self.criterion_clicks.add(cite)
            elapsed = None if result == "unobserved" else ms
            if key == "opened_unresolved_evidence" and result == "met":
                elapsed = self.clicks[cite][1]
            self.scores[key] = {"result": result, "elapsed_ms": elapsed,
                                "by_deadline": None if self.tasks[key] is None or elapsed is None
                                else result == "met" and elapsed <= self.tasks[key] * 1000}
        elif operation == "counts":
            fields(event, "event unsupported irrelevant", "Counts need unsupported and irrelevant observations (or null).")
            require(self.counts is None and all(event[k] is None or type(event[k]) is int and 0 <= event[k] <= 1000
                    for k in ("unsupported", "irrelevant")), "Invalid or repeated adjudication counts.")
            self.counts = {k: event[k] for k in ("unsupported", "irrelevant")}
        elif operation == "finish":
            fields(event, "event outcome", "Finish needs completed, timeout or stopped.")
            require(event["outcome"] in ("completed", "timeout", "stopped"), "Unknown termination outcome.")
            self.ended = True
        else:
            raise InvalidTrial("Unknown event.")
        self.last_ms = ms

    def summary(self, outcome):
        first = min((self.clicks[key][1] for key, verified in self.verified.items() if verified), default=None)
        bound = min((self.clicks[key][1] for key in self.criterion_clicks), default=None)
        rows = {key: self.scores.get(key, {"result": "unobserved", "elapsed_ms": None, "by_deadline": None}) for key in self.tasks}
        return {"outcome": outcome, "verified_citation_ms": first if self.citation_policy is None else bound,
                "facilitator_relevant_click_ms": first, "criteria": rows, "counts": self.counts,
                "criteria_recorded": len(self.scores), "criteria_expected": len(rows)}


def record(args, source=sys.stdin, clock=time.monotonic_ns):
    manifest_id, inputs, checkpoints, zone = frozen_details(args.manifest)
    require(manifest_id == args.manifest_sha256, "Manifest no longer matches the facilitator's frozen fingerprint.")
    require(args.checkpoint in checkpoints and slug(args.participant) and slug(args.facilitator)
            and args.participant != args.facilitator, "Unknown checkpoint or invalid anonymous roles.")
    checkpoint = checkpoints[args.checkpoint]
    require(args.arm in checkpoint["arms"], "The assigned arm isn't in this checkpoint.")
    require(args.kind != "uncoached-human" or (source.isatty() and args.cold_start and args.unfamiliar),
            "Human observations need an interactive facilitator, unfamiliar participant and cold start.")
    check_inputs(inputs)
    paired = checkpoint["exercise"] != "first-visit"
    strict = getattr(args, "preregistered", False) or (args.kind == "uncoached-human" and paired)
    citation_policy = None
    predecessor_digest = None
    prior_path = getattr(args, "previous_attempt", None)
    if strict:
        require(paired, "Preregistered comparison mode requires a paired workstream.")
        document_chain(inputs, checkpoint, zone)  # Required for either arm, not just the document reader.
        rubric = next(item for item in inputs.values() if item["kind"] == "rubric")
        rubric_hash, raw = file_bytes(rubric["path"], keep=True)
        require(rubric_hash == rubric["sha256"], "Rubric no longer matches the frozen input.")
        try:
            rubric_value = decode(raw)
            scorer = sibling("trial_scoring_rubric").scoring_policy
            def policy_for(person, cp, arm):
                return scorer(rubric_value, checkpoints, person, cp, arm, TASKS[checkpoints[cp]["exercise"]], SOURCE_TASKS)
            citation_policy = policy_for(args.participant, args.checkpoint, args.arm)
        except ValueError as err:
            raise InvalidTrial(f"Preregistered scoring policy rejected: {err}") from None
        ordering = sibling("trial_comparison")
        previous_cp = ordering.previous(checkpoints, args.checkpoint)
        require((previous_cp is None) == (prior_path is None),
                "Supply the immediately previous attempt only when this is a later dated checkpoint.")
        if prior_path is not None:
            try:
                prior = sibling("trial_result_reader").read_attempt(protocol(), Path(prior_path).absolute(), manifest_id,
                                                                   checkpoints, policy_for)
            except ValueError:
                raise InvalidTrial("Earlier receipt or its scoring policy could not be verified.") from None
            require(ordering.same_exposure(prior, args.participant, args.arm, args.kind, previous_cp),
                    "Earlier attempt does not match this participant, arm, run kind and immediately preceding checkpoint.")
            predecessor_digest = prior["digest"]
    else:
        require(prior_path is None, "A previous attempt applies only to a preregistered paired trial.")
    attempt = Attempt(checkpoint, citation_policy)
    with output_file(args.output) as out:
        append(out, encoded({"schema": LOG, "manifest_sha256": manifest_id, "kind": args.kind, "arm": args.arm,
                             "checkpoint": args.checkpoint, "participant": args.participant, "facilitator": args.facilitator,
                             "preregistered_pair": strict,
                             **({"previous_attempt_sha256": predecessor_digest} if strict else {}),
                             "cold_start_attested": args.cold_start, "unfamiliar_attested": args.unfamiliar}))
        print("Ready. Press Enter on “begin”; then enter observer commands or JSON. Do not enter private answers or source contents.", file=sys.stderr)
        require(source.readline(4097) == "\n", "No start signal; attempt remains incomplete.")
        started = clock()
        outcome = "stopped"
        for _ in range(200):
            raw = source.readline(4097)
            ms = (clock() - started) // 1_000_000
            if not raw:
                break
            require(len(raw) <= 4096, "Event exceeds the maximum length.")
            try:
                event = observer_event(raw)
                attempt.apply(event, ms)
            except InvalidTrial as err:
                if not source.isatty():
                    raise
                print(f"Not recorded: {err}", file=sys.stderr)
                continue
            append(out, encoded({"elapsed_ms": ms, **event}))
            if attempt.ended:
                outcome = event["outcome"]
                break
        # Never label a changed input set as one completed on the frozen build.
        current, _ = file_bytes(os.path.abspath(args.manifest), private=True, keep=True)
        require(current == manifest_id, "Manifest changed during the attempt.")
        check_inputs(inputs)
        summary = {"kind": args.kind, "arm": args.arm, "checkpoint": args.checkpoint,
                   "preregistered_pair": strict, **attempt.summary(outcome)}
        append(out, encoded({"event": "summary", **summary}))
        return summary


def protocol():
    """One recorder format and one event state machine for writing and replay."""
    return SimpleNamespace(Attempt=Attempt, InvalidTrial=InvalidTrial, LOG=LOG, RUN_TYPES=RUN_TYPES,
                           TASKS=TASKS, SOURCE_TASKS=SOURCE_TASKS, file_bytes=file_bytes, decode=decode,
                           document_chain=document_chain, frozen_details=frozen_details, require=require,
                           sibling=sibling, slug=slug)


def compare(manifest, expected, directory):
    try:
        return sibling("trial_comparison").compare(protocol(), manifest, expected, directory)
    except InvalidTrial:
        raise
    except ValueError:
        raise InvalidTrial("Frozen assignment or cohort data is invalid.") from None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    lock = commands.add_parser("freeze", help="Hash an explicit inventory into a new private manifest.")
    lock.add_argument("--spec", required=True)
    lock.add_argument("--output", required=True)
    check = commands.add_parser("check", help="Recheck the exact build and pinned study inputs.")
    check.add_argument("--manifest", required=True)
    check.add_argument("--manifest-sha256")
    audit = commands.add_parser("audit-briefs", help="Verify original-document coverage; prints source metadata, not the documents.")
    for argument in ("manifest", "manifest-sha256", "checkpoint"):
        audit.add_argument("--" + argument, required=True)
    packet = commands.add_parser("briefs-packet", help="Create a new private ZIP of byte-identical original documents. No redaction or sharing.")
    for argument in ("manifest", "manifest-sha256", "checkpoint", "output"):
        packet.add_argument("--" + argument, required=True)
    overview = commands.add_parser("overview-input", help="Write the exact native replay input for an approved checkpoint.")
    for argument in ("manifest", "manifest-sha256", "checkpoint", "output"):
        overview.add_argument("--" + argument, required=True)
    run = commands.add_parser("record", help="Record facilitator observations without scoring acceptance.")
    for argument in ("manifest", "output", "checkpoint", "participant", "facilitator"):
        run.add_argument("--" + argument, required=True)
    run.add_argument("--manifest-sha256", required=True)
    run.add_argument("--arm", choices=("overview", "briefs"), required=True)
    run.add_argument("--kind", choices=sorted(RUN_TYPES), required=True)
    run.add_argument("--cold-start", action="store_true")
    run.add_argument("--unfamiliar", action="store_true")
    run.add_argument("--preregistered", action="store_true", help="Exercise the same source, assignment and scoring gates as a paired human trial.")
    run.add_argument("--previous-attempt", help="Immediately preceding private receipt for this participant, arm and workstream.")
    report = commands.add_parser("compare", help="Compare all local receipts in one private study directory, without exposing answers.")
    for argument in ("manifest", "manifest-sha256", "attempts-dir"):
        report.add_argument("--" + argument, required=True)
    report.add_argument("--output", help="Write a new owner-only JSON report (otherwise print to stdout).")
    args = parser.parse_args(argv)
    try:
        if args.command == "freeze":
            print(freeze(args.spec, args.output))
        elif args.command == "check":
            digest, inputs, checkpoints = frozen(args.manifest)
            require(args.manifest_sha256 is None or args.manifest_sha256 == digest, "Manifest no longer matches the expected fingerprint.")
            check_inputs(inputs)
            print(f"{digest} · {len(inputs)} pinned inputs, {len(checkpoints)} dated checkpoints")
        elif args.command == "overview-input":
            overview_input(args.manifest, args.manifest_sha256, args.checkpoint, args.output)
        elif args.command == "audit-briefs":
            print(json.dumps(audit_briefs(args.manifest, args.manifest_sha256, args.checkpoint), sort_keys=True))
        elif args.command == "briefs-packet":
            print(json.dumps(briefs_packet(args.manifest, args.manifest_sha256, args.checkpoint, args.output), sort_keys=True))
        elif args.command == "compare":
            result = compare(args.manifest, args.manifest_sha256, args.attempts_dir)
            if args.output:
                require(not str(args.output).endswith(".jsonl"), "Keep result reports separate from JSONL receipts.")
                with output_file(args.output) as out:
                    append(out, encoded(result))
            else:
                print(json.dumps(result, sort_keys=True, allow_nan=False))
        else:
            print(json.dumps(record(args), sort_keys=True))
    except (InvalidTrial, OSError, KeyboardInterrupt) as error:
        message = str(error) if isinstance(error, InvalidTrial) else "Interrupted or could not read or write the specified local file."
        print(message, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
