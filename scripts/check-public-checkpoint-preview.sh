#!/bin/sh
# Exercise an already-built debug Hub using only generated example data.
# Usage: sh scripts/check-public-checkpoint-preview.sh [debug-binary-directory]
# Keeps the synthetic captures and diagnostic logs in the printed owner-only directory.
set -eu
umask 077
unset CDPATH
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
fail() { printf 'checkpoint preview: %s\n' "$*" >&2; exit 1; }

[ "$(/usr/bin/uname -s)" = Darwin ] || fail "macOS only"
[ "$#" -le 1 ] || fail "expected at most one debug binary directory"
BIN_DIR=$(cd -- "${1:-$ROOT/apps/MenuBar/.build/debug}" && pwd -P) ||
    fail "run make check first, or pass the directory containing the two debug executables"
CLI="$BIN_DIR/bridge"
APP="$BIN_DIR/ClaudeCodexBridgeMenuBar"
[ -x "$CLI" ] && [ -x "$APP" ] || fail "missing debug executables; run make check first"

# Foundation can turn a temporary home under /private/tmp into the /tmp
# symlink. Use a physical path so the adapters' no-symlink check still runs.
SYNTHETIC_ROOT=$(cd -- "/Users/"Shared && pwd -P)
WORK=$(/usr/bin/mktemp -d "$SYNTHETIC_ROOT/agent-hub-public-checkpoint.XXXXXXXX")
printf 'Synthetic preview artifacts: %s\n' "$WORK"
SAFE_HOME="$WORK/home"
PROJECT="$WORK/example/project"
PROFILES="$WORK/example/profiles"
/bin/mkdir -p "$SAFE_HOME"
REAL_HOME=$(cd -- "$HOME" && pwd -P)

# Provide the two executable files and their resource directory, not the
# checkout, to the app. Both processes also get an invented home and no keys.
/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$SAFE_HOME" LC_ALL=C \
    /usr/bin/python3 -BI "$ROOT/scripts/prepare-project-memory-example.py" "$WORK/example"
/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$SAFE_HOME" LC_ALL=C \
    /usr/bin/python3 -BI - "$WORK" "$REAL_HOME" "$BIN_DIR" "$PROJECT" <<'PY'
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import sqlite3
import sys

work, real_home, binaries, project = map(Path, sys.argv[1:])
home = work / "home"
root = home / ".gemini" / "antigravity"
identifier = "6dc9b85e-d412-48ba-8a3e-8f17cb9240b5"  # Synthetic, never taken from an account.
transcript = root / "brain" / identifier / ".system_generated" / "logs" / "transcript.jsonl"
transcript.parent.mkdir(parents=True)
now = datetime.now(timezone.utc).replace(microsecond=0)

def at(seconds_ago):
    return (now - timedelta(seconds=seconds_ago)).isoformat().replace("+00:00", "Z")

model = "example-antigravity-high"
with sqlite3.connect(root / "conversation_summaries.db") as db:
    db.execute("""CREATE TABLE conversation_summaries (
        conversation_id TEXT, title TEXT, step_count INTEGER, last_modified_time TEXT,
        workspace_uris TEXT, parent_conversation_id TEXT, last_user_input_time TEXT)""")
    db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?,?,?,?)",
               (identifier, "Fictional workspace review", 17, at(120),
                json.dumps([project.as_uri()]), None, at(500)))

rows = [
    dict(step_index=0, created_at=at(500), type="USER_INPUT", status="DONE",
         source="USER_EXPLICIT", text="PUBLIC-SMOKE-IGNORED-PAYLOAD"),
    *[dict(step_index=index, created_at=at(500-index*100), type="PLANNER_RESPONSE", status="DONE",
           source="MODEL", model=model, input_tokens=90, output_tokens=11, cache_read_tokens=31,
           tool_calls=[dict(name="read_file", args=dict(path="PUBLIC-SMOKE-IGNORED-PAYLOAD"))])
      for index in range(1, 4)]
]
transcript.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
quota = home / "Library" / "Application Support" / "ClaudeCodexBridge" / "antigravity-quota-observation.json"
quota.parent.mkdir(parents=True)
quota.write_text(json.dumps(dict(
    schema="antigravity-quota-observation/1", observedAt=at(90*86400), plan="Fictional plan",
    modelGroup="Example group", remainingPercent=37, period="weekly", resetShown="2d 4h",
    selectedModel="Fictional selected model", selectedEffort="High")), encoding="utf-8")

rule = lambda image, required, forbidden=(): dict(image=image, required=required, forbidden=forbidden)
# Exercise the original optional-field-absent path as well as the handover.
profile = json.loads((work / "example/profiles/field-notes.json").read_text())
profile.pop("handover")
legacy_profiles = work / "without-handover"
legacy_profiles.mkdir(mode=0o700)
(legacy_profiles / "field-notes.json").write_text(json.dumps(profile), encoding="utf-8")
(work / "visible.json").write_text(json.dumps([
    rule("handover.png", ["Operating handover", "Read handover", "Conditional target", "Resuming work", "Copy resumption summary"]),
    rule("project-memory.png", ["Field Notes", "Search walkthrough", "3 target revisions", "Actual imports unknown"]),
    rule("bridge.png", ["Field Notes", "Captain’s Brief", "What needs you", "Who last worked here"]),
    # A step-only provider previously trapped inside Charts on the 24h Overview.
    rule("antigravity-overview.png", ["Overview", "Model steps per hour", "Antigravity"]),
    rule("antigravity-agents.png", ["Agents", "with transcript detail", "3 tool requests", "output tokens", "response span", "Inspection"],
         ["PUBLIC-SMOKE-IGNORED-PAYLOAD", "Tool timing unavailable"]),
    rule("antigravity-sessions.png", ["Antigravity", "Fictional workspace review", model, "3 model steps"],
         ["PUBLIC-SMOKE-IGNORED-PAYLOAD"]),
    rule("antigravity-quota.png", ["Google Antigravity", "Fictional plan", "37% left at capture",
                                  "Manual weekly reading", "Reset passed", "Not live", "Fictional selected model"]),
]), encoding="utf-8")

# json.dumps safely escapes literal paths for the sandbox language.
quote = lambda path: json.dumps(str(path))
(work / "preview.sb").write_text("\n".join([
    "(version 1)", "(allow default)", "(deny network*)",
    f"(deny file-read* (subpath {quote(real_home)}))",
    "(deny file-read* (subpath \"/Users\"))",
    # Descriptor-based receipt reads open each ancestor by name. Permit
    # these two directory nodes, never the real home or its contents.
    "(allow file-read* (literal \"/Users\"))",
    f"(allow file-read* (literal {quote(work.parent)}))",
    f"(allow file-read* (subpath {quote(binaries)}))",
    f"(allow file-read* (subpath {quote(work)}))",
    "(deny file-write*)",
    f"(allow file-write* (subpath {quote(work)}))",
]) + "\n", encoding="utf-8")
PY

# Run by absolute path with a clean environment and a physical, isolated
# home. CFFIXED_USER_HOME is needed for Foundation's home lookup on macOS.
isolated() {
    /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$SAFE_HOME" CFFIXED_USER_HOME="$SAFE_HOME" \
        TMPDIR="$WORK/" TZ=UTC LC_ALL=C "$@"
}
if isolated /usr/bin/sandbox-exec -f "$WORK/preview.sb" /bin/ls "$REAL_HOME/Library" >/dev/null 2>&1; then
    fail "the sandbox did not block the real home"
fi
isolated /usr/bin/sandbox-exec -f "$WORK/preview.sb" /bin/ls "$SAFE_HOME" >/dev/null ||
    fail "the sandbox cannot read the fictional home"

isolated /usr/bin/sandbox-exec -f "$WORK/preview.sb" "$CLI" activity antigravity > "$WORK/activity.json" ||
    fail "the isolated CLI could not read the synthetic Antigravity index"
isolated /usr/bin/python3 -BI - "$WORK/activity.json" "$PROJECT" <<'PY'
import json, sys

with open(sys.argv[1], encoding="utf-8") as stream:
    raw = stream.read()
assert "PUBLIC-SMOKE-IGNORED-PAYLOAD" not in raw
overview = json.loads(raw)
session, = overview["sessions"]
assert session["provider"] == "antigravity" and session["projectPath"] == sys.argv[2]
assert session["nativeTrajectorySteps"] == 17
turn, = session["turns"]
assert len(turn["modelSteps"]) == 3 and turn["toolCount"] == 3
assert all(s["model"] == "example-antigravity-high" for s in turn["modelSteps"])
assert all(s["usage"].get("total") is None for s in turn["modelSteps"])
print("ok synthetic Antigravity attribution and usage boundaries")
PY

capture() {
    name=$1
    page=$2
    isolated /usr/bin/env BRIDGE_UI_PREVIEW=1 BRIDGE_GOAL_REPLAY_PREVIEW=1 BRIDGE_REPORTS_PREVIEW=1 \
        BRIDGE_REPORTS_SECTION="$page" BRIDGE_REPORTS_SIZE=1600x1340 BRIDGE_UI_SNAPSHOT_DELAY=8 BRIDGE_NONINTERACTIVE_CAPTURE=1 \
        BRIDGE_REPORTS_PERIOD="${4:-7 days}" BRIDGE_PREVIEW_ANTIGRAVITY="${5:-0}" \
        BRIDGE_PROJECT_PROFILES="${3:-$PROFILES}" BRIDGE_RESUME_PROJECT="$PROJECT" \
        BRIDGE_REFRESH_FIXTURE="$WORK/activity.json" BRIDGE_REPORTS_SNAPSHOT="$WORK/$name.png" \
        /usr/bin/perl -e 'alarm shift; exec @ARGV' 30 /usr/bin/sandbox-exec -f "$WORK/preview.sb" \
        "$APP" -AppleLocale en_US -AppleLanguages '(en)' > "$WORK/$name.log" 2>&1 ||
        fail "could not render $name; see the synthetic log"
    [ -s "$WORK/$name.png" ] || fail "no capture for $name"
}
capture project-memory 'Project Overview' "$WORK/without-handover"
capture handover 'Project Overview'
capture bridge 'Bridge'
capture antigravity-overview Overview "$PROFILES" "24 hours"
capture antigravity-agents Agents "$PROFILES" "24 hours" 1
capture antigravity-sessions Sessions
capture antigravity-quota Accounts
isolated /usr/bin/swift "$ROOT/scripts/check-dated-replay-captures.swift" "$WORK" "$WORK/visible.json"

# Exercise each command in a fresh, isolated process. Use the fictional
# metadata above as the initial index, with its responses only in overview.txt.
isolated /usr/bin/python3 -BI - "$WORK" "$CLI" <<'PY'
from pathlib import Path
import json, sqlite3, subprocess, sys
work, cli = map(Path, sys.argv[1:])
home = work / "home"
example = json.loads((work / "activity.json").read_bytes())
session, = example["sessions"]
assert session["nativeID"] == "6dc9b85e-d412-48ba-8a3e-8f17cb9240b5"
directory = home / ".gemini/antigravity/brain" / session["nativeID"] / ".system_generated/logs"
(directory / "transcript.jsonl").rename(directory / "overview.txt")
session.update(turns=[], source="antigravity-summary-index/1")
db_file = home / "Library/Application Support/ClaudeCodexBridge/activity.sqlite"
db_file.touch(mode=0o600, exist_ok=False)
db = sqlite3.connect(db_file)
db.executescript("""
CREATE TABLE activity_meta(key TEXT PRIMARY KEY, payload BLOB);
CREATE TABLE activity_sessions(id TEXT PRIMARY KEY, updated REAL, payload BLOB);
CREATE TABLE activity_turns(session_id TEXT, id TEXT, event_time REAL, payload BLOB, PRIMARY KEY(session_id,id));
""")
db.execute("INSERT INTO activity_meta VALUES('last-refresh',?)", (json.dumps(example["generatedAt"]).encode(),))
db.execute("INSERT INTO activity_sessions VALUES(?,1,?)", (session["id"], json.dumps(session).encode()))
db.commit()
db.close()

def check(*args, ok=True):
    result = subprocess.run(["/usr/bin/sandbox-exec", "-f", work / "preview.sb", cli, "history", *args, "--json"],
                            cwd=work, stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
    assert (result.returncode == 0) == ok, args[0]
    assert b"PUBLIC-SMOKE-IGNORED-PAYLOAD" not in result.stdout
    if ok:
        return json.loads(result.stdout)

before = check("coverage", "--provider", "antigravity")
plan = check("scan", "--provider", "antigravity")
assert plan["additions"]["responses"] == 3 and plan["additions"]["requests"] == 3
assert check("preview", "--plan", plan["id"]) == plan
apply = ("apply", "--plan", plan["id"])
check(*apply, ok=False)
assert check("receipts") == []
receipt = check(*apply, "--confirm")
assert check(*apply, "--confirm") == receipt
assert check("scan", "--provider", "antigravity")["additions"]["responses"] == 0
undo = ("undo", "--receipt", receipt["id"])
check(*undo, ok=False)
assert check(*undo, "--confirm")["undoOf"] == receipt["id"]
assert check("coverage", "--provider", "antigravity") == before
assert len(check("receipts")) == 2
print("ok isolated legacy scan, preview, explicit apply, replay, receipts, undo")
PY
