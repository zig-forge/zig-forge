# Compatibility status

Nothing below is claimed as compatible until an observed test exists.
Reference baseline: Forgejo `764c11b45e8ea13965507a581094dbd9193449f4`
(v18.0.0-dev). The spec proposed v15.0.13.

Legend: **implemented** (exercised), **partial**, **not implemented**,
**blocked**.

| Area | Status | Evidence / deviation |
|---|---|---|
| Git smart HTTP clone/fetch | implemented | Real `git clone`/`fetch` through `git http-backend`; public and private repos. |
| Git smart HTTP push | implemented | Real `git push`; receive policy service; owner/worker branch rules. |
| Protected default branch | partial | Hook denies non-fast-forward/non-owner/worker writes; merge API uses CAS lease push. Branch protection is one boolean, not a rule model. |
| SSH Git | not implemented | P4 roadmap. |
| Forgejo REST `/api/v1/...` | partial | `/version`, `/user`, `/user/repos`, repo metadata, issues (list/get/create/edit/assign/comment/close), pulls (list/get/diff/reviews/merge). No labels, milestones, orgs, teams, hooks, actions, packages, LFS, releases. |
| Forgejo-compatible IDs/pagination | not implemented | Native opaque IDs instead of legacy numeric IDs; no link/header pagination. |
| Forgejo webhook payloads | not implemented | Durable event log exists internally. |
| Forgejo DB import | not implemented | P4; no in-place DB reuse. |
| Forgejo Actions / runner | not implemented | Checks contract not implemented either. |
| Forgejo MCP client compatibility | not tested | Requires a running reference client and compatible REST subset. |
| Issue/PR shared numbering | implemented | Kernel owns one per-repo sequence and typed locators, like upstream's shared `issue` numbering. |
| Replaceable issue provider | implemented | Two separately built executables, independent DBs, export/import and binding switch. |
| PR domain externalization | implemented | `zigforge-pullrequests` child process; PR endpoint 503 during outage while issues/Git stay up (resilience suite). |
<<<<<<< HEAD
=======
| Self-hosting | implemented | ZigForge source hosted in its own instance; deterministic issue→PR→review→merge loop verified. |
>>>>>>> main
| Worker domain externalization | not implemented | Worker provider remains in-process with its own DB; admin CLI opens it directly. |
| Wiki domain | not implemented | |
| Dynamic frontend shell / UI slots | not implemented | Server-rendered HTML only. |
| Native worker assignment | implemented (fake runtime) | Real branch/PR/review/merge; deterministic runtime, no LLM. |
| OpenCode runtime | implemented (offline-tested) | Adapter for opencode v2.4.5; live run gated. |
| Live Codex execution | blocked | Requires credentials, network, budget and explicit approval. Adapter is offline-tested only. |
| Worker isolation (Podman) | not implemented | Local workspace executor for the trusted deterministic runtime. Codex live execution is gated; no claim of sandbox isolation. |
| UI | partial | Login, repo list/create, code overview, issue list/detail/create/assign/comment/close, PR list/detail/diff/review/merge, worker admin. No Forgejo visual parity. |

Known baseline deviation: the local reference checkout is v18.0.0-dev, not the
spec's v15.0.13 LTS. Behavior is only verified against v18.0.0-dev.

## Not safe for production

No TLS termination is built in (loopback/trusted proxy only), no CSRF token,
no provider OS-level isolation, no rate limiting, no webhook signature
verification, no independent security review. These are explicit gaps, not
hidden behind the "prototype" label.
