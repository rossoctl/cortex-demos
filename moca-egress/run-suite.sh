#!/bin/sh
# run-suite.sh -- run moca's own egress conformance suite against a Cortex hostegress build.
#
# This is what Cortex CI's `moca egress conformance (hostegress)` job runs
# (.github/workflows/ci.yaml in the cortex repo, "moca-conformance"), on a laptop:
# build cortex-hostegress from a cortex checkout, build moca's moca-egress-conformance
# runner from the commit pinned in that checkout, run the 30 cases, and hand the output
# to check.sh with the same known-failures file CI uses.
#
#   CORTEX_DIR   a cortex checkout (default: ../cortex beside this repo). Its HEAD is
#                what gets built; the commit is printed before the run.
#   WORK         keep builds in this directory (default: a fresh mktemp -d, removed on exit)
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
CORTEX_DIR="${CORTEX_DIR:-$(cd "$here/../../.." && pwd)/../cortex}"
[ -d "$CORTEX_DIR/scripts/moca-conformance" ] || {
    echo "run-suite.sh: no cortex checkout at $CORTEX_DIR; set CORTEX_DIR" >&2
    exit 2
}

WORK="${WORK:-$(mktemp -d /tmp/moca-egress-demo.XXXX)}"
trap '[ -n "${KEEP:-}" ] || rm -rf "$WORK"' EXIT

echo "cortex: $CORTEX_DIR at $(git -C "$CORTEX_DIR" rev-parse HEAD)"
echo "moca:   $(cat "$CORTEX_DIR/scripts/moca-conformance/MOCA_COMMIT") (pinned by that cortex commit)"

# Build hostegress, as the CI job does: tags from scripts/profile-tags, GOWORK off.
TAGS=$(GOWORK=off go -C "$CORTEX_DIR/scripts/profile-tags" run . hostegress)
GOWORK=off go -C "$CORTEX_DIR/cmd/cortex" build -tags "$TAGS" -o "$WORK/cortex-hostegress" .

# Build moca's conformance runner from the pinned commit. The runner's module replaces
# moca's generated code with a path in the same repository, so it builds from a clone.
MOCA_COMMIT=$(cat "$CORTEX_DIR/scripts/moca-conformance/MOCA_COMMIT")
git init -q "$WORK/moca"
git -C "$WORK/moca" fetch -q --depth 1 https://github.com/rossoctl/moca.git "$MOCA_COMMIT"
git -C "$WORK/moca" checkout -q FETCH_HEAD
GOWORK=off go -C "$WORK/moca/remote-worker" build -o "$WORK/moca-egress-conformance" ./cmd/moca-egress-conformance

# Streamed, so a timeout still shows the case it hung on (as in CI).
code=0
"$WORK/moca-egress-conformance" -bin "$WORK/cortex-hostegress" -timeout 15s >"$WORK/conformance.txt" 2>&1 || code=$?
cat "$WORK/conformance.txt"
sh "$CORTEX_DIR/scripts/moca-conformance/check.sh" \
    "$CORTEX_DIR/scripts/moca-conformance/known-failures.txt" \
    "$WORK/conformance.txt" "$code"
