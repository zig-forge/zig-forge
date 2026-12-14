# Live worker trial procedure (Codex and OpenCode)

Status: **not executed**. No credentials or paid-request authorization were
provided. Both adapters are implemented and offline-tested; the deterministic
runtime remains the only verified runtime.

## What is verified

| Capability | Codex | OpenCode |
|---|---|---|
| CLI flags checked against installed version | 0.177.4 | v2.4.5 |
| Non-interactive invocation | `codex exec --json -C <ws> --sandbox workspace-write -m <model>` | `opencode run --format json --auto --standalone -m <provider/model#variant>` |
| Session resume | `codex exec resume <session>` | `--session <id>` |
| Reasoning configuration | `-c model_reasoning_effort="<level>"` | model variant suffix `#<variant>` (documented CLI syntax) |
| JSONL parsing (tolerant) | fixture-tested, unverified live | fixture-tested, unverified live |
| Podman isolation, timeout, cancellation | yes | yes |
| Live authorization gate | `ZIGFORGE_ALLOW_LIVE_CODEX=1` | `ZIGFORGE_ALLOW_LIVE_OPENCODE=1` |
| Worker image | `localhost/zigforge-worker:codex-0.177.4-zig-0.17.1` | `localhost/zigforge-worker:opencode-v2.4.5-zig-0.17.1` |

## Default worker configuration (OpenCode + SubQ Savant, free capacity)

`opencode models` on this host lists both `subq/subq-savant-1.4` and
`opencode/subq-savant-1.4-free`. Because only free capacity is authorized, the
default worker profile is:

- runtime `opencode`
- model `opencode/subq-savant-1.4-free`
- reasoning `high` (encoded as the `#variant` suffix when the model has no
  variant)

Do not select the paid `subq/...` model without explicit authorization.
Worker images for OpenCode include Node/npm so workers can build the frontend
(`npm install`, `tsc`, `vite build`); network access to the npm registry
requires the `named` network policy rather than `none`.

## Authorization checklist

1. Owner authorizes paid model requests and a budget.
2. A supported model ID is verified for each runtime:
   - Codex: `codex --help`, provider documentation.
   - OpenCode: `opencode models` (provider/model list); reasoning variants are
     shown in the model string.
3. Credentials are supplied at run time, never in worker profiles or the image:
   - Codex: a `CODEX_HOME` directory containing `auth.json`, mounted read-only.
   - OpenCode: `$XDG_DATA_HOME/opencode/auth.json` from `opencode auth login`,
     or the provider's API-key environment variable.
4. Egress is restricted to the model endpoint: use a dedicated Podman network
   (`--worker-network named`) or an allowlisting proxy. `none` cannot reach a
   model.
5. A disposable repository and worker are used first.

## Exact commands

```sh
./scripts/worker-image.sh codex
./scripts/worker-image.sh opencode

export ZIGFORGE_ALLOW_LIVE_OPENCODE=1   # explicit authorization gate
zigforge serve --data-dir ./var/live --port 7880 \
  --worker-runtime opencode \
  --worker-executor podman \
  --worker-image localhost/zigforge-worker:opencode-v2.4.5-zig-0.17.1 \
  --worker-network named --worker-timeout 1800

zigforge worker create --data-dir ./var/live --name atlas \
  --model "<verified-provider/model#variant>" --reasoning high
# create an issue, assign atlas, then review the PR:
#   - first turn: branch + PR
#   - request changes: resumes the saved session and updates the same PR
#   - human approves and merges
```

## Known gaps before a live run

- The executor passes credentials only through its environment allowlist; a
  read-only auth-file mount (Codex `CODEX_HOME`, OpenCode `auth.json`) is not
  yet implemented. Prefer adding a narrow secret mount over putting keys in
  the environment.
- Real JSONL event shapes, session-ID fields and usage/cost reporting are
  unverified for both CLIs.
- Model/effort validation against a live provider is unverified.
- No live run may be reported as passing until it is performed and observed.
