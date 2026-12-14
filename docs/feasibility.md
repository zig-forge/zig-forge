# Feasibility report

Date: 2026-12-14. Investigation run on Debian 13, x86_64.
This report separates **feasibility** from **implementation completeness**.

## 1. Baseline

| Item | Value |
|---|---|
| Forgejo reference | `764c11b45e8ea13965507a581094dbd9193449f4`, v18.0.0-dev-408 |
| Spec baseline request | v15.0.13 LTS (deviation: local checkout only) |
| Zig | 0.17.1, pinned official tarball |
| Git | 2.47.3 host, 2.52.0 in the container image |
| SQLite | `libsqlite3.so.0` loaded at runtime (no header on host) |
| Podman | 5.4.2 rootless |
| Codex CLI | 0.177.4 installed; adapter offline-tested only |

## 2. What actually works

| Gate | Result | Evidence |
|---|---|---|
| F-01 pinned toolchain build | PASS | `zig build`, `zig build test` (10 unit tests) |
| F-02 upstream baseline | PARTIAL | SHA and census recorded; no disposable Forgejo instance was built |
| F-03 bootstrap user/token/repo | PASS | Demo bootstraps admin, second user, worker and private repo |
| F-04 real Git clone/fetch/push | PASS | Demo clones, seeds and pushes with the Git CLI |
| F-05 unauthorized private read/write | PASS | Second user cannot clone private repo or push |
| F-06 protected ref / injection | PARTIAL | Receive policy denies non-owner and non-fast-forward; argv-only Git calls; no dedicated fuzz/injection suite |
| F-07 restart recovery | NOT TESTED | No crash-recovery test in this run |
| F-08 external issue provider CRUD | PASS | Create/get/assign/comment/close through provider RPC |
| F-09 alternate provider conformance | PASS | Same operations exercised after switch |
| F-10 provider replacement | PASS | Same IDs/numbers/URLs/comments/assignee; kernel digest unchanged |
| F-11 provider failure isolation | PARTIAL | Missing provider → 503 on issue endpoint, Git still works; no crash/backoff test |
| F-12 real PR diff/review | PASS | Real Git diff, review at head SHA, inline comment |
| F-13 human merge + concurrent ref change | PARTIAL | CAS lease push and approval checks; no concurrent-race test |
| F-14 duplicates/out-of-order events | NOT TESTED | Idempotency keys exist; no failure-injection test |
| W-01 distinct worker profiles | PASS | Worker principal + profile, separate from humans |
| W-02 native assignment starts worker | PASS | Ordinary assignee API/UI triggers one assignment |
| W-03 human-only assignment | PASS by code path | No worker job created when no worker assignee exists |
| W-04 duplicate/missed assignment | PARTIAL | DB unique active index + in-memory claim; no event-loss test |
| W-05 capacity/queue | PARTIAL | Concurrency limit and queued state implemented; waiting states free capacity; no automated two-issue test |
| W-06 clarification + reply | PARTIAL | Implemented (comment reply resumes), not exercised in the demo |
| W-07 fake runtime implements/tests | PASS | Real branch, commit, test script, PR with evidence |
| W-08 review changes → same PR | PASS | Same PR number, new head, review round recorded |
| W-09 human merges | PASS | Merge commit in Git; issue closed; worker did not merge |
| W-10 unassign/disable mid-turn | PARTIAL | Fencing fields exist; not exercised |
| W-11 crash during turn/PR create | NOT TESTED | |
| W-12 unauthorized mention/self-comment | PARTIAL | Only assignment/review triggers implemented; mention triggers absent |
| W-13 worker merge/protected ref | PASS | Merge API rejects non-human; hook denies worker protected writes |
| W-14 host/peer secrets | PARTIAL | Local executor, no container isolation; Codex live execution gated |
| W-15 limits/unknown cost | PARTIAL | Concurrency limit only; no turn timeout enforcement or cost metering |
| W-16 human changes worker branch | PARTIAL | Head equality check blocks continuation; not exercised |
| W-17 unsupported model/effort | PASS for Codex adapter | Explicit validation error; fake runtime accepts its own profile |
| W-18 closed unmerged PR/issue | PARTIAL | State handling exists; no test |
| W-19 two worker assignees | PASS by code path | Conflict comment, no parallel implementation |
| W-20 unapproved CI workflow change | NOT TESTED | No CI provider |
| W-21 runtime session lost | PARTIAL | Explicit blocked path for workspace/head mismatch; Codex resume unverified |
| W-22 unauthorized network | BLOCKED | No Podman executor / network sandbox in this run |
| W-23 timeout after accepted publication | NOT TESTED | |
| W-24 provider switch with waiting worker | NOT TESTED | PR/worker data are provider-independent by design |
| W-25 live Codex | BLOCKED | No credentials/budget/approval; hard env gate implemented |
| M-01…M-08 migration | NOT IMPLEMENTED | P4 roadmap |

## 3. Genuine modularity evidence

- Issue provider is a **separate executable**, not a Zig module: kernel spawns
  `zigforge-issues` / `zigforge-issues-alt` as child processes.
- Each has an **independent SQLite database**; the kernel never opens them.
- The alternate provider uses a meaningfully different schema (JSON documents
  plus a separate comments table and acceptance-criteria extension) rather than
  the same relational layout under another name.
- Replacement used the canonical export document, not shared tables. Issue ID,
  number, URL, title, assignee and comments survived.
- `sha256(zigforge)` was identical before and after the switch.
- With a missing provider binding, issue endpoints returned **503** while Git
  clone/fetch still worked.

## 4. Zig friction observed

- **std API churn**: 0.17 uses the new `std.Io` reader/writer/process/network
  APIs; porting required reading the installed std sources. This is a
  toolchain-documentation cost, not evidence that the design is impossible.
- **`takeDelimiterExclusive`** in 0.17.1 leaves the delimiter in the stream;
  the CGI header parser had to use `takeDelimiterInclusive`.
- **Cross-thread mutex**: `std.Io.Mutex` is futex-based through the process Io
  instance and is aimed at Io-managed tasks; worker turns run on plain
  `std.Thread`s. A pthread-backed mutex (ADR-0007) removed a real deadlock.
- **Allocator/ownership discipline** was the main source of real bugs:
  arena-borrowed keys escaping a thread, a config pointer to a stack local, and
  a nested lock in a store method. All were found by running the demo, not by
  compilation.
- **SQLite without headers** worked well through a small audited `dlopen`
  binding; no C dependency was vendored.
- HTTP streaming via `git http-backend` was workable with a bounded CGI parser,
  a feeder thread for request bodies, and explicit child cleanup.

## 5. Metrics (observed, this host)

- Source: 6314 lines of Zig across the application, providers, workers and
  infrastructure.
- Unit tests: 10, all passing (`zig test src/tests.zig -lc`).
- Executables: `zigforge`, `zigforge-issues`, `zigforge-issues-alt`.
- Container build: `x86_64-linux-musl`, dynamically linked, succeeds through
  `./build.sh build`; runtime image verified with `podman run ... version`.
- No performance benchmark was run; no claim of performance parity.

## 6. Verdict

**Continue with a narrower scope.**

Rationale: the specification's meaningful GO criteria are met for the vertical
slice - real Git transport, an actually interchangeable issue provider, and
native issue assignment driving a tested PR through human review and merge,
with policy and identity intact. The architecture is demonstrably viable in
Zig. What is *not* demonstrated is Forgejo parity: migration, SSH, Actions,
organizations/permissions parity, webhooks, isolation, and the large failure-
injection/security matrix remain. Continuing the full rewrite is plausible but
its cost is dominated by parity and hardening work, not by the core design.

A "stop" verdict would be dishonest given the working slice; an unconditional
"full rewrite on track" verdict would overstate the evidence.

## 7. Next smallest steps

1. Enforce worker turn timeouts and resource limits; add the crash/lost-response
   reconciliation test (W-11, W-23).
2. Implement the Podman executor for the Codex adapter, with network deny and
   a pinned runtime image; keep live Codex behind explicit approval (W-22/W-25).
3. Add conformance tests that run the same WorkItems suite against both
   providers automatically, including malformed frames and provider crash.
4. Add a concurrent merge/base-movement test around the CAS lease (F-13).
5. Start P4 with a read-only Forgejo SQLite snapshot importer and an ID map,
   using the pinned reference schema.
