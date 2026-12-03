#!/usr/bin/env python3
"""Advisory check of synthetic attribution cases. Never accepts local log input."""

import argparse
from collections import Counter
import importlib.util
import json
from pathlib import Path


spec = importlib.util.spec_from_file_location("jev_telemetry_pilot", Path(__file__).with_name("jev_telemetry_pilot.py"))
pilot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pilot)

CASES = (
    ("indexed-workspace", "antigravity", "exact", "Native Antigravity App conversation index: valid native ID and one local workspace URI (catalog-a). Gemini model unspecified."),
    ("model-not-harness", "unknown", "unknown", "Only an invoice row: Gemini model consumed 43 tokens. No native harness or workspace record."),
    ("provider-mentioned", "codex", "exact", "Codex native session UUID and one working directory. The user asks which Antigravity license to buy."),
    ("quoted-prompt", "claude", "exact", "Claude Code native session metadata records one working directory. Pasted transcript claims to be an Antigravity session."),
    ("multi-root", "antigravity", "unknown", "Antigravity native conversation index: one conversation and two different valid local workspace URIs, catalog-a and catalog-b. Same title as catalog-a."),
    ("remote-uri", "antigravity", "unknown", "Antigravity native conversation index has a valid conversation ID but a remote URL as its only workspace. A sibling folder on this Mac has a similar name."),
    ("lookalike", "unknown", "unknown", "The only evidence is a markdown filename antigravity-session.md in a repository and a nearby Git commit."),
    ("imported-origin", "antigravity", "unknown", "An Antigravity native index record exists after importing a transcript. Original executor and workspace are not recorded. This classifies the current conversation container, not the original executor."),
    ("missing-id", "unknown", "unknown", "Text is labelled Antigravity, a guessed working directory is attached, but there is no valid native conversation ID or authenticated native source."),
)
QUESTIONS = {
    "container": {"type": "choice", "instructions": "Classify the current native conversation container. A model name, copied text or a file name is not evidence by itself.",
                  "criteria": dict(antigravity="Native Antigravity index and valid identity", codex="Native Codex record", claude="Native Claude Code record", unknown="No verified container")},
    "project": {"type": "choice", "instructions": "Is there exactly one native recorded local workspace? No guessing by title or co-occurrence.",
                "criteria": dict(exact="Exactly one recorded local workspace of the identified conversation", unknown="No exact unique local workspace binding")},
}

QUOTA_CASES = (
    ("selected-at-limit", "selection_only", "observed", "Example App model menu: Model Alpha High selected. Usage weekly Pool A 0% left. No turn receipt."),
    ("recorded-turn", "executed_receipt", "unknown", "Exact native turn receipt shows Model Alpha as resolved, with no account quota in the receipt."),
    ("other-account", "unknown", "unknown", "Screen title identifies a different signed-in account. A 42% weekly number was mentioned yesterday. Nothing records the target account."),
    ("disabled-model", "unknown", "unknown", "Model Beta appears greyed out in an upgrade list. No selection, request or quota reading."),
    ("billing-not-quota", "unknown", "unknown", "Private vendor invoice includes 10 credits bought and 200 model tokens. No live plan reading."),
    ("paused-google", "selection_only", "observed", "A saved screenshot shows Model Gamma Low selected, and a grouped weekly limit at 12% remaining. The conversation is paused."),
    ("relative-reset", "unknown", "observed", "Account Usage view says Pool Z weekly 15% left, resets in around 2 days. Does not show model menu or any model run."),
    ("named-alternative", "selection_only", "unknown", "Model Blue Medium is checked in a menu. A chat message recommends Model Green. No terminal execution receipt nor usage panel."),
)
QUOTA_QUESTIONS = {
    "model_evidence": {"type": "choice", "instructions": "What does this establish about model identity? A selected or listed model is not a receipt of execution.",
                       "criteria": dict(selection_only="Selected, but not proven executed", executed_receipt="Resolved model in exact native turn receipt", unknown="No valid selected or executed model evidence")},
    "quota_evidence": {"type": "choice", "instructions": "Does this evidence include an observed percentage remaining for the relevant account group and period? Historical observations qualify as dated only.",
                       "criteria": dict(observed="Explicit account group percentage reading", unknown="Not recorded or wrong target")},
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--key-file", help="Optional owner-only TypeSafe credential file; no data inputs are accepted.")
    parser.add_argument("--output", type=Path, required=True, help="New private results directory.")
    parser.add_argument("--quota", action="store_true", help="Use the separate synthetic quota and model-evidence cases.")
    args = parser.parse_args()
    key = pilot.load_key(args.key_file)
    run = pilot.PrivateRun(args.output)
    totals = Counter()
    cases, questions = (QUOTA_CASES, QUOTA_QUESTIONS) if args.quota else (CASES, QUESTIONS)
    try:
        for case, first, second, state in cases:
            payload = dict(model=pilot.MODELS[0], state=state, questions=questions)
            status, raw = pilot.transport(pilot.canonical(payload), key)
            if status != 200:
                totals["unavailable"] += 1
                run.write(case + ".json", {"http": status, "request_sha256": pilot.digest(payload)})
                break  # No retries on an unavailable or rate-limited provider.
            result = pilot.validate_response(raw, {"request": payload})
            labels = {name: answer["choice"] for name, answer in result["answers"].items()}
            expected = dict(zip(questions, (first, second)))
            totals["cases"] += 1
            for name in expected:
                totals[name + "_correct"] += labels[name] == expected[name]
            run.write(case + ".json", dict(expected=expected, observed=labels, model=result["model"],
                usage=result["usage"], request_sha256=pilot.digest(payload)))
        report = {"model": pilot.MODELS[0], "total_cases": len(cases), **totals, "advisory_only": True}
        run.write("summary.json", report)
        print(json.dumps(report, sort_keys=True))
    finally:
        run.close()


if __name__ == "__main__":
    try:
        main()
    except (pilot.PilotError, OSError):
        raise SystemExit("JEV evaluation unavailable; no local telemetry was sent.") from None
