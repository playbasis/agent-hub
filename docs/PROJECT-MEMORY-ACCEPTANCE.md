# Project Memory: local validation

All bundled examples are fictional. Do not publish your operator profiles,
provider transcripts, correspondence, or local evidence database.

```sh
make check
python3 -BI scripts/prepare-project-memory-example.py /absolute/new-example-directory
```

After building, `sh scripts/check-public-checkpoint-preview.sh` exercises
the native Overview, Antigravity Sessions and saved quota with an invented
local history, a sandboxed preview and no provider credentials.

The generator refuses an existing destination. It creates a fictional
profile, deployment receipt, local demo plan, feed readback and discovery
receipt under the new directory. To inspect the example without changing
your saved profiles:

```sh
BRIDGE_PROJECT_PROFILES=/absolute/new-example-directory/profiles \
  swift run --package-path apps/MenuBar bridge overview \
  --project /absolute/new-example-directory/project
```

The example also includes a fictional operating handover. In Projects →
Overview, open **Read handover**, then inspect the recovery check. The
target is a plan; the green evidence state is scoped to its named source.

The recorded deployment, local demo, production promotion and partner
import are different claims. An empty additions list in a successful,
complete discovery run is zero; a missing receipt is not. Feed readback
reports published targets and does not establish partner import.

## Compare the Overview with original documents

Use the offline `scripts/project_memory_trial.py --help` workflow:
`freeze`, `check`, `audit-briefs`, `briefs-packet`, `overview-input`,
`record`, and `compare`. Pass frozen manifest fingerprints explicitly.
Assign a workflow per workstream before the first dated checkpoint;
serve the same approved source bytes to both arms as of each date.
Keep the rubric and report directory private. Brief packets reproduce
source bytes: they do not redact them or authorize disclosure.

For later checkpoints, supply the private `--previous-attempt` receipt.
Keep repeats and failed attempts. `compare` replays observations against
the frozen rubric and reports coverage, not only successful attempts.
No rehearsal or model-assisted run counts as human evidence.

The automated checks do not establish usability. For an uncoached
first visit, assess what is usable, delivered and worth checking at
30 seconds. By 90 seconds check recorded deployment, what the local
demo does not promise, one demonstrated unattended stage, and whether
the person opened a relevant source. Ask what they would verify next
and why.
