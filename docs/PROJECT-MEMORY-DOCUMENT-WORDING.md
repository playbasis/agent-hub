# Decision document wording

On the Overview, **Document wording** inspects exact approved Markdown or
plain-text lines for one decision. It shows physical line locations and
advisory wording labels: proposal, observation, decision wording, or
quotation. A label does not establish a fact or an authorized decision.
The inspector does not return the source text, index it, send it to a
model, or write the register. A reported speaker, where configured, is
not authenticated identity.

An existing decision reference is eligible only when its profile binds it
to the exact project and unique decision key, pins the file by SHA-256,
and specifies a line. That approves **that line only**; it does not approve
the entire document or the surrounding excerpt. Structured JSON receipts
keep their dedicated readback adapters.

To explicitly approve a range, add a `documentApprovals` entry to the
private project profile:

```json
{
  "id": "local-demo-notes",
  "decisionKey": "search-demo",
  "path": "/absolute/local/review/notes.md",
  "sha256": "<whole-file SHA-256 in lowercase hex>",
  "firstLine": 18,
  "lastLine": 31,
  "reportedSpeaker": "reviewer"
}
```

`reportedSpeaker` is optional. Use `author`, `operatorNote`, `reviewer`,
or `assistant` only for a range with that recorded attribution. The source
must be a small local UTF-8 file without symlink components, and the range
must be within the document (maximum 256 lines). Conflicting pins for the
same path are not treated as interchangeable.

Each click inspects up to 24 approved lines. Empty pages still advance.
The next page rechecks the whole-file pin and the original decision and
range. Edits anywhere in the file invalidate the approval, even outside
the selected range. Prior lines are visited for syntax only, so a selected
line inside an earlier code fence or comment is not classified as prose.
The scanner also skips front matter, familiar secret patterns, indented
and list-nested code fences, and common raw HTML blocks. It masks inline
code and links before labeling, and keeps ambiguous Markdown quote
continuations as quotations. It does not run wording classification on
the earlier lines used for delimiter context.

Kept locations are 1-based physical line numbers and zero-based byte offsets
in the approved file. Revealing the document in Finder rechecks the pin
and decision first. A file opened later in another editor may have changed.
The labels are conservative heuristics, not a complete Markdown parser or
secret detector. The scope and approval choices are deterministic; there
is no JEV or other provider call in the inspection.
