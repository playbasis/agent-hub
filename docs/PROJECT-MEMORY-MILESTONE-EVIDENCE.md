# Linked work for a milestone

**Open decision evidence** is a separate, local link. It works when one
milestone and one visible decision share an exact project, plan path and
line, and due date, and the decision's approved source fingerprint still
matches. The source must contain that nonempty line. A title, nearby
session, or same file on a different line is not enough. **Back to
milestone** returns to the same row in the current project without
changing the time filter or the open decision disclosure.

This shared-plan link does not attach an agent session, count tokens,
prove delivery, or change a decision's status. The independent **Inspect
linked work** path below requires its own reviewed provider evidence.

In **Projects → Milestones**, **Inspect linked work** is shown when the
private profile explicitly approves a link for that milestone. The app does
not infer a chain from a title, a similar session identifier, or a nearby
timestamp. Neither a related link nor a matched result contributes tokens,
workstream credit, release readiness, or approval.

Add an optional `milestoneEvidenceLinks` array to the profile. A reference
names `id`, the exact `projectID` matching `memoryProjectID`,
`milestoneTitle`, `milestoneDue`, and two pins: `milestoneSource` and
`manifest`. Each pin is an absolute `path` with a `sha256` of the entire
reviewed file. The title, due date, and milestone source path must identify
one configured milestone. Both files must match their hashes when the
operator opens the link. Use small retained local files (1 MiB per pin),
not symlinks or credential locations.

The manifest is a JSON object of schema
[`project-memory-milestone-link/1`](../schemas/project-memory-milestone-link-v1.schema.json).
It repeats `id`, `projectID`, `milestoneTitle`, and `milestoneDue`, and
supplies `milestoneSourceSHA256`, `provider` (`codex` or `claude`),
and exact `nativeSessionID`. With no `toolResult` it is a **related
session only**. A full link also supplies:

```json
{
  "turnID": "<exact saved Hub turn ID>",
  "nativeItemID": "<provider's result item ID>",
  "callID": "<native call ID attached to the result>",
  "payloadSHA256": "<result digest as recorded by the Hub evidence adapter>",
  "output": {
    "path": "/absolute/local/retained/acceptance.json",
    "sha256": "<sha256 of the retained file>"
  },
  "outputKind": "acceptanceReceipt"
}
```

`outputKind` is `artifact` or `acceptanceReceipt`. This mapping is a
reviewed association to that artifact, not independent authentication of
its contents or a claim that the provider reports acceptance. Only create
it after inspecting the exact native result. A merged call/output record
without a distinct result identity is not silently accepted.

A matching session and turn open the existing drawer on the saved snapshot.
**Back** returns to the same Overview; **Forward** restores the same saved
turn and item selection. Switching projects discards the detail route.
When the result has not been loaded, is not present in the bounded page,
has a different digest, or is ambiguous, the chain stops. Opening the artifact
requires matching the native item ID, call ID, kind and digest, then
rechecking the current approval and output file pin. The action reveals
the local file in Finder; it does not process or execute it.
