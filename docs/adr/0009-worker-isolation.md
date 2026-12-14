# ADR-0009: Rootless Podman worker execution

Status: accepted for the investigation.

## Decision

- Untrusted agent execution runs through `src/workers/executor.zig`, which
  builds a `podman run` argv with: `--rm --init`, `no-new-privileges`, all
  capabilities dropped, `--userns keep-id`, read-only rootfs, tmpfs for `/tmp`
  and `/run`, `--pids-limit`, `--cpus`, `--memory`/`--memory-swap`, an explicit
  network policy (`none` by default, or a named network), and only the
  workspace mounted at `/workspace`.
- Environment is explicit. `LD_*`, `PODMAN_*`, `PATH` and `HOME` are rejected,
  so neither the dynamic linker nor Podman control variables can be injected.
  Host secrets, the host home and the Podman socket are never passed.
- The supervisor enforces a wall-clock timeout. On timeout the process is
  killed and the turn is treated as uncertain, never successful.
- Codex is wrapped by this executor when `--worker-executor podman` and a
  worker image are configured; the kernel refuses to start the turn if the
  image is missing rather than silently running on the host.
- The deterministic fake runtime stays local: it is trusted test code, runs
  instantly, and is what the automated demo uses.

## Evidence

`scripts/isolation_test.sh` (9/9): workspace write visible on host, runs as the
invoking UID, outbound connection denied under `--network none`, timeout
returns 124 within 7 s for a `sleep 30`, host secret absent from container
environment, host home and Podman socket not mounted, root filesystem
read-only.

## Limitations

Rootless containers are not a complete hostile multi-tenant boundary; a VM is
required for a stronger threat model. Egress is only as strong as the configured
network policy. Live Codex execution remains unauthorized/unverified.
