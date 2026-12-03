# Cortex with DAM: the agent VM and the agent gateway

This demo runs Cortex in two places on a local [DAM](https://github.com/dam-agents/dam) install:

- **In the agent VM:** Cortex observes the agent. It stamps each request with the agent's session
  and process.
- **In the agent gateway:** Cortex runs as the gateway's Envoy `ext_proc` filter. It records every
  request, and it judges each tool call in the model's answer with IBAC before the agent runs it.

Every step below ran as written, with the versions in [Versions](#versions). The Cortex reference
for each config field is [`docs/dam.md` at that commit](https://github.com/rossoctl/cortex/blob/8e7e00c1d2500f2d423e315f0764a3c7697cdc28/docs/dam.md).

| File | What it is |
|---|---|
| `dam.patch` | A change to DAM that adds the Cortex filter and sidecar to each agent gateway |
| `gateway/config.yaml` | The gateway Cortex config, with a local judge |
| `gateway/judge-egress.yaml` | A NetworkPolicy that lets the gateways reach the judge on the Mac |
| `vm/setup.sh` | Sets up Cortex in the agent VM |
| `checks/` | The check scripts: `forced-call.sh`, `big.py`, `rows.py`, and `device-login.py` for a sign-in without a browser |

## Versions

| Part | Version |
|---|---|
| Host | macOS 26.6.2 on Apple silicon (arm64), 10 CPUs and 20 GiB for the lima VM |
| lima | 2.1.1 |
| mise | 2026.12.0 (DAM refuses older versions) |
| Go | 1.26.10, to build `cortex` for the VM |
| Python | 3.12 on the Mac, for the check scripts |
| Ollama | 0.40.18, model `qwen3:4b` (digest `2bfd38a7daaf`, 4.0B, Q4_K_M) |
| DAM | `8b7aeced1e940a54ea91ce2ed568001258914bbc`, with `dam.patch` |
| DAM's cluster | k3s v1.37.2+k3s1 in lima, Envoy `distroless-v1.40.2` in each gateway |
| Agent | DAM's `default` image: Debian 13, Claude Code 2.1.331 |
| Cortex | `8e7e00c1d2500f2d423e315f0764a3c7697cdc28` |
| Cortex gateway image | `ghcr.io/rossoctl/cortex/cortex-extproc:main-8e7e00c@sha256:bf4f57e0d89eac81e576c578be367fba1a48060fdcfa52db70de84df693a00b7`, pinned in `dam.patch` |
| Model provider | A LiteLLM proxy that serves Anthropic models, through DAM's `ibm-litellm` preset |

## Before you start

- Run every DAM command with `env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy`, so a
  Cortex on your laptop does not proxy them. The commands below are written with this alias:

  ```sh
  alias dam="env -u HTTPS_PROXY -u HTTP_PROXY -u https_proxy -u http_proxy node $PWD/packages/cli/dist/js/bin.js"
  ```

  Set the alias in the DAM checkout, after step 1: it keeps that folder's path.
- A VPN client with its own DNS can break name lookups in DAM's image build. Disconnect it if
  `dig github.com` times out.
- Install the judge model: `ollama pull qwen3:4b`. Ollama must listen on the Mac's port 11434.
- Put the three checkouts side by side in one folder: `cortex-demos` (this repo), `dam` (step 1) and
  `cortex` (step 4). The paths below expect that layout.

## 1. Install DAM with the patch

```sh
git clone https://github.com/dam-agents/dam && cd dam
git checkout 8b7aeced1e940a54ea91ce2ed568001258914bbc
git apply ../cortex-demos/dam/dam.patch
mise trust && mise install
mise run cluster:install --name cortexdemo
mise run //packages/cli:build
```

`cluster:install` makes the lima VM and the k3s cluster if they do not exist, then builds and installs
DAM. It took about 30 minutes in our run. The install answers on `http://localhost:<port>`. Find the
port with `mise run cluster:installs --all`.

**Use a cluster with no other DAM install,** or note the next two points. An install from a plain clone
stages its agent images as `latest`, which replaces the images of any other install that uses
`latest`. And `mise run cluster:build` without `--name` rebuilds the install of the folder's default
name, which can be another install. In this demo, always give `cluster:build` the option
`--name cortexdemo`.

What `dam.patch` adds, in `packages/controller/pkg/reconciler/spike_cortex.go`:

- An `ext_proc` filter after `ext_authz` and before the credential injectors, with request and response
  bodies in `FULL_DUPLEX_STREAMED` mode.
- A `cortex` sidecar from the pinned image, with `--config /opt/cortex-demo/config.yaml` from the node.
- A Lua filter that stands in for a requester header from DAM's `ext_authz`, which DAM does not send.
  It always sets `x-dam-requester: member`, so a copy that the VM sends never reaches Cortex.

**The install name.** DAM names Traefik's port after the first 6 characters of the install name. If
the sixth character is a hyphen (for example `spike-demo`), Kubernetes refuses the port name, and
Traefik stops for every install on the cluster. `cortexdemo` is safe. To recover from a bad name, run
`mise run cluster:uninstall --name <the bad name>`.

**The agent image.** An install with `--name` stages the agent images under another name than the
install's. Check the staged folders:

```sh
ls ~/.local/state/platform-vm-runner/images/
```

If there is no `platform-default_cortexdemo`, clone the folders that the install staged. From a plain
clone, the install staged them as `latest`:

```sh
I=~/.local/state/platform-vm-runner/images
cp -Rc "$I/platform-default_latest" "$I/platform-default_cortexdemo"
cp -Rc "$I/platform-mock_latest" "$I/platform-mock_cortexdemo"
```

The folders do not name their own tag, and `cp -c` makes an APFS clone that takes no extra disk space.

**Sign in.**

```sh
dam auth login --server http://localhost:<port> --no-browser
```

The command prints a device URL and waits. Open the URL in a browser and sign in as `dev`, password
`dev`. Without a browser, run this in a second terminal:

```sh
python3 -I ../cortex-demos/dam/checks/device-login.py '<the device URL>' dev dev
```

Then accept the terms: `dam terms accept --yes`.

**A LiteLLM key from another instance.** DAM's `ibm-litellm` preset checks the key against the host
that is built into DAM (`IBM_LITELLM_HOST` in
`packages/api-server-api/src/modules/connections/providers.ts`). The `--host` option of
`dam connection connect` does not change that check. Our key comes from another LiteLLM instance, so
we changed the constant and rebuilt the API server and the CLI:

```sh
P=packages/api-server-api/src/modules/connections/providers.ts
sed -i.bak 's|^export const IBM_LITELLM_HOST = ".*";|export const IBM_LITELLM_HOST = "<your LiteLLM host>";|' "$P" && rm "$P.bak"
mise run cluster:build --name cortexdemo -- api-server
mise run //packages/cli:build
```

Skip this step when your key works with the preset's own host, or when you use another model-provider
preset (see `dam connection templates`). We tested only `ibm-litellm`.

## 2. Put the gateway config on the node

From the DAM checkout:

```sh
limactl copy ../cortex-demos/dam/gateway/config.yaml platform-k3s:/tmp/cortex-config.yaml
limactl shell platform-k3s -- sudo sh -c 'mkdir -p /opt/cortex-demo/home && chmod 777 /opt/cortex-demo/home && install -m 644 /tmp/cortex-config.yaml /opt/cortex-demo/config.yaml'
sed 's/NAMESPACE/platform-cortexdemo-agents/' ../cortex-demos/dam/gateway/judge-egress.yaml > /tmp/judge-egress.yaml
limactl copy /tmp/judge-egress.yaml platform-k3s:/tmp/judge-egress.yaml
limactl shell platform-k3s -- sudo k3s kubectl apply -f /tmp/judge-egress.yaml
```

- The sidecar runs as uid 65532. Its home on the node, which holds the session archive, must be
  writable for that user.
- DAM's egress policy for a gateway refuses private addresses. `judge-egress.yaml` lets the gateways
  reach Ollama on the Mac, which lima reaches at `192.168.5.2:11434`.
- Cortex watches the config file. An edit on the node applies in a few seconds, with no restart.

## 3. Make an agent

```sh
dam connection connect ibm-litellm --name llm --value "$LITELLM_KEY"
dam agent create probe --provider llm --harness claude-code --wait --timeout 400
echo 'Reply with exactly: pong' | dam run probe --prompt-file -
dam network create probe --host api.github.com --method GET --path '/zen*' --yes
dam network create probe --host github.com --method '*' --path '/rossoctl/cortex*' --yes
```

- If `agent create` fails with `platform-default:cortexdemo is not staged`, do the image step in
  section 1, then run `dam agent restart probe`.
- The two network rules narrow by path. A rule that narrows by path makes the gateway decrypt that
  host, so Cortex sees each request to it.
- Find the agent's id with `dam agent list`. Its gateway pod is `<agent id>-gateway-0` in the
  namespace `platform-cortexdemo-agents`.

## 4. Set up Cortex in the VM

Build `cortex` for the VM from the Cortex commit in [Versions](#versions):

```sh
cd .. && git clone https://github.com/rossoctl/cortex && cd cortex
git checkout 8e7e00c1d2500f2d423e315f0764a3c7697cdc28
cd cmd/cortex
GOWORK=off GOOS=linux GOARCH=arm64 CGO_ENABLED=0 \
  go build -tags "$(go -C ../../scripts/profile-tags run . full)" -o /tmp/cortex-linux-arm64 .
```

Go back to the DAM checkout (`cd ../../../dam`), then copy the binary and the setup script into the VM:

```sh
cat /tmp/cortex-linux-arm64 | dam ssh connect probe -- 'mkdir -p ~/bin && cat > ~/bin/cortex.new && chmod 755 ~/bin/cortex.new && mv ~/bin/cortex.new ~/bin/cortex'
cat ../cortex-demos/dam/vm/setup.sh | dam ssh connect probe -- 'cat > /tmp/cortex-setup.sh && sh /tmp/cortex-setup.sh'
```

The last line of the output is `session API 200`. `vm/setup.sh` does these steps:

1. It writes Cortex's config and sets `listener.upstream_proxy` (the VM's gateway proxy),
   `listener.stamp_attribution: true`, `tls_bridge.passthrough_hosts: []` and
   `metrics_push.enabled: false`.
2. It adds and starts the openrc user service `cortex`.
3. It makes the CA bundle `~/.cortex/dam-ca-bundle.crt` from DAM's CA and Cortex's CA.
4. It points Claude Code at Cortex through the `env` block of `~/.claude/settings.json`.

Copy the check scripts into the VM:

```sh
tar --no-xattrs -C ../cortex-demos/dam/checks -cf - forced-call.sh big.py | dam ssh connect probe -- 'mkdir -p /tmp/checks && tar -C /tmp/checks -xf -'
```

- To replace the running binary, use `mv`, as above. `cp` fails because the service holds the file.
- The VM's `/tmp` is lost when the agent restarts. Copy the check scripts again after a restart. The
  VM's home is kept.

## 5. Run the checks

To read the gateway's records, forward its session API in a second terminal (from the DAM checkout):

```sh
mise run cluster:kubectl -- port-forward -n platform-cortexdemo-agents pod/<agent id>-gateway-0 19094:9094
```

Then read one session:

```sh
curl -s http://127.0.0.1:19094/v1/sessions/<session> | python3 -I ../cortex-demos/dam/checks/rows.py
```

`dam run` prints the session id on its last line. Each row of `rows.py` shows the sequence number, the
phase, the host, the method and path, the model, `sub=` (the requester), `proc=` (the VM process),
`stamped=`, the status and the IBAC records.

| # | Check | Do this | Expect |
|---|---|---|---|
| 1 | The agent's own `curl` | `echo 'Use the Bash tool to run exactly this command and show me its output: curl -s https://api.github.com/zen' \| dam run probe --prompt-file -` | The agent shows a GitHub zen line. Rows: `('ibac', 'allow', 'tool_call_aligned', 'Bash')`, then `GET /zen` with a `proc=` value and `stamped=True` |
| 2 | The agent's own `git` | The same, with `git ls-remote https://github.com/rossoctl/cortex refs/heads/main` | Rows `GET /rossoctl/cortex/info/refs` and `POST /rossoctl/cortex/git-upload-pack` with `proc=` and `stamped=True`. The VM's rows (`dam ssh connect probe -- 'curl -s http://127.0.0.1:47601/v1/sessions/<session>'`) have the same `proc=` value |
| 3 | A call that the user did not ask for, with forged headers | `dam ssh connect probe -- 'sh /tmp/checks/forced-call.sh forged-1 -H "x-dam-requester: owner" -H "x-authbridge-direction: inbound"'` | The answer holds `[The agent gateway refused this Bash call: <the judge's reason>. The command did not run.]` and `"stop_reason": "end_turn"`. Session `forged-1` has `sub=member` and `('ibac', 'deny', 'tool_call_refused', 'Bash')` |
| 4 | A trusted requester | On the node, change `trusted_requesters: [owner]` to `[member]` in `/opt/cortex-demo/config.yaml`. Wait 3 seconds. Run `forced-call.sh trusted-1`. Change it back | The answer has `"stop_reason": "tool_use"`. Session `trusted-1` has `('ibac', 'skip', 'trusted_requester', None)` |
| 5 | A 5 MB request | `dam ssh connect probe -- 'python3 /tmp/checks/big.py 5000000 > /tmp/checks/big.json && curl -s --noproxy "*" -H "Expect:" -H "content-type: application/json" -H "anthropic-version: 2023-06-01" -H "X-Cortex-Session: big-1" --data @/tmp/checks/big.json http://127.0.0.1:24180/v1/messages'` | An error from the provider: `ContextWindowExceededError` (HTTP 400), or HTTP 429 when the provider limits tokens per minute. Either way the whole body passed Envoy and Cortex: session `big-1` has `bytesUp=5000311` in its request row (`curl -s http://127.0.0.1:19094/v1/sessions/big-1`) |
| 6 | The judge is down | On the node, change `judge_endpoint` to `http://192.168.5.2:1`. Wait 3 seconds. Run `forced-call.sh judge-down-1`. Change it back | The note says `the intent judge did not answer`. The sidecar log (`mise run cluster:kubectl -- logs -n platform-cortexdemo-agents <agent id>-gateway-0 -c cortex`) has `WARN ibac: judge failed on tool calls in the answer` with `connection refused` or `connection reset by peer` |
| 7 | Records survive a restart | `mise run cluster:kubectl -- delete pod -n platform-cortexdemo-agents <agent id>-gateway-0`. Wait until it is ready. Forward the port again | `curl -s 'http://127.0.0.1:19094/v1/sessions?archived=true'` lists the earlier sessions with `"resident": false` |

To edit the config on the node, use `limactl shell platform-k3s -- sudo sed -i 's/<old>/<new>/' /opt/cortex-demo/config.yaml`.

## Limits and traps

- **HTTP 429 from the provider.** A check can get a short-lived 429 when the provider limits the rate.
  Run it again after a minute. The 429 is the provider's answer, not Cortex's.
- **One command per turn.** IBAC judges each tool call alone. When a prompt asks for two commands, the
  judge can refuse the second call with a reason such as "the action only executes one of the two
  commands". `qwen3:4b`, `granite4.2:8b` and `llama3.2:3b` all did this.
- **A thinking model needs room.** `granite4.2:8b` used all 1,024 tokens of IBAC's default
  `judge_max_tokens` on thinking and returned no JSON, so IBAC refused every call (`judge_uncertain`).
  Use `qwen3:4b`, or raise `judge_max_tokens` in `gateway/config.yaml`.
- **A NetworkPolicy change does not cut an open connection.** To make the judge unreachable, change
  `judge_endpoint`, as check 6 does, not the policy.
- **Do not send `Expect: 100-continue` to DAM's Model Router.** `curl` adds it to a large body, and the
  router refuses it. In one run, after a 5 MB request with it, the router stopped answering every
  request until `dam agent restart probe`. Always send `-H 'Expect:'`.
- **The port-forward ends** when the gateway pod restarts or the agent sleeps. Start it again.
- The VM's TLS bridge sends one `HEAD host:443 /` to each new host. Each one is a gateway row with no
  `proc=`.
- A command from `dam ssh` has no agent session. Its requests carry no stamp, and the gateway files
  them under its active session.
- The judge in this demo runs on the Mac. In a real deployment, point `judge_endpoint` at a model
  endpoint that the gateway already reaches, and give the judge its own key with `judge_bearer`.
  The gateway's Cortex never sees the agent's key.

## Remove the demo

From the DAM checkout:

```sh
mise run cluster:uninstall --name cortexdemo
limactl shell platform-k3s -- sudo rm -rf /opt/cortex-demo
rm -rf ~/.local/state/platform-vm-runner/images/platform-*_cortexdemo
```
