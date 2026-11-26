#!/usr/bin/env python3
"""Calibrate the Hub's hard-coded command rules against JEV, sending nothing but shapes.

A shell command's *shape* is what the rules look at: its program, subcommands and
the affixes of a script's name (test, check, build). This tool turns real commands
from local Claude Code and Codex session files into normalised shapes, asks JEV
what each shape was for, and reports where JEV and the rules disagree, so the
rules can be reviewed by a person. JEV is an independent second opinion, never
the rule.

What leaves the machine: only normalised shapes such as
    node <d>/x-test.mjs | tail -<n>
Paths become <d>/x with only check-like affixes kept, strings and numbers become
<s> and <n>, here-document bodies are removed, and only well-known program and
subcommand words survive. No code, output, file names, IDs or project names.

Modes (each writes only into a new private directory, mode 0700):
    --collect OUT      read transcripts, write shapes.json (and local-only raw.json)
    --run OUT          ask JEV about the shapes in OUT (needs --key-file)
    --report OUT       compare JEV's answers with a classifier file (local-only)

The key is read only through jev_telemetry_pilot.load_key (explicit key file with
owner-only permissions, or TYPESAFE_API_KEY); it is never printed or stored.
"""
import argparse
import collections
import glob
import hashlib
import json
import os
import random
import re
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import jev_telemetry_pilot as pilot  # noqa: E402

MODELS = pilot.MODELS
HARD_MAX_CALLS = 6000
HARD_MAX_USD = 5.0

PROGRAMS = set("""node nodejs npm npx pnpm pnpx yarn bun deno tsx ts-node python python3 pytest py.test pip pip3 uv ruby gem bundle rake rspec php composer go cargo rustc
swift swiftc xcodebuild xcrun make cmake ninja just task gradle gradlew mvn mvnw dotnet java javac kotlinc flutter dart mix elixir
git gh hg svn curl wget ssh scp rsync docker docker-compose podman kubectl helm terraform doctl aws gcloud az wrangler vercel netlify
rg grep egrep fgrep ag fd find ls cat sed awk head tail wc sort uniq cut tr tee xargs jq yq diff cmp stat file less more nl bat tree du df
cd pwd echo printf export env set unset source true false test sleep kill pkill ps lsof open which whereis mkdir touch cp mv rm ln chmod chown
bash sh zsh sudo time nohup timeout date uname hostname tar zip unzip gzip gunzip shasum md5 openssl base64
tsc vite vitest jest mocha eslint prettier playwright cypress tox nox ctest bats psql sqlite3 mysql redis-cli brew apt apt-get""".split())
SUBCOMMANDS = set("""run test tests build check verify validate lint format install add remove uninstall init start stop restart dev serve watch exec up down logs ps
status diff log show commit push pull checkout branch merge rebase fetch clone stash tag reset apply plan list get describe deploy publish release
migrate seed generate create delete update upgrade install-deps ci e2e unit integration smoke bench audit fix typecheck compile package clean
rev-parse ls-files grep blame worktree cherry-pick restore switch config version help""".split())
AFFIXES = set("test tests spec specs check checks verify validate e2e lint build smoke unit integration bench audit typecheck".split())


def skeleton_word(word, position):
    if word.startswith("-") and not re.fullmatch(r"-\d+", word):
        return word.split("=")[0] + ("=<s>" if "=" in word else "")
    if "://" in word:
        return "<url>"
    if re.fullmatch(r"[A-Z_][A-Z0-9_]*=.*", word):
        return word.split("=")[0] + "=<s>"
    if re.fullmatch(r"-?\d+(\.\d+)?", word):
        return "<n>"
    lower = word.lower()
    if position == 0 and lower.split("/")[-1] in PROGRAMS:
        return lower.split("/")[-1]
    if "/" in word or re.search(r"\.[A-Za-z0-9]{1,5}$", word) or word.startswith("~"):
        base = word.rstrip("/").split("/")[-1]
        stem, dot, ext = base.rpartition(".")
        if not dot:
            stem, ext = base, ""
        parts = [p if p.lower() in AFFIXES else "x" for p in re.split(r"([-_.])", stem) if p not in ("", )]
        compact = "".join(p if p in "-_." or p in AFFIXES else "x" for p in parts)
        compact = re.sub(r"x(?:[-_.]?x)+", "x", compact)
        shape = ("<d>/" if "/" in word else "") + (compact or "x") + (("." + ext.lower()) if ext and len(ext) <= 5 else "")
        return shape
    if ":" in word and not word.startswith("<"):
        return ":".join(p if p.lower() in AFFIXES or p.lower() in SUBCOMMANDS else "x" for p in word.split(":"))
    if lower in PROGRAMS or lower in SUBCOMMANDS or lower in AFFIXES:
        return lower
    return "<w>"


def split_heredocs(command):
    out, terminator = [], None
    for line in command.split("\n"):
        if terminator is not None:
            if line.strip() == terminator:
                terminator = None
            continue
        out.append(line)
        m = re.search(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", line)
        if m:
            terminator = m.group(1)
            out[-1] = line[: m.start()] + "<heredoc>"
    return "\n".join(out)


def skeleton(command):
    text = split_heredocs(command)[:4000]
    text = re.sub(r"\$\([^)]*\)|`[^`]*`", "<s>", text)
    text = re.sub(r"'[^']*'|\"[^\"]*\"", "<s>", text)
    pieces = re.split(r"(&&|\|\||[;|\n])", text)
    shaped = []
    for piece in pieces:
        if piece in ("&&", "||", ";", "|", "\n"):
            shaped.append(piece if piece != "\n" else ";")
            continue
        words = piece.split()
        if not words:
            continue
        shaped.append(" ".join(skeleton_word(w, i) if w != "<s>" and w != "<heredoc>" else w for i, w in enumerate(words)))
    result = " ".join(shaped)
    result = re.sub(r"\s+", " ", result).strip()
    return result[:400]


def collect_commands(claude_roots, codex_files, limit_per_source=400_000):
    found = collections.Counter()
    raw = {}
    def add(command, provider):
        if not command or len(command) > 20_000:
            return
        shape = skeleton(command)
        if len(shape) < 2:
            return
        key = (provider, shape)
        found[key] += 1
        raw.setdefault(key, command[:2000])
    for root in claude_roots:
        for path in glob.glob(os.path.join(root, "*.jsonl")):
            for line in open(path, errors="ignore"):
                if '"name":"Bash"' not in line or len(line) > 1_500_000:
                    continue
                try:
                    obj = json.loads(line)
                except ValueError:
                    continue
                for block in (obj.get("message") or {}).get("content") or []:
                    if isinstance(block, dict) and block.get("type") == "tool_use" and block.get("name") == "Bash":
                        add((block.get("input") or {}).get("command"), "claude")
    for path in codex_files:
        for line in open(path, errors="ignore"):
            if '"CommandExecution"' not in line or len(line) > 1_500_000:
                continue
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            item = ((obj.get("payload") or {}).get("item")) or {}
            command = item.get("command")
            if isinstance(command, list):
                command = command[2] if len(command) >= 3 and os.path.basename(command[0]) in ("bash", "zsh", "sh") else " ".join(command)
            add(command, "codex")
    return found, raw


def private_dir(path):
    p = Path(path)
    p.mkdir(mode=0o700)
    os.chmod(p, 0o700)
    return p


def write_private(path, value):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as handle:
        json.dump(value, handle, ensure_ascii=False, sort_keys=True, indent=1)


PURPOSES = {
    "runs_checks": "Runs an automated test, verification, validation, lint or health check whose pass or fail is the point of the command.",
    "builds": "Compiles, bundles or builds something, with no check of behaviour as the point.",
    "reads_or_searches": "Only reads, lists, searches or prints existing files or system state; changes nothing.",
    "edits_files": "Writes, patches or rewrites files, including through a script or here-document.",
    "version_control": "A git or similar version-control operation: status, diff, log, commit, push, branch.",
    "runs_app_or_script": "Starts or exercises an application, server or script for its effect, not as a check.",
    "installs_or_configures": "Installs dependencies, configures the environment or system, or manages processes and files in bulk.",
    "other": "None of the above is the dominant purpose, or the shape is too opaque to tell.",
}

INSTRUCTIONS = (
    "Decide what the whole shell command was for, from its normalised shape only. Identifiers were removed on purpose: "
    "<d> is a directory, <w> a word, <s> a string, <n> a number, x a name; words such as test, check, spec, verify, "
    "e2e, lint and build were kept because they matter. Judge the dominant purpose of the command as a whole. "
    "A command that edits files and then runs a check has two purposes: choose runs_checks only if the run of the check "
    "is clearly the point. Use other when unsure. Do not guess at hidden content."
)


def request(model, shape, provider):
    return {"model": model, "state": {"provider": provider, "shell_command_shape": shape},
            "questions": {"purpose": {"type": "choice", "instructions": INSTRUCTIONS, "criteria": PURPOSES}}}


def validate(raw, req):
    data = pilot.strict_json(raw)
    if not isinstance(data, dict) or data.get("model") != req["model"] or "answers" not in data:
        raise pilot.PilotError("response_shape")
    answer = data["answers"].get("purpose")
    if not isinstance(answer, dict) or answer.get("choice") not in PURPOSES:
        raise pilot.PilotError("response_answer")
    return answer, data.get("usage") or {}


def run_calls(out, key, jobs, workers, max_calls, max_usd):
    if len(jobs) > min(max_calls, HARD_MAX_CALLS):
        raise pilot.PilotError("plan_exceeds_call_budget")
    price = float(pilot.PRICE)
    spent, results, errors = [0.0], {}, collections.Counter()
    lock, stop = threading.Lock(), threading.Event()
    queue = list(enumerate(jobs))

    def worker():
        while not stop.is_set():
            with lock:
                if not queue:
                    return
                number, job = queue.pop()
                if spent[0] + price * 3000 > max_usd:
                    stop.set(); return
            req = request(job["model"], job["shape"], job["provider"])
            for attempt in range(4):
                try:
                    status, raw = pilot.transport(pilot.canonical(req), key)
                    if status == 429 or status >= 500:
                        time.sleep(2 ** attempt); continue
                    if status != 200:
                        raise pilot.PilotError(f"http_{status}")
                    answer, usage = validate(raw, req)
                    with lock:
                        spent[0] += price * (usage.get("input_tokens", 0) + usage.get("output_tokens", 0))
                        results[number] = {"model": job["model"], "shape": job["shape"], "provider": job["provider"], "choice": answer["choice"],
                                           "confidence": answer.get("confidence"), "probabilities": answer.get("probabilities")}
                    break
                except Exception as error:  # noqa: BLE001
                    with lock:
                        errors[str(error)[:60]] += 1
                    break
            time.sleep(0.05)

    threads = [threading.Thread(target=worker) for _ in range(workers)]
    for t in threads: t.start()
    for t in threads: t.join()
    return list(results.values()), dict(errors), spent[0]


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    modes = p.add_mutually_exclusive_group(required=True)
    modes.add_argument("--collect"); modes.add_argument("--run"); modes.add_argument("--report")
    p.add_argument("--claude-root", action="append", default=[], help="a ~/.claude/projects/<folder> directory (repeat)")
    p.add_argument("--codex-list", help="a file listing Codex rollout paths, one per line")
    p.add_argument("--limit", type=int, default=1500)
    p.add_argument("--key-file"); p.add_argument("--workers", type=int, default=4)
    p.add_argument("--max-calls", type=int, default=4000); p.add_argument("--max-usd", type=float, default=2.0)
    p.add_argument("--classifier", help="JSON {shape: category-or-null} produced locally from the raw commands")
    args = p.parse_args()

    if args.collect:
        codex = [l.strip() for l in open(args.codex_list)] if args.codex_list else []
        found, raw = collect_commands(args.claude_root, codex)
        ranked = sorted(found.items(), key=lambda kv: -kv[1])
        rng = random.Random(7)
        head, tail = ranked[: args.limit * 2 // 3], ranked[args.limit * 2 // 3:]
        chosen = head + rng.sample(tail, min(len(tail), args.limit - len(head)))
        out = private_dir(args.collect)
        write_private(out / "shapes.json", [{"provider": k[0], "shape": k[1], "count": c} for k, c in chosen])
        write_private(out / "raw-local-only.json", [{"provider": k[0], "shape": k[1], "command": raw[k]} for k, _ in chosen])
        print(f"collected {len(found)} distinct shapes; kept {len(chosen)} (counts {sum(c for _, c in chosen)} of {sum(found.values())} commands)")
    elif args.run:
        key = pilot.load_key(args.key_file)
        out = Path(args.run)
        shapes = json.load(open(out / "shapes.json"))
        jobs = [{"model": m, "shape": s["shape"], "provider": s["provider"]} for s in shapes for m in MODELS]
        results, errors, spent = run_calls(out, key, jobs, args.workers, args.max_calls, min(args.max_usd, HARD_MAX_USD))
        write_private(out / f"answers-{int(time.time())}.json", results)
        print(f"calls ok {len(results)} of {len(jobs)}; errors {errors}; estimated spend ${spent:.4f}")
    else:
        out = Path(args.report)
        answers = json.load(open(sorted(glob.glob(str(out / "answers-*.json")))[-1]))
        classifier = json.load(open(args.classifier))
        by_shape = collections.defaultdict(dict)
        for a in answers: by_shape[a["shape"]][a["model"]] = a
        counts = {s["shape"]: s["count"] for s in json.load(open(out / "shapes.json"))}
        both = [(s, m) for s, m in by_shape.items() if len(m) == 2]
        agree = sum(1 for s, m in both if m[MODELS[0]]["choice"] == m[MODELS[1]]["choice"])
        mapping = {"runs_checks": "tests", "reads_or_searches": "research", "version_control": "review"}
        table = collections.Counter(); disagreements = []
        for shape, m in both:
            if m[MODELS[0]]["choice"] != m[MODELS[1]]["choice"]:
                continue
            jev = m[MODELS[0]]["choice"]; rule = classifier.get(shape)
            expected = mapping.get(jev)
            verdict = "agree" if expected == rule or (expected is None and rule is None) else "differ"
            table[(jev, rule or "none", verdict)] += counts.get(shape, 1)
            if verdict == "differ" and jev in ("runs_checks",) or (verdict == "differ" and rule == "tests"):
                disagreements.append({"jev": jev, "rule": rule, "count": counts.get(shape, 1), "shape": shape,
                                      "confidence": round(min(m[MODELS[0]]["confidence"] or 0, m[MODELS[1]]["confidence"] or 0), 2)})
        disagreements.sort(key=lambda d: -d["count"])
        print(f"shapes answered by both models {len(both)}; the two models agree on {agree} ({agree / max(1, len(both)):.0%})")
        total = sum(table.values()); same = sum(v for (j, r, vd), v in table.items() if vd == "agree")
        print(f"weighted by how often each command ran: rules and JEV agree on {same / max(1, total):.1%} of {total} commands (where both models agree)")
        for (j, r, vd), v in sorted(table.items(), key=lambda kv: -kv[1])[:14]:
            print(f"  JEV {j:<22} rules {r:<9} {vd:<6} {v}")
        print("disagreements worth reading (check-like on one side):")
        for d in disagreements[:30]:
            print(f"  x{d['count']:<5} JEV={d['jev']:<18} rules={d['rule'] or 'none':<9} conf={d['confidence']}  {d['shape']}")


if __name__ == "__main__":
    main()
