# ADR-0012: Pull request provider extraction

Status: accepted; workers still pending.

## Decision

The pull request domain is an independently executing component
(`zigforge-pullrequests`) with its own SQLite database. It serves
PullRequests v1 and Reviews v1 over the framed RPC from ADR-0002.

The kernel keeps only:
- the shared per-repo number allocation and typed locators;
- merge policy (human/owner authorization, approval-at-head-SHA, CAS ref
  push and the receive hook as final authority);
- routing, authentication and UI/API composition.

`src/kernel/pr_client.zig` is a thin typed client. It preserves the previous
store-shaped API so call sites did not gain a second abstraction, but every
call is an RPC to the provider, routed through the supervised provider
registry so a dead provider restarts.

Contract DTOs live in `src/contracts/pullrequests.zig`. No Zig struct layout
crosses the boundary; only JSON.

## Consequences

- The kernel binary does not change when the PR provider is replaced, and
  the PR database is closed to it.
- A PR-provider outage returns 503 for PR endpoints and does not disable
  issues or Git.
- The worker provider is not yet extracted; the same pattern applies, but
  the assignment engine and admin CLI currently use the worker store
  directly.
