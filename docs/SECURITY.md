# Security notes

## Protected assets

- Source code and uncommitted work in the selected project
- Claude and Codex credentials managed by their own CLIs
- Prompts, tool traces, decision logs, and the bridge bearer token

## Primary threats

- A local process forging events or control requests
- Prompt injection causing unsafe tool behavior
- A malformed meta-model decision causing uncontrolled execution
- Shell injection through prompts, paths, or hook payloads
- Infinite agent ping-pong consuming quota
- Secrets copied into logs or a remote meta-model request

## Controls

- The optional Team Chat Gemini API key is independent of the active
  coordinator and stored in an owner-only file. The catalog is refreshed
  explicitly, redirects are refused, and model selection is not evidence
  of execution. A Team Chat call sends room context to the selected provider.
  Local Antigravity reporting does not use this key or start a model.
- Keep ship's-log entries free of private data: they are files in your
  checkout and can be committed. A commit review decision instead goes in
  the Hub's private ledger. The app does not write ship's-log entries.

- Loopback binding plus token authentication; the server refuses to start if
  `server.host` names anything but `127.0.0.1`, `::1` or `localhost`
- The app and CLI never send the token. Each request carries an HMAC of the
  method, target, body and time, which works once and expires after a minute,
  so a program that takes the port while the Hub is closed gets nothing it can
  reuse. It can still read the request bodies sent to it.
- Claude Code hooks can't sign, so they carry a separate token accepted only for
  hook events. Run `bridge install-hooks` again to replace hooks installed
  earlier, which carry the full token. The server still accepts the full token
  as a bearer for scripts.
- `0600` configuration and local hook settings
- Argument-array subprocess execution; prompts use stdin
- Strict event/decision validation and bounded payload sizes
- Workspace-scoped default agent permissions
- Managed Claude safe mode and managed Codex user-config isolation
- Folder-silent startup with lazy, explicit project attachment on Resume
- Session deadline, subprocess timeout, dispatch lock, and event deduplication
- Local deterministic classifier by default
- Redaction of bearer tokens and common credential-shaped fields in logs
- Plan usage is obtained by invoking the signed-in provider CLIs; the bridge
  never reads `~/.codex/auth.json` or Claude OAuth files.
  Refresh is user-initiated and runs from app-owned Application Support
- Remote coordinator keys are accepted only by the authenticated loopback
  control plane or an explicit environment variable. Durable keys are stored
  in a separate mode-`0600` Application Support credential file, never in
  `config.json`, logs, decision records, proof artifacts, or agent prompts.
  This avoids recurring login-Keychain dialogs for ad-hoc development
  signatures; a Developer ID build should restore a stable Keychain adapter
- Every routing record includes coordinator identity and fallback state, so a
  rules fallback cannot be misrepresented as a Gemini-coordinated decision

## Residual risk

Workspace-scoped agents can still damage files inside the selected repository.
Use version control, review diffs, and begin with a disposable project. Local
malware running as the same macOS user can usually read user-owned configuration
and should be considered outside the protection offered by a loopback token.
A project intentionally located in Desktop, Documents, or Downloads can still
produce a legitimate macOS Files & Folders prompt when the user starts or
resumes work in that project.
