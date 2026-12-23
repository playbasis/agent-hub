#!/usr/bin/env python3
"""List every name the Hub has to label, from the agents' own local records.

Reads Claude Code, Codex and Antigravity history on this Mac, read-only, and
collects tool names, record types, model IDs and usage field names. No prompts,
replies, commands, outputs or paths are kept, and nothing is sent anywhere.

    python3 -BI scripts/label_inventory.py --check [--home HOME]
"""
import argparse
import collections
import glob
import json
import os
import re
import sys
from pathlib import Path

MAX_LINE = 4_000_000
INNER_TOOL = re.compile(r"\btools\.([A-Za-z_][A-Za-z0-9_]*)\s*\(")
# `tools.x(` also appears in ordinary code with a variable named tools.
NOT_TOOLS = {"append", "map", "count", "click", "contains", "values", "most_common", "getAttribute", "update", "removeAll",
             "require_live_release_admission", "platform_image_reference", "untrusted_input"}
# Names a model wrote for a tool that does not exist.
INVENTED = {"untrusted_input"}
ITEM_TOOLS = ("CommandExecution", "FileChange", "McpToolCall", "DynamicToolCall", "CollabAgentToolCall", "WebSearch",
              "ImageView", "ImageGeneration", "Sleep", "EnteredReviewMode")


class Inventory:
    def __init__(self):
        self.counts = collections.defaultdict(collections.Counter)

    def seen(self, kind, provider, name, n=1):
        if isinstance(name, str) and name and len(name) <= 120:
            self.counts[kind][(provider, name)] += n

    def usage(self, provider, value, prefix=""):
        if not isinstance(value, dict):
            return
        for key, child in value.items():
            if isinstance(child, dict):
                self.usage(provider, child, prefix + key + ".")
            elif isinstance(child, (int, float)) and child:
                self.seen("usage_field", provider, prefix + key)


def opened(path):
    """Codex compresses older rollouts; most of its history is in them."""
    if not path.endswith(".zst"):
        return open(path, "rb")
    from compression import zstd  # Python 3.14; older versions report the file as unreadable
    return zstd.open(path, "rb")


def lines(path):
    with opened(path) as handle:
        for line in handle:
            if len(line) <= MAX_LINE:
                yield line


def claude(path, inv):
    if os.path.basename(path) == "journal.jsonl":  # workflow journals, which the Hub does not read
        return
    counted = set()
    for line in lines(path):
        try:
            root = json.loads(line)
        except ValueError:
            continue
        inv.seen("claude_record", "claude", root.get("type"))
        message = root.get("message")
        if root.get("type") != "assistant" or not isinstance(message, dict):
            continue
        model = message.get("model")
        identity = root.get("requestId") or message.get("id")
        if identity not in counted:
            counted.add(identity)
            inv.seen("model", "claude", model)
            inv.usage("claude", message.get("usage"))
        for block in message.get("content") or []:
            if isinstance(block, dict) and block.get("type") == "tool_use":
                inv.seen("tool", "claude", block.get("name"))


def codex(path, inv):
    wanted = (b'"item_completed"', b'"custom_tool_call"', b'"function_call"', b'"turn_context"', b'"token_count"',
              b'"token_usage_record"', b'"session_meta"', b'"web_search_call"', b'"local_shell_call"')
    for line in lines(path):
        if not any(marker in line[:600] for marker in wanted):
            continue
        try:
            root = json.loads(line)
        except ValueError:
            continue
        kind, payload = root.get("type"), root.get("payload")
        if not isinstance(payload, dict):
            continue
        inner = payload.get("type")
        if kind == "turn_context":
            inv.seen("model", "codex", payload.get("model"))
        elif kind == "token_usage_record":
            inv.seen("record", "codex", "token_usage_record")
            inv.usage("codex", payload.get("usage"))
        elif inner == "token_count":
            inv.usage("codex", (payload.get("info") or {}).get("last_token_usage"))
        elif inner == "item_completed":
            item = payload.get("item") or {}
            inv.seen("item", "codex", item.get("type"))
            if item.get("type") in ("McpToolCall", "DynamicToolCall", "CollabAgentToolCall"):
                inv.seen("tool", "codex", item.get("tool") or item.get("name"))
        elif inner in ("custom_tool_call", "function_call"):
            inv.seen("record", "codex", inner)
            name = payload.get("name")
            inv.seen("tool", "codex", name)
            script = payload.get("input") or payload.get("arguments") or ""
            if name == "exec" and isinstance(script, str):
                for tool in INNER_TOOL.findall(script):
                    if tool not in NOT_TOOLS:
                        inv.seen("wrapped_tool", "codex", tool)
        elif inner in ("web_search_call", "local_shell_call"):
            inv.seen("record", "codex", inner)


def antigravity(path, inv):
    for line in lines(path):
        try:
            root = json.loads(line)
        except ValueError:
            continue
        inv.seen("record", "antigravity", str(root.get("type")))
        for call in root.get("tool_calls") or []:
            if isinstance(call, dict):
                inv.seen("tool", "antigravity", call.get("name"))


FIXTURE = Path(__file__).resolve().parent.parent / "tests" / "fixtures" / "observed-labels.json"
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
KINDS = {"tools": ("tool", "wrapped_tool"), "models": ("model",), "usage_fields": ("usage_field",),
         "claude_records": ("claude_record",)}


def vocabulary(table):
    """The names the Hub has to label, without counts or anything private."""
    return {label: sorted({UUID.sub("<server>", row["name"]) if label == "tools" else row["name"] if label == "claude_records" else f"{row['provider']}:{row['name']}"
                           for kind in kinds for row in table.get(kind, [])
                           if not row["name"].endswith("_placeholder") and row["name"] != "<synthetic>" and row["name"] not in INVENTED})
            for label, kinds in KINDS.items()}


def unseen(table, fixture):
    return {label: sorted(set(names) - set(fixture.get(label, []))) for label, names in vocabulary(table).items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--check", action="store_true",
                        help="fail when local history holds a name the checked-in fixture lacks")
    parser.add_argument("--home", default=str(Path.home()))
    args = parser.parse_args()
    try:
        from compression import zstd  # noqa: F401
    except ImportError:
        print("note: this Python cannot read .zst files (3.14 can), so compressed Codex history is skipped")
    home, inv, files, failed = args.home, Inventory(), collections.Counter(), collections.Counter()
    sources = (
        ("claude", claude, [f"{home}/.claude/projects/**/*.jsonl"]),
        ("codex", codex, [f"{home}/.codex/{root}/**/*.jsonl{end}" for root in ("sessions", "archived_sessions") for end in ("", ".zst")]),
        ("antigravity", antigravity, [f"{home}/.gemini/{name}/brain/*/.system_generated/logs/transcript.jsonl"
                                      for name in ("antigravity", "antigravity-cli", "antigravity-ide")]),
    )
    for provider, read, patterns in sources:
        for pattern in patterns:
            for path in glob.glob(pattern, recursive=True):
                try:
                    read(path, inv)
                    files[provider] += 1
                except Exception:  # noqa: BLE001 - a damaged or unsupported file is counted, not fatal
                    failed[provider] += 1
    table = {kind: [{"provider": p, "name": n, "count": c} for (p, n), c in values.most_common()]
             for kind, values in inv.counts.items()}
    table["files"], table["unreadable"] = dict(files), dict(failed)
    print(f"files {dict(files)}; unreadable {dict(failed)}")
    for kind, values in table.items():
        if kind not in ("files", "unreadable"):
            print(f"  {kind}: {len(values)} distinct")
    if args.check:
        new = {k: v for k, v in unseen(table, json.load(open(FIXTURE))).items() if v}
        for label, names in new.items():
            print(f"unlabelled {label}: {', '.join(names)}")
        if new:
            sys.exit("Add each to tests/fixtures/observed-labels.json and give it a label (ToolCatalog, model, usage reader).")


if __name__ == "__main__":
    main()
