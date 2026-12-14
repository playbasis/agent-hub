import Foundation

/// The two texts a project needs to start a ship's log. `docs/SHIP-LOG.md`
/// carries both verbatim and a test keeps them equal; the README's examples are
/// validated as real entries.
public enum ShipLogGuide {
    /// Goes in AGENTS.md (CLAUDE.md can import it). Short on purpose: the format
    /// lives in the folder's README, which an agent reads before its first entry.
    public static let instructionSnippet = """
    ## Ship's log

    This project keeps a log of where work stands and why, in `.agent-hub/log/`: one small JSON file per entry. Read `.agent-hub/log/README.md` before you write your first entry.

    - **End of watch.** The last thing you do before your final answer on any task that changed something is to write an end of watch entry: what you did and verified, what is half done, what comes next, what you are unsure of. Do it even for a small finished task: the next session reads your latest entry, and an out-of-date one misleads it.
    - **Decision.** When you choose between real options, write a decision entry. Skip trivial choices.
    - **Hard to undo.** Such a choice is only proposed: write the entry, then stop and ask the user. Their answer becomes a new entry that resolves it.
    - Never edit or delete an entry; write a new one. Never put secrets, tokens, customer data or personal paths in one. The log is committed with the code.
    """

    /// Written to `.agent-hub/log/README.md` by `bridge shiplog init`.
    public static let directoryReadme = """
    # Ship's log

    Entries here say where work stands and why it went that way. Each is one JSON file named `<id>.json`. Write a new file; never edit or delete an old one. Anyone with this repository can read them, so leave out secrets, tokens, customer data and personal paths.

    Check what you wrote with `bridge shiplog check .agent-hub/log` or, from a checkout of the Agent Hub repository, `python3 scripts/check-ship-log.py .agent-hub/log`.

    ## Naming

    Get the time from `date -u +%Y-%m-%dT%H:%M:%SZ`. If it prints `2026-12-08T14:30:05Z`, then `at` is that text, the id is `20261208T143005Z-claude-code` (the time without dashes and colons, then your tool's name: `claude-code`, `codex`, `antigravity` or `human`) and the file is `20261208T143005Z-claude-code.json`. For a second entry in the same second, end the id with `-2`.

    ## End of watch

    Write one when you stop, finished or not. A list may be empty: that says there is nothing to report. Put something in `verified` only if you saw it happen, and say how.

    ```json
    {
      "schema": "ship-log/1",
      "id": "20261208T143005Z-claude-code",
      "type": "end-of-watch",
      "at": "2026-12-08T14:30:05Z",
      "author": {"agent": "claude-code", "model": "claude-sonnet-5-5"},
      "summary": "Reader and tests are done; the command is half wired.",
      "state": {"revision": "aaaa1111", "branch": "example/log", "uncommitted": 3},
      "done": ["Added the entry parser"],
      "verified": [{"what": "Parser tests pass", "how": "swift test --filter ShipLogTests, exit 0", "revision": "aaaa1111"}],
      "half_done": ["The show command prints entries but not findings"],
      "next": ["Wire findings into show", "Run make check"],
      "unsure": ["Whether findings belong on stderr"],
      "learned": ["Release builds hold the SwiftPM lock"]
    }
    ```

    ## Decision

    Write one when you choose between real options. `choice` is one of the option names, spelled the same. `reversible` says whether the choice can be undone cheaply and `undo` says how.

    ```json
    {
      "schema": "ship-log/1",
      "id": "20261208T150000Z-claude-code",
      "type": "decision",
      "at": "2026-12-08T15:00:00Z",
      "author": {"agent": "claude-code"},
      "summary": "Store each entry as its own file.",
      "status": "made",
      "decided_by": "agent",
      "options": [{"name": "One file per entry"}, {"name": "One file per day", "note": "Two writers on one day would collide"}],
      "choice": "One file per entry",
      "reasoning": "Separate files never collide and merge cleanly.",
      "reversible": true,
      "undo": "Concatenate the files into one per day."
    }
    ```

    You don't decide alone when a choice is hard to undo. Write it with `"status": "proposed"` and no `decided_by`, put your recommendation in `choice`, then stop and ask the user. When they answer, write a new decision with `"status": "made"`, `"decided_by": "captain"` and `"resolves"` set to the proposal's id. A decision that replaces an earlier one names it in `"supersedes"`.
    """
}
