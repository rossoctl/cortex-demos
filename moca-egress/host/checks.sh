#!/bin/sh
# checks.sh -- run INSIDE the container, as root: prove the drop-in works, with eyes-on checks.
# Each check fails the script when its expectation is not met; silence is never success.
set -eu

# killpat PATTERN: kill every process whose cmdline matches (the container ships no
# procps, so no pkill/pgrep).
killpat() {
    for c in /proc/[0-9]*/cmdline; do
        p=${c#/proc/}; p=${p%/cmdline}
        if [ "$p" = "$$" ]; then continue; fi
        tr '\0' ' ' <"$c" 2>/dev/null | grep -q "$1" && kill "$p" 2>/dev/null || true
    done
}
SOCK=/run/moca-egress/control.sock

echo "==> the service runs the Cortex build"
systemctl is-active --quiet moca-egress.service || { echo "FAIL: moca-egress.service not active"; exit 1; }
pid=$(systemctl show -p MainPID --value moca-egress.service)
exe=$(readlink "/proc/$pid/exe")
[ "$exe" = "/usr/local/bin/moca-egress" ] || { echo "FAIL: unit runs $exe, not /usr/local/bin/moca-egress"; exit 1; }
systemctl status moca-egress.service --no-pager -l | sed -n '1,4p'
[ -S "$SOCK" ] || { echo "FAIL: no control socket at $SOCK"; exit 1; }
echo "ok - active, /usr/local/bin/moca-egress, control socket bound"

echo "==> register a guest listener with moca's own control client"
# Built inside a writable copy of moca's remote-worker module, so it can import moca's
# internal control client (the /src/moca mount is read-only).
rm -rf /src/moca-writable && cp -r /src/moca /src/moca-writable
mkdir -p /src/moca-writable/remote-worker/demo-guest && cp /demo/guest/main.go /src/moca-writable/remote-worker/demo-guest/
GOWORK=off go -C /src/moca-writable/remote-worker build -o /usr/local/bin/demo-guest ./demo-guest
killpat demo-guest # a guest from an earlier run holds port 3128
/usr/local/bin/demo-guest "$SOCK" &
sleep 1

echo "==> an allowlisted host passes (api.github.com is in moca's seeded allowlist)"
code=$(curl -s --max-time 20 -x http://127.0.0.1:3128 -o /dev/null -w '%{http_code}' https://api.github.com/zen)
[ "$code" = 200 ] || { echo "FAIL: allowed host got $code, want 200"; exit 1; }
echo "ok - api.github.com -> 200"

echo "==> an off-allowlist host is refused, with moca's refusal shape"
# Plain HTTP (absolute-form) so curl shows the proxy's own 403; over CONNECT curl only
# reports the tunnel failure. The body and code are the shapes moca's conformance case
# off_allowlist_named_403 pins.
body=$(curl -s --max-time 10 -x http://127.0.0.1:3128 -w '\n%{http_code}' http://example.com/)
code=$(printf '%s' "$body" | tail -1)
[ "$code" = 403 ] || { echo "FAIL: example.com got $code, want 403"; exit 1; }
printf '%s' "$body" | head -1 | grep -q 'destination_denied: example.com' || {
    echo "FAIL: refusal body not moca's shape: $(printf '%s' "$body" | head -1)"; exit 1; }
echo "ok - example.com -> 403: $(printf '%s' "$body" | head -1)"

echo "==> audit events land in the journal (moca's audit contract)"
journalctl -u moca-egress.service --no-pager -n 20 | grep -q '"via":"moca-egress"' || { echo "FAIL: no audit lines in the journal"; exit 1; }
journalctl -u moca-egress.service --no-pager -n 3 | grep '"via"' | sed 's/^/  | /'
echo "checks: all green"
