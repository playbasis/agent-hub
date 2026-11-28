#!/bin/sh
# Runnable demo of the local evidence gate, entirely on invented data and a
# temporary ledger. Nothing here touches your real outcome ledger, the network
# or any credential. It walks: claim -> target -> broken run -> a result for the
# right target but another build -> a result exported for another claim (refused)
# -> fixed build -> passing run -> another environment -> back to the broken build.
#
#   sh scripts/verification-demo.sh            (builds `bridge` first if needed)
#   BRIDGE_BIN=/path/to/bridge sh scripts/verification-demo.sh
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/verification-demo.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
LEDGER="$WORK/outcome-ledger.jsonl"

if [ -n "${BRIDGE_BIN:-}" ]; then
  BRIDGE="$BRIDGE_BIN"
else
  swift build --package-path "$ROOT/apps/MenuBar" --product bridge >/dev/null
  BRIDGE="$(swift build --package-path "$ROOT/apps/MenuBar" --product bridge --show-bin-path)/bridge"
fi

BROKEN="tree:sha256:$(printf 'broken-build' | shasum -a 256 | cut -d' ' -f1)"
FIXED="tree:sha256:$(printf 'fixed-build' | shasum -a 256 | cut -d' ' -f1)"
CHECK_NAME="Project A finishes after B opens"
CHECK_ID="ProjectOrderTests/testAFinishesAfterBOpens"

step() { printf '\n== %s\n' "$*"; }
verify() { "$BRIDGE" verify "$@" --ledger "$LEDGER"; }
fail() { printf 'DEMO FAILED: %s\n' "$*" >&2; exit 1; }

select_target() { # claim artifact -> prints the CLI's three lines
  verify target --claim "$1" --artifact "$2" --environment local --check "$CHECK_NAME" --identity "$CHECK_ID"
}

step "1. Make a claim"
CLAIM=$(verify claim --project /demo/order --title "A finishes after B opens" --criterion "Project A finishes after Project B opens")
echo "claim $CLAIM"

step "2. Set the target: the broken build, in local, with the named check"
TARGET_OUT=$(select_target "$CLAIM" "$BROKEN")
echo "$TARGET_OUT"
BROKEN_TARGET=$(echo "$TARGET_OUT" | awk '$1=="target"{print $2}')
VERSION=$(echo "$TARGET_OUT" | awk '$1=="criterion_version"{print $2}')
DIGEST=$(echo "$TARGET_OUT" | awk '$1=="criterion_digest"{print $2}')
[ -n "$BROKEN_TARGET" ] && [ -n "$VERSION" ] && [ -n "$DIGEST" ] || fail "the target output was not understood"

run_check() { # schedule target-id artifact environment
  python3 -I "$ROOT/scripts/verification-demo-check.py" --schedule "$1" --target-id "$2" --artifact "$3" --environment "$4" \
    --criterion-version "$VERSION" --criterion-digest "$DIGEST"
}

step "3. Run the check on the broken build (it fails) and import the result"
run_check broken "$BROKEN_TARGET" "$BROKEN" local >"$WORK/broken.json" || true
verify import --claim "$CLAIM" --input "$WORK/broken.json"

step "4. A pass for the right target that ran on ANOTHER build is kept, explained as 'Other build', and must not rescue it"
run_check fixed "$BROKEN_TARGET" "$FIXED" local >"$WORK/other-build.json"
verify import --claim "$CLAIM" --input "$WORK/other-build.json"

step "5. A result exported for ANOTHER claim is refused, never re-bound to this one"
CLAIM_B=$(verify claim --project /demo/order --title "A finishes after B opens (copy)" --criterion "Project A finishes after Project B opens")
TARGET_B_OUT=$(select_target "$CLAIM_B" "$BROKEN")
TARGET_B=$(echo "$TARGET_B_OUT" | awk '$1=="target"{print $2}')
[ "$TARGET_B" != "$BROKEN_TARGET" ] || fail "two claims share a target ID"
echo "claim B target $TARGET_B differs from claim A target $BROKEN_TARGET, though every other field is identical"
if verify import --claim "$CLAIM_B" --input "$WORK/broken.json"; then
  fail "claim A's result was imported into claim B"
fi
echo "(refused, as intended)"
verify show --claim "$CLAIM_B"

step "6. Select the fixed build as the target for claim A: nothing is proven for it yet"
FIXED_OUT=$(select_target "$CLAIM" "$FIXED")
FIXED_TARGET=$(echo "$FIXED_OUT" | awk '$1=="target"{print $2}')
verify show --claim "$CLAIM"

step "7. Run the check on the fixed build now, and import it: verified for that build and environment only"
echo "(The step 4 file is refused here: it names the earlier target, and evidence can't be retroactive.)"
run_check fixed "$FIXED_TARGET" "$FIXED" local >"$WORK/fixed.json"
verify import --claim "$CLAIM" --input "$WORK/fixed.json"

step "8. A pass reported for another environment doesn't count either"
run_check fixed "$FIXED_TARGET" "$FIXED" staging >"$WORK/staging.json"
verify import --claim "$CLAIM" --input "$WORK/staging.json"

step "9. Back to the broken build: its own failure stands again"
select_target "$CLAIM" "$BROKEN" >/dev/null
verify show --claim "$CLAIM"

printf '\nLedger lines written (append-only): %s\n' "$(wc -l <"$LEDGER" | tr -d ' ')"
