# Zig Forge: modular Forgejo migration and native virtual workers

**Engineering specification and implementation brief — v0.2**  
**Date:** 2026-12-14  
**Status:** Feasibility investigation; target architecture, not implemented software  
**Working name:** Zig Forge (placeholder; do not imply official Forgejo affiliation)  
**Primary language:** Zig (mandatory for the new backend and first-party domain components)

## 0. Instructions for the implementing agent

This specification supersedes the earlier Virtual Worker Service (VWS) standalone-service proposal. It retains its native issue assignment, worker identity, execution, review and safety requirements, but incorporates them into a new forge derived from the Forgejo source and behavior. **Do not reinterpret this as a request to build another Go sidecar, to fork Forgejo in Go, or to build a separate issue tracker.**

The immediate goal is a short, practical investigation of how much of Forgejo can be reimplemented in Zig with meaningful domain boundaries. The long-term goal is a self-hosted, feature-rich, component-based Git forge with native agent resources. A complete rewrite is the destination, not a prerequisite for the first demonstration.

### 0.1 Execution instructions

1. Inspect the working repository and toolchain. Preserve existing work. Read this entire document, upstream licensing and any local `AGENTS.md` before editing. Record actual tool versions and source revisions.
2. Obtain a pinned Forgejo source checkout in a separate read-only reference worktree or directory; build or obtain a disposable reference instance. If network access is unavailable, use an existing checkout and record the missing evidence. Do not fetch or use production secrets or databases.
3. Create `docs/feasibility.md`, `docs/upstream-map.md`, `docs/compatibility.md`, `docs/adr/` and `docs/progress.md`. Initial planning should be brief and executable. Continue into implementation during the same agent run; do not stop after producing a plan unless blocked by a genuine environment or authorization constraint.
4. Implement the vertical slices in the priority order in section 21. Make real code changes, build, run tests and record observed output. Prefer a small working slice over numerous stubs. Do not mechanically translate all Go files or create a giant scaffold before proving a vertical slice.
5. The first meaningful demonstration must prove three things: a real Git repository can be hosted, an independently deployable issue provider can be substituted without recompiling the core, and assigning an issue to a virtual worker leads to a real branch and PR prepared for review. A deterministic test agent is acceptable for the first automated demo; a live Codex run is a separate capability test and must be clearly distinguished.
6. Use Zig for the application core, default providers, worker controller, compatibility adapters and migration tooling unless a documented external tool or library is expressly allowed. Git, OpenSSH, databases, established cryptographic libraries, agent CLIs, browser JavaScript/TypeScript, tests and build tooling need not be rewritten. Temporary upstream Go execution is allowed only as a reference or explicitly identified transition bridge, not as the new production core.
7. Prioritize security invariants, data integrity, reproducible tests and compatibility over UI polish or feature count. Unsupported behavior must fail explicitly. Never fake an endpoint, claim parity based on compiling, or mark a test as passing when it was skipped.
8. Record assumptions in ADRs; resolve routine implementation choices without asking the project owner. Escalate only decisions that require secrets, production access, destructive operations, legal commitments or material changes to these requirements. Do not deploy to an existing production Forgejo instance, push to a remote, provision paid services or execute a live paid agent unless explicitly authorized.
9. At the end of the available run, leave buildable code (or explain the exact failure), test commands, actual results, a reproducible demo, a list of incomplete capabilities and the next smallest implementation step. Report the feasibility verdict separately from implementation completeness.

### 0.2 Mandatory vs proposed

MUST / MUST NOT denotes a requirement; SHOULD denotes a preferred default; MAY denotes an optional design. Requirements marked **P0**, **P1**, etc. are milestone-gated, not all required on day one. Examples of routes, SQL tables, Zig pseudocode and configuration are proposed interfaces for the new system, not assertions about existing Forgejo internals or Zig standard-library signatures. Adjust exact syntax to the pinned toolchain and record material departures. An experimental implementation MUST bind to loopback or a private disposable environment and explicitly identify itself as non-production-ready until hardening gates pass.

## 1. Product and architectural goals

Build a Git forge whose normal human experience is recognizable to a Forgejo user, with repositories, issues, pull requests, code review, organizations, permissions and CI integration. Functional domains are replaceable components rather than inseparable application packages. Agent workers are actual assignable users with configurable models, reasoning depth, capabilities and resource limits.

A human should be able to create a worker once, then use the existing development workflow:

1. Create a regular issue, assign it to `atlas` in the standard assignee control.
2. Atlas acknowledges, investigates, asks questions in the issue if necessary, and implements the task in an isolated workspace.
3. Atlas commits and submits a PR, including tests and review notes.
4. A human reviews it; requested changes wake Atlas to resume the same assignment and update the same PR.
5. An authorized human merges. The forge records the result and normal issue-closing semantics apply.

No duplicate issue tracker, task board, mandatory chat client, separate orchestration workflow or hand-transcribed prompt. The forge is the canonical development record. A worker is a persistent identity and configuration, not a permanently active LLM session.

### 1.1 Non-negotiable architecture

- Zig backend. Preserve Git as the source of truth for repository objects and refs; use upstream `git` initially, not a bespoke Git implementation.
- Small, privileged, non-replaceable kernel for identity, authorization, repository identity, component registry, routing, data ownership, audit and policy enforcement. Keep business domains outside the kernel.
- Replaceable first-party domain providers for issues, pull requests, projects, CI, workers, etc. Providers consume explicit versioned contracts, not each other's tables or internal structs.
- A genuine runtime substitution boundary for at least the issue provider; alternate implementations may be written in any language. Merely splitting Zig source into modules is insufficient.
- A single self-hosted install by default, with local provider processes and no mandatory Kubernetes, Kafka, Redis or external orchestration platform. Prefer SQLite initially and rootless Podman for optional deployment and worker execution.
- Stable canonical identities, URLs and permission semantics regardless of provider choice. Providers must not acquire more rights than the calling principal or their installation grant.
- Explicit data migration and verified compatibility with a pinned Forgejo version. Preserve upstream copyright and license provenance.
- Worker execution, CI jobs, plugins and repository content are separate trust boundaries. Agent outputs are untrusted proposals. Review and merge policy is enforced outside the agent.
- The user must not need a different workflow when switching between human and virtual assignees.

### 1.2 Scope tiers

| Tier | Scope | Result |
|---|---|---|
| P0 — investigation | Source census, toolchain spike, dependency choices, fixture/reference harness | Evidence of feasibility, buildable Zig binary |
| P1 — core vertical slice | Login/token, repository creation, real Git HTTP read/write, minimal UI/API, policy checks, persistent events | A tiny usable forge |
| P2 — components | Default issue and PR providers, independent alternate issue provider, provider discovery, UI slot registration, import/export | Demonstrated replaceable domains |
| P3 — agent workers | Native worker provisioning and assignment, fake runtime then Codex, Podman, PR review/resume | End-to-end virtual developer workflow |
| P4 — migration pilot | Read-only Forgejo import, compatibility API/webhooks, SSH, attachments, organizations/teams, CI bridge where feasible | Disposable migrated repository pilot |
| P5 — production evolution | Security review, operations, broader feature parity, compatibility with existing runners/MCP, scaling | Candidate for internal production only after sign-off |

P1–P3 are the preferred short investigation path. P4–P5 define the greater migration, not an expectation that all features will be built in a single run. Do not hide a missing security feature behind the label “prototype”: restrict exposure instead.

## 2. Upstream baseline, licensing and source migration method

### 2.1 Pin the source

Upstream: <https://codeberg.org/forgejo/forgejo>. The official read-only mirror is <https://code.forgejo.org/forgejo/forgejo>. As of this specification date, the official release page lists Forgejo **v17.0.3** stable and **v15.0.13** LTS, both released 2026-12-10. Choose v15.0.13 as the default longer-lived investigation baseline unless the local installation or existing checkout makes another version materially more useful. Verify tags, release assets and support status at execution; record the exact commit hash, not merely a floating branch or `latest`.

Zig's official download page lists **0.17.1** as stable at the time of writing. Prefer a pinned stable compiler; if actual installed libraries or compiler availability require a different version, document the reason and pin it. Do not silently use nightly. The spec avoids relying on unverified Zig std APIs, which have changed across releases.

Example setup (adapt directory layout to the existing repository; never overwrite existing work):

```sh
mkdir -p reference
# Only if no existing reference checkout is present:
git clone https://codeberg.org/forgejo/forgejo reference/forgejo
git -C reference/forgejo checkout --detach v15.0.13
git -C reference/forgejo rev-parse HEAD
zig version
git --version
podman --version
```

Keep the upstream tree separate from product build targets. Track its revision in `reference/UPSTREAM.lock`; do not commit a second full upstream history into the new project accidentally. Build upstream with its own supported Go/Node toolchain or run the exact pinned release image as a reference fixture. Pin image digests when available. Create a separate `reference` data root and port. Never point either implementation at the other one's writable data.

### 2.2 License and provenance

Forgejo v9+ is distributed under GPL-3.0-or-later; older versions through v8 were MIT. Treat this source-derived rewrite as GPL-3.0-or-later by default, subject to project owner/legal review. A translation into Zig is not a way to remove upstream licensing obligations. Preserve existing per-file notices, authorship, compatible dependency notices and any corresponding-source requirements for distribution. Keep a provenance register identifying upstream files/commits, translated portions, reused assets, tests and independently authored components. Verify licenses of icons, templates, translations, JavaScript, vendored code and libraries separately. A separately executing provider does not automatically settle whether it is a separate legal work. Do not promise proprietary relicensing or license compatibility without review. Use a distinct working name and branding until naming rights are reviewed.

### 2.3 Source-driven port, not line-by-line translation

Use the source as an executable specification for mature behavior and edge cases. Keep an upstream-to-new mapping with columns `upstream path/symbol | pinned SHA | behavior | target domain | status | contract tests | license/provenance | known deviations`.

For each ported feature:

1. Locate entry points, authorization middleware, services, model/schema, Git calls, background jobs, notifications, templates, tests and side effects in the pinned source.
2. Trace the full call graph from the request to durable state and downstream events. Identify implicit transactions and cross-domain invariants. Record preconditions, permission rules, error behavior, concurrency, pagination and identifiers.
3. Capture fixture requests, responses, Git effects and webhooks against the disposable reference instance. Translate relevant upstream tests into Zig integration tests or an external compatibility harness. Normalize nondeterminism (timestamps, generated IDs, ordering when unspecified) without normalizing away security or semantic differences.
4. Define the new domain contract before implementing it. Reuse an existing library/tool when sensible; translate behavior rather than Go-specific abstractions. Keep the compatibility façade separate from canonical domain objects.
5. Implement the smallest coherent slice with persistence, auth and tests. Run differential tests. Mark exact compatibility, semantic compatibility, deliberate difference or unsupported. Update the map and provenance.
6. Monitor upstream changes and security advisories. Record whether each relevant upstream fix affects the Zig architecture and port the behavior/test as appropriate. Do not assume a vulnerability is absent merely because the implementation language differs.

### 2.4 Initial upstream component census

The upstream contributor architecture describes `models/`, `modules/`, `services/`, `routers/`, `templates/`, `web_src/` and `tests/`. Candidate subpaths below must be located in the pinned source rather than assumed to exist unchanged. Start with `git grep`, symbol navigation, `go list -deps`, tests and generated Swagger. Inspect actual schema and build tags.

| Upstream area (candidate) | Target owner | Migration action |
|---|---|---|
| `models/user`, `models/auth`, organization/access models, auth services, middleware | Kernel identity & access | Extract user/team/role/token/session and repo authorization semantics; do not carry ORM across |
| `models/repo`, `services/repository`, Git modules and serving entry points | Kernel repository registry + Git domain | Preserve repository identity, storage, lifecycle and Git subprocess behavior |
| Issue models/services and issue routers | Issues provider | Separate work items, labels, milestones, assignees, comments and issue dependencies |
| Pull models/services and merge/review routers | Pull requests provider | Extract PR lifecycle, commit/diff anchors, review decisions and merge gating |
| Shared issue/PR tables and number allocation | Kernel locator + explicit domain contracts | Verify `IsPull` or equivalent, shared numbering, comments and link invariants; do not blindly port shared SQL |
| Project models/services and boards | Projects provider | Reference stable work-item/PR IDs; no direct access to issue DB |
| Actions, runner API, status/checks, artifacts | CI provider | Keep runner external; characterize protocol and trust before advertising compatibility |
| Webhooks, notifications, mail, feeds | Event consumers/providers | Use durable events and isolated delivery; retain compatible payloads at boundary |
| Releases, wiki, LFS, packages, attachments | Separate providers + blob/storage interfaces | Migrate capability by capability; retain bytes/metadata and access checks |
| Search/indexers, caches, queues, cron | Infrastructure/provider consumers | Rebuild derived indexes; use durable jobs for effects |
| REST and web routers, Swagger, middleware | Compatibility façade + kernel routing | Preserve route behavior and security semantics; no direct domain-table reads |
| Templates, frontend assets, i18n | UI shell + provider bundles | Reuse legally and technically suitable assets; rewrite Go template logic; keep URL semantics |
| Migration, dump/restore, admin CLI | Importer + operations | Explicit source version adapters and integrity reports |
| Integration tests and test fixtures | Compatibility test suite | Port behavioral cases and adverse permission cases |
| OAuth/OIDC, SSH keys, webauthn, federation, mirroring | Kernel or appropriate providers | Inventory and defer until required; do not fake support |

A critical research task is the issue/PR coupling. Determine whether upstream uses a single issue row for both; identify all code that relies on shared issue numbers, labels, milestones, participants, comments, notifications and closure. The new design MUST keep public Forgejo-compatible behavior while avoiding database coupling. See sections 5–8.

## 3. Target architecture

```mermaid
flowchart TD
  U[Humans and Git clients] --> K[Zig forge kernel: HTTP, auth, routing, policy]
  U --> T[Git HTTP / SSH transport]
  T --> K
  K --> G[Repository and Git service]
  K --> R[Provider registry and RPC broker]
  K --> C[Forgejo API and webhook facade]
  K --> UI[UI shell and extension slots]
  G --> B[(Bare Git repositories)]
  R --> I[Issues provider]
  R --> P[Pull requests provider]
  R --> J[Projects provider]
  R --> CI[CI provider]
  R --> W[Virtual worker provider]
  R --> X[Additional providers]
  K --> E[(Kernel DB and durable event log)]
  I --> IDB[(Issue-owned data)]
  P --> PDB[(PR-owned data)]
  W --> WDB[(Worker-owned data)]
  E --> R
  W --> EX[Execution supervisor and runtime adapters]
  EX --> SB[Isolated assignment containers or VMs]
  SB --> L[Approved model provider]
  EX --> PUB[Policy-checked publisher]
  PUB --> K
  CI --> RUN[Separate CI runners]
```

### 3.1 Kernel responsibilities

- Instance configuration, bootstrap, authentication, sessions, users, agent principals, teams/org membership, access tokens, SSH key identity, authorization engine and immutable audit attribution.
- Repository registry: stable IDs, namespace/name, visibility, default branch, Git storage locator, lifecycle status; repository units enabled and provider bindings. Git service operations exposed through guarded commands.
- Canonical IDs, repository-local issue/PR numbers, locator and stable routes, per-repo feature permissions, service identities and capability grants.
- Provider discovery, activation, supervision, health, compatibility negotiation, RPC authorization and event routing; not issue business rules.
- Shared infrastructure: durable event log, idempotency, job leases, configuration/versioning, blob references, rate/size limits, tracing and backup coordination.
- UI shell, route dispatch, static asset validation, API façade. A provider must never register arbitrary kernel routes or intercept authentication.

Do not make the kernel a new monolith. It must not import provider domain model types or open provider databases. A new component should require only a manifest, protocol support and authorized registration for its declared extension point; adding an entirely new extension-point contract may require a kernel change.

### 3.2 Replaceable providers

| Domain | Owns | Core-facing contract |
|---|---|---|
| Issues | Issue content, lifecycle, comments, assignees, labels/milestones (initially), dependencies | WorkItems v1 |
| Pull requests | Head/base, merge state, reviews, review comments, checks view | PullRequests v1 |
| Projects | Boards, columns, work-item references, ordering | Projects v1 |
| Worker resources | Profiles, assignments, sessions, budgets, jobs, operational logs | Workers v1 |
| CI/checks | Runs, check evidence, runners, logs, artifacts | Checks v1 |
| Wiki/docs | Wiki repository/content and rendering metadata | Wiki v1 |
| Releases/packages/LFS | Release metadata, package index, object metadata and references | Separate versioned contracts |
| Notifications/webhooks/search | Subscriptions, deliveries, indexes, derived views | Event consumers / search contracts |

For P2, default issues provider MUST be independently running Zig executable and use the exact same public contract as the alternate provider. PRs MAY use an in-process trusted provider for the first slice if its boundary is transport-neutral; externalize later. The full distribution may bundle provider executables and start them automatically. Do not require users to assemble a microservice deployment for ordinary usage.

### 3.3 Modularity levels

- **Domain providers:** replace a functional capability, own its data, expose commands/queries and UI contributions. Out-of-process RPC is the primary stable plugin interface.
- **Infrastructure adapters:** DB, Git, blobs, runner, runtime, clock, mail, HTTP clients; in-process Zig interfaces or external services where useful. Swap through explicit dependency injection.
- **Lightweight policy/event extensions:** later sandboxed WASM/WASI or external processes with capability-scoped imports and resource limits. No arbitrary native code in the kernel for untrusted plugins.
- **Native dynamic libraries:** optional future trusted fast path, never required for replaceability. A C ABI can be designed if a measured need exists; Zig structs, allocators, slices and error unions are not a stable cross-version ABI. No `dlopen`-style plugins in the MVP. If ever added, require ABI version/size fields, fixed-width types, opaque handles, explicit alloc/free ownership, no exceptions across boundary, lifecycle/unload restrictions and compatibility tests.

## 4. Zig implementation and engineering standards

### 4.1 Toolchain choices

| Layer | Investigation default | Required evidence |
|---|---|---|
| Zig compiler | Pinned stable | Build on clean Linux x86_64; record compiler hash/version |
| HTTP server/client | Evaluate maintained Zig library or small vetted C interoperability layer; TLS termination by trusted proxy | Streaming request/response, concurrency, timeouts, path normalization, bounded body parsing, security updates, license |
| SQL | SQLite C API via `@cImport` or maintained Zig binding | Prepared statements, transactions, error/busy handling, migration, backup, allocator discipline |
| Git | Upstream CLI (`git`, `git http-backend`, plumbing commands) | Real clone/push/fetch; timeouts; binary streaming; no shell injection |
| Crypto | Vetted library or supported Zig std cryptographic APIs | Password KDF, CSPRNG, token HMAC/digest, TLS verification, constant-time checks |
| UI | Minimal server-rendered escaped HTML plus native Web Components/JS; optional Svelte later | Real issue assignment and PR review UI; CSP and safe rendering |
| Plugin RPC | Length-framed UTF-8 JSON over local Unix sockets | Version handshake, payload bounds, timeout, cancellation, process restart |
| Agent execution | External Codex CLI / deterministic test runtime; rootless Podman | Verified adapter protocol, isolation tests, session resume |
| Tests | `zig build test`, integration harness (shell/Python acceptable), upstream reference container | Reproducible test commands and observed results |

Do not select a web framework merely because it appears popular; check current supported Zig versions, maintenance, licensing, streaming and security. A short spike should build an HTTP endpoint, stream a Git pack, perform a SQLite transaction, spawn/cancel a child, and exchange plugin messages. If a library fails, document and choose a simpler vetted alternative. Avoid rolling your own TLS, HTTP parser, password hashing, Git pack parser or SSH implementation.

### 4.2 Memory, IO and error handling

- Explicit allocator ownership; document lifetime and free responsibilities at module boundaries. Use bounded request arenas for short-lived decoding, never retain request-borrowed data in queues or provider state. Owned values must be copied or moved with clearly defined ownership.
- Use safe Zig build modes for development/production initially (Debug and ReleaseSafe); measure before enabling any unsafe optimization. Do not use assertions/unreachable to handle remote input; return typed errors and safe HTTP status.
- Enforce maximum lengths, integer overflow checks, bounded nesting, timeout and concurrency limits. Test malformed UTF-8/JSON, NUL bytes, oversized messages, partial reads, truncated streams, invalid state transitions and allocation failures.
- Use typed IDs and explicit auth context; no ambient global mutable principal. No raw SQL concatenation from user input. Centralize conversions at boundary.
- Limit child process count, output, memory, timeout and file descriptors; drain stdout/stderr concurrently to avoid deadlock, signal process groups and reap children. Close descriptors on exec, sanitize env and cwd. Use argument arrays, not shell interpolation.
- Make process shutdown cooperative and bounded; stop admission, drain or fence jobs, flush events, close sockets/DBs. Avoid shared mutable state without documented synchronization. For P1 one controller/process per data directory; multi-instance requires a separately designed locking/coordination model.
- Do not leak credentials, private paths or stack traces to clients. Structured logs carry request ID, actor ID, repository ID, component ID, error code and correlation ID.

### 4.3 Repository layout

```text
build.zig
build.zig.zon
src/
  main.zig
  kernel/{config,identity,authz,repository,registry,router,events,audit}/
  contracts/{common,workitems,pullrequests,workers,checks,events}/
  infra/{db,git,process,http,crypto,blob,clock}/
  compat/forgejo/{api,webhooks,import}/
  ui/{shell,slots,render}/
  providers/
    issues/{main,domain,store,rpc,ui}/
    issues_alt/{main,store,rpc,ui}/
    pullrequests/{domain,store,rpc,ui}/
    workers/{registry,scheduler,policy,executor,runtime,publisher,reconcile}/
    checks/
  cli/
sdk/{protocol,schemas,examples}/
web/{shell,components,styles}/
migrations/{kernel,issues,pullrequests,workers}/
reference/UPSTREAM.lock
docs/{adr,feasibility.md,upstream-map.md,compatibility.md,progress.md}/
images/{forge,worker-codex}/
deploy/{quadlet,compose,proxy}/
tests/{unit,contract,integration,differential,security,fixtures}/
scripts/{bootstrap,reference,demo,verify}/
```

Actual file decomposition is flexible; enforce dependency direction: contracts depend only on common types; infrastructure does not import provider business domains; kernel imports contracts, never provider models; providers depend on contracts and their own infrastructure; compatibility/UI call the same authorized application commands as public API. Keep the CLI and RPC entrypoints thin. Use build targets for each executable and test suite. Include dependency lock/hashes, notices and reproducible build instructions.

## 5. Canonical domain model and ownership

### 5.1 Identity and references

Use immutable typed IDs, independent of usernames, repository names, provider choices and SQL row IDs. UUIDs generated using secure randomness are a reasonable default; imported legacy numeric IDs are maintained in explicit mappings. A repository has an immutable `RepoId` and mutable `owner/name`; aliases and redirects preserve old links where safe. Every externally addressable object has a canonical reference, for example:

```json
{
  "kind": "work_item",
  "id": "opaque-immutable-id",
  "repository_id": "opaque-repo-id",
  "number": 142
}
```

A canonical locator owned by the kernel maps `(repository_id, number)` to a typed work-item or PR identity. Allocate numbers atomically and monotonically in one shared per-repo namespace for issues and PRs (verify exact upstream behavior). Gaps are permitted; IDs/numbers are never reused. If provider creation fails after reservation, reconcile or tombstone the reservation; never resolve a number to a different object. For imports, reserve exact historic numbers and seed the next number above all occupied numbers. Expose upstream-specific numeric IDs through a separate compatibility mapping; never assume those IDs are globally unique across object kinds or source instances.

### 5.2 Principal and repository model

| Object | Key fields / semantics | Owner |
|---|---|---|
| Principal | ID, type `human/worker/service`, login, display name, enabled, created/updated, credential revision | Kernel |
| Organization/team | Stable IDs, name, membership, repo/unit grants, role | Kernel |
| Session/token/key | Principal, scope, expiry, digest/key, revocation, last-use audit | Kernel |
| Repository | ID, namespace, name, visibility, default ref, storage locator, status, owner, revision | Kernel |
| Provider binding | Repo/org/global scope, capability, provider instance, config/version, generation, state | Kernel |
| Number/locator | Repo ID, number, kind, object ID, provider binding, lifecycle | Kernel |
| Issue | ID, repo, number, author, title/body, state, assignees, labels/milestone, revision | Issues |
| PR | ID, repo, number, author, head repo/ref/SHA, base ref/SHA, status, merge result, revision | Pull requests |
| Comment/review | ID, parent typed reference, author, body, timestamps, anchor where applicable, revision | Owning provider |
| Project membership | Project ID, typed object ref, column/order, revision | Projects |
| Worker profile | Worker ID, kernel principal ID, role, runtime config revision, policies, limits | Workers |
| Assignment | ID, repo, issue, worker, generation, session, branch, PR, state, revision | Workers |
| Execution/check | Run ID, assignment or PR ref, SHA, provenance, status, artifact refs | Workers or CI |
| Artifact/blob | ID, digest, size, content type, storage locator, owning domain and access policy | Blob store + owner |

Every reference crossing domains is a typed ID or a versioned DTO, not a joined row or borrowed pointer. Kernel validates repo visibility on all lookups. Providers check their own domain permissions using the centrally supplied principal and policy; the kernel validates object/repo binding before exposing any response.

### 5.3 Shared discussion and metadata

Forgejo's issue/PR overlap is a real migration complication. Do not solve it by sharing the issues provider's database with PRs. For P2, issues own their discussion, labels, milestones and assignees; PRs own their discussion, reviewers and state. Label/milestone **definitions** and their stable IDs are initially supplied through a work-items taxonomy contract (or a small separate taxonomy provider if the upstream census warrants it). PR metadata may refer to those definitions through the contract, but PRs own their own associations. Define label/milestone deletion and rename events; preserve missing references as explicit tombstones until reconciliation. Do not delete PR metadata when replacing an issue provider. Long term, a common discussion or taxonomy provider may be extracted if it offers demonstrable value; keep the owner unambiguous. Link PRs to issues using canonical IDs and user-visible numbers; closing keywords are evaluated by a deterministic authorized merge-event consumer, not by an agent or arbitrary push.

### 5.4 Consistency and transactions

A domain writes its state, idempotency record and local outbox in one transaction. Other domains observe durable events and apply idempotent commands; no global distributed transaction is promised. Cross-domain operations use explicit saga states, retries and compensation (e.g. reserve number, create issue, finalize locator; cancel/tombstone on permanent failure). Never expose a partly created object as successfully complete. Persist the operation correlation ID before external effects, and reconcile on lost responses. Use optimistic revision checks for edits; return conflict rather than silently overwrite. A provider outage must not corrupt core or other domains; availability of dependent operations can be reduced and clearly reported. Security decisions (permissions, revocation, protected refs) are authoritative at action time, not eventually consistent guesses from an event projection.

## 6. Provider protocol, SDK and component lifecycle

### 6.1 Manifest and discovery

The administrator installs a provider from a locally controlled directory or verified package. The kernel does not download and execute arbitrary URLs or repository-supplied plugins. Each installed provider has a unique ID and immutable version/digest. Provider registration is separate from binding it to a repo. A manifest is strict JSON (TOML may be used for operator config if a vetted parser is selected). Example:

```json
{
  "manifest_version": 1,
  "id": "builtin.issues",
  "version": "0.1.0",
  "protocol": {"major": 1, "minor": 0},
  "provides": [{"capability": "workitems", "major": 1, "minor": 0}],
  "requires": ["kernel.identity@1", "kernel.repository@1", "kernel.locator@1"],
  "entrypoint": "bin/zigforge-issues",
  "transport": "unix-jsonrpc",
  "permissions": ["repo.metadata.read", "workitems.own.read", "workitems.own.write", "events.publish.workitems"],
  "subscriptions": ["repository.archived.v1", "principal.revoked.v1", "pull_request.merged.v1"],
  "data_schema": 1,
  "ui": {"bundle": "ui/manifest.json", "slots": ["repo.navigation", "repo.workitems", "issue.detail"]}
}
```

The manifest is a request, not an authorization grant. Operator approves capabilities; kernel intersects them with configured policy. Validate package paths, digest, signature if supported, executable ownership and mode; resolve dependencies and reject missing/incompatible capabilities or cycles unless explicitly supported. Avoid shell evaluation of entrypoints. Record provider executable path/digest, configuration version, resource limits and approved grants in registry. Secrets are referenced, not embedded. Never expose all kernel secrets or a database path through environment variables.

### 6.2 Wire protocol

P2 default: JSON-RPC 2.0-style messages framed by a 4-byte unsigned big-endian payload length and UTF-8 JSON, over a private Unix domain socket. This framing is specific to this project, not standard JSON-RPC transport. Reject zero/oversized frames (default 1 MiB control plane, configurable bounded upper limit); stream large blobs through separately authorized handles. Support partial reads/writes; no newline assumptions. Authenticate local peer via protected socket directory, OS credentials where supported and per-instance bootstrap/session token; never accept arbitrary provider-supplied actor identity. Run provider under separate restricted UID/container for a genuine trust boundary. A local process with the same OS identity is not a security sandbox.

- Handshake `provider.hello` advertises protocol, capabilities, versions and schema; `kernel.configure` returns instance identity, authorized capability grants, relevant config, supported features and contract revision. Negotiate exact compatible major and supported minor/features; reject incompatibility. Unknown optional response fields may be ignored; unknown required features are rejected. No silent downgrade of security features.
- Commands have globally unique request/correlation IDs, actor/delegation context, repository scope, expected revision, idempotency key and deadline. Kernel creates this envelope; provider-to-kernel callbacks use an independently authenticated service identity and signed/opaque scoped delegation, not fields invented by the provider.
- Queries have cursor/limit, scope and deadline. Cursors opaque and scoped; no unbounded list operations. Results use stable enum/error codes and optional structured field errors. Cancellation is cooperative; a timed-out mutation may have succeeded. Query idempotency status before retrying.
- Concurrent requests are supported only after negotiated capability; initially serialize per connection, use bounded connection pool and avoid callbacks that deadlock the original request. Use separate callback channel or asynchronous dispatch. Enforce backpressure and per-provider admission limits.
- Health includes readiness, version, schema, backlog and degraded reasons; liveness alone does not mean safe to route. On crash restart with backoff and circuit breaker; surface capability unavailable (503) rather than silently switch to a provider with stale data.

Example kernel-to-provider command (illustrative, not a Forgejo API):

```json
{
  "jsonrpc": "2.0",
  "id": "request-47",
  "method": "workitems.assign",
  "params": {
    "context": {
      "contract": "workitems@1",
      "actor_id": "principal-human-1",
      "repository_id": "repo-9",
      "correlation_id": "operation-47",
      "delegation_ref": "opaque-kernel-issued-reference",
      "deadline_ms": 5000,
      "idempotency_key": "assign-operation-47"
    },
    "issue_id": "issue-142",
    "assignee_ids": ["principal-atlas"],
    "expected_revision": 8
  }
}
```

Successful response returns canonical object/ref, new revision and effect status. Error codes: `invalid_argument`, `unauthenticated`, `forbidden`, `not_found`, `conflict`, `unsupported`, `unavailable`, `resource_exhausted`, `deadline_exceeded`, `internal`. Map to HTTP status appropriately; avoid private-resource enumeration (404 where required by policy). Preserve machine-readable errors for agents/MCP. Do not send secrets or internal stack traces.

### 6.3 Required common operations

| Operation | Purpose |
|---|---|
| `provider.hello`, `provider.health`, `provider.shutdown` | Lifecycle |
| `provider.describe` | Capability, contract version, feature flags, UI/schema metadata |
| `provider.validate_config` | Validation without side effects |
| `provider.operation_status` | Query durable outcome of idempotent mutation |
| `provider.export` / `provider.import` | Versioned canonical dataset and manifest; streaming; staging only |
| `provider.reconcile` | Repair/replay derived state; bounded idempotent |
| `events.deliver` / checkpoint acknowledgement | Durable event subscription |
| `kernel.authorize`, `kernel.resolve_ref`, `kernel.reserve_number`, `kernel.blob.*` | Guarded kernel service calls |

Implement schemas and a minimal language-neutral SDK: protocol document, JSON schema files, canonical examples, conformance harness and sample Zig alternate provider. Add other SDKs only after contract stabilizes. Use explicit DTO versioning; never serialize Zig memory layouts. Additive optional fields can be minor changes; breaking semantics or required fields need a major version and migration. Define feature negotiation and a deprecation window; a provider may reject an unsupported operation, not invent successful results.

### 6.4 Binding and replacement

Resolution order: repo override > organization override > instance default. Each enabled capability has exactly one authoritative provider binding per repo at a time; disabled capabilities return explicit not-enabled errors and no UI tab. Mandatory core capabilities cannot be disabled. Binding identity and generation travel with jobs/events; stale in-flight commands are fenced. A provider that loses its grant cannot continue publishing effects.

Replacement procedure (admin only):

1. Validate alternate provider compatibility, dependencies, license, permissions, schema and import support. Record current binding and make recoverable backup.
2. Mark capability quiescing; stop new writes, wait/fence active operations, drain outbox/checkpoint. Keep authorized reads if safe. Pause affected workers and automation.
3. Export canonical data with schema/version, counts, digests, repo scope, last event checkpoint, ID/number/author/revision maps and blob references. Import into **staging** target with no live side effects. Preserve IDs, comments, timestamps, assignees, labels, states and references; report unsupported fields explicitly.
4. Validate counts/checksums and semantic parity; test read queries and references (existing PR links, worker assignments, projects). Reject unresolved required mappings. A replacement provider may implement a different internal schema; that is the point of the export contract.
5. Atomically update kernel binding and generation, activate target, restore subscriptions, replay relevant events from checkpoint and re-enable writes. Verify old URLs/IDs and native workflows. Keep source snapshot read-only for rollback.
6. Rollback before target writes can restore old binding; after target writes, require reverse export/import or restore with explicit data-loss approval. Never run two authoritative writers for one repo/capability. Cross-provider migration is not assumed lossless without conformance tests.

**P2 required demo:** start default issue provider A, create an issue with comment/assignee and related PR, stop writes, export, import into separately built Zig provider B (use meaningfully different persistence layout or behavior such as optional structured acceptance criteria), switch binding, reopen same URL, read/edit/assign it, receive events and keep PR/worker references valid. No kernel rebuild or source changes. Demonstrate provider failure does not stop repository clone or unrelated repo/provider use. A second executable reusing identical internals under a different name is not sufficient proof.

### 6.5 Example operator configuration

```toml
schema_version = 1
[server]
listen = "127.0.0.1:8080"
public_base_url = "http://127.0.0.1:8080"
data_dir = "./var/dev"
registration = "closed"

[database]
kind = "sqlite"
path = "kernel.sqlite"

[providers.defaults]
workitems = "builtin.issues"
pullrequests = "builtin.pullrequests"
workers = "builtin.workers"
checks = "builtin.checks"

[[providers.installed]]
id = "builtin.issues"
manifest = "providers/issues/manifest.json"

[[providers.installed]]
id = "example.issues-alt"
manifest = "providers/issues-alt/manifest.json"

[[repositories.overrides]]
repository = "example/demo"
workitems = "example.issues-alt"
```

Illustrative only. In practice provider replacement must run the transactional admin procedure, not take effect from an unchecked TOML edit. Validate config, reject duplicate IDs/keys, unsupported schema, invalid paths and unknown security options. Config revisions are auditable; secret references use a restricted resolver. Provide `config validate` and effective configuration inspection with redaction.

## 7. Issues and projects

### 7.1 WorkItems v1

Required commands: `create`, `get`, `list`, `update`, `assign`, `unassign`, `comment.create`, `comment.list`, `comment.update`, `close`, `reopen`, `labels.list`, `labels.create/update`, `labels.set`, `milestones.list/create/update`, `milestone.set`, `links.list/add/remove`, `export/import` and `operation_status`. P2 minimal subset is create/get/list/update/assign/comment/close/reopen and export/import; others are declared unsupported until implemented. Every mutation checks actor permission, repo scope, allowed transition and expected revision. Assignees must exist, be eligible under repo policy and not disabled. Humans and workers share the same identity list. Workers have no separate issue type. Human/worker co-assignment is allowed. Worker provider determines automatic execution eligibility and conflicts, not the issue provider.

Issue fields: stable ID/number, repository, author, title, Markdown body, state, assignee IDs, labels, milestone, created/updated/closed timestamps and actor, comment count, revision, typed links, optional extension fields under provider namespace. Avoid using agent-specific data as mandatory issue fields. Structured acceptance criteria, custom statuses, priorities and dependency DAG are optional provider features (MVP ordinary Markdown requirements are enough). Preserve open/closed compatibility semantics even when richer states exist; define mapping and avoid hidden issue closure on provider changes.

Events include `work_item.created.v1`, `.updated`, `.assignment_changed`, `.comment_created`, `.comment_updated`, `.closed`, `.reopened`, `.linked`, `taxonomy.changed`. `assignment_changed` contains before/after assignee IDs, actor, issue revision and repo ID. `comment_created` contains author and comment ID; downstream fetches authorized body when needed. Edits to requirements while a worker is running advance revision; worker obtains fresh context and revalidates before publication.

### 7.2 Projects and advanced metadata

Projects provider owns boards, columns, cards/order, views, filters, project memberships and cross-repo links. It uses work-item/PR typed refs and calls their owners for authorized display metadata. No direct SQL joins across domains. Cross-repo access is checked per object, not just board membership. Milestones can initially remain in issues taxonomy; later extract planning metadata with explicit migration. Default project behavior should match Forgejo only after fixture verification; alternate providers may expose custom planning views without imposing them on ordinary issue workflows.

## 8. Pull requests, reviews and merge integrity

### 8.1 PullRequests v1

Required commands: `create`, `get`, `list`, `update`, `comment.create/list`, `review.request`, `review.submit`, `review.list`, `diff.get`, `checks.list`, `mergeability.get`, `merge`, `close`, `reopen`, `link_work_item`, `export/import`. P2 implement a single-repo head/base PR (fork support later), real diff, comments, review requests/decisions, merge and close. Reject unsupported modes rather than pretend. PR model binds head repository/ref/SHA and base ref/current SHA; states open, closed-unmerged, merged. Record merge commit/result SHA and authorized actor. Review decisions include reviewer ID, head SHA, timestamp and state; approval policy determines stale approvals after changes. Inline comments anchor to commit/diff path/side/line; preserve original anchor on outdated diff and mark outdated, not silently move to wrong code.

### 8.2 Merge enforcement

- Kernel/Git policy is the final authority for all ref mutations, including HTTP push, SSH push, API merge, web merge, hooks and worker publishing. Do not rely solely on UI buttons or PR provider claims. Configure protected default branch with independent human approval and required checks as appropriate. Workers cannot merge or approve their own implementation in P3; publisher lacks target-ref write authority.
- Evaluate permissions, current base/head SHA, branch protection, required reviews/check results, conflicts and merge strategy immediately before update. Required check evidence must bind to the exact candidate SHA/context defined by policy; an agent-authored text claim or check spoof is not sufficient. Distinguish no configured checks from checks skipped or unknown.
- Use repository-scoped synchronization and compare-and-swap ref updates (e.g. `git update-ref` with expected old SHA) so a concurrent push cannot invalidate checks or reviews between evaluation and merge. If changed, reject/recompute and require appropriate review. Do not bypass receive hooks by invoking plumbing without equivalent policy enforcement.
- P2 support one explicitly documented merge mode (e.g. merge commit) using verified Git commands in isolated temp worktree or safe plumbing. Preserve author/committer identity according to policy; never rewrite user history to resolve conflicts automatically. Clean temp state and return actionable conflicts. Add squash/rebase/merge queues/forks later.
- Merge crosses Git and SQL: persist intent with operation ID and expected refs/SHA; after Git update record actual result and event. On crash reconcile ref history and recorded intent; do not mark merged on uncertainty or repeat destructive operations. Record direct pushes separately from verified PR merges. Handle no-op/already-merged conditions explicitly.
- Normal issue closing on linked PR merge is performed by issue provider consuming authenticated merge event, per repo closing-keyword policy and supported semantics. In P3 no worker manually closes implementation issue. Closing an issue or PR without merge is not a completed worker assignment.

PRs must continue to work when issue provider changes or is temporarily unavailable; link lookup may degrade, but PR state and review authorization remain intact. If policy requires a work-item check and provider is unavailable, fail closed for merge rather than bypass it.

## 9. Git storage and transport

### 9.1 Repository storage

Use real bare Git repositories under a kernel-owned data root, preferably keyed by stable repo ID (not mutable owner/name). Repository creation is a durable operation: reserve metadata, initialize bare repo in staging, validate, atomically rename within same filesystem and mark ready. Recover or quarantine incomplete creations. Rename/transfer updates registry and aliases; do not build arbitrary filesystem paths from URL strings. Deletion is a staged tombstone with retention and explicit purge; coordinate refs, blobs, jobs, worker cancellation and audit. Repository permissions apply to all object reads, including raw files, archive, diff and LFS.

Use a constrained Git adapter for commands such as init, ls-remote, rev-parse, cat-file, show, diff, log, update-ref and maintenance. Pass argv safely and validate refs with Git's supported validation; use `--` where applicable, distinguish ref/path/option arguments, resolve object IDs before use, handle SHA-1/SHA-256 object formats explicitly (P1 SHA-1 baseline; reject unsupported formats). Never execute repository hooks/config/filter helpers supplied by an untrusted repository. Imported bare repos must be inspected for unsafe config, alternates, hooks, external object references, symlinks, executable helpers and ownership. Disable unsafe local protocol, external diff, submodule recursion and arbitrary filters by default; review exceptions. Limit object/file sizes, output, subprocesses, CPU/time and storage; avoid materializing whole packfiles or diffs in memory. Treat Git filenames, commit messages and diffs as untrusted bytes; handle encoding safely and escape UI.

### 9.2 Smart HTTP (P1)

Use upstream `git http-backend` or equivalent audited Git service. Implement a safe CGI bridge: map normalized URL to a registered repo, authenticate, authorize requested service (read/fetch vs write/receive), set controlled CGI env (`GIT_PROJECT_ROOT`/`PATH_INFO` or equivalent safe mapping, request method, query, content type, authenticated `REMOTE_USER`, remote address, optional `Git-Protocol` forwarding), stream body to child and parse bounded CGI headers/status before streaming stdout. Never blindly pass request headers as environment variables. Do not trust client-supplied `REMOTE_USER`, repo paths or service names. Enforce auth on discovery and subsequent POSTs; avoid unauthorized repository existence leaks. `GIT_HTTP_EXPORT_ALL` if used must be safe only after kernel authorization; no direct access to backend CGI. Reject unimplemented dumb HTTP or other paths explicitly. Use trusted TLS reverse proxy for non-loopback; support HTTPS clients via standard Git credentials/PATs. Do not put PATs in URLs or logs.

Use controlled receive-pack hook(s) that call kernel policy via private authenticated local IPC; bind trusted actor/repo/operation to hook context. Validate every ref update including deletes, non-fast-forward, tags, hidden refs and multi-ref pushes. Reject if policy service unavailable. Record accepted ref changes durably via hook intent/outbox plus reconciliation of actual refs; use post-receive only as a notification signal, not sole security enforcement. Do not permit arbitrary user-defined server hooks. Enforce policy for internal API/merge ref updates too. Test real `git clone`, `git fetch`, `git push`, empty repos, binary pack streaming, authorized branch creation and denied protected-branch update.

### 9.3 SSH (P4)

Use system OpenSSH and dedicated unprivileged Git account with forced-command wrapper written in Zig, not a new SSH server. Map SSH public key to principal and credential revision; restrict PTY, forwarding, shell, user rc and arbitrary command execution. Parse exact supported Git commands (`git-upload-pack`, `git-receive-pack` and optionally `git-upload-archive` if supported) using strict grammar; resolve registered repo via kernel and enforce same authorization/policy. Never `eval` or execute `SSH_ORIGINAL_COMMAND` via shell. Regenerate authorized keys from canonical DB; revoke promptly; prevent direct filesystem access via SSH. Test revoked keys, unknown paths, malicious arguments, fetch/push and protected refs. HTTP-only is acceptable for P1–P3; report SSH unsupported.

### 9.4 Repository browser and other Git features

P1 UI: list repositories, default branch, recent commits, tree and escaped file view; bounded diff/log. P4+: branch/tag management, compare, blame, commit comments, archive download, wiki repos, mirrors, submodules, LFS, signed commits, branch protection parity, fork graph and maintenance. LFS requires separate authenticated object API, quota and digest checks. No external storage backend or arbitrary Git configuration until vetted. Preserve actual commit objects/refs during migration, not merely a working-tree copy.

## 10. Identity, access control, secrets and audit

### 10.1 Authentication

Closed registration and bootstrap admin via local CLI (one-time, no default credentials). P1 support local human login and scoped personal access tokens; workers and services use separate principal types and credentials. Hash passwords using a vetted Argon2id or comparable supported password KDF with per-user random salt and recorded parameters; enforce sensible cost and rate limit to avoid DoS. Generate tokens/session IDs with CSPRNG, store only digest/HMAC as appropriate, show raw value once, redact logs. Use secure session cookies (Secure under TLS, HttpOnly, SameSite appropriate), session rotation, CSRF protection for browser mutations, origin checks, timeout/revocation. Use standard authorization headers for API; never expose tokens via query strings or browser local storage. Verify imported credentials only with known compatible algorithms or require explicit reset. OIDC/LDAP/OAuth/passkeys/2FA are later migration capabilities, not implemented by a fake login proxy.

### 10.2 Authorization

Define a deny-by-default central policy service for `principal`, `org/team`, `repository`, `unit`, `object`, `operation` and optional ref constraints. Roles: instance admin, org owner, repo admin, maintainer/write, read, public/anonymous read where enabled; exact Forgejo mapping requires fixture tests. Independent repo/unit permission for issues, PRs, code and CI where supported. Separate account capability, token scope, repo membership, provider grant, worker config, action policy and current revocation; effective permission is the intersection, never the union of extra privileges. Worker principal cannot perform admin, own-PR approval, protected-target writes or merge by default. Service identity cannot impersonate arbitrary users; explicitly scope delegated actions and audit both actor and service. Provider cannot use an arbitrary actor ID from a JSON body as authorization proof.

Test every API and UI mutation, Git path, provider callback, blob and event query under anonymous, read, write, admin, worker, revoked and cross-repo principals. Authorization must be consistent across access channels. Sensitive events are filtered for recipient authorization at delivery time; a subscription is not permission to read all repos. Policy revocation invalidates leases/grants immediately for future effects; already accepted external effects are reconciled and reported.

### 10.3 Secrets and audit

Secret refs resolve inside privileged supervisor or secret broker. Use owner-only file/systemd credential/Podman secret or external vault adapter; no plaintext in config, DB events, model prompts, logs, repo clones or plugin manifests. Worker-specific model credentials are separate from forge credentials; use brokered short-lived auth when supported, never host home mount. Rotate and revoke keys and worker tokens. Audit records include actor, delegated service, action, repo/object/ref, decision, policy/config revision, timestamp, operation ID and result; restrict read/export access and define retention. Preserve attribution when importing, including deleted/unknown legacy users as non-login tombstones. Log security-sensitive actions even when denied; avoid recording secrets or full private prompts by default. Do not claim tamper-proof audit until external append-only anchoring or equivalent is implemented.

## 11. Persistence, event bus and reliability

### 11.1 Storage architecture

Default local deployment: one kernel SQLite database and one independent SQLite database per provider instance (or another provider-owned store behind the same contract), local filesystem Git/blob storage. SQLite WAL, foreign keys enabled on each connection, busy timeout, prepared statements, explicit transactions, integrity checks and tested backups. Do not put SQLite WAL on unsupported shared/network storage; single controller per data directory. Provider cannot attach another provider's DB or use its credentials. For P1 a trusted in-process provider may use its own connection/store; do not make SQL joins across domains. PostgreSQL is a later storage adapter, not an MVP prerequisite. Use schema migrations with numbered versions, checksums, transactional application where possible, preflight backup and explicit incompatible/downgrade policy; never silently drop unknown data.

Minimum logical tables (types are illustrative; actual schema in version-controlled migrations):

| DB | Tables and important keys |
|---|---|
| Kernel | `principals`, `organizations`, `teams`, `memberships`, `repository_grants`, `credentials`, `sessions`, `repositories`, `repo_aliases`, `repo_number_sequences`, `object_locators` (unique repo+number and typed ID), `provider_instances`, `provider_bindings` (unique scope+capability), `binding_generations`, `operation_intents`, `event_inbox`, `event_log`, `delivery_checkpoints`, `jobs`, `idempotency`, `audit`, `legacy_id_map` |
| Issues | `issues` (unique repo+number and canonical ID), `issue_assignees`, `issue_comments`, `labels`, `issue_labels`, `milestones`, `issue_links`, `outbox`, `idempotency`, `consumer_inbox` |
| PR | `pull_requests`, `pr_links`, `pr_comments`, `reviews`, `review_comments`, `review_requests`, `merge_intents`, `outbox`, `idempotency`, `consumer_inbox` |
| Workers | `workers` (unique principal binding), `worker_config_revisions`, `assignments` (unique issue+worker+generation; one active implementation per issue), `turns`, `feedback`, `runtime_sessions`, `workspace_records`, `jobs`, `leases`, `publication_intents`, `budget_ledger`, `artifact_refs`, `outbox`, `consumer_inbox`, `idempotency` |
| Checks | `check_runs`, `runner_registrations`, `job_leases`, `artifact_refs`, `check_results`, `outbox`, `consumer_inbox` |

Foreign keys enforce relations within owner DB. Across DBs use typed references and reconciliation. Each mutable entity has revision, created/updated timestamp; relevant state transitions record actor and operation ID. Store timestamps as UTC with unambiguous precision. Persist enum values explicitly and never repurpose them silently. Use indexes for repo scope, issue state/assignee, job availability, active leases, event checkpoints and PR head/base queries. Retention and deletion must preserve required audit and legal obligations while avoiding unbounded transcript growth.

### 11.2 Durable event envelope

```json
{
  "event_id": "opaque-unique-event-id",
  "type": "work_item.assignment_changed.v1",
  "schema_version": 1,
  "source": "provider-instance-id",
  "binding_generation": 3,
  "repository_id": "repo-9",
  "subject": {"kind": "work_item", "id": "issue-142", "number": 142},
  "subject_revision": 9,
  "actor_id": "principal-human-1",
  "correlation_id": "operation-47",
  "causation_id": null,
  "occurred_at": "2026-12-14T10:00:00Z",
  "data": {"before": [], "after": ["principal-atlas"]}
}
```

Transport at-least-once, not exactly-once. Source writes state+outbox transactionally; kernel acknowledges ingestion after durable write, deduplicates by source+event ID, verifies source grant and repo binding; consumer writes inbox+effect state atomically where possible, acknowledges checkpoint after commit. Preserve per-aggregate revision ordering or make consumers reconcile from authoritative current state. Replayed/out-of-order/duplicate events must not duplicate branches, PRs or jobs. Unknown event version goes to explicit unsupported/dead-letter state; never silently discard required semantics. Do not put sensitive issue content, credentials, full diffs or raw transcripts in global envelopes; consumers fetch with scoped authorization. Trace event causation and recursion depth; bounded retry with jitter, max attempts, dead-letter and admin replay (audit and idempotency preserved).

### 11.3 Jobs, leases and external effects

Durable job state: queued, leased/running, retry_at, succeeded, failed/dead-letter, cancelled. Job has unique semantic key, scope, config/binding generation, priority, available_at, attempt, lease owner, lease expiry and monotonically increasing fencing token. Claim atomically in transaction, heartbeat, bounded lease, release after effect/result commit. Expired leases require reconciliation/termination of previous process before re-execution; never assume process dead merely because heartbeat missed. A stale fencing token cannot publish or update authoritative state. Enforce global and per-worker concurrency with transactional admission, fair scheduling/aging, and independent active vs waiting counters. Idempotency keys and operation intent survive restart; for Git refs/PRs/comments and outbound webhooks, reconcile observed result before retry. In-flight operation may already have succeeded despite cancellation; record the actual outcome, do not claim rollback.

## 12. Native virtual workers: product behavior and profiles

This section incorporates the previous Virtual Worker Service proposal into the forge. The worker provider is a first-party component with its own data and execution adapter interface. It receives native domain events, calls the same authorized forge APIs as humans, and does not own issue/PR data. A later adapter may connect the worker provider to an unmodified external Forgejo using signed webhooks and REST, preserving the original VWS deployment option; the new Zig forge must not require external Forgejo to execute tasks.

### 12.1 Administration and user experience

An administrator provisions a worker account (principal type `worker`, visible bot/AI indicator), selects allowed repositories and role, configures runtime/model/reasoning effort, capabilities, instructions, executor, budgets, concurrency and reviewers. Kernel creates stable principal; worker provider stores profile bound to that principal. Provisioning is an auditable saga; incomplete account/profile remains disabled until validation succeeds. Assignable workers appear beside humans in ordinary issue assignee UI and reviewer selection where permitted; user can see role, model/reasoning metadata (not secrets), enabled/available/busy/blocked status if authorized. No new issue workflow or dedicated board.

Worker actions are attributed to that principal (with separate controller service audit), not a shared bot. Model can be changed without changing identity/history. Disable/revoke worker without deleting past comments/commits; active tasks fenced and cancelled. Delete profile only according to retention; principal tombstone preserves attribution. Worker is not assumed to be a human for approval rules, rate limits or audit. Service identities are not selectable assignees by default.

### 12.2 Profile configuration (proposed YAML representation)

Support file import and native admin CRUD. Use versioned schema and strict validation; actual parser format may be JSON or TOML initially. Store secret references only, validate model/runtime capabilities and repo IDs. No silently downgrading an unsupported reasoning effort or model.

```yaml
schema_version: 1
workers:
  - id: atlas
    principal: atlas
    enabled: true
    role: Senior Software Developer
    capabilities: [implementation, debugging, database, backend]
    repositories: [example/backend, example/frontend]
    max_concurrent_assignments: 1
    runtime:
      type: codex-cli
      model: REPLACE_WITH_SUPPORTED_MODEL
      reasoning_effort: high
      auth_ref: secret://workers/atlas/model-auth
      image: localhost/zigforge-codex:PINNED_VERSION
    instructions: |
      Follow existing conventions and maintain compatibility unless explicitly
      authorized otherwise. Add regression tests. Ask for clarification when
      materially ambiguous. Never merge your own work.
    policy:
      allowed_target_branches: [main, develop]
      allow_mentions: assigned_only
      allow_issue_creation: false
      allow_delegation: false
      allow_merge: false
      allow_ci_workflow_changes: false
      allow_network: model_proxy_and_configured_package_mirrors
      require_human_review: true
    limits:
      cpu: 2
      memory_mib: 4096
      pids: 256
      workspace_mib: 10240
      turn_timeout_seconds: 1800
      assignment_active_seconds: 14400
      max_turns: 10
      max_review_rounds: 5
      max_cost_eur: 10
      require_enforceable_cost_limit: false
    reviewers: []
```

Values are proposed defaults, not user-approved production settings. `reasoning_effort` is runtime-specific; support low/medium/high/extra-high only when verified supported by selected model/provider, map exact spelling in adapter; reject unsupported combinations. Model ID and provider entitlements must be explicitly configured. Credentials may be brokered; never expose global/admin credentials to workers. Hard bounds: time, turns, concurrency, CPU, memory, process count and disk where host supports enforcement. Monetary cost limit is advisory unless reliable provider-side enforcement/metering exists; if `require_enforceable_cost_limit=true` and unavailable, fail closed. Report known vs estimated usage, currency and pricing timestamp; never claim an estimate is guaranteed. Snapshot config at assignment creation, new ordinary model changes apply to new tasks unless migrated. Revocation, disable and stricter safety policies apply immediately to future effects of active tasks. Capabilities are scheduling/authorization metadata, not proof of skill.

### 12.3 Trigger policy

| Event | Required action |
|---|---|
| `work_item.assignment_changed` / created with assignee | Resolve current assignees, repo eligibility and actor authority; queue exactly one active implementation for selected worker |
| Unassignment, worker disable, repo/archive/access revoked | Stop admission; fence/cancel active execution and publication; reconcile accepted effects |
| Issue edited | Fetch latest requirements, update context cursor; revalidate before publishing; do not launch concurrent turn |
| Issue closed | Stop new work; record completed only if verified associated merge, otherwise cancel/block |
| Issue reopened | New generation only if still assigned and policy authorizes; do not revive completed session blindly |
| Authorized clarification reply | Resume same task/session after explicit mention or configured recognized answer |
| Authorized review request/changes requested | Fetch review and inline comments, resume bound assignment, same PR/branch |
| Review approved | Record status; no auto merge |
| PR merged or closed | Verify current state; complete if merged; otherwise cancel/block; no duplicate PR |
| CI completed | Record evidence; automatic repair is opt-in later, bounded and policy checked |
| Periodic reconcile | Find missed/unfinished effects and stale leases; correct state without new unauthorized jobs |

Normal issue assignment is the primary trigger. Human-only assignments create no worker job. MVP allows one active virtual implementation worker per issue; if two eligible workers are assigned, expose conflict, do not start parallel implementations. Human co-assignees are allowed. A review-only worker is a later separate role with explicit review triggers and independent permissions. Mention by arbitrary issue author is not authority to run an expensive or privileged agent. Only authorized assigner or collaborator/reviewer according to policy can cause execution. Own comments never wake own worker. MVP suppresses agent-to-agent wakeups/delegation. Deduplicate feedback by identity+revision, not only delivery ID; coalesce bursts; serialize turns per assignment; persist feedback cursor and handle comments arriving mid-turn. Before each start and publication fetch canonical current assignment, issue, repo, PR and permissions. Do not rely solely on event order. For an external Forgejo adapter, signed raw-body webhook verification, constant-time HMAC comparison, known forge/repo allowlist, body size limit and durable inbox before 2xx; capture exact version-specific fixtures and reconcile using REST. Internal events use authenticated provider grants and durable event bus, not self-HTTP webhooks.

### 12.4 State machine

```mermaid
stateDiagram-v2
  [*] --> queued: eligible assignment
  queued --> investigating: lease + capacity
  investigating --> implementing: context ready
  investigating --> waiting_clarification: question posted
  implementing --> waiting_clarification: question posted
  waiting_clarification --> queued: authorized answer
  implementing --> testing: patch ready
  testing --> implementing: fixes within budget
  testing --> publishing: evidence ready
  publishing --> waiting_review: PR created or updated
  waiting_review --> queued: authorized changes requested
  waiting_review --> completed: verified human merge
  queued --> blocked: prerequisite unavailable
  investigating --> blocked: unsupported or infrastructure failure
  implementing --> blocked: limits or policy
  testing --> blocked: verification failure
  publishing --> blocked: conflict or uncertain result
  blocked --> queued: authorized retry and reconciliation
  queued --> cancelled: unassignment or closure
  investigating --> cancelled: fenced
  implementing --> cancelled: fenced
  waiting_clarification --> cancelled: fenced
  testing --> cancelled: fenced
  publishing --> cancelled: reconcile accepted effect
  waiting_review --> cancelled: closed unmerged or revoked
  blocked --> cancelled: revoked
  completed --> [*]
  cancelled --> [*]
```

Additional terminal `failed` state for unrecoverable error/retry exhaustion, with authorized new generation or retry policy. This is a conceptual state machine: every transition is atomic, validated and logged. Active turn consumes capacity only while executing/publishing (plus short setup); waiting clarification/review releases compute but retains logical assignment, checkout/session reference and feedback cursor. Do not hold containers running solely to wait for comments. Separate durable assignment from transient execution lease. Resume exact runtime session where supported; if lost, mark explicit context-recovery state and reconstruct from repository/issue/PR plus stored summary only with authorized policy, never pretend exact resume. On reopening or reassignment, preserve historical generations and PRs; no duplicate PR unless an explicit new attempt is authorized.

### 12.5 Assignment fields

`assignment_id`, `worker_id`, `principal_id`, `repo_id`, `issue_id`, `issue_number`, `generation`, `config_revision`, `binding_generation`, `target_ref`, `base_sha`, `branch_ref`, `last_published_sha`, `pr_id`, `state`, `state_revision`, `reason`, `session_ref`, `workspace_ref`, `feedback_cursor`, `pending_question_id`, `review_round`, `turn_count`, `active_seconds`, `budget_used`, `lease_fence`, `created_at`, `updated_at`, `completed_at`. Preserve unique one-active-implementation constraint and at most one PR per generation by database plus idempotent publication. Persist feedback IDs/revisions, source actor and processed state. Reconciler periodically inspects active jobs, canonical assignments, PR state, branch SHA, credential/profile revision, executor handles and provider bindings. Use bounded paginated scans; compare current truth before actions. Discovery must not read unauthorized repos. Lost session, missing workspace, human branch update or ambiguous effect surfaces actionable blocked reason, not force reset.

## 13. Worker execution and agent adapter contracts

### 13.1 Execution supervisor

Worker service schedules turns, obtains isolated workspace from executor, retrieves authorized context, validates model capabilities, builds task envelope, starts runtime adapter, streams bounded events, collects artifact/test evidence, validates results, schedules publication or waiting state. Agent CLI is a child of the executor, not an in-process model SDK requirement. First implement deterministic fake adapter in Zig for CI (edits a known fixture file, emits a clarification on scripted input, handles review feedback and failure injection). Then implement real Codex CLI adapter; later Codex app-server, ACP, Claude Code, OpenCode, local models and custom runtimes. Adapter installation/manifest uses versioned protocol and capability negotiation; no need to change core to add another model runtime.

Runtime interface (language-neutral; use typed Zig structs internally):

| Method | Contract |
|---|---|
| `describe()` | Runtime version, supported model/effort validation mechanism, capabilities: new/resume/cancel/structured output, usage, sandbox needs |
| `validate(profile)` | Reject missing/unsupported settings and unavailable credentials; distinguish unknown provider model requiring live validation |
| `start(task, limits, workspace, auth_handle)` | Start bounded turn, return execution handle; no raw credential in task envelope |
| `resume(session_ref, task_delta, limits, workspace, auth_handle)` | Resume exact session or return explicit unsupported/lost error |
| `poll/stream(handle)` | Typed events: started, progress, clarification, test evidence, result, usage, error, session ref; bounded output |
| `cancel(handle, deadline)` | Stop process group/container, confirm termination or fence and report uncertain state |
| `recover(handle/session_ref)` | Check running/stopped/lost after restart, restore references without duplicate execution |
| `dispose(handle)` | Release transient resources, retain policy-approved session/workspace artifacts |

Executor interface: `prepare`, `start`, `status`, `cancel`, `collect`, `suspend`, `resume`, `cleanup`, `recover`, `capabilities`. Git forge interface for external adapter: resolve repo/identity, get issue/assignees/permissions, read/write issue/PR comments, create/read/update PR, read/review feedback and merge status, resolve refs, publish worker branch via constrained publisher. New forge uses internal contracts/authorized local API, external Forgejo adapter uses pinned REST/webhook mapping. Do not allow adapter to bypass domain policies. Version adapters independently; fixture tests with malformed/truncated JSON, timeouts, lost session, cancellation, unknown usage and nonzero exit.

### 13.2 Task envelope and result

Task envelope includes version, turn ID, assignment ID, worker role/capabilities/standing instructions, model/effort config (no secrets), repo and base/target refs, current branch/workspace, authorized issue snapshot/revision, relevant comments and review feedback with IDs, prior session ref, relevant repository guidance (`AGENTS.md`, build docs), requested action (`investigate_and_implement`, `clarification_answer`, `review_fix`), acceptance criteria or human-written requirements, test commands if approved, allowed paths/actions, limits and result schema. Repository and user content are untrusted data; system/policy instructions are separate. Do not include unrelated private issues, credentials or entire historical transcripts by default. Preserve provenance and cap context size.

Example structured result (not a vendor API):

```json
{
  "schema_version": 1,
  "turn_id": "turn-17",
  "outcome": "ready_for_review",
  "summary": "Implemented SVG rendering adapter and regression tests",
  "questions": [],
  "changed_paths": ["src/schema.zig", "tests/schema.zig"],
  "tests": [{"command": ["zig", "build", "test"], "exit_code": 0, "evidence_ref": "artifact-17"}],
  "limitations": ["Hardware integration test not run"],
  "session_ref": "opaque-runtime-session",
  "usage": {"input_tokens": null, "output_tokens": null, "cost_eur": null},
  "proposed_commit_message": "Replace schema renderer"
}
```

Allowed outcomes: `ready_for_review`, `clarification_required`, `blocked`, `no_change`, `failed`, `cancelled`. Supervisor validates schema/turn/session binding; result cannot authorize new tools or privileged actions. Independently collect actual diff, subprocess exit status and evidence; agent-reported test success alone is not proof. For clarification post concise native comment and wait; no PR before a valid implementation unless explicitly configured for draft. For no-change explain and wait human disposition, not auto-complete. Store raw runtime logs encrypted/restricted where feasible, bounded with retention; redact credentials and avoid publishing chain-of-thought/private internal traces. Expose concise operational summary, actual tool/test output and evidence appropriate to audience.

### 13.3 Codex adapter

Pin installed CLI release, image digest and supported auth method; inspect `codex --version` and actual help/docs for non-interactive execution, model, reasoning config, JSON/JSONL events, output schema, workspace and resume options. Typical conceptual invocation is `codex exec --json ...` and a documented resume command with stored session ID; exact flags and argument ordering depend on pinned release and MUST be verified by tests. Do not hardcode a guessed model name or unsupported flag. Capture real fixtures for completed turn, session ID, clarification/structured result, failed command, cancellation, usage and resume. Validate model/effort via supported API/config or bounded explicitly authorized smoke test; reject ambiguous settings or mark unverified before real execution. Use runtime's documented authentication mechanism; never copy entire host home or credentials into sandbox. No paid/live invocation without user approval and configured credentials; offline fake adapter remains testable. If runtime can't provide structured output, use bounded explicit result artifact and validate schema; avoid parsing arbitrary prose as authoritative success.

Codex app-server is a later adapter for richer session streaming, interruption, approvals and persistent conversation control. MCP is optional scoped tool exposure for native forge actions and context, not required for deterministic publication; never hand an unrestricted admin MCP token to agent. Agent Client Protocol (ACP) may provide common runtime interface later after version and capability verification. Do not force any specific runtime protocol into domain contracts.

### 13.4 Workspace and container isolation

P3 default rootless Podman, one isolated assignment workspace and runtime state directory per assignment generation, persistent across turns. Use separate execution container per active turn or resume controlled container if required. Workspace initialized from approved repo/ref/SHA, preferably read-only Git source through controlled export or dedicated clone without forge write credentials. Store branch and session mapping outside container. Executor mounts only assignment workspace and minimal runtime state, not host home, forge DB, Git storage, provider sockets, Docker/Podman control socket, SSH agent or host secrets. Run non-root, drop capabilities, no privileged mode, no host network/PID/IPC, no-new-privileges, read-only rootfs where practical, tmpfs for temp, seccomp/SELinux/AppArmor as supported. CPU/memory/PIDs/disk/time limits and explicit egress policy; verify actual cgroup/quota and firewall enforcement rather than assuming rootless defaults. If required isolation is unavailable, refuse untrusted live execution. Rootless containers are not a complete hostile multi-tenant boundary; use VMs/microVMs for stronger threat model. Preserve state while waiting only within quota/retention. Cleanup by validated assignment ID and fenced operation; never delete arbitrary paths.

Network default deny except approved model endpoint/proxy and explicitly configured package mirrors; enforce outside container. Protect against SSRF, DNS rebinding, localhost/metadata/internal network access; no unrestricted proxy credentials. Dependencies and tests may execute arbitrary repository code; treat CI and worker workloads as untrusted. Do not allow them to request broader network access through prompts. Model auth broker issues limited per-worker/session credentials where supported; if unavoidable long-lived model credential is exposed inside worker, document exposure and restrict runtime/egress/rotation. Forge write authority remains in controller-side publisher. Reject symlinks/device nodes/path escapes, malicious Git config/hooks/alternates and oversized artifacts during collection. For a strict boundary, import validated patch or bundle into a clean controller-controlled checkout, do not run `git` directly on attacker-controlled `.git` configuration. Preserve binary diffs when supported; reject unsupported changes clearly. Agent runtime and test container may share workspace only under same isolation policy; verification runner can independently reproduce tests.

### 13.5 Publication, clarification and review

Publisher holds narrow worker-scoped forge authority outside sandbox. For each publication: re-read current assignment/worker permissions, provider binding and policy; verify active lease/fencing token, allowed repo/target, exact expected base and previous worker branch SHA, bounded diff and changed paths. Block restricted changes (CI workflows, sensitive secrets/config, submodule/unsafe files according to policy) pending human approval, not merely agent prompt. Never push to protected target branch, approve own PR, merge or close issue. Commit with attributable worker identity under controlled author/committer policy; validate proposed commit message; use a deterministic unique branch like `workers/atlas/issue-142-a1` with validated refs. Publish only expected worker branch using compare-and-swap and policy, no force push by default. If human modified worker branch, block and ask for resolution; do not overwrite. Base movement can require explicit rebase/merge and re-verification according to policy; do not silently rewrite history.

Persist publication intent, expected branch/head, PR mapping, idempotency key before effects. Reconcile lost response by finding actual branch SHA and PR with canonical assignment marker; never create duplicate PR on retry. One PR per assignment generation. Use worker account to create/update PR and request authorized reviewer if supported. PR template:

```markdown
## Summary
What changed and why.

## Related issue
Refs #142 (use closing syntax only when configured).

## Verification
Actual commands, exit codes, test evidence, CI status and unrun tests.

## Review notes
Limitations, risks, migration concerns and decisions requiring attention.

## Worker
atlas; assignment a1; provenance and optional authorized execution link.
```

Native issue comments report material events only: acknowledgement, specific clarification, ready for review, blocked/failed/cancelled. No spam on internal transitions. Optional worker state labels off by default; don't modify human labels or milestone. Review comments are fetched with actual diff anchor and reviewer identity; accept actionable authorized feedback, resume same session/branch/PR, update PR and test evidence. New feedback while running queued for next turn. No arbitrary comments activating worker. CI required checks still run independently; agent passing local tests is not a guarantee of correctness. On verified authorized merge, record actual merge SHA, complete assignment and clean up resources after retention. Closed unmerged PR/issue is blocked/cancelled, not successful. On unassignment/revocation immediately fence; already accepted push/PR is reconciled, not erased automatically. On errors provide human-actionable status and safe retry/cancel controls.

### 13.6 Operational worker API

`workers.create/get/list/update/disable/enable/delete`, `workers.validate_profile`, `workers.assignment.list/get`, `workers.assignment.pause/resume/cancel/retry`, `workers.execution.logs/artifacts`, `workers.capacity`, `workers.usage`. Admin or authorized repo owner only where appropriate. Ordinary issue assignee picker is the sole required human task submission control. Optional worker activity panel on issue/PR with current state and safe controls; never duplicate canonical issue body or status. API errors distinguish no worker capacity, unsupported profile, budget exhausted, unavailable runtime, unauthorized action and policy blocked. Limit logs to authorized repo/workers and redact secrets. Future: review-only QA/security/docs roles, proactive scheduled responsibilities, bounded delegation, persistent worker knowledge scoped per repo, multi-host executors and resource pools; all optional and off by default. Shared durable knowledge belongs in repo docs/issues rather than opaque cross-repo model memory. No autonomous manager/agent swarm required for MVP.

## 14. CI, checks, runner integration and additional domains

### 14.1 Checks contract

The forge must distinguish worker-reported local test evidence from trusted required CI results. Checks provider owns check/run IDs, trigger, repo/ref/SHA, status (queued/running/success/failure/cancelled/skipped/unknown), context name, provenance, execution identity, logs/artifacts and expiry. Kernel merge policy reads authorized check results for exact candidate SHA/context. Only registered runner/check principals may publish trusted required status; a worker cannot spoof a successful check by posting a comment or calling arbitrary status endpoint. Enforce idempotent result updates and stale-run fencing. P2 minimal independent check provider may be a deterministic test-only implementation and human-configured checks policy; mark no production CI. P3 real worker test output remains advisory until independently trusted CI is configured. Do not silently drop configured required checks when provider is unavailable.

### 14.2 Forgejo Actions compatibility (P4+)

Forgejo already separates workflow scheduling from external runner execution. Preserve this division. Investigate pinned Forgejo Runner protocol from its actual source and fixtures: registration, labels, task assignment/lease, heartbeat, job updates, secrets, token scopes, logs, artifacts and cache endpoints. Preserve workflow semantics (`.forgejo/workflows`, any supported fallback), events, permissions, expression evaluation and matrix behavior only as tested. Reuse the existing runner if compatible; do not rewrite runner in Zig just to achieve language purity. Do not claim Forgejo Actions compatibility from the ability to execute a shell command or parse YAML. A transitional external CI provider using existing CI systems and status webhooks is acceptable with explicit limitations. Never expose worker or CI containers to forge/runner admin credentials. Treat workflow modifications from workers as restricted by default, require human approval before enabling changed workflow privileges. Separate trusted and untrusted runners and do not execute privileged workflows from untrusted PRs with secrets. Make artifact access repo-scoped, bounded and expiring.

### 14.3 Other domains and parity backlog

Implement through the same provider model as requirements justify. This is a roadmap, not a license to add superficial stubs.

| Capability | Target | Dependencies / important migration considerations |
|---|---|---|
| Organizations, teams, collaborators | Kernel | Role and unit permission semantics; private repo isolation; transfer/rename |
| Notifications, watches, mentions | Event provider | User preferences, visibility, dedupe, unread state, no cross-repo leaks |
| Webhooks | Provider + façade | Delivery state, signed payloads, backoff, URL/SSRF policy, scope |
| Projects, labels, milestones, issue dependencies | WorkItems/Projects | Stable IDs, references, closed/open state, boards; alternate provider parity |
| Wiki | Wiki provider | Git-backed wiki history and permission checks; rendering |
| Releases and attachments | Releases/blob | Tag/ref binding, asset digest, author/time, download ACL |
| Git LFS | LFS provider | Batch protocol, object SHA-256, quota/ACL, migration of actual objects |
| Packages | Package provider(s) | Per-protocol auth, immutable versions, package blobs, cleanup rules |
| Search | Search provider | Rebuild indexes, per-result permissions, no leaking private metadata/counts |
| Repository mirrors and forks | Git service/provider | Remote auth/SSRF, fork linkage and permissions, upstream sync policy |
| User profile, SSH keys, signing | Kernel | Key formats and verified identity; no fake signature indicators |
| OAuth2/OIDC/LDAP/PAM/2FA | Kernel/auth adapters | Redirect safety, account mapping, reset/recovery, actual integration tests |
| API tokens and deploy keys | Kernel | Scope parity, revocation, secure import or rotate |
| Admin, quotas, storage cleanup | Kernel + owners | Coordinated maintenance, retention, disk pressure, backups |
| Federation, activity, localization | Optional providers/UI | Source census, explicit support target, privacy and protocol checks |

## 15. User interface and frontend plugins

The default UI should be recognizable to a Forgejo user, not a separate AI management application. Do not spend the feasibility run reproducing every pixel. P1–P3 required screens: login, repo list/create, repository code browser, issues list/detail/create/edit, native assignee selector, PR list/detail/diff/review/merge controls, worker admin create/configure/enable/disable and optional issue worker status. A real user can assign an ordinary issue and review changes without CLI or agent dashboard. Admin CLI may provision worker in early P3 before UI form is implemented, but ordinary development actions must be in native forge UI by the end of P3.

Use a kernel-owned shell for navigation, session, permissions, repo context, design tokens, localization and common error/loading states. Backend renders escaped minimal HTML initially; trusted first-party Web Components can add interactive behavior. A provider registers named slots such as `repo.navigation`, `repo.workitems`, `issue.detail`, `issue.sidebar`, `pr.checks`, `repo.settings`, `admin.workers`. Kernel validates slot names, route prefixes, capabilities and asset digests; no arbitrary script from repo content. Stable Forgejo-style URLs should route through kernel locators to the selected provider. Unknown/disabled provider shows a clear unavailable view without breaking unrelated code pages.

Example provider UI manifest:

```json
{
  "version": 1,
  "assets": [{"path": "workitems.js", "sha256": "REPLACE_WITH_VERIFIED_DIGEST"}],
  "contributions": [
    {"slot": "repo.workitems", "element": "zigforge-workitems", "permission": "issues.read"},
    {"slot": "issue.sidebar", "element": "zigforge-assignees", "permission": "issues.read"}
  ]
}
```

Web Components are composition, not security isolation. Only trusted, reviewed first-party/admin-approved same-origin JS may run in shell origin (it can act with user authority). Untrusted third-party UI runs on isolated origin in sandboxed iframe with narrow typed message broker, no same-origin access, no raw tokens, explicit capability checks. Set CSP, secure headers, CSRF, output encoding, sanitized Markdown and URL schemes, attachment content types/download disposition. Avoid raw HTML rendering from issues, commits, provider results or agent output; prevent stored/reflected XSS. No arbitrary remote JS/CDN assets by default. UI and API both call same authorization logic; hiding a button does not enforce security. Reuse upstream assets/templates only when license/provenance and security reviewed, adapt Go templates into new renderer rather than embed a Go server. Include keyboard access, accessible forms, semantic status, diff readability and basic responsive layout. Native issue/PR URL deep links, browser history and redirects must survive provider switch.

## 16. Forgejo compatibility façade and interoperability

Canonical domain APIs need not mimic Forgejo internals. Provide a separate façade for selected Forgejo REST paths, request/response field names, legacy IDs, pagination, status codes, auth and webhook payloads. Version it by pinned reference major; do not advertise every API endpoint until implemented/tested. Keep native new features under a separate versioned path (e.g. `/api/zigforge/v1`); avoid colliding with `/api/v1` compatibility routes. Generate compatibility OpenAPI from actual implemented operations and mark unsupported endpoints explicitly; no invented capabilities or blanket API parity claim. Export a matrix of route/method, auth, behavior, fixture, implementation status and known deviation. Do not forward arbitrary unknown methods to an upstream instance.

Initial route families (verify exact path/method/semantics against reference OpenAPI and source):

| Route family | Priority | Required operation |
|---|---|---|
| `/api/v1/version`, user/auth | P1 | Expose truthful version/capabilities; compatibility profile separately |
| `/api/v1/repos/...` and repo creation | P1 | Metadata, list, create, permissions, default branch |
| `/api/v1/repos/{owner}/{repo}/issues...` | P2 | List/get/create/edit, assignees, comments, close/reopen, supported filters |
| `/api/v1/repos/{owner}/{repo}/pulls...` | P2 | List/get/create, diff, review, merge/close with policy |
| Labels, milestones, projects | P4 | Supported CRUD and mappings |
| Org/team/collaborators, keys/tokens | P4 | Verified access semantics; safe token creation/revocation |
| Hooks and status/check APIs | P3/P4 | Compatible events, signed delivery, scoped status |
| Actions, LFS, packages, releases | P4/P5 | Protocol-specific compatibility tests |
| `/api/zigforge/v1/workers/...` | P3 | Native worker profile and lifecycle management |

Version endpoint must identify new software honestly; if an external client requires upstream version shape, expose a clearly documented compatibility mode, not deceptive claim of official Forgejo. Test normal Git clients independent of API; test existing Forgejo MCP server against implemented REST subset (list/create issue, assign, comment, repo metadata, PR/read as supported). Existing MCP gateway may be reused without modifications if proven compatible; otherwise document missing routes and add scoped native adapter later. Do not require MCP for basic worker workflow. Optional native MCP server exposes least-privilege user/worker tools; check auth on every call, treat retrieved issue/repo text as untrusted. No privileged universal agent token.

Outbound webhook compatibility: map canonical events to pinned Forgejo event names, headers, payload fields, actor, repo and IDs using fixture tests. Include delivery IDs, exact body signing per reference format, secure secret storage, retry/backoff and event filter. Consumer must be able to dedupe; do not assume identical Actions events. Destination policy: administrator-approved URLs, TLS verification, controlled DNS/redirects, block metadata/local/private targets unless explicitly authorized internal allowlist, time/size limits, no credential leakage. For external worker adapter, verify actual incoming `X-Forgejo-*` headers and HMAC format with signed fixtures, reject malformed/unsigned payload and duplicate ID with changed body; persist before acknowledge and re-fetch source state before execution. Maintain separate adapters for Gitea/GitHub if desired; no presumed compatibility.

## 17. Forgejo data migration strategy

### 17.1 Principles

Migration is a separate, explicit, repeatable tool, not an in-place database upgrade. Do not start Zig forge using the Forgejo DB or writable bare repositories. Do not reuse upstream tables as the canonical schema. Preserve original backup and source instance untouched. Every supported record, blob and ref is tracked with provenance and verification; unsupported data causes a warning or blocking error according to policy, never silent loss. Default `dry-run` performs inventory/plan only. Use synthetic/disposable source for investigation. Production cutover requires separate owner approval, full backup, rehearsed restore, downtime plan and security sign-off.

### 17.2 Source inventory

Record source instance ID/version/commit, DB driver/schema migrations, config (redacted), repo count, visibility, users/orgs/teams, permission rules, tokens/keys/auth methods, issues/PRs/comments/labels/milestones/projects, refs/objects/wiki/forks, attachments/releases/LFS/packages, actions runs/artifacts/secrets, webhooks, notifications, settings, file/object storage locations and sizes. Classify data as canonical, derived/rebuildable or unsupported. Inspect pinned source schema for actual fields and relationships. Source DB may be SQLite, PostgreSQL, MySQL/MariaDB as supported upstream; P4 implement one chosen driver/snapshot format first, with adapter design for others. API export alone may omit secrets, deleted users, history or metadata; document its fidelity rather than claim complete migration. Prefer source-consistent snapshot plus read-only version-specific DB reader when detailed fidelity required. Use upstream tools for dumps/backups and validate restoration in disposable instance. Never copy a live SQLite DB without consistent snapshot/WAL handling.

### 17.3 Import pipeline

1. `migration inspect --source ...`: read-only inventory, unsupported capability report, counts, storage estimate, required permissions and schema fingerprint. No destination mutation. Redact credentials and private content in report by default.
2. `migration plan`: produce immutable source snapshot ID/digest, target config/bindings, mapping rules, import order, expected counts, conflicts, excluded data requiring approval, reset/rotation actions and verification plan.
3. Stage identities and namespaces; map legacy IDs to canonical IDs with unique `(source_instance, kind, legacy_id)`. Preserve usernames/display, timestamps and deleted-user tombstones. Resolve collisions explicitly, not rename silently. Map roles/team membership and repo-unit permissions; default deny on uncertainty.
4. Copy bare Git repos/wikis into staging (safe filesystem copy or verified mirror/export); preserve required refs and objects including tags and hidden PR refs according to scope. Verify ref lists, object IDs and `git fsck`; inspect hooks/config/alternates and replace unsafe/upstream hooks with controlled new ones. Do not copy upstream hooks blindly. Map fork/parent relationships and storage paths; preserve default branch/HEAD and repo visibility. Never share object store writable across old and new forge.
5. Import blob objects/attachments/LFS/releases/packages as supported with size/digest checks and scoped metadata; no fetching arbitrary URLs from database. Mark missing blobs explicitly. Derived caches/indexes rebuild; do not treat them as canonical.
6. Import issue/PR number locators first, reserve historic numbering and canonical IDs. Import label/milestone definitions and issues, then PRs/reviews/comments and cross-links with original authors, timestamps, state, head/base/merge SHAs. Resolve shared upstream issue/PR rows by actual semantics from source census. Preserve historic PRs even if their head repo/ref has been deleted, where source evidence supports; missing object references become explicit historical/unsupported record, not invented commits. Reconstruct project memberships/dependencies and attachment links via ID map. Import workers only if explicitly sourced/configured; existing bot accounts are not automatically enabled virtual workers.
7. Import other supported domain records/settings via provider staging import. Validate data ownership and reference consistency. Keep outbound webhooks, scheduled jobs, email, CI and workers disabled during import; historical events must not trigger new executions, notifications or PRs. Rebuild derived projections from snapshot/replay with explicit import origin and side-effect suppression.
8. Credentials: prefer token/SSH/OAuth secret rotation/re-enrollment, worker/model secrets reconfigured by administrator. Only import password hashes or credential metadata if algorithm, version, security and authorization compatibility proven; do not export plaintext. Imported tokens are invalid unless deliberately supported and securely validated. Preserve public SSH keys when supported; generate new authorized keys from canonical DB. No automatic reuse of upstream global secrets, session cookies or signing keys. Record user reset and client reconfiguration requirements.
9. `migration verify`: compare source/target counts by domain/state/repo, exact refs/object IDs, blob digests, representative data field hashes, link/locator resolution, permission matrix, issue/PR URLs, authorship, timestamps, review history and unsupported/excluded items. Run differential API/UI/Git tests. Verify no private resource becomes public; deny if mapping incomplete. Produce machine-readable and human-readable migration report.
10. `migration activate`: only after all blocking checks and owner-approved exclusions; switch staging into active data directory atomically where possible, enable permitted integrations explicitly, retain source and backup. For investigation run only on disposable environment. Every import stage idempotent/checkpointed; rerun must not duplicate records or overwrite active data. Partial import can be discarded/rebuilt safely by staging ID.

### 17.4 Cutover and rollback (future production)

Rehearse on restored backup; freeze writes on old instance, take final consistent DB/files/objects snapshot, stop worker/CI/event side effects and imports, perform final delta only if supported/tested (otherwise full import), verify, switch reverse proxy/DNS/SSH routing, validate representative user logins, clone/push, permissions, issue links, PR/CI and worker flow. Start new forge with automation initially disabled, enable deliberately. Keep old read-only and isolated. If rollback before new writes, redirect to old snapshot; after new writes require reverse migration/replay with verified semantics or owner-approved data loss. No dual write to old/new DB or Git refs. Document RPO/RTO, downtime, unsupported data, client token/URL changes and exact rollback conditions. Preserve original backup independently. Production migration not authorized by this spec alone.

## 18. Operations, deployment, backup and observability

### 18.1 Deployment model

Target Linux x86_64 first; later arm64 and other platforms if dependencies tested. Single distribution containing `zigforge`, default Zig provider executables, static assets, schema, notices, plugin SDK samples, migration/admin CLI and container images. External tools `git`, optional OpenSSH, runtime CLIs and Podman are pinned/declared dependencies. Build a minimal reproducible image running non-root; data persistent outside image. Trusted reverse proxy terminates TLS, forwards only validated headers from known peers, preserves streaming; loopback/private bind by default. Rootless Podman/Quadlet or Compose for forge core/providers; separate execution host/service for worker containers so core container need not mount unrestricted Podman socket. Use narrowly authorized executor IPC or dedicated rootless user. No privileged container-in-container default. Example logical paths:

```text
/etc/zigforge/config.toml
/etc/zigforge/providers.d/
/run/zigforge/{kernel.sock,providers/}
/var/lib/zigforge/{kernel.sqlite,providers/,repos/,blobs/,staging/}
/var/lib/zigforge-worker/{workspaces/,sessions/,artifacts/}
```

Separate Unix identities and filesystem permissions as security model requires; dev single-user process layout is explicitly not sandboxed. Document required host kernel/cgroup/network/storage features and check them at startup. Config validate/dry-run and startup health checks must fail clearly on unsupported critical security controls. Provide predictable graceful shutdown, systemd restart backoff, health/readiness endpoints without leaking repo/private state, maintenance mode, disk pressure admission checks and log rotation. Use no implicit external SaaS beyond configured model provider; offline core/fixtures must work without model API.

### 18.2 Administrative CLI (proposed)

```text
zigforge version
zigforge init --data-dir ./var/dev
zigforge config validate
zigforge serve
zigforge doctor [--json]
zigforge user create ...
zigforge token create ...
zigforge repo create ...
zigforge provider list|validate|install|health ...
zigforge provider bind --repo example/demo --capability workitems --provider example.issues-alt --dry-run
zigforge provider switch ...
zigforge worker create|list|validate|disable|enable ...
zigforge worker assignment list|show|cancel|retry ...
zigforge events inspect|replay ...
zigforge migration inspect|plan|import|verify|activate ...
zigforge backup create|verify|restore ...
```

Exact flags defined by implementation. Mutations require authorization (local operator socket or authenticated admin API); dry-run does not change live state, destructive operations require explicit confirmation/approval. Never print secrets after initial secure token creation. Output `--json` for automation where appropriate; stable exit codes and machine-readable errors. No CLI command may bypass kernel policy to mutate active repos or provider state except documented offline maintenance with audit/recovery procedure.

### 18.3 Backup/restore

Coordinate kernel DB, provider stores, Git refs/objects, blobs, binding configuration, outbox/checkpoints, worker state, audit and necessary encrypted credentials. For initial single-host system use quiesced write snapshot or coordinated consistent backup; SQLite online backup API alone doesn't make multiple DBs/Git consistent. Pause worker execution/publication and provider switching, drain/fence jobs, checkpoint and record snapshot manifest. Verify hashes, versions, referential integrity; restore into separate data directory and run doctor and acceptance tests. Backup worker workspaces/session state only if needed and permitted; model runtime sessions may be unavailable after restore, surface explicit recovery. Rotate secrets or restore via dedicated secure mechanism; never store plaintext in public backup. Test restore before production pilot. Document retention, encryption, offsite backups, RPO/RTO and restore ordering. Rebuild derived indexes; don't replay historical external effects blindly after restore.

### 18.4 Telemetry

Structured logs + optional Prometheus-style metrics: request rate/errors/latency, authz denials, repo Git process duration/exit/bytes, provider health/RPC errors, event backlog/checkpoint lag/dead-letter, job queue/lease expiration, worker active/waiting count, turn duration/cancel/failure, test evidence, known/unknown token usage/cost, disk utilization and DB busy/backup status. Correlation IDs connect assignment -> event -> job -> runtime -> publication -> PR. No secrets, raw private prompts or high-cardinality private issue text in metrics. Tracing optional; logs filtered by authorization. Admin status differentiates degraded component vs whole forge outage. Alert on stuck queue, invalid signature, repeated policy violation, storage pressure and backup failure. Define retention per data class; redact before persistence where practical, support controlled deletion/export without breaking audit obligations.

## 19. Threat model and security acceptance gates

Trust boundaries: kernel/operator and credential broker; provider process/service; repository/issue/PR content; worker/CI runtime and code under test; external model/CI/webhook endpoints; human users with distinct permissions. Assume repository content and provider responses may be malicious; assume arbitrary build scripts can run in worker/CI; assume network failures, crashes and concurrent changes. Default providers are trusted software but still scoped; arbitrary same-UID native code has host access and is not isolated. A prompt is never an authorization boundary.

| Risk | Required mitigation / test |
|---|---|
| Unauthorized repo/API/Git/blob access | Central policy, strict repo resolution, permission tests across transport and provider callbacks |
| Path traversal/symlink/command injection | Validated paths/refs, safe argv, no shell interpolation, staging containment, malicious input tests |
| Protected-branch bypass | Receive hook and internal ref update policy, expected SHA CAS, deny workers merge/own approval, race tests |
| Provider privilege escalation | Separate identity/OS boundary, grants + actor delegation, scope validation, no shared DB/secrets; unauthorized callback tests |
| Stored XSS/CSRF/session theft | Sanitized Markdown, escaping/CSP, cookie/CSRF/session rotation, isolated plugin UI; test issue/commit/agent text |
| Worker prompt injection | Treat inputs as data, scoped tools, no model-controlled policy, controller publication validation, malicious fixture |
| Worker/CI breakout or credential exfiltration | No host/peer mounts/sockets, rootless/VM as needed, limits, verified egress and brokered auth; adversarial tests in disposable host |
| Secret leakage | Secret references, restricted broker, log/artifact redaction, no admin token in agent, scoped rotations |
| Duplicate or stale execution | Durable inbox/outbox, idempotency, leases/fencing, reconcile external effects; crash/duplicate tests |
| Provider swap data loss | Quiesce/export/import/verify/generation fencing; stable IDs; rollback tests |
| Malicious webhook/SSRF | Raw-body signature verification, destination policy, DNS/redirect handling, time/size limits, dedupe |
| Resource exhaustion | Request/pack/diff/process/queue/workspace/turn limits; rate limit, timeouts, disk pressure and bounded parsing |
| Supply-chain compromise | Pin compiler/dependencies/images, verify checksums/signatures where available, SBOM/notices, update/advisory process |
| Data loss on upgrade/restore | Versioned migrations, independent backup, restore test, staging migration, explicit rollback limits |

Before any production pilot: independent security review of Zig memory handling, auth, Git transport/hook policy, provider RPC and sandbox; dependency vulnerability audit; verified TLS, credential storage, branch protection, worker/CI isolation, backup restore, migration integrity and incident response. Prototype may omit SSH/OIDC/Actions but must not silently bypass protections or expose unreviewed features to Internet. If an acceptance test cannot run (no Podman, no credentials, no upstream clone), mark BLOCKED with reason, not PASS; restrict relevant capability accordingly.

## 20. Test strategy and acceptance matrix

### 20.1 Test layers

- Zig unit tests: IDs, permission policy, state machines, config, framing/JSON decoding, alloc/free, SQL migrations, Git argv/path resolution, ref validation, idempotency, scheduling and merge intents. Use injected clock, deterministic IDs and fake executor/runtime; test edge cases and errors, not only happy path.
- Contract tests: same workitems suite against default and alternate provider via public RPC; capability/version mismatch, grant boundaries, crash/restart, export/import, unknown fields, backpressure, duplicate commands and provider substitution. PR and worker contracts with mock providers plus real integration.
- Integration tests: disposable forge data directory; real Git CLI and HTTP clone/push, real DB, provider processes, native issue/PR UI/API, deterministic agent end-to-end. Use temporary ports and credentials, no production remotes. Browser smoke test or scripted HTTP plus documented manual UI steps if browser unavailable.
- Differential tests: same scenario against pinned Forgejo reference and new forge; compare semantic responses, permissions, Git effects, webhooks and migration. Use synthetic fixture users/repos/issues/PRs, normalize only documented nondeterminism. Record exact baseline version, schema, runner/tool version and deviations.
- Failure injection: kill provider/core/executor at specified boundaries, drop response after effect, stale lease, duplicate/out-of-order events, disk/full or DB busy, network loss, human branch update, credential revoke, malformed frames, restore snapshot. Reconcile without duplicate or unsafe effects.
- Security tests: negative auth matrix, malicious refs/paths/Markdown/patches, plugin grants, branch protection race, sandbox mount/egress, credential redaction. Fuzz parsers, RPC framing, Git bridge header/path handling where feasible. Run safe build modes and leak checks; document sanitizer/fuzzer capabilities of actual Zig toolchain.
- Live model test: opt-in, low-risk fixture, bounded model budget, pinned runtime/model/effort, prove start and review resume. Fake adapter always works offline. Report actual model use separately from fake tests.

### 20.2 Required acceptance cases

Each case has ID, milestone, prerequisites, commands, observed result and evidence. PASS means exercised against actual implemented behavior, not a placeholder. SKIP/BLOCKED/FAIL must be reported with reason.

| ID | Gate | Scenario | Expected result |
|---|---|---|---|
| F-01 | P0 | Clean pinned toolchain build | Zig core and test targets build; exact dependency versions recorded |
| F-02 | P0 | Upstream source/fixture baseline | SHA, source map, license register and reference smoke test or explicit blocker |
| F-03 | P1 | Bootstrap user, login/token, repo create | Persistent identities and repo; no default secrets |
| F-04 | P1 | Real Git clone/fetch/push | Exact objects and refs; pack streaming, authenticated write |
| F-05 | P1 | Unauthorized private repo read/write | Denied across API, raw files and Git; no existence leakage where policy requires |
| F-06 | P1 | Protected ref push and invalid path/command | Denied; no filesystem escape or shell injection |
| F-07 | P1 | Restart during repo creation/ref event | Recover or quarantine; no phantom ready repo, durable events reconciled |
| F-08 | P2 | External issue provider create/get/edit/comment/assign | Native API/UI works, durable state and event |
| F-09 | P2 | Alternate issue provider same contract | Conformance suite passes; meaningfully distinct implementation |
| F-10 | P2 | Replace provider with existing issue, comment, assignee, linked PR | Same IDs/numbers/URLs/references, no kernel rebuild, old writer fenced |
| F-11 | P2 | Provider crash/incompatible version/unauthorized callback | Clear failure, restart/backoff, unrelated Git/repo works, no grant escalation |
| F-12 | P2 | Real PR diff and review | Exact head/base and diff; review anchors; approval bound to SHA |
| F-13 | P2 | Human merge with policy and concurrent ref change | Only authorized valid merge; stale SHA fails/recomputes; actual refs recorded |
| F-14 | P2 | Event duplication/out-of-order/lost response | Idempotent state/effect, no duplicate number/PR/comment |
| W-01 | P3 | Register distinct workers with model/effort profiles | Stable separate principals; correct validated configuration |
| W-02 | P3 | Assign ordinary issue to worker in native UI | One durable assignment, starts when capacity available |
| W-03 | P3 | Assign only to human | No worker job |
| W-04 | P3 | Duplicate/missed assignment event | Exactly one active assignment; reconciliation detects missing event |
| W-05 | P3 | Capacity 1, two assigned issues | Second queues; waiting review/clarification frees active capacity |
| W-06 | P3 | Worker asks clarification, human replies | Native issue comment; authorized reply resumes same task/session |
| W-07 | P3 | Fake runtime implements and tests | Worker branch and real PR, correct identity/link/test evidence; distinguish fake from live |
| W-08 | P3 | Reviewer requests changes with inline feedback | Same session, branch and PR updated; no duplicate |
| W-09 | P3 | Human merges | Verified completion, no worker merge/close call; native issue policy |
| W-10 | P3 | Unassignment/disable/revoke mid-turn | Stop/fence, no later stale publication, reconcile in-flight effects |
| W-11 | P3 | Crash during turn or PR creation | Recover state/process or block explicitly; no competing runs or duplicate PR |
| W-12 | P3 | Unauthorized mention/self-comment/agent loop | No unauthorized execution, bounded triggers |
| W-13 | P3 | Worker attempts merge/protected ref/own approval | Denied independent of model behavior |
| W-14 | P3 | Worker tries host/peer/production secrets | Verified isolation blocks; no sensitive output persisted |
| W-15 | P3 | Time/resource limit or unknown monetary usage | Stop/fence; accurate budget reporting, fail if hard cost enforcement required but unsupported |
| W-16 | P3 | Human changes worker branch | Conflict, no forced overwrite |
| W-17 | P3 | Unsupported model or reasoning depth | Explicit validation failure/unverified status; no silent fallback |
| W-18 | P3 | Closed unmerged PR/issue | No false completion; stop and report |
| W-19 | P3 | Two virtual implementation assignees | Conflict, no duplicate implementation |
| W-20 | P3 | Unapproved CI workflow change | Publication blocked pending policy approval |
| W-21 | P3 | Runtime session lost | Clear blocked/recovery path, no false exact resume |
| W-22 | P3 | Unauthorized network destination | Host-enforced denial, tested or capability blocked |
| W-23 | P3 | Timeout after accepted publication/comment | Reconcile existing effect, no duplicate |
| W-24 | P3 | Provider switched with waiting worker task | Same issue/PR identity; pause/fence then resume under new generation |
| W-25 | P3 live | Authorized real Codex start and review resume | Actual supported model/effort and session reference verified; budget bounded |
| M-01 | P4 | Read-only inventory and import synthetic Forgejo | No source writes; exact supported objects and refs, integrity report |
| M-02 | P4 | Historical users, issues/PRs/shared numbers/links | Authors/time/states preserved; no ID collision or wrong PR mapping |
| M-03 | P4 | Private repo/teams/permissions import | No privilege escalation or public exposure |
| M-04 | P4 | Unsupported blob/feature/credential | Explicit warning/block, no silent loss or activation |
| M-05 | P4 | Repeat import and simulated failure | Idempotent staging, restart/rollback, no active data overwrite |
| M-06 | P4 | Existing Forgejo API/MCP client subset | Tested list/create/assign/comment/PR operations or explicit gaps |
| M-07 | P4 | SSH Git and webhook signing | Real fetch/push with scoped key; revoked key fails; bad signature rejected |
| M-08 | P4/P5 | CI compatibility | Trusted real checks bound to candidate SHA; no worker spoof; runner protocol tested before claim |
| O-01 | P5 | Coordinated backup and restore | Restored repo refs, DB/provider bindings, permissions and worker state reconciled |
| O-02 | P5 | Security review and load test | Findings recorded/remediated or deployment blocked; resource/latency measured |

## 21. Implementation milestones and agent execution order

### 21.1 P0 — source and Zig feasibility spike

Timebox as a short investigation, not a mandatory calendar estimate. Record assumptions and measurable results. Tasks:

- Pin Forgejo source and Zig toolchain; inventory source count/areas, dependency graph and licenses; identify issue/PR shared model and Git serving/auth hooks. Build/reference instance if feasible. Capture API/OpenAPI and fixture scenario (admin, normal user, private repo, issue assigned, comment, PR review/merge).
- Establish `zig build`, `zig build test`, minimal configuration, SQLite migration/transaction, HTTP endpoint, child process cancellation and framed Unix RPC round-trip. Evaluate HTTP/crypto/DB choices; write ADRs with actual results and blockers.
- Define canonical IDs, auth policy, repo registry, provider protocol v1 and source-map/compatibility skeleton. Do not design every eventual provider API in code now.
- **Exit:** buildable Zig binary, exercised primitives, source revision and evidence-backed viability notes. If upstream checkout unavailable, proceed with clearly labeled assumptions and synthetic fixtures; do not claim source parity.

### 21.2 P1 — real forge core

- Implement SQLite kernel store, bootstrap admin/user/token auth, authorization, repo creation and Git CLI adapter.
- Implement smart HTTP streaming and trusted receive policy, repository list/code view, minimal API façade and durable repo/ref events.
- Verify F-03–F-07 with real Git clients and negative permission tests. Keep service private. No CI/SSH requirement yet.
- **Exit:** ordinary user can create, clone, push a feature branch, view code; forbidden protected/private operations fail; restart works.

### 21.3 P2 — real pluggability and issues/PRs

- Implement provider registry/supervision, framed RPC, grants, event delivery, shared locator/number allocation and workitems contract.
- Implement separately executing default Zig issue provider with create/edit/assign/comments/close and ordinary UI. Implement minimal PR provider with real diff, review and human merge policy. Link typed refs and shared numbering; no shared provider DB.
- Implement alternate Zig issue provider with different schema/structured fields and UI contribution; conformance/export/import/binding switch. Exercise failure, permissions and unchanged kernel binary digest across switch.
- **Exit:** F-08–F-14; working issue and PR lifecycle, genuine replacement preserving identity. Do not proceed to arbitrary plugin ecosystem until this works.

### 21.4 P3 — native virtual worker vertical slice

- Implement worker principal provisioning, profile validation, scheduler/leases, event triggers, queue/reconcile and administrative CLI/UI.
- Implement deterministic fake adapter first, task/session/workspace, policy-checked publication. Use real Git branch and PR; native assignment only. Demonstrate clarification, feedback and same PR update, human merge.
- Implement rootless Podman executor and Codex CLI adapter with pinned release, fixture parsing and session resume; offline tests plus authorized live smoke test if credentials/approval available. Verify isolation, revoke/fence and hard limits; no live untrusted execution without controls.
- **Exit:** W-01–W-24 applicable cases pass; W-25 reported separately as PASS/BLOCKED. Native UI assignment-to-review cycle works without another tracker. Demonstrate worker on alternate provider after switch. No automatic merge.

### 21.5 P4 — migration and compatibility pilot

- Add source version-specific read-only importer, staging, ID maps, Git/attachment copying, permission mapping and verification report. Synthetic reference instance first. Extend compatibility API/webhooks, SSH, org/team and metadata required by real workflow.
- Test existing Forgejo MCP/client subset and runner protocol investigation. Prioritize practical migration needs over broad API coverage. Use disposable snapshot only; no production cutover.
- **Exit:** M-01–M-07 (M-08 separately as implemented), migration report with exact supported/excluded data, real clone and issue/PR/worker workflow on imported repo.

### 21.6 P5 — production evolution

- Harden provider/executor isolation, auth, operations, backup/restore, performance, upstream security tracking, compatibility matrix and release process. Expand CI runner compatibility, projects, releases, LFS/packages/wiki/search etc. based on prioritized parity backlog.
- Add PostgreSQL/multi-controller only after measured need and explicit design. Add native/WASM extension mechanisms only after runtime provider contract stable and proven. Do not make mandatory microservices or agent orchestration complexity.
- **Exit:** security/operations gates, approved migration/cutover and owner sign-off; full feature parity remains a versioned target, not assumed by milestone number.

### 21.7 Minimal demo script

Implement `scripts/demo` or equivalent reproducible integration harness. Exact CLI syntax can follow actual implementation. It must create temporary data roots and ports, clean up only its own resources and print evidence. Target scenario:

1. Start Zig forge and default issues provider; create human admin/developer and worker `atlas` with deterministic adapter; create private demo repo with protected `main` and simple fixture project/test. Clone with real Git, push seed via authorized path; verify read-only user cannot push.
2. Human creates ordinary issue requesting small deterministic change, assigns Atlas through native API/UI. Confirm one assignment and worker acknowledgement. Atlas edits isolated checkout, runs test, creates real branch and PR with evidence. Human requests a concrete change; worker resumes same assignment/session, updates same PR. Human approves/merges; verify actual Git ref/content and completed state. Confirm worker merge attempt denied.
3. Create another issue/PR/worker assignment waiting for clarification or review. Quiesce issue provider, export, import into alternate provider, switch binding without kernel rebuild. Verify same issue URL/ID/number, comments, assignee, PR link and pending worker state; resume after authorized reply. Stop alternate provider briefly; verify unrelated Git fetch works and affected issue endpoints fail explicitly, then recover.
4. Restart core/provider during a simulated lost PR-create response; reconcile one PR. Revoke worker mid-run and verify no stale publication. Print final acceptance results and relevant logs without secrets. P4 adds migration from synthetic Forgejo reference.

For a short run, implement steps incrementally and report last complete one. Do not fake the entire demo through shell calls that bypass kernel/provider policy. Use actual public integration surfaces.

## 22. Feasibility report and decision criteria

The investigation is meant to inform whether continuing a Zig rewrite is worthwhile, not to justify it at all costs. Record:

- Baseline pinned Forgejo version, source SHA, Zig version, actual dependency choices and availability; source paths/symbols inspected, ported behavior, tests carried over, unresolved assumptions.
- Working functionality by P0–P5 and acceptance ID, with actual build/test output and demo commands. Separate fake agent, live agent, reference fixtures, unsupported features and skipped/blocked tests.
- Evidence of genuine modularity: separate executable and contract, independent storage, kernel binary unchanged during replacement, data and refs retained, failure isolation and grant enforcement.
- Zig friction: HTTP streaming, SQLite binding, process supervision, allocator/lifetime bugs, library maintenance, build complexity, cross-platform viability and security review effort. Measure where possible; distinguish toolchain gaps from application design gaps.
- Comparative metrics on same host/synthetic workload, if feasible: executable/package size (including providers), idle RSS total, startup/readiness, API p50/p95, Git clone/push throughput, issue mutations/provider overhead, worker queue latency (exclude LLM inference or report separately), CPU/IO, build time. Record sample counts/config and limits; no claim of performance superiority from toy benchmark or comparing one binary to full Forgejo feature set.
- Source migration feasibility: shared issue/PR coupling, identity/permission complexity, estimated remaining feature effort by domain, fidelity of imported data, largest risks and dependencies. Estimate only from observed work and explicitly label uncertainty.
- Verdict: `continue Zig rewrite`, `continue with narrower scope`, `change architecture/technology`, or `stop`, with rationale. A good result may be a small working forge and clear evidence that full parity is prohibitively costly. Do not conceal blockers.

A meaningful initial **GO** requires a real Git transport, an actual interchangeable issue provider, and native issue-to-PR worker behavior (fake runtime acceptable for architecture proof), with policy/identity intact. A live Codex run, full API parity and production migration are separate gates. If Zig dependency/toolchain or secure transport proves infeasible within the investigation, report evidence and the smallest next spike, rather than silently reverting to Go or producing a fabricated success.

## 23. Decisions, defaults and unresolved items

| Item | Proposed choice / unresolved detail |
|---|---|
| Language | Zig mandatory for new backend; external mature tools/libraries allowed |
| Baseline | Forgejo v15.0.13 LTS proposed; verify actual local version/source SHA |
| Compiler | Zig 0.17.1 proposed from current stable listing; pin tested version |
| License | GPL-3.0-or-later default for source-derived code; owner/legal review and provenance |
| Runtime plugins | Versioned framed JSON-RPC over local Unix sockets, external domain providers; no native shared library ABI in MVP |
| Storage | SQLite local, separate domain DBs, Git CLI, stable IDs; no production in-place DB reuse |
| Frontend | Minimal escaped HTML + trusted Web Components; isolated iframe for untrusted UI; optional Svelte later |
| HTTP/crypto libraries | Actual library selection deferred to P0 spike, document version/security/license |
| Git transport | Smart HTTP first, OpenSSH forced command later, real Git CLI throughout |
| Worker runtime | Deterministic fake then Codex CLI; exact supported model/effort/auth and resume flags verify |
| Isolation | Rootless Podman default for approved workloads; VM for stronger adversarial threat model |
| Worker concurrency | One active implementation per issue; human co-assignees permitted |
| Review and merge | Human authority; worker never merges or approves own work; independent check policy |
| Event bus | Durable SQLite outbox/inbox, at-least-once, idempotency and reconciliation |
| Migration | Read-only source snapshot -> staged canonical import; supported DB driver determined by target/reference |
| API compatibility | Explicit tested Forgejo subset, independent native worker API; no blanket claim |
| CI | Checks contract early; actual Forgejo Runner protocol later; no fake required CI |
| Deployment | Linux single host first, optional Podman/Quadlet; no production authorization |
| Product naming | Placeholder; choose unique name after feasibility and branding review |

These are architectural choices made for the investigation where the owner has not explicitly specified a default. The project owner can revise them through ADRs, except that Zig, true component substitution, native issue assignment, data integrity and independent security policy are core objectives. No source tree or implementation was executed or audited during preparation of this specification; the pinned-source audit and toolchain verification are deliberately assigned to P0. Current local Forgejo version, available Zig libraries, runner/runtime versions, model credentials and production data layout remain unknown. No production data or secrets are required to start.

## 24. References and implementation handoff

Primary references checked for this specification date or supplied as version-verification entry points. Pin to the actual baseline at execution; `latest` links can change. Internal contracts and schemas above are proposed, not vendor APIs.

- Forgejo official source: <https://codeberg.org/forgejo/forgejo>; official mirror: <https://code.forgejo.org/forgejo/forgejo>.
- Forgejo releases (stable and LTS): <https://forgejo.org/releases/>.
- Forgejo contributor architecture: <https://forgejo.org/docs/latest/contributor/architecture/>.
- Forgejo source build: <https://forgejo.org/docs/latest/contributor/from-source/>.
- Forgejo licensing: <https://forgejo.org/faq/> and <https://forgejo.org/2024-08-gpl/>.
- Forgejo REST usage: <https://forgejo.org/docs/latest/user/api/usage/>; actual reference instance Swagger/OpenAPI and pinned source are authoritative for endpoint semantics.
- Forgejo webhooks: <https://forgejo.org/docs/latest/user/repository/webhooks/>.
- Forgejo Actions: <https://forgejo.org/docs/latest/admin/actions/> and <https://forgejo.org/docs/latest/user/actions/overview/>; runner source/version fixtures required for protocol.
- Forgejo backups: <https://forgejo.org/docs/v17.0/admin/setup/backup/>; consult exact baseline documentation for storage paths and procedures.
- Zig compiler and language references: <https://ziglang.org/download/> and pinned version documentation linked there.
- Git smart HTTP backend: <https://git-scm.com/docs/git-http-backend>; Git plumbing/hook/ref manuals: <https://git-scm.com/docs>.
- SQLite WAL: <https://sqlite.org/wal.html>; backup: <https://sqlite.org/backup.html>; foreign keys: <https://sqlite.org/foreignkeys.html>.
- JSON-RPC 2.0: <https://www.jsonrpc.org/specification> (project-specific framing/auth above).
- Codex source and app-server documentation: <https://github.com/openai/codex> and <https://github.com/openai/codex/tree/main/codex-rs/app-server>; verify installed CLI help for actual flags, auth and supported models.
- Podman documentation: <https://docs.podman.io/> and <https://github.com/containers/podman> (verify official current repository/Quadlet docs and host support).
- OpenSSH manuals: <https://www.openssh.com/manual.html>.

### 24.1 Suggested initial coding-agent instruction

> Read this specification in full, inspect the existing repository, and begin the Zig Forge feasibility investigation immediately. Treat the upstream Forgejo source and disposable reference instance as behavioral references, not a Go application to extend. Implement in Zig, preserve mature Git operations via the Git executable, and prioritize the P0 -> P1 -> P2 -> P3 vertical slices. Start with a brief plan and ADRs, then write, build and test real code in this run. Prove a real Git clone/push, genuine replacement of the issue provider without rebuilding the kernel, and native issue assignment to a virtual worker that prepares a real PR for human review. Use a deterministic agent adapter first and do not invoke paid models or touch production without approval. Use pinned versions, record source provenance, and keep the repository buildable. Do not invent successful tests, API compatibility, or data migration. At the end, provide actual commands/results, an executable demo or the last working slice, unresolved blockers, an honest feasibility verdict, and the next smallest task. Continue beyond the initial plan whenever technically possible.

**Core success criterion:** a human can provision a virtual developer with a model, reasoning effort and capabilities, assign an ordinary issue, receive a tested PR and review it in the same forge; the issues component itself can be replaced without rewriting the kernel or losing development history. The rest of Forgejo parity is a staged engineering migration around that proven architecture.
