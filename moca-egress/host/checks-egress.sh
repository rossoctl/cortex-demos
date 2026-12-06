#!/bin/bash
# (bash for $SECONDS, like install.sh)
# checks-egress.sh -- run INSIDE the container, as root, after install.sh and checks.sh:
# turn on credential injection through the same drop-in moca's install-host.sh --egress
# writes, and prove the proxy injects the owner's credential into a guest request.
#
# The drop-in below mirrors install_egress_credentials (install-host.sh:475): the same
# LoadCredential= lines, the same Environment= for the URL. The credential endpoint is a
# stand-in for moca's control plane (creds/main.go, the suite's fakeCP on the same wire),
# because the real bundle comes from a control plane this demo has none of.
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
CREDS=/run/demo-creds

echo "==> start the credential fixtures (fake control plane + TLS upstream)"
rm -rf /src/moca-writable && cp -r /src/moca /src/moca-writable
mkdir -p /src/moca-writable/remote-worker/demo-creds && cp /demo/creds/main.go /src/moca-writable/remote-worker/demo-creds/
GOWORK=off go -C /src/moca-writable/remote-worker build -o /usr/local/bin/demo-creds ./demo-creds
mkdir -p "$CREDS" && killpat demo-creds
/usr/local/bin/demo-creds "$CREDS" &
sleep 1
ls "$CREDS/token" "$CREDS/ica.crt" >/dev/null || { echo "FAIL: fixtures wrote no files"; exit 1; }

echo "==> up.test resolves to loopback, and is allowed (an operator edit moca documents)"
grep -q 'up.test' /etc/hosts || echo '127.0.0.1 up.test' >>/etc/hosts
# egress-allow.env's header: "Existing host: sudo install ... ; sudo systemctl restart".
# MOCA_EGRESS_PERMIT_CIDRS=127.0.0.1/32 is how moca's own suite permits its loopback
## upstreams (conformance.go loopbackUpstreams).
# A bare entry matches only the default ports (80/443), so the upstream's port is named:
# moca's own suite allowlists "up.test:<port>" the same way (conformance.go loopbackUpstreams).
grep -qE '(^|,)up\.test:18443($|,)' /etc/sbx/moca-egress.env ||
    sed -i 's/^MOCA_EGRESS_ALLOW=\(.*\)$/MOCA_EGRESS_ALLOW=\1,up.test:18443/' /etc/sbx/moca-egress.env
grep -qE '(^|,)up\.test:18443($|,)' /etc/sbx/moca-egress.env || { echo "FAIL: up.test:18443 not on the allowlist"; exit 1; }

echo "==> write the credential drop-in (mirrors install_egress_credentials, install-host.sh:475)"
install -d -m 0755 /etc/systemd/system/moca-egress.service.d
{
    printf '# Credential injection, as install-host.sh --egress writes it.\n[Service]\n'
    printf 'LoadCredential=egress-token:%s/token\n' "$CREDS"
    printf 'LoadCredential=egress-ca.crt:%s/ica.crt\n' "$CREDS"
    printf 'LoadCredential=egress-ca.key:%s/ica.key\n' "$CREDS"
    printf 'LoadCredential=egress-api-ca.crt:%s/cp-ca.pem\n' "$CREDS"
    printf 'Environment=MOCA_EGRESS_CREDENTIALS_URL=https://127.0.0.1:18444\n'
    printf 'Environment=MOCA_EGRESS_UPSTREAM_CA=%s/upstream.pem\n' "$CREDS"
    printf 'Environment=MOCA_EGRESS_PERMIT_CIDRS=127.0.0.1/32\n'
    # In this container systemd cannot chown LoadCredential's copies to the unit's
    # dynamic user (podman's user namespace has no mapping for it), so the service
    # cannot read them. moca's env names take the same files by absolute path -- the
    # values an operator may set instead of the CREDENTIALS_DIRECTORY defaults. On a
    # real host the LoadCredential lines above alone are what --egress writes.
    printf 'Environment=MOCA_EGRESS_CREDENTIALS_TOKEN_FILE=%s/token\n' "$CREDS"
    printf 'Environment=MOCA_EGRESS_CREDENTIALS_CA=%s/cp-ca.pem\n' "$CREDS"
    printf 'Environment=MOCA_EGRESS_CA_CERT_FILE=%s/ica.crt\n' "$CREDS"
    printf 'Environment=MOCA_EGRESS_CA_KEY_FILE=%s/ica.key\n' "$CREDS"
} >/etc/systemd/system/moca-egress.service.d/sbx-credentials.conf
systemctl daemon-reload
systemctl reset-failed moca-egress.service || true
systemctl restart moca-egress.service || { journalctl -u moca-egress --no-pager | tail -15; echo "FAIL: restart"; exit 1; }
deadline=$((SECONDS + 30))
until [ -S "$SOCK" ]; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "FAIL: no control socket after restart"; exit 1; }
    sleep 1
done

echo "==> register the guest again (the restart dropped the binding)"
killpat demo-guest
/usr/local/bin/demo-guest "$SOCK" &
sleep 1

echo "==> a guest request gets the owner's credential injected"
# The guest sends moca's placeholder (the spec's inert value); the upstream must see the
# real secret, not the placeholder, and the second header the credential sets.
out=$(curl -s --max-time 15 -x http://127.0.0.1:3128 --cacert "$CREDS/ica.crt" \
    -H 'Authorization: Bearer moca-placeholder' https://up.test:18443/echo)
echo "  | $out"
echo "$out" | grep -q 'Authorization: "Bearer demo-secret-token"' || {
    echo "FAIL: upstream did not receive the injected credential"; exit 1; }
echo "$out" | grep -q 'X-Injected: "yes"' || {
    echo "FAIL: the credential's second header did not arrive"; exit 1; }
echo "ok - placeholder replaced with the owner's credential, X-Injected set"

echo "==> the injected request's audit event"
journalctl -u moca-egress.service --no-pager -n 10 | grep '"via"' | grep 'up\.test' | tail -1 | sed 's/^/  | /'

echo "==> and the allowlist still refuses what is not on it"
code=$(curl -s --max-time 10 -x http://127.0.0.1:3128 -o /dev/null -w '%{http_code}' http://example.com/)
[ "$code" = 403 ] || { echo "FAIL: example.com got $code, want 403"; exit 1; }
echo "ok - example.com -> 403 with credentials on"

echo "checks-egress: all green"
