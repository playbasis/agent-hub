#!/usr/bin/env python3
"""Run the compiled macOS XCTest suites without access to the operator's Hub or provider data.

Run `make check` first. Then run `python3 -BI scripts/check-isolated-tests.py`.
SwiftPM applies its own sandbox to package manifests and cannot nest that
sandbox inside this one. Here we exercise the already-built XCTest bundles
directly, with no opt-in probe variables, provider credentials or live fixtures.
"""
import argparse
import json
import os
from pathlib import Path
import pwd
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SUITES = (("packages/WorkspaceContracts", "WorkspaceContractsPackageTests"),
          ("apps/MenuBar", "ClaudeCodexBridgePackageTests"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preflight-only", action="store_true", help="test the sandbox, without running XCTest")
    args = parser.parse_args()
    if sys.platform != "darwin" or not Path("/usr/bin/sandbox-exec").is_file():
        sys.exit("Requires macOS sandbox-exec; refusing to run unprotected.")
    runner = subprocess.check_output(["/usr/bin/xcrun", "--find", "xctest"], text=True).strip()
    account = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve(strict=True)
    protected = ("Library/Application Support/ClaudeCodexBridge", "Library/Logs/ClaudeCodexBridge",
                 ".codex", ".claude", ".claude.json", ".gemini", ".grok", ".ssh")
    # Resolve actual roots, not HOME or any provider environment override.
    with tempfile.TemporaryDirectory(prefix="hub-isolated-check-") as directory:
        tmp = Path(directory).resolve()
        fake = tmp / "account"
        fake.mkdir(mode=0o700)
        canary = tmp / "blocked"
        canary.mkdir(mode=0o700)
        (canary / "marker").touch()
        deny = {canary}
        for name in protected:
            path = account / name
            deny.update((path, path.resolve()))
        rules = ["(version 1)", "(allow default)"]
        for path in sorted(deny):
            quoted = json.dumps(str(path), ensure_ascii=False)
            rules.append(f"(deny file-read* file-write* (subpath {quoted}))")
        # The suite includes local HTTP and application-server fixtures.
        rules.extend(['(deny network-outbound (remote ip "*:*"))',
                      '(allow network-outbound (remote ip "localhost:*"))'])
        sandbox = ["/usr/bin/sandbox-exec", "-p", "\n".join(rules)]
        env = {"PATH": os.pathsep.join(p for p in os.get_exec_path() if p.startswith("/")),
               "CFFIXED_USER_HOME": str(fake), "TMPDIR": str(tmp) + "/", "LANG": "en_US.UTF-8",
               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
        # Prove a deny actually worked, rather than mistaking a missing file,
        # a broken sandbox, or an inaccessible compiler for successful isolation.
        subprocess.run([*sandbox, "/bin/ls", "-d", str(fake)], env=env, check=True, stdout=subprocess.DEVNULL)
        for command in (["/bin/cat", str(canary / "marker")], ["/usr/bin/touch", str(canary / "new")]):
            result = subprocess.run([*sandbox, *command], env=env, capture_output=True)
            if result.returncode == 0 or b"Operation not permitted" not in result.stderr:
                sys.exit("Could not verify read/write denial. Refusing to launch XCTest.")
        print("Verified sandbox read/write denial; Hub logs, Hub support and native provider stores excluded.", flush=True)
        if args.preflight_only:
            return
        for directory, name in SUITES:
            package = ROOT / directory
            bundle = package / ".build" / "debug" / (name + ".xctest")
            if not bundle.is_dir():
                sys.exit(f"Missing {name}. Run make check first.")
            print("Running isolated " + name, flush=True)
            subprocess.run([*sandbox, runner, str(bundle.resolve(strict=True))], cwd=package, env=env, check=True)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as failure:
        sys.exit(f"Isolated check failed with exit status {failure.returncode}")
