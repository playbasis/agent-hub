# Codex compatibility

Run `apps/MenuBar/.build/debug/bridge codex` after a debug build to inspect
the client the Hub can use, locally listed models, known rate coverage and
feature flags. This starts no model turn. A listed model does not guarantee
account access. GPT-6 and later prefer the bundled desktop client when the
configured command is the default. An explicit executable still wins.

## What changed with Codex 0.177

The app server can return the original JSONL path for an archived rollout.
The Hub reads a present plain file first and checks for its Zstandard sibling
only when absent. It streams the observed single-frame format with a declared
size, an 8 MiB decoder window limit and a 2 GiB output limit. It never writes
decompressed transcripts to disk. The dependency is pinned in the Swift
package and linked into the app and CLI at build time.

The collector asks for all model providers. It separately rotates pages for
interactive owners, attached conversations and spawned descendants. A side
chat is not automatically an agent. Older clients may expose less history.
Paging is bounded to 90 sessions per pass. A missing or partial read is
reported as incomplete and cannot clear previously observed turns.
Unlisted or explicitly archived conversations are not automatically restored.
Project analysis can read a partial prefix of large compressed files. The
post-run lookup skips compressed files over its 8 MiB limit.

## Interpreting the numbers

Models can show a model associated with a turn even when an individual
usage event does not identify its model. Token History leaves that breakdown
unclassified. The backend field distinguishes OpenAI, Azure and other
recorded providers without storing custom endpoint names. Older records may
have no backend information. Estimates use dated catalog rates, not a bill.

Use `make check`, then `python3 -BI scripts/check-isolated-tests.py` on
macOS. The second command runs the compiled suites without access to your
Hub or provider data. Tests use invented examples, not a subscription or
a decision-model API key.
