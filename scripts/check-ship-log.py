#!/usr/bin/env python3
"""Independent reader for ship-log/1 entries.

Re-implements the format's validation and reading rules (docs/SHIP-LOG.md,
schemas/ship-log-entry-v1.schema.json) with the Python standard library only,
and checks tests/fixtures/ship-log/v1 against expected.json. If the Swift
reader and this script agree, the format is portable, not an artefact of one
implementation.

  python3 scripts/check-ship-log.py             check the fixtures (make test runs this)
  python3 scripts/check-ship-log.py PATH...     validate entry files, or folders of them, strictly
"""
import json
import os
import pathlib
import re
import stat
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "tests" / "fixtures" / "ship-log" / "v1"
MAX_BYTES = 64 * 1024
MAX_DEPTH = 64
MAX_FILES = 2000
LOG_DIR = (".agent-hub", "log")


class Problem(Exception):
    def __init__(self, code, message):
        super().__init__(f"{code}: {message}")
        self.code, self.message = code, message


class Float(str):
    """A number written with a fraction or exponent; the format has no such fields."""


def _no_duplicates(pairs):
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError(f"duplicate key {key!r}")
        seen[key] = value
    return seen


def _depth(value, level=0):
    if level > MAX_DEPTH:
        raise ValueError("nested too deeply")
    children = value.values() if isinstance(value, dict) else value if isinstance(value, list) else ()
    for child in children:
        _depth(child, level + 1)


def load(data):
    if len(data) > MAX_BYTES:
        raise Problem("too-large", f"is larger than {MAX_BYTES // 1024} KiB")
    try:
        text = data.decode("utf-8")
        refuse = lambda name: (_ for _ in ()).throw(ValueError(name))
        document = json.loads(text, object_pairs_hook=_no_duplicates, parse_float=Float, parse_constant=refuse)
        _depth(document)
    except (UnicodeDecodeError, ValueError, RecursionError) as error:
        raise Problem("not-json", str(error))
    return document


# ---- schema rules -----------------------------------------------------------

def is_id(text):
    return isinstance(text, str) and re.fullmatch(r"[0-9]{8}T[0-9]{6}Z-[a-z0-9][a-z0-9-]{0,39}", text) is not None


def is_agent(text):
    return isinstance(text, str) and re.fullmatch(r"[a-z0-9][a-z0-9-]{0,31}", text) is not None


def is_revision(text):
    return isinstance(text, str) and re.fullmatch(r"[0-9a-f]{7,64}", text) is not None


def is_stamp(text):
    return isinstance(text, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", text) is not None


def schema_error(path, message):
    return Problem("schema", f"{path} {message}")


def text_field(value, path, maximum):
    if not isinstance(value, str):
        raise schema_error(path, "must be a string")
    if not 1 <= len(value) <= maximum or re.search(r"\S", value) is None:
        raise schema_error(path, f"must be 1 to {maximum} characters and not blank")
    return value


class Reading:
    def __init__(self, strict):
        self.strict, self.warnings = strict, []

    def fields(self, value, path, known):
        if not isinstance(value, dict):
            raise schema_error(path, "must be an object")
        for key in sorted(value):
            if key not in known and not key.startswith("x-"):
                if self.strict:
                    raise schema_error(f"{path}.{key}", "isn't a property the format defines")
                self.warnings.append({"code": "unknown-property", "detail": f"{path}.{key}"})
        return value

    def need(self, obj, path, key):
        if key not in obj:
            raise schema_error(path, f'is missing "{key}"')
        return obj[key]

    def notes(self, obj, path, key, required):
        if key not in obj:
            if required:
                raise schema_error(path, f'is missing "{key}"')
            return []
        items = obj[key]
        if not isinstance(items, list):
            raise schema_error(f"{path}.{key}", "must be a list")
        if len(items) > 20:
            raise schema_error(f"{path}.{key}", "has more than 20 items")
        return [text_field(item, f"{path}.{key}[{i}]", 400) for i, item in enumerate(items)]

    def optional_text(self, obj, path, key, maximum):
        return text_field(obj[key], f"{path}.{key}", maximum) if key in obj else None

    def optional_revision(self, obj, path, key):
        if key not in obj:
            return None
        if not is_revision(obj[key]):
            raise schema_error(f"{path}.{key}", "must be a lowercase hex revision of 7 to 64 characters")
        return obj[key]

    def entry(self, doc):
        if not isinstance(doc, dict):
            raise schema_error("$", "must be an object")
        if doc.get("schema") != "ship-log/1":
            raise schema_error("$.schema", 'must be "ship-log/1"')
        kind = doc.get("type")
        if kind not in ("end-of-watch", "decision"):
            raise schema_error("$.type", 'must be "end-of-watch" or "decision"')
        known = {"schema", "id", "type", "at", "author", "summary"}
        known |= ({"state", "done", "verified", "half_done", "next", "unsure", "learned"} if kind == "end-of-watch" else
                  {"status", "decided_by", "options", "choice", "reasoning", "reversible", "undo", "resolves", "supersedes"})
        root = self.fields(doc, "$", known)
        if not is_id(self.need(root, "$", "id")):
            raise schema_error("$.id", "must be an id like 20261208T143005Z-claude-code")
        if not is_stamp(self.need(root, "$", "at")):
            raise schema_error("$.at", "must be a UTC time like 2026-12-08T14:30:05Z")
        author = self.fields(self.need(root, "$", "author"), "$.author", {"agent", "model", "session"})
        if not is_agent(self.need(author, "$.author", "agent")):
            raise schema_error("$.author.agent", "must be a lowercase slug like claude-code")
        self.optional_text(author, "$.author", "model", 80)
        self.optional_text(author, "$.author", "session", 120)
        text_field(self.need(root, "$", "summary"), "$.summary", 280)
        (self.watch if kind == "end-of-watch" else self.decision)(root)
        return root

    def watch(self, root):
        if "state" in root:
            state = self.fields(root["state"], "$.state", {"revision", "branch", "uncommitted"})
            self.optional_revision(state, "$.state", "revision")
            self.optional_text(state, "$.state", "branch", 200)
            if "uncommitted" in state:
                count = state["uncommitted"]
                if isinstance(count, bool) or not isinstance(count, int):
                    raise schema_error("$.state.uncommitted", "must be a whole number")
                if count < 0:
                    raise schema_error("$.state.uncommitted", "can't be negative")
        verified = self.need(root, "$", "verified")
        if not isinstance(verified, list):
            raise schema_error("$.verified", "must be a list")
        if len(verified) > 20:
            raise schema_error("$.verified", "has more than 20 items")
        for i, item in enumerate(verified):
            path = f"$.verified[{i}]"
            item = self.fields(item, path, {"what", "how", "revision"})
            text_field(self.need(item, path, "what"), f"{path}.what", 300)
            text_field(self.need(item, path, "how"), f"{path}.how", 300)
            self.optional_revision(item, path, "revision")
        for key in ("done", "half_done", "next", "unsure"):
            self.notes(root, "$", key, True)
        self.notes(root, "$", "learned", False)

    def decision(self, root):
        status = self.need(root, "$", "status")
        if status not in ("made", "proposed"):
            raise schema_error("$.status", "isn't one of the allowed values")
        if "decided_by" in root and root["decided_by"] not in ("agent", "captain"):
            raise schema_error("$.decided_by", "isn't one of the allowed values")
        if status == "made" and "decided_by" not in root:
            raise schema_error("$", 'is missing "decided_by"')
        options = self.need(root, "$", "options")
        if not isinstance(options, list):
            raise schema_error("$.options", "must be a list")
        if not 2 <= len(options) <= 8:
            raise schema_error("$.options", "needs 2 to 8 options")
        for i, option in enumerate(options):
            path = f"$.options[{i}]"
            option = self.fields(option, path, {"name", "note"})
            text_field(self.need(option, path, "name"), f"{path}.name", 100)
            self.optional_text(option, path, "note", 300)
        text_field(self.need(root, "$", "choice"), "$.choice", 100)
        text_field(self.need(root, "$", "reasoning"), "$.reasoning", 800)
        if not isinstance(self.need(root, "$", "reversible"), bool):
            raise schema_error("$.reversible", "must be true or false")
        self.optional_text(root, "$", "undo", 300)
        for key in ("resolves", "supersedes"):
            if key in root and not is_id(root[key]):
                raise schema_error(f"$.{key}", "must be an id like 20261208T143005Z-claude-code")


# ---- rules a schema can't say ----------------------------------------------

def real_time(stamp):
    year, month, day = int(stamp[0:4]), int(stamp[5:7]), int(stamp[8:10])
    hour, minute, second = int(stamp[11:13]), int(stamp[14:16]), int(stamp[17:19])
    if not 1 <= month <= 12 or hour > 23 or minute > 59 or second > 59:
        return False
    leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
    return 1 <= day <= [31, 29 if leap else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]


def check_rules(entry, file_name):
    if not real_time(entry["at"]):
        raise Problem("time-invalid", f"{entry['at']} isn't a real UTC time")
    if file_name is not None and file_name != entry["id"] + ".json":
        raise Problem("id-mismatch", f"the id {entry['id']} doesn't match the file name {file_name}")
    if entry["id"][:16] != entry["at"].replace("-", "").replace(":", ""):
        raise Problem("id-time-mismatch", f"the id doesn't spell the time {entry['at']}")
    slug, agent = entry["id"][17:], entry["author"]["agent"]
    if slug != agent and not slug.startswith(agent + "-"):
        raise Problem("id-agent-mismatch", f"the id doesn't end with the author {agent}")
    if entry["type"] != "decision":
        return
    names = [option["name"] for option in entry["options"]]
    if len(set(names)) != len(names):
        raise Problem("duplicate-option", "two options share a name")
    if entry["choice"] not in names:
        raise Problem("choice-not-an-option", f"the choice {entry['choice']} isn't one of the options")
    if entry["status"] == "proposed" and any(key in entry for key in ("decided_by", "resolves", "supersedes")):
        raise Problem("proposal-fields", "a proposal says who decided and what it settles only once it is ruled on")
    if "resolves" in entry and entry.get("decided_by") != "captain":
        raise Problem("ruling-not-captain", "only the captain's ruling can resolve a proposal")
    for key in ("resolves", "supersedes"):
        if key in entry and not entry[key] < entry["id"]:
            raise Problem("reference-not-earlier", f"{entry[key]} isn't an earlier entry")


def parse(data, file_name=None, strict=False):
    """(entry, warnings) or Problem. Checks run in a fixed order; the first failure is reported."""
    reading = Reading(strict)
    entry = reading.entry(load(data))
    check_rules(entry, file_name)
    return entry, sorted(reading.warnings, key=lambda w: w["detail"])


# ---- reading a project --------------------------------------------------------

def log_files(label, path, maximum, findings):
    folder, relative = pathlib.Path(path), ""
    for part in LOG_DIR:
        folder, relative = folder / part, f"{relative}/{part}" if relative else part
        try:
            mode = os.lstat(folder).st_mode
        except OSError:
            return []
        if stat.S_ISLNK(mode):
            findings.append({"code": "skipped-symlink", "worktree": label, "file": relative, "id": None, "detail": None})
            return []
        if not stat.S_ISDIR(mode):
            return []
    names = sorted((n for n in os.listdir(folder) if n.endswith(".json")), reverse=True)
    if len(names) > maximum:
        findings.append({"code": "too-many-files", "worktree": label, "file": None, "id": None, "detail": str(len(names) - maximum)})
    found = []
    for name in names[:maximum]:
        problem = None
        try:
            info = os.lstat(folder / name)
            if stat.S_ISLNK(info.st_mode):
                problem = "skipped-symlink"
            elif not stat.S_ISREG(info.st_mode):
                continue
            elif info.st_size > MAX_BYTES:
                problem = "too-large"
            else:
                found.append((name, (folder / name).read_bytes()))
        except OSError:
            problem = "unreadable"
        if problem:
            findings.append({"code": problem, "worktree": label, "file": name, "id": None, "detail": None})
    return found


def read_tree(worktrees, maximum=MAX_FILES):
    findings, copies = [], {}
    for label, path in worktrees:
        for name, data in log_files(label, path, maximum, findings):
            try:
                entry, warnings = parse(data, name)
            except Problem as problem:
                findings.append({"code": problem.code, "worktree": label, "file": name, "id": None, "detail": None})
                continue
            for warning in warnings:
                findings.append({"code": warning["code"], "worktree": label, "file": name, "id": entry["id"], "detail": warning["detail"]})
            copies.setdefault(entry["id"], []).append((label, entry))
    entries = {}
    for entry_id, versions in sorted(copies.items()):
        if any(entry != versions[0][1] for _, entry in versions):
            findings.append({"code": "conflict", "worktree": None, "file": None, "id": entry_id, "detail": ",".join(label for label, _ in versions)})
        else:
            entries[entry_id] = ([label for label, _ in versions], versions[0][1])
    latest, resolved, superseded, irreversible = {}, {}, {}, []
    for entry_id, (_, entry) in entries.items():
        if entry["type"] == "end-of-watch":
            latest[entry["author"]["agent"]] = entry_id
            continue
        if entry["status"] == "made" and entry["decided_by"] == "agent" and not entry["reversible"]:
            irreversible.append(entry_id)
        for key, wanted, into in (("resolves", "proposed", resolved), ("supersedes", "made", superseded)):
            target = entry.get(key)
            if target is None:
                continue
            found = entries.get(target)
            if found is None:
                findings.append({"code": "dangling-reference", "worktree": None, "file": None, "id": entry_id, "detail": target})
            elif found[1]["type"] == "decision" and found[1]["status"] == wanted:
                into[target] = entry_id
            else:
                findings.append({"code": "reference-mismatch", "worktree": None, "file": None, "id": entry_id, "detail": target})
    findings.sort(key=lambda f: [f[k] or "" for k in ("code", "worktree", "file", "id", "detail")])
    return {
        "worktrees": [label for label, _ in worktrees],
        "entries": [{"id": i, "type": e["type"], "agent": e["author"]["agent"], "worktrees": labels} for i, (labels, e) in entries.items()],
        "findings": findings,
        "latestWatchByAgent": latest,
        "openProposals": [i for i, (_, e) in entries.items() if e["type"] == "decision" and e["status"] == "proposed" and i not in resolved],
        "resolvedBy": resolved,
        "supersededBy": superseded,
        "irreversibleWithoutRuling": irreversible,
    }


# ---- checking the fixtures -----------------------------------------------------

def project(entry, warnings):
    out = {"id": entry["id"], "type": entry["type"], "agent": entry["author"]["agent"], "at": entry["at"],
           "summaryScalars": len(entry["summary"]), "warnings": warnings}
    if entry["type"] == "end-of-watch":
        for key in ("done", "verified", "half_done", "next", "unsure", "learned"):
            out[key] = len(entry.get(key, []))
        state = entry.get("state")
        out["state"] = None if state is None else {k: state.get(k) for k in ("revision", "branch", "uncommitted")}
    else:
        out.update(status=entry["status"], decidedBy=entry.get("decided_by"), choice=entry["choice"], reversible=entry["reversible"],
                   options=len(entry["options"]), resolves=entry.get("resolves"), supersedes=entry.get("supersedes"))
    return out


def fixture_failures():
    expected = json.loads((FIXTURES / "expected.json").read_text())
    failures = []

    def check(label, actual, wanted):
        if actual != wanted:
            failures.append(f"{label}\n  expected {json.dumps(wanted, sort_keys=True)}\n  actual   {json.dumps(actual, sort_keys=True)}")

    for group in ("valid", "tolerated"):
        folder = FIXTURES / "entries" / group
        check(f"{group}: files listed in expected.json", sorted(p.name for p in folder.glob("*.json")), sorted(expected[group]))
        for path in sorted(folder.glob("*.json")):
            try:
                entry, warnings = parse(path.read_bytes(), path.name)
                check(f"{group}/{path.name}", project(entry, warnings), expected[group].get(path.name))
                if group == "tolerated":
                    try:
                        parse(path.read_bytes(), path.name, strict=True)
                        failures.append(f"{group}/{path.name}: a strict reader should refuse unknown properties")
                    except Problem:
                        pass
            except Problem as problem:
                failures.append(f"{group}/{path.name}: {problem}")

    folder = FIXTURES / "entries" / "invalid"
    check("invalid: cases listed in expected.json", sorted(p.name for p in folder.iterdir()), sorted(expected["invalid"]))
    for case in sorted(p for p in folder.iterdir() if p.name in expected["invalid"]):
        (path,) = list(case.glob("*.json"))
        try:
            parse(path.read_bytes(), path.name)
            failures.append(f"invalid/{case.name}: should be refused")
        except Problem as problem:
            check(f"invalid/{case.name}", problem.code, expected["invalid"][case.name])

    tree = FIXTURES / "trees" / "crew"
    worktrees = [(name, str(tree / name)) for name in ("main", "feature-a", "feature-b", "feature-c")]
    check("trees/crew", json.loads(json.dumps(read_tree(worktrees))), expected["trees"]["crew"])
    return failures + docs_failures() + hostile_failures()


def docs_failures():
    """The examples a project's agents are taught from must be entries every reader accepts."""
    failures = []
    blocks = re.findall(r"^```json\n(.*?)\n```$", (ROOT / "docs" / "SHIP-LOG.md").read_text(), re.S | re.M)
    if len(blocks) != 2:
        failures.append(f"docs/SHIP-LOG.md: expected 2 JSON examples, found {len(blocks)}")
    for number, block in enumerate(blocks, 1):
        try:
            entry, _ = parse(block.encode(), None, strict=True)
            parse(block.encode(), entry["id"] + ".json", strict=True)
        except Problem as problem:
            failures.append(f"docs/SHIP-LOG.md example {number}: {problem}")
    return failures


def hostile_failures():
    """The same hostile folders the Swift tests build: links, oversize files, the file cap, deep nesting."""
    failures = []
    source = (FIXTURES / "entries" / "valid" / "20261203T100000Z-codex.json").read_text()

    def check(label, actual, wanted):
        if actual != wanted:
            failures.append(f"{label}: expected {wanted!r}, got {actual!r}")

    def codes(report):
        return [f["code"] for f in report["findings"]]

    with tempfile.TemporaryDirectory() as scratch:
        scratch = pathlib.Path(scratch)
        outside = scratch / "outside.json"
        outside.write_text(source)
        worktree = scratch / "w"
        log = worktree / ".agent-hub" / "log"
        log.mkdir(parents=True)
        (log / "20261203T100000Z-codex.json").symlink_to(outside)
        report = read_tree([("w", str(worktree))])
        check("a linked file is skipped", (report["entries"], codes(report)), ([], ["skipped-symlink"]))
        for child in log.iterdir():
            child.unlink()
        log.rmdir()
        log.symlink_to(scratch)
        report = read_tree([("w", str(worktree))])
        check("a linked folder is skipped", [(f["code"], f["file"]) for f in report["findings"]], [("skipped-symlink", ".agent-hub/log")])
        log.unlink()
        log.mkdir()
        (log / "20261203T100000Z-codex.json").write_bytes(bytes(MAX_BYTES + 1))
        check("an oversize file is reported", codes(read_tree([("w", str(worktree))])), ["too-large"])
        (log / "20261203T100000Z-codex.json").unlink()
        for hour in ("08", "09", "10"):
            entry_id = f"20261203T{hour}0000Z-codex"
            (log / f"{entry_id}.json").write_text(source.replace("20261203T100000Z-codex", entry_id).replace("2026-12-03T10:00:00Z", f"2026-12-03T{hour}:00:00Z"))
        report = read_tree([("w", str(worktree))], maximum=2)
        check("only the newest files are read past the cap",
              ([e["id"] for e in report["entries"]], [(f["code"], f["detail"]) for f in report["findings"]]),
              (["20261203T090000Z-codex", "20261203T100000Z-codex"], [("too-many-files", "1")]))
    try:
        parse(source.replace('"summary"', '"x-deep": ' + "[" * 70 + "]" * 70 + ',\n  "summary"').encode())
        failures.append("deeply nested extensions should be not-json")
    except Problem as problem:
        check("deeply nested extensions", problem.code, "not-json")
    try:
        parse(b'{"x-padding": "' + b"x" * MAX_BYTES + b'"}')
        failures.append("an oversize document should be refused")
    except Problem as problem:
        check("an oversize document", problem.code, "too-large")
    return failures


def validate(paths):
    problems = 0
    for argument in paths:
        path = pathlib.Path(argument)
        files = sorted(path.glob("*.json")) if path.is_dir() else [path]
        for file in files:
            try:
                parse(file.read_bytes(), file.name, strict=True)
                print(f"ok {file}")
            except (Problem, OSError) as problem:
                problems += 1
                print(f"{file}: {problem}")
    return problems


def main():
    if len(sys.argv) > 1:
        sys.exit(1 if validate(sys.argv[1:]) else 0)
    failures = fixture_failures()
    for failure in failures:
        print("MISMATCH", failure)
    if failures:
        sys.exit(1)
    print("ok ship-log fixtures")


if __name__ == "__main__":
    main()
