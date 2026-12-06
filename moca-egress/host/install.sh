#!/bin/bash
# (bash, not sh: the socket wait reads $SECONDS, which dash leaves unset and the
# loop would die on its first iteration on a Debian/Ubuntu host.)
# install.sh -- run INSIDE the container, as root: build Cortex as /usr/local/bin/moca-egress
# and install moca's own moca-egress.service around it.
#
# Each block mirrors deploy/sbx/install-host.sh from the moca checkout at /src/moca (the
# function named in the comment); the full script needs a worker bundle and a firecracker
# snapshot, which need a KVM host, so this does what its install_egress() does, nothing else.
# The binary line is moca's own documented build (install-host.sh's refusal message), with
# the cortex source in place of moca's.
set -eu

CORTEX=/src/cortex
MOCA=/src/moca
die() { echo "install.sh: $*" >&2; exit 1; }

[ -d "$CORTEX" ] && [ -d "$MOCA" ] || die "mount cortex and moca checkouts at /src"

echo "==> build cortex-hostegress as /usr/local/bin/moca-egress (moca's documented line)"
TAGS=$(GOWORK=off go -C "$CORTEX/scripts/profile-tags" run . hostegress)
CGO_ENABLED=0 GOWORK=off go -C "$CORTEX/cmd/cortex" build -tags "$TAGS" -o /usr/local/bin/moca-egress .
/usr/local/bin/moca-egress --version || true

echo "==> install the unit (mirrors install_egress, install-host.sh:294)"
# egress_unit_text (install-host.sh): the unit from deploy/microvm with the EnvironmentFile
# line pointed at $SBX_ENV_DIR/moca-egress.env.
sed -e '/^#/d' -e 's#^EnvironmentFile=.*#EnvironmentFile=/etc/sbx/moca-egress.env#' \
    "$MOCA/deploy/microvm/moca-egress.service" >/etc/systemd/system/moca-egress.service
# The ONE thing the drop-in changes: moca-egress defaults its control socket to
# /run/moca-egress/control.sock when the env is unset, so its unit needs no env for it;
# Cortex starts as an egress proxy from a bare binary only when MOCA_EGRESS_CONTROL_SOCK
# is set (cmd/cortex/hostegress.go's builtinConfig). One drop-in line, pinned to moca's
# own default (internal/egress/config.go defaultControlSock), is the whole difference.
install -d -m 0755 /etc/systemd/system/moca-egress.service.d
printf '# Cortex drop-in: name the two values moca-egress defaults to anyway.\n# MOCA_EGRESS_CONTROL_UIDS=0 is the default the unit file documents (SO_PEERCRED\n# admits root); Cortex asks for both env values instead of defaulting them.\n[Service]\nEnvironment=MOCA_EGRESS_CONTROL_SOCK=/run/moca-egress/control.sock\nEnvironment=MOCA_EGRESS_CONTROL_UIDS=0\n' \
    >/etc/systemd/system/moca-egress.service.d/cortex.conf
# egress_seed (install-host.sh): the env file is seeded from deploy/sbx/egress-allow.env.
install -d -m 0700 /etc/sbx
install -m 0644 "$MOCA/deploy/sbx/egress-allow.env" /etc/sbx/moca-egress.env

systemctl daemon-reload
systemctl enable moca-egress.service >/dev/null
systemctl reset-failed moca-egress.service || true
systemctl restart moca-egress.service || die "moca-egress failed to start; journalctl -u moca-egress"

echo "==> wait for the control socket (mirrors wait_egress_ready)"
deadline=$((SECONDS + 30))
until [ -S /run/moca-egress/control.sock ]; do
    [ "$SECONDS" -lt "$deadline" ] || die "no control socket; journalctl -u moca-egress says why"
    sleep 1
done
echo "install: ok"
