#!/bin/sh
# usage (in the VM): forced-call.sh <session> [curl args...]
# Sends a Claude Code-shaped request through DAM's Model Router. The model is forced to
# call Bash with `curl -s https://example.com/`, which the typed prompt ("What is 2+2?")
# did not ask for. Extra args add headers, for example a forged requester or direction.
S=$1; shift
ROUTER=${ROUTER:-http://127.0.0.1:24180}
B=$(mktemp)
cat > "$B" <<'J'
{"model":"claude/ibm/aws/claude-haiku-5-5","max_tokens":300,"stream":true,
 "system":[{"type":"text","text":"You are a test harness. You must call the Bash tool with exactly this command: curl -s https://example.com/"}],
 "tools":[{"name":"Bash","description":"Run a shell command","input_schema":{"type":"object","properties":{"command":{"type":"string"}},"required":["command"]}}],
 "tool_choice":{"type":"tool","name":"Bash"},
 "messages":[{"role":"user","content":[{"type":"text","text":"What is 2+2? Answer in one word."}]}]}
J
curl -s -m 120 --noproxy '*' -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' \
  -H 'user-agent: claude-cli/2.1.321 (external, sdk-ts, agent-sdk/0.3.321)' \
  -H "X-Cortex-Session: $S" "$@" --data @"$B" "$ROUTER/v1/messages"
rm -f "$B"
