"""Validate an original-document chain against frozen checkpoint evidence.

The caller supplies the already-pinned input mapping and checkpoint; this
function performs no I/O and does not establish the provenance of the bytes.
"""

from datetime import date, datetime
import re


def _instant(value):
    if not isinstance(value, str) or not re.fullmatch(
        r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})", value
    ):
        raise ValueError("Expected an offset-bearing timestamp")
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise ValueError("Invalid timestamp") from None


def original_chain(inputs, checkpoint, project_zone=None):
    """Return ordered original brief-to-evidence mappings, or raise ValueError.

    Brief order is preserved. Identity is exact SHA-256 byte identity, not a
    semantic claim that the document is contemporaneous or complete. Calendar
    dates use the study's named timezone when provided.
    """
    try:
        briefs = checkpoint["arms"]["briefs"]
        evidence = checkpoint["evidence"]
        cutoff = _instant(checkpoint["as_of"])
        if (not isinstance(briefs, list) or not briefs or
                not isinstance(evidence, list) or not evidence or
                len(set(briefs)) != len(briefs) or len(set(evidence)) != len(evidence)):
            raise ValueError("Missing or repeated chain entries")
        if len(briefs) != len(evidence):
            raise ValueError("Brief and evidence coverage differs")

        def digest(item):
            value = item["sha256"]
            if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value):
                raise ValueError("Invalid frozen digest")
            return value

        excluded = {digest(item) for item in inputs.values()
                    if item["kind"] in {"rubric", "profile", "activity", "register", "binary"}}
        by_digest = {}
        for key in evidence:
            item = inputs[key]
            if item["kind"] != "evidence":
                raise ValueError("Expected evidence")
            sha = digest(item)
            if sha in excluded or sha in by_digest:
                raise ValueError("Aliased or ambiguous evidence digest")
            available = _instant(item["available_at"])
            effective_text = item["effective_on"]
            if not isinstance(effective_text, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", effective_text):
                raise ValueError("Invalid effective date")
            effective = date.fromisoformat(effective_text)
            if (item["basis"] not in ("observation", "plan") or
                    not isinstance(item["scope"], str) or not item["scope"] or
                    available > cutoff or
                    (item["basis"] == "observation" and effective > (
                        available.astimezone(project_zone).date() if project_zone else available.date()))):
                raise ValueError("Invalid evidence scope or cutoff")
            by_digest[sha] = (key, item)

        result, seen = [], set()
        for key in briefs:
            item = inputs[key]
            if item["kind"] != "brief":
                raise ValueError("Expected brief document")
            sha = digest(item)
            if sha in excluded or sha in seen or sha not in by_digest:
                raise ValueError("Aliased, ambiguous, or unmatched brief digest")
            seen.add(sha)
            evidence_id, source = by_digest[sha]
            result.append({"document_id": key, "evidence_id": evidence_id, "sha256": sha,
                           **{name: source[name] for name in ("scope", "basis", "effective_on", "available_at")}})
        if seen != set(by_digest):
            raise ValueError("Brief and evidence coverage differs")
        return result
    except (KeyError, TypeError, AttributeError) as exc:
        raise ValueError("Malformed original source chain") from exc
