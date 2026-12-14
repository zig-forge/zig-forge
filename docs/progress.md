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
