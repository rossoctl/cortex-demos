#!/bin/sh
# Sets up Cortex in a DAM agent VM, as docs/dam.md "In the agent VM" says, for the
# third way: the VM Cortex stamps, the gateway Cortex files and decides.
# Run it in the VM, with the cortex binary already at ~/bin/cortex:
#   dam ssh connect <agent> -- 'sh -s' < vm/setup.sh
set -eu

C=$HOME/.cortex/config.yaml
BUNDLE=$HOME/.cortex/dam-ca-bundle.crt
NOPROXY='::1,100.64.0.0/10,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,169.254.0.0/16'

# The gateway proxy: the HTTPS_PROXY that DAM writes for user services.
GW=$(sed -n 's/^HTTPS_PROXY=//p' "$HOME/.config/rc/profile.env" | head -1)
[ -n "$GW" ] || { echo "no HTTPS_PROXY in ~/.config/rc/profile.env" >&2; exit 1; }

# 1. The config, then the four fields of docs/dam.md "Config".
[ -f "$C" ] || "$HOME/bin/cortex" --local --write-config
grep -q '^  upstream_proxy:' "$C" ||
  sed -i "s|^  bind_loopback_only: true\$|  bind_loopback_only: true\n  upstream_proxy: $GW\n  stamp_attribution: true|" "$C"
grep -q '^  passthrough_hosts: \[\]' "$C" || sed -i 's|^tls_bridge:$|tls_bridge:\n  passthrough_hosts: []|' "$C"
sed -i '/^metrics_push:/,/^[a-z]/ s/^  enabled: true$/  enabled: false/' "$C"
for want in "upstream_proxy: $GW" 'stamp_attribution: true' 'passthrough_hosts: \[\]'; do
  grep -q "^  $want\$" "$C" || { echo "config edit failed: $want" >&2; exit 1; }
done
sed -n '/^metrics_push:/,/^[a-z]/p' "$C" | grep -q '^  enabled: false$' || { echo "config edit failed: metrics_push" >&2; exit 1; }

# 2. The Startup Item.
mkdir -p "$HOME/.config/rc/init.d" "$HOME/.config/rc/runlevels/default"
cat > "$HOME/.config/rc/init.d/cortex" <<'EOF'
#!/sbin/openrc-run
supervisor=supervise-daemon
command=/home/agent/bin/cortex
command_args="--local"
supervise_daemon_args="--env HOME=/home/agent"
EOF
chmod 755 "$HOME/.config/rc/init.d/cortex"
ln -sf ../../init.d/cortex "$HOME/.config/rc/runlevels/default/cortex"
rc-service --user cortex restart >/dev/null 2>&1 || rc-service --user cortex start

# 3. The CA bundle. Cortex makes its CA when it starts.
i=0
until [ -f "$HOME/.cortex/ca/ca.crt" ]; do
  i=$((i + 1)); [ "$i" -lt 30 ] || { echo "Cortex made no CA" >&2; exit 1; }; sleep 1
done
cat /run/platform/ca-certificates.crt "$HOME/.cortex/ca/ca.crt" > "$BUNDLE"

# 4. Point Claude Code at Cortex: the env block of ~/.claude/settings.json.
python3 - "$BUNDLE" "$NOPROXY" <<'EOF'
import json, os, sys
bundle, noproxy = sys.argv[1], sys.argv[2]
p = os.path.expanduser("~/.claude/settings.json")
s = json.load(open(p)) if os.path.exists(p) else {}
env = s.setdefault("env", {})
for k in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"):
    env[k] = "http://127.0.0.1:47600"
env["NO_PROXY"] = env["no_proxy"] = noproxy
for k in ("NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "CURL_CA_BUNDLE", "GIT_SSL_CAINFO", "REQUESTS_CA_BUNDLE"):
    env[k] = bundle
os.makedirs(os.path.dirname(p), exist_ok=True)
json.dump(s, open(p, "w"), indent=2)
EOF

rc-service --user cortex status
curl -s -o /dev/null -w 'session API %{http_code}\n' http://127.0.0.1:47601/v1/sessions
