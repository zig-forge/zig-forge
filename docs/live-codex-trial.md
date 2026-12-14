# Live Codex trial procedure

Status: **not executed**. No model credentials or paid-request authorization
were provided in this investigation. The deterministic runtime is the only
verified runtime; the Codex adapter is implemented and fixture-tested.

## What is already in place

- Codex CLI adapter built from verified `codex-cli 0.177.4` help:
  `codex exec --json -C <ws> --sandbox workspace-write -m <model>` and
  `codex exec resume <session>` for review rounds.
- Tolerant JSONL event parsing (unknown events ignored, never treated as
  success), session reference capture.
- Rootless Podman executor: read-only rootfs, all capabilities dropped,
  `no-new-privileges`, keep-id, CPU/memory/PID limits, explicit environment
  allowlist, network policy, enforced wall-clock timeout.
- Hard gate: the adapter refuses to run unless `ZIGFORGE_ALLOW_LIVE_CODEX=1`.
- Reproducible worker image: `scripts/worker-image.sh` builds
  `localhost/zigforge-worker:codex-<ver>-zig-0.17.1` containing the pinned Zig
  toolchain, Git, SQLite runtime and Codex.

## Authorization checklist (all required)

1. The project owner explicitly authorizes paid model requests and a budget.
2. Model credentials are supplied by a secret reference, never baked into the
   image or config. Mount them only into the worker container.
3. A supported model ID and reasoning effort are verified for the pinned CLI
   (`codex --help`, provider docs). Unsupported combinations must be rejected,
   not silently downgraded.
4. Egress is limited to the model endpoint. `--network named` with a dedicated
   Podman network (or an allowlisting proxy) is required; `none` cannot reach a
   model.
5. A disposable repository and worker are used first.

## Exact procedure

```sh
# 1. build the worker image (offline, local artifacts)
./scripts/worker-image.sh

# 2. start an instance with the Codex runtime and Podman executor
export ZIGFORGE_ALLOW_LIVE_CODEX=1        # explicit authorization gate
zigforge serve --data-dir ./var/live --port 7880 \
  --worker-runtime codex \
  --worker-executor podman \
  --worker-image localhost/zigforge-worker:codex-0.177.4-zig-0.17.1 \
  --worker-network named --worker-timeout 1800

# 3. provision a worker with a verified profile
zigforge worker create --data-dir ./var/live --name atlas \
  --model <VERIFIED_MODEL_ID> --reasoning high

# 4. create an issue, assign it to atlas (web or API), then:
#    - worker clones the repo into an isolated workspace
#    - Codex runs in the worker container (network = model endpoint only)
#    - the controller verifies the diff, runs tests, commits and pushes only
#      workers/atlas/issue-N-a1, then opens a PR
# 5. request changes on the PR -> the worker resumes the saved Codex session
#    and updates the same PR
# 6. a human approves and merges; the assignment completes
```

## Known unverified points

- Real JSONL event shape and session ID field for the pinned CLI (fixtures are
  synthetic).
- Whether `codex exec` needs the sibling helper binaries (`codex-exec-server`,
  `codex-code-mode-host`); the worker image includes all `codex*` binaries.
- Auth flow inside the container (`CODEX_HOME`), token refresh and usage/cost
  reporting.
- Model/effort validation against a live provider.

A live run must be reported separately from deterministic tests and must not
be claimed as passing until performed.
