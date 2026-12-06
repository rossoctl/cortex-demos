#!/bin/sh
# run.sh -- build the drop-in container and run the demo legs inside it (Mac or Linux host).
#
#   CORTEX_DIR   a cortex checkout (default: ../cortex beside this repo), like run-suite.sh
#   MOCA_DIR     a moca checkout (default: a shallow clone of the pinned commit, like run-suite.sh)
#
# The container runs systemd as PID 1, so moca's own moca-egress.service runs unmodified.
# Tear-down first, so a stale container from an earlier run cannot make this one lie.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
# $here is moca-egress/host, one level deeper than run-suite.sh's; the extra .. reaches
# the same base: the folder that holds cortex-demos and cortex side by side.
CORTEX_DIR="${CORTEX_DIR:-$(cd "$here/../../.." && pwd)/cortex}"
[ -d "$CORTEX_DIR/scripts/moca-conformance" ] || {
    echo "run.sh: no cortex checkout at $CORTEX_DIR; set CORTEX_DIR" >&2
    exit 2
}
MOCA_COMMIT=$(cat "$CORTEX_DIR/scripts/moca-conformance/MOCA_COMMIT")

if [ -z "${MOCA_DIR:-}" ]; then
    MOCA_DIR="${TMPDIR:-/tmp}/moca-egress-demo-moca"
    rm -rf "$MOCA_DIR"
    git init -q "$MOCA_DIR"
    git -C "$MOCA_DIR" fetch -q --depth 1 https://github.com/rossoctl/moca.git "$MOCA_COMMIT"
    git -C "$MOCA_DIR" checkout -q FETCH_HEAD
fi
echo "cortex: $CORTEX_DIR at $(git -C "$CORTEX_DIR" rev-parse HEAD)"
echo "moca:   $MOCA_DIR at $(git -C "$MOCA_DIR" rev-parse HEAD)"

podman build -q -t moca-egress-demo -f "$here/Containerfile" "$here" >/dev/null
podman rm -f moca-egress-demo >/dev/null 2>&1 || true
# --privileged: the unit's DynamicUser=yes and ProtectSystem=strict need user namespaces
# and mounts that an unprivileged container denies.
podman run -d --name moca-egress-demo --privileged \
    -v "$CORTEX_DIR:/src/cortex:ro" -v "$MOCA_DIR:/src/moca:ro" -v "$here:/demo:ro" \
    localhost/moca-egress-demo >/dev/null
cleanup() { podman rm -f moca-egress-demo >/dev/null 2>&1 || true; }
trap cleanup EXIT
fail() {
    # The journal is the evidence install.sh's die messages point at, so show it and
    # KEEP the container for inspection instead of letting the trap destroy it.
    trap - EXIT
    podman exec moca-egress-demo journalctl -u moca-egress.service --no-pager 2>/dev/null | tail -15
    echo "run.sh: failed; the container is kept for inspection: podman exec -it moca-egress-demo bash" >&2
    exit 1
}

podman exec moca-egress-demo bash /demo/install.sh || fail
podman exec moca-egress-demo bash /demo/checks.sh || fail
podman exec moca-egress-demo bash /demo/checks-egress.sh || fail
