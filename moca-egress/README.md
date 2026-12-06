# Cortex in moca's seat: moca-egress, dropped in

moca runs one egress proxy per KVM host, `moca-egress`, between every sandbox guest and the
network. This demo shows Cortex in that seat, with nothing of moca's changed: moca's own
conformance suite run against a Cortex build, and moca's own `moca-egress.service` running the
Cortex binary under moca's env, socket and audit contract.

The claim it backs is [moca ADR-0050](https://github.com/rossoctl/moca/blob/main/docs/adrs/0050-multi-tenant-egress-in-moca-egress-first.md)'s
first condition for a swap: *the replacement passes the conformance suite unchanged*. Where the
second condition stands — a capability only Cortex has — is at the end.

Every step below ran as written, with the versions in [Versions](#versions).

| File | What it is |
|---|---|
| `run-suite.sh` | Leg 1: builds `cortex-hostegress` and moca's own conformance runner, runs moca's 30-case suite |
| `host/run.sh` | Leg 2, on the Mac: builds the drop-in container and runs the demo scripts in it |
| `host/Containerfile` | A systemd container (CentOS Stream 9), so moca's unit runs as written |
| `host/install.sh` | Leg 2, in the container: builds Cortex as `/usr/local/bin/moca-egress` and installs moca's unit around it, mirroring moca's `install-host.sh` |
| `host/guest/main.go` | A stand-in sandbox guest: registers its listener with moca's own control client |
| `host/checks.sh` | Leg 2, in the container: the eyes-on checks (allowlist, refusals, audit) |
| `host/checks-egress.sh` | Leg 2 continued: turns on credential injection through moca's `--egress` drop-in and proves it |
| `host/creds/main.go` | The credential fixtures: a fake control plane on moca's lookup wire, and a TLS upstream that echoes what it received |

## Versions

| Part | Version |
|---|---|
| Host | macOS 26.6.2 on Apple silicon (arm64); any Linux works too |
| podman | 5.5.2, `podman machine` (applehv) running |
| Container | `quay.io/centos/centos:stream9`, image `e840c3ffbe2b` (built by `host/run.sh`) |
| Go | whatever the container's `golang` package ships (1.26.x); and locally for leg 1 |
| Cortex | `f54445d824f6375ae37b969af1ecd3d8d5324f2d` (tag `v0.11.0-rc.2`, 2026-12-06) |
| moca | `6599e67da2d0e9441b256eec00b8298a473b647a` — the commit Cortex's `scripts/moca-conformance/MOCA_COMMIT` pins |

## Before you start

- Put a cortex checkout beside this repo (`../cortex`), or set `CORTEX_DIR`. Any commit works;
  the one above is what was verified. The moca checkout is cloned at the pinned commit
  automatically.
- Leg 1 needs Go on the Mac. Leg 2 needs podman with a running machine.
- Nothing here touches a Cortex running on your laptop: the suite binds `127.0.0.1:0`, and the
  proxy runs inside the container.

## 1. The conformance suite

```sh
./run-suite.sh
```

This is exactly what Cortex CI's `moca egress conformance (hostegress)` job runs, on your
machine: it builds the `hostegress` profile of `cmd/cortex`, builds moca's
`moca-egress-conformance` runner from the pinned moca commit, runs all 30 cases against the
Cortex binary, and checks the result with the same `check.sh` and `known-failures.txt` CI uses.

Expected (at the versions above):

```
moca-conformance: 30 cases ran, 1 known failures
```

29 of 30 pass, including every refusal-shape, caller-cap and credential-injection case. The one
failure is `audit_query_removed`: a request whose `Host` header carries userinfo dies inside
Go's `net/http` (`400 malformed Host header`) before the proxy sees it. moca-egress passes that
case and has the same net/http behavior underneath — moca filed it as
[rossoctl/moca#1108](https://github.com/rossoctl/moca/issues/1108); Cortex would need a
Host-header rewrite in its plain forward path.

## 2. The drop-in

```sh
./host/run.sh
```

A systemd container comes up, and inside it:

1. `install.sh` builds Cortex with moca's own documented build line —
   `CGO_ENABLED=0 go build -o /usr/local/bin/moca-egress ...` — with the cortex source in
   place of moca's.
2. It installs `moca-egress.service` verbatim from moca's `deploy/microvm/` (the
   `EnvironmentFile` line repointed, exactly as moca's `install-host.sh` does) and seeds
   `/etc/sbx/moca-egress.env` from moca's `deploy/sbx/egress-allow.env`.
3. It starts the unit and waits for `/run/moca-egress/control.sock`, as moca's
   `wait_egress_ready` does.

Then `checks.sh` proves, with moca's own client and nothing reimplemented:

- the service is active and its process is `/usr/local/bin/moca-egress` (the Cortex build);
- a guest listener registered through moca's `internal/egress/control` client is served;
- an allowlisted host (`api.github.com`, in moca's seeded allowlist) tunnels: `200`;
- an off-allowlist host (`example.com`) is refused: `403`, body `destination_denied: example.com`,
  the shape moca's suite case `off_allowlist_named_403` pins;
- audit JSON lands in the journal in moca's shape, e.g.
  `{"via":"moca-egress","vm_id":"vm-demo","sid":"sid-demo","host":"api.github.com",...,"decision":"tunnel"}`.

Expected last line: `checks: all green`.

### Credential injection

`run.sh` then continues with `checks-egress.sh`, which turns on credential injection the way
moca's `install-host.sh --egress` does — the same `LoadCredential=` lines and the same
`MOCA_EGRESS_CREDENTIALS_URL` in a `moca-egress.service.d/sbx-credentials.conf` drop-in. The
credential endpoint is a stand-in for moca's control plane (`host/creds/main.go`), speaking the
same lookup wire (`POST /v1/egress/credential`, bearer, `{"sandbox","host"}`); the real bundle
comes from a control plane this demo has none of.

What you see:

```
==> a guest request gets the owner's credential injected
  | upstream saw Authorization: "Bearer demo-secret-token" X-Injected: "yes"
ok - placeholder replaced with the owner's credential, X-Injected set
==> and the allowlist still refuses what is not on it
ok - example.com -> 403 with credentials on
```

The guest sent moca's inert placeholder (`Authorization: Bearer moca-placeholder`); the proxy
looked up the sandbox owner's credential, minted a TLS leaf with the interception CA the guest
trusts, and the upstream received the real secret. The journal carries the same request as
moca's audit event, owner and credential named:

```
{"via":"moca-egress","vm_id":"vm-demo","sid":"sid-demo","sub":"demo-owner","host":"up.test","dial_addr":"127.0.0.1:18443","method":"GET","path":"/echo","status":200,"credential":"demo","decision":"credential_injected"}
``` If a step fails, `run.sh` prints the last journal
lines and keeps the container (`podman exec -it moca-egress-demo bash`) for inspection.

### On a real Linux host, without podman

Only `host/run.sh` is podman-specific; everything it runs inside the container works on a
host directly, with root and systemd. The two in-container scripts expect the same paths the
container mounts:

```sh
sudo mkdir -p /src
sudo cp -r <cortex checkout> /src/cortex
sudo cp -r <moca checkout at the pinned commit> /src/moca
sudo cp -r <this demo's host dir> /demo
sudo bash /demo/install.sh   # needs /src/cortex, /src/moca
sudo bash /demo/checks.sh    # needs /demo, /src/moca
```

On such a host you can go further than this demo: moca's unmodified
`deploy/sbx/install-host.sh` installs and wires this same unit for real, with the Cortex
binary already at `/usr/local/bin/moca-egress`.

### The one thing the drop-in adds

moca's unit starts the binary with no arguments and no `MOCA_EGRESS_*` for the control socket:
moca-egress defaults both (`internal/egress/config.go`). Cortex starts as an egress proxy from a
bare binary only when `MOCA_EGRESS_CONTROL_SOCK` is set, and also asks for
`MOCA_EGRESS_CONTROL_UIDS`. The demo adds one drop-in, `moca-egress.service.d/cortex.conf`, with
those two `Environment=` lines pinned to moca's own documented defaults
(`/run/moca-egress/control.sock`, root-admitted). That is the whole difference between the unit
files; a real swap would put the same two lines in moca's unit when it switches the binary.

## What this demo does not show

- **Guest VMs.** A real guest is a firecracker microVM handed its listener by
  `microvm-worker`; that needs a KVM host, which a Mac container cannot provide. The guest here
  is a stand-in process doing the same socket hand-off with moca's own control client. On a real
  KVM host, moca's unmodified `deploy/sbx/install-host.sh` installs and wires this same unit —
  with the Cortex binary already at `/usr/local/bin/moca-egress`, it needs nothing else beyond
  the two drop-in lines above.
- **The real `--egress` bundle.** Credential injection IS shown live (see "credential
  injection" above), but its control plane is a stand-in speaking moca's lookup wire, not
  moca's control plane, and the token/CA files are named by env instead of arriving through
  `LoadCredential=` (podman's user namespace keeps systemd's credential copies unreadable by
  the unit's dynamic user; on a real host the `LoadCredential=` lines alone are what `--egress`
  writes). The suite's 15 credential cases in leg 1 cover the behavior against the same wire.
- **Phase-2 grants.** `MOCA_TENANCY=multi` and grant-bound lookups are built in neither proxy;
  moca is building them first (ADR-0050), and Cortex mirrors them in
  [rossoctl/cortex#2090](https://github.com/rossoctl/cortex/issues/2090) once moca's contract
  exists.
- **The one failing suite case**, `audit_query_removed`, detailed in step 1.

The swap's second condition — a capability only Cortex has — is
[rossoctl/cortex#1487](https://github.com/rossoctl/cortex/issues/1487), body-reading plugins
(IBAC, SPARC, tool-prune) on the sandbox path, and it is not ready. Until it is, this demo is
parity, not a reason to switch: ADR-0050 says switching only to switch adds a hop and a larger
attack surface.
