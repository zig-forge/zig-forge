# Progress log

Observed results only. Commands run on Debian 13 (trixie), x86_64, 2026-12-14.

## Environment / P0

- Read `docs/zig-forge-migration-spec.md` in full (1106 lines).
- Zig 0.17.1 from `.zig/zig-x86_64-linux-0.17.1` (official tarball,
  statically linked compiler).
- Git 2.47.3 on the host; Git 2.52.0 inside the local Forgejo container image.
- Podman 5.4.2 (rootless). Codex CLI 0.177.4 installed (adapter only; no live
  call). No network access assumed.
- Host has `libsqlite3.so.0` but no `sqlite3.h`, no `libsqlite3.so` linker
  symlink and no `sqlite3` CLI. This drove ADR-0001 (runtime `dlopen` binding).
- Reference checkout: `temp/forgejo` at
  `764c11b45e8ea13965507a581094dbd9193449f4`,
  `v18.0.0-dev-408-g764c11b45e` (the spec proposed v15.0.13 LTS; deviation
  recorded).
- Source census of the reference: 3408 Go files; 56 files in
  `models/issues`; 56 in `routers/api/v1/repo`; `models/pull` contains
  `automerge.go` and `review_state.go`.
- Inspected `models/issues/issue.go`: `IsPull bool` lives on the shared
  `issue` row and numbering is shared per repository. The Zig design keeps the
  shared kernel number space but splits provider-owned data (ADR-0003).

## Toolchain spike

- `zig build` and `zig build test` pass with Zig 0.17.1.
- Zig 0.17's `std.Io` API (`std.process.Init` in `main`, `std.Io.Reader`/
  `Writer`) was adopted; `std.Io.net` replaced the old `std.net`.
- SQLite: schema creation, prepared statements, binding, transactions and row
  reads exercised by unit tests against `:memory:`.
- HTTP/1.1 server via `std.http.Server`; real requests exercised by the demo.
- Child processes: `git`, `git http-backend` and provider executables.
- Framed Unix-socket RPC exercised by the kernel ↔ provider demo.
- Notable toolchain friction: `takeDelimiterExclusive` leaves the delimiter in
  the stream in 0.17.1 (worked around with `takeDelimiterInclusive`);
  `std.Io.Mutex` is intended for Io-managed threads, so cross-thread domain
  stores use a pthread mutex (ADR-0007).

## P1

- Kernel SQLite store: principals, tokens, sessions, repositories, per-repo
  number sequences, locators, provider bindings, event log, audit,
  idempotency.
- Bootstrap CLI: `init`, `user create`, `token create`, `repo create`.
- Argon2id password hashing and SHA-256-digested bearer tokens.
- Real Git smart HTTP through `git http-backend` with kernel auth first.
- Receive policy via a kernel Unix-socket service called from a generated
  pre-receive hook; fails closed when unavailable; quarantine object
  directories are forwarded for ancestry checks.
- Verified in the demo: authenticated clone/push, private-repo read denial,
  non-owner push denial, owner seed push, human merge via CAS lease push.

## P2

- Provider registry/supervision and framed JSON-RPC (4-byte big-endian length).
- Default issues provider (`zigforge-issues`) with its own relational SQLite DB.
- Alternate provider (`zigforge-issues-alt`) with a JSON-document SQLite schema
  and an acceptance-criteria extension; same WorkItems v1 operations.
- Export → binding switch → import preserves issue IDs, numbers, titles,
  assignees and comments; kernel binary digest unchanged.
- In-process pull-request provider with its own DB: create, real diff, reviews,
  inline comments, outdated anchors, merge state.
- Verified in the demo: same issue URL/number after switch, preserved comment
  and assignee, PR and worker references intact, provider outage returns 503
  for issue endpoints while Git fetch continues.

## P3

- Worker principals + profiles (model, reasoning, capabilities, concurrency),
  assignments with a one-active-implementation constraint, turns.
- Native assignment trigger from the ordinary issue assignee path.
- Deterministic fake runtime; real workspace clone, real worker branch and
  commit, policy-checked push, real PR row/link/locator, issue acknowledgement.
- Review changes-requested resumes the same assignment/PR; human approval and
  merge; assignment completes; linked issue closes. Worker merge is denied.
- Codex CLI adapter implemented from verified 0.177.4 help output, with
  fixture-tested tolerant JSONL parsing, resume argument support, and a hard
  `ZIGFORGE_ALLOW_LIVE_CODEX=1` gate. **No live Codex run was performed.**

## Final verification (this run)

- `zig build test`: pass (10 unit tests).
- `bash scripts/demo.sh`: `DEMO PASSED` (full end-to-end).
- `./build.sh build`: containerised musl dynamic build, exit 0.
- `./build.sh image` + `podman run ... version`: runtime image works.

## 2026-12-14 (second milestone)

Committed the prototype as `43aed4a`, then continued.

- **Baseline resolved (item 8):** `reference/UPSTREAM.lock` records the exact
  Forgejo commit `764c11b4…` (`v18.0.0-dev-408`), the requested v15.0.13
  baseline, and why it could not be fetched (no network assumed). Zig
  toolchain hash prefix and Git versions are recorded there too.
- **Component registry and manifests (items 4, 5):** strict manifest parser
  (`src/kernel/manifest.zig`), `provider_instances` registry table,
  `zigforge provider install|list|bind`, and `provider.hello` capability
  negotiation before routing. Adding a component no longer requires a kernel
  change.
- **Language-independent SDK (item 4):** `sdk/protocol.md`, a Python provider
  (`sdk/examples/issues_minimal.py`) and `sdk/conformance.py`. Conformance:
  17/17 checks pass against each of `zigforge-issues`,
  `zigforge-issues-alt` and the Python provider.
- **Isolated execution (item 1):** rootless Podman executor with read-only
  rootfs, dropped capabilities, no-new-privileges, keep-id, cgroup
  CPU/memory/PID limits, explicit env allowlist, network policy and enforced
  wall-clock timeout; wired into the Codex adapter and worker config.
  `scripts/isolation_test.sh`: 9/9 (workspace mount, UID, network denied,
  timeout, host secret/home/socket absent, read-only rootfs).
- **Crash recovery and reconciliation (item 6):** startup reconciliation from
  authoritative assignment/PR state, PR reuse by branch before creation,
  fencing before publication, and one-shot fault injection
  (`src/infra/faults.zig`) for a simulated lost response after PR creation.
- **Benchmarks (item 9):** `scripts/bench.sh` with results in
  `docs/benchmarks.md` (startup 61 ms; issue mutation p50 1.03 ms; list p50
  3.05 ms; push 200×4 KiB 78 ms; clone 39 ms; kernel idle RSS ≈ 7.4 MiB).
- **Resilience suite (item 7):** `scripts/resilience_test.sh` covers concurrent
  pushes, provider crash/restart, interrupted publication with lost response,
  restart reconciliation and unauthorized access.

### Outstanding / deviations

- Item 3 (extract PR and worker domains into separately executing providers)
  is **not done**. They remain in-process providers with their own databases;
  only WorkItems is externally replaceable. This is the next architectural
  task (see ADR-0003).
- Durable event delivery to external consumers (`events.deliver` with
  checkpoints) is not implemented; recovery is state-based (ADR-0011).
- Live Codex execution (W-25) remains BLOCKED: no credentials/budget were
  provided, and the adapter enforces `ZIGFORGE_ALLOW_LIVE_CODEX=1`.
- The requirements document (`docs/zig-forge-migration-spec.md`) is left
  unchanged on purpose: it is the specification baseline, and implementation
  status is tracked here, in `docs/compatibility.md` and in the ADRs.
- **Observed suites at the end of this milestone:**
  - `zig build test`: pass (11 unit tests include the Argon2id round-trip,
    SQLite, stores, and Codex event-parsing fixture).
  - `scripts/demo.sh`: DEMO PASSED (end-to-end, single process tree).
  - `scripts/resilience_test.sh`: 10/10 (concurrent pushes, provider
    crash/restart, lost response after PR creation, reconciliation, authz).
  - `scripts/isolation_test.sh`: 9/9 (real rootless Podman).
  - `sdk/conformance.py`: 17/17 checks for each of the two Zig providers and
    the Python provider.
- Bugs found and fixed by these tests: concurrent-push HTTP deadlock (request
  body is now read fully before the Git backend starts), provider restart
  panic after `kill()` (kill already reaps), provider outage mapping to 503,
  and an assignment-reconciliation gap for crash residue.

## 2026-12-14 (third milestone: Componentized Forge 0.0.3, partial)

- **Pull request domain extracted** into an independently executing provider
  (`zigforge-pullrequests`) speaking PullRequests v1 / Reviews v1 over the
  framed RPC. Contract DTOs moved to `src/contracts/pullrequests.zig`; the
  kernel talks to it through `src/kernel/pr_client.zig` and the supervised
  registry. The kernel never opens the PR database.
- Verified: the full assignment → PR → review → merge demo still passes;
  resilience suite 15/15 including: killing the PR provider returns 503 for
  PR endpoints while issues (200) and Git remain available, and the provider
  restarts on the next call.
- **Workers were NOT extracted** in this run: the worker store is still
  in-process (own database), and the admin CLI opens it directly. This is the
  main outstanding acceptance item.
- The wiki domain, dynamic frontend shell/UI slots, and the generic
  dependency-resolution/event-delivery infrastructure are not implemented in
  this run.
- Live Codex execution remains BLOCKED (no authorization/credentials).

## 2026-12-14 (Self-Development Bootstrap milestone)

- **ZigForge hosts its own source**: `admin/zigforge` created on the running
  instance and `main` pushed (commit `de9f479` at the time). An independent
  bare mirror is kept at `var/mirror/zigforge.git`. The external repository is
  untouched.
- **Native loop on its own repository (deterministic runtime):** issue #16
  assigned to worker `backend` → branch `workers/backend/issue-16-a1` → PR #17
  → changes requested with inline feedback → same PR updated (head
  `9e516d6`→`5c6a91e`) → human approval → merged as `acda0ad` → issue #16
  closed. This verifies the workflow, not live model development.
- **Virtual team**: `architect`, `backend`, `frontend`, `qa`, `reviewer`, one
  concurrent assignment each, created through the admin API.
- **Backlog**: issues #1–#15 created in `admin/zigforge` for the outstanding
  architectural and product work (worker extraction, dependencies, events, UI
  composition, wiki, hardening, SSH, API compatibility, benchmarks, migration,
  CI, MVP UI, execution console, release pipeline).
- **Worker image**: `localhost/zigforge-worker:codex-0.177.4-zig-0.17.1`
  (1.01 GB) built offline from `scripts/worker-image.sh`; verified inside with
  `--network none`: Zig 0.17.1, Codex CLI 0.177.4, Git 2.52.0.
- **Release tooling**: `scripts/release.sh` supports commit-tagged images,
  staging deploy, smoke test, consistent SQLite+Git-bundle backups, explicit
  promotion and rollback. Verified this run: staging deployment of
  `localhost/zigforge:dev` on 127.0.0.1:7879 with a passing smoke test, and a
  backup at `var/backups/20261214T135751Z`. Promotion was NOT performed (it
  requires explicit authorization and would replace the stable instance).
- **Live Codex execution remains pending authorization.** Procedure:
  `docs/live-codex-trial.md`. No paid model request was made.

## 2026-12-14 (Live Worker Bootstrap milestone)

- Added a first-class OpenCode runtime adapter beside Codex, with the same
  worker lifecycle, structured result, session resume, Podman executor,
  timeout and live-authorization gate (`ZIGFORGE_ALLOW_LIVE_OPENCODE=1`).
  Flags verified against installed `opencode v2.4.5`.
- Built both worker images offline:
  `localhost/zigforge-worker:codex-0.177.4-zig-0.17.1` and
  `localhost/zigforge-worker:opencode-v2.4.5-zig-0.17.1`; each verified under
  `--network none` with Zig 0.17.1, Git and the respective CLI.
- Reconciled the self-hosted repository with the external history: merge
  commit `f82e025` contains both the external commits and the independently
  merged PR #17; pushed to `admin/zigforge`. Recovery mirror refreshed.
- Unit tests pass (12). Live execution was NOT performed: no authorization or
  credentials were supplied. Procedure: `docs/live-worker-trial.md`.

## 2026-12-14 (MCP integration)

- Implemented the MCP Streamable HTTP gateway at `POST /mcp`
  (`src/kernel/mcp.zig`): initialize, ping, tools/list, tools/call,
  notifications and DELETE. Bearer-token auth via the kernel; every call runs
  as the authenticated principal and is audited with the calling application.
- 14 kernel tools for repositories, issues, pull requests and workers, plus
  dynamic component tools from installed manifests (`mcp_tools`).
- Verified with curl on a disposable instance: unauthenticated request → 401;
  initialize returns protocol `2025-06-18`; tools/list returns all 14 tools;
  issue_create/issue_assign through MCP persist real issue state. No live
  model client was used.
- Documented in `docs/mcp.md`, including OpenAI Secure MCP Tunnel setup.

## 2026-12-14 (frontend standard adoption)

- Adopted `docs/UI_STYLE_GUIDE.md` as the authoritative frontend standard and
  referenced it from the new project `AGENTS.md`.
- Established `web/` with pinned Web Awesome Core, Lit and TypeScript
  dependencies, strict `tsconfig`, Vite static-bundle config, the canonical
  `--zf-*` token set with the single `--wa-*` bridge (`web/src/tokens.css`),
  a shared SDK surface, and a first Lit/TS component (`zf-status-badge`).
- Applied the tokens incrementally to the existing server-rendered pages
  (inline token block mirroring `web/src/tokens.css`; the full static asset
  pipeline is pending).
- `npm install` cannot run in this environment: no package registry is
  reachable, so the TypeScript bundle is not built yet. Source, configuration
  and the design contract are committed; this is recorded in `web/README.md`.
- `zig build` and `zig build test` still pass.
- Follow-up: the package registry is reachable from this environment after all
  (the earlier no-network assumption was wrong). `npm install`, `tsc --noEmit`
  and `vite build` now run: `web/dist/zigforge-ui.js` (23.4 kB) and
  `zigforge-web.css` (2.65 kB). The kernel serves them at `/assets/` (single
  validated path segments, known content types) and the page loads them with a
  strict CSP. Container image generation also copies `web/dist`.

## 2026-12-14 (live worker bootstrap: OpenCode/SubQ defaults, MCP expansion)

- Default worker configuration is now OpenCode with SubQ Savant on free
  capacity: runtime `opencode`, model `opencode/subq-savant-1.4-free`,
  reasoning `high`. `opencode models` lists both this and the paid
  `subq/subq-savant-1.4`; the paid id is not selected. Codex support remains
  first-class but unused.
- MCP toolset expanded from 14 to 25 tools: repository browsing
  (branches/tree/file), issue editing, PR diff/reviews/review submission,
  worker enable/disable, assignment turns (execution logs), cancel and retry.
  Verified with curl: tools/list returns all 25.
- OpenCode worker image build updated to include Node/npm (frontend
  development); rebuild in progress at the end of the run.
- MCP tunnel instructions now use a dedicated `chatgpt-mcp` identity.
- No live OpenCode assignment was executed in this run (see final report).

### Live OpenCode/SubQ execution (authorized free capacity)

- Runtime smoke: `opencode run --format json -m opencode/subq-savant-1.4-free`
  returned "OK", cost 0, session `ses_d8ad...`.
- Full native lifecycle on a disposable host instance (`var/live`, port 18170):
  issue #1 assigned to `atlas` → real OpenCode execution → `src/math.zig`
  modified with `sub` plus Zig tests → `test.sh` passed → worker branch pushed →
  **PR #2** created. Then changes were requested with inline feedback; the
  worker resumed the same assignment/PR (review_round 1), updated the head
  `6b86663`→`178d2ec`, and a human approved and merged (`a3f8698`).
- Paid Codex capacity was not used. No paid SubQ model was selected.
- Git smart HTTP was reimplemented directly on `git upload-pack|receive-pack
  --stateless-rpc` because the runtime container's Git lacks
  `git http-backend`; real clone, push and clone were verified.
- Self-hosted `admin/zigforge` synchronized (fast-forward) with the current
  implementation; independent mirror refreshed. Existing history, including
  the merged PR #17, is preserved.
- Dedicated MCP identity `chatgpt-mcp` created on the stable instance; its
  scoped bearer token is stored in `var/chatgpt-mcp-token.txt` (mode 600,
  gitignored). It is currently an instance admin because the permission model
  has no per-repository collaborator grants yet (documented risk; OAuth 2.1
  delegated scopes are the planned replacement).
- Container deployment: `zigforge:dev` promoted to stable (`0.0.0.0:7878`)
  after staging and stable smoke tests passed. Git smart HTTP, providers and
  MCP were verified in the deployed container.

## 2026-12-14 (final milestone: MCP identity, regressions, runtime backlog, live self-dev)

- **MCP with the dedicated identity:** `chatgpt-mcp` token exercised against
  the deployed stable instance: initialize (clientInfo `chatgpt-tunnel-sim`),
  `tools/list` (25 tools), `issue_get`, `issue_edit` (revision 1→2) and
  `repo_list`. Kernel audit rows confirm principal, tool, decision and calling
  application. The OpenAI Secure MCP Tunnel transport itself is **not
  verified**: no tunnel client or OpenAI credentials are installed on this
  host. Configuration procedure is in `docs/mcp.md`.
- **Regression suites on the final build:** `zig build test` pass;
  `scripts/demo.sh` DEMO PASSED; `scripts/resilience_test.sh` 15/15;
  `scripts/isolation_test.sh` 9/9; SDK conformance 17/17 for each of the two
  Zig providers and the Python provider. Git smart HTTP clone/push verified
  through the deployed container (self-hosted push).
- **Runtime backlog created in the self-hosted tracker:** #18 Agent Runtime API
  v1, #19 independent containerized runtime wrappers, #20 OCI image-based
  runtime registration (local Podman store first; registry not implemented),
  #21 runtime capability discovery (models/reasoning), #22 removal of
  harness-specific CLI logic from the forge.
- **Live self-development:** issue in `admin/zigforge-dev` assigned to `atlas`
  (OpenCode/SubQ free capacity) → the worker added duplicate-capability
  rejection plus a regression test to `src/kernel/manifest.zig` → PR #2 →
  changes requested (add an explanatory comment) → same session/PR resumed
  (`544fc2f`→`e1fed5f`) → human approval → merged `23a2a2f`. Only
  `opencode/subq-savant-1.4-free` was used; no paid capacity.

## 2026-12-14 (MCP handoff fix and atlas profile)

- **MCP argument mismatch fixed:** the `pr_number` argument was required
  unconditionally for every tool after `repo_get`, so `issue_list`,
  `repo_file`, `repo_tree`, `repo_branches`, `pull_*` and `issue_edit` failed
  with `MissingField` even with correct arguments. It is now parsed only by
  the tools that need it. `repo_get` accepts the advertised `name` (and the
  legacy `repo`).
- **Regression test:** `sdk/mcp_regression.py` boots a disposable instance and
  calls `tools/call` with the exact client argument shapes. Local result:
  **14/14 pass** (repo_list, worker_list, assignment_list, repo_get with
  name/repo, issue_list with/without state, issue_get, pull_list, repo_file
  with/without ref, repo_tree, repo_branches, issue_edit).
- **Worker profile:** `zigforge worker update` added (admin CLI, idempotent
  field update that preserves identity, role and history). `atlas` on the
  stable instance was set twice (idempotent) to runtime `opencode`, model
  `opencode/subq-savant-1.4-free`, reasoning `default`; the other five workers
  are unchanged (`fake`).
- Important limitation: the instance's runtime is selected by the server
  flag `--worker-runtime`, which is still `fake` on the stable container. The
  profile alone does not make atlas live; that requires a deployment, which
  this milestone explicitly forbids.
- The MCP fix is committed locally but **not deployed** (no stable
  deployment), so the instance the tunnel reaches keeps the old behavior until
  an operator promotes it.
