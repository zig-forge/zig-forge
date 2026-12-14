# Upstream map (Forgejo → Zig Forge)

Pinned source: `temp/forgejo` @ `764c11b45e8ea13965507a581094dbd9193449f4`
(`v18.0.0-dev-408-g764c11b45e`). The specification proposes v15.0.13 LTS; the
local checkout differs, so every observation below is from v18.0.0-dev.

## Census (observed)

- 3408 Go files in the checkout.
- `models/issues/`: 56 Go files.
- `routers/api/v1/repo/`: 56 Go files.
- `models/pull/`: `automerge.go`, `review_state.go`.
- Repository size of the checkout: ~245 MiB.

## Mapping

| Upstream path/symbol | Pinned SHA | Behavior | Target domain | Status | Contract tests | License/provenance | Known deviations |
|---|---|---|---|---|---|---|---|
| `models/issues/issue.go` (`IsPull`) | 764c11b | One shared `issue` row for issues and PRs; `IsPull` distinguishes them; per-repo shared numbering | Kernel locator + Issues/PR providers | Inspected | Demo: shared number sequence across issue #1 and PR #2 | Upstream GPL-3.0-or-later; no code copied | New design keeps shared numbering but separate provider DBs (ADR-0003) |
| `models/issues/*` | 764c11b | Issue state, assignees, labels, comments, dependencies, stats | Issues provider | Inspected at file-list level only | Provider contract exercised via RPC + export/import | No code copied | Labels/milestones/dependencies not implemented in the provider yet |
| `models/pull/*` | 764c11b | PR and review state | Pull requests provider | Not inspected in depth | PR lifecycle exercised by demo | No code copied | In-process provider, single-repo PRs only |
| `routers/api/v1/repo/*` | 764c11b | REST surface | Compatibility façade | Not inspected in depth | Only a small Zig-native subset is tested | No code copied | No blanket parity claim |
| `modules/*`, `services/*`, `routers/*` | 764c11b | Auth, Git serving, issue/PR services | Kernel | Not inspected in depth | — | No code copied | Investigation used the spec's domain boundaries, not a Go translation |

## Method

For each ported behavior: locate entry point → trace authorization, service,
schema and Git effects → record here with a contract test name. No line-by-line
Go translation. The reference tree is read-only and is never a build target of
the Zig project.
