# moca-egress drop-in demo Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `moca-egress/` demo in cortex-demos that shows `cortex-hostegress` dropped in for `moca-egress`: moca's own conformance suite passing, and the real systemd unit running Cortex under moca's unit, env and socket.

**Architecture:** Three legs. Leg 1 rebuilds exactly what Cortex CI's `moca-conformance` job does, on any machine. Leg 2 runs in a podman Linux container with systemd: it installs moca's `moca-egress.service` the way moca's `install-host.sh`'s `install_egress()` does, with a Cortex build at `/usr/local/bin/moca-egress`, then drives it through the control socket with moca's own control client. Leg 3 is the README.

**Tech Stack:** bash, Go, podman + systemd container, moca's `remote-worker` Go module.

**Spec:** the approved design in the 2026-12-05 conversation (approach 3 + "moca's instructions must work with cortex in place").

## Global Constraints

- Both repos used as-is at pins; **no code change in cortex or moca**. Demo files only.
- Pin `MOCA_COMMIT` from `cortex/scripts/moca-conformance/MOCA_COMMIT` (`6599e67da2d0e9441b256eec00b8298a473b647a`) and the cortex commit used to verify.
- The suite's one known failure (`audit_query_removed`) is shown and explained, never hidden (moca#1108).
- Where a step copies moca's script, cite the function/lines it mirrors; never silently diverge.
- Cortex build line mirrors moca's documented one (`CGO_ENABLED=0 go build -o /usr/local/bin/moca-egress ...`) with the cortex hostegress tags from `scripts/profile-tags`.
- Follow cortex-demos' `dam/` demo shape: README with file table, Versions, numbered steps with expected output.

## Review Focus

- A reader on Linux without podman must be able to run leg 2 on a real host: the README says which commands are podman-specific and which are not.
- Leg 2 must fail loudly if the service did not start or the socket is missing — silence is not success.
- The suite leg must not pick up a stale binary: it builds into a temp dir, never into the user's PATH.
- `MOCA_EGRESS_ALLOW` env in leg 2 must be seeded from moca's own `deploy/sbx/egress-allow.env`, not invented.
- Stale pods/containers from a previous run must not make a rerun lie (tear down by name first).

---

### Task 1: Branch and skeleton

**Files:**
- Create: `moca-egress/` in cortex-demos, branch `feat/moca-egress-demo` (plan committed with it).

- [ ] From `~/git/rossoctl/cortex-demos`: `git checkout main && git pull`, then `git checkout -b feat/moca-egress-demo`. Commit this plan file.
- [ ] Commit: `docs: add the moca-egress drop-in demo plan`.

### Task 2: The suite leg (`run-suite.sh`)

**Files:**
- Create: `moca-egress/run-suite.sh`
- Consumes: a cortex checkout (`$CORTEX_DIR`, default `../cortex` like the other demos) and moca at `scripts/moca-conformance/MOCA_COMMIT`.

**Interfaces:**
- Produces: `run-suite.sh` exit 0 = suite result matches `known-failures.txt`; prints every case line plus check.sh's summary.

- [ ] Write `run-suite.sh`: build `cortex-hostegress` from `$CORTEX_DIR/cmd/cortex` with `$(go -C $CORTEX_DIR/scripts/profile-tags run . hostegress)` tags into a mktemp dir; clone moca at the pin (shallow, like CI) and build `remote-worker/cmd/moca-egress-conformance`; run the runner with `-bin` and `-timeout 15s`; pipe to `check.sh $CORTEX_DIR/scripts/moca-conformance/known-failures.txt` (copy check.sh's invocation from `.github/workflows/ci.yaml:910-918`).
- [ ] Verify on this Mac with cortex main (`git -C $CORTEX_DIR rev-parse HEAD` recorded). Expected: 29 PASS lines, 1 FAIL `audit_query_removed`, `moca-conformance: 30 cases ran, 1 known failures`, exit 0.
- [ ] Commit: `feat: run moca's egress conformance suite against cortex-hostegress`.

### Task 3: The drop-in leg (`host/`)

**Files:**
- Create: `moca-egress/host/Containerfile` (or `podman run` line), `moca-egress/host/install.sh`, `moca-egress/host/guest/main.go`, `moca-egress/host/checks.sh`
- Consumes: moca clone at pin inside the container; `deploy/microvm/moca-egress.service`, `deploy/sbx/egress-allow.env` from it.

**Interfaces:**
- `install.sh` (run in container): builds cortex-hostegress → `/usr/local/bin/moca-egress`, writes the unit to `/etc/systemd/system/moca-egress.service` copied verbatim from moca's `deploy/microvm/moca-egress.service`, seeds `/etc/sbx/moca-egress.env` from moca's `deploy/sbx/egress-allow.env`, then `systemctl daemon-reload && systemctl enable --now moca-egress.service`, then polls `/run/moca-egress/control.sock` (mirrors `install_egress()`, `install-host.sh:294-350`, and `wait_egress_ready`). Every mirrored block carries a comment naming the moca function it copies.
- `guest/main.go`: a tiny Go program built inside moca's `remote-worker` module (so it may import `internal/egress/control`) that `Register`s a VM listener and serves a plain HTTP forward — the smallest stand-in for a guest's per-VM listener (MI1 I3).
- `checks.sh`: asserts the socket accepts; `curl` an allowlisted host through the guest listener → 200; curl a blocked host → 403 with moca's refusal body shape; prints audit JSON lines from `journalctl -u moca-egress`. Fails on the first missing expectation.

- [ ] Verify podman machine is running (`podman machine list`).
- [ ] Write the files; run the leg: build the container (systemd-enabled base, e.g. `registry.fedoraproject.org/fedora-systemd` + go + git), run `install.sh`, then `checks.sh`. Expected: all checks pass; `systemctl status moca-egress.service` shows the process `/usr/local/bin/moca-egress`; audit lines present.
- [ ] Iterate until green; record the container base image digest for the Versions table.
- [ ] Commit: `feat: the systemd drop-in leg — moca's unit running cortex`.

### Task 4: README

**Files:**
- Create: `moca-egress/README.md`

- [ ] Write it in the `dam/` shape: what the demo claims (ADR-0050's two conditions and where each stands), file table, Versions (host, podman, container image digest, Go, cortex commit, moca commit), Before-you-start, then steps 1 (suite) and 2 (drop-in) with exact commands and expected output, and a plain "What this demo does not show" section: no firecracker guest VMs (KVM-only), no phase-2 grants (`MOCA_TENANCY=multi` — neither proxy has them), the one known suite failure and its moca#1108 cause, and that a real KVM host runs moca's own `install-host.sh` unmodified with the binary already at `/usr/local/bin/moca-egress`.
- [ ] Commit: `docs: the moca-egress drop-in demo README`.

### Task 5: Fresh-clone verification and PR

- [ ] Verify from fresh clones in `~/git/demo-verify/moca-egress/{cortex,cortex-demos,moca-as-needed}` following only the README, as the DAM demo was verified (memory: dam demo PR #1 process). Both legs green.
- [ ] Fix what the fresh run breaks; re-verify.
- [ ] Commit any fixes; push `feat/moca-egress-demo` and open the cortex-demos PR (title `docs: Add the moca-egress drop-in demo`), ending with the attribution lines CLAUDE.md requires.
