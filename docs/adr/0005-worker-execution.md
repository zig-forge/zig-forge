# ADR-0005: Worker execution and runtime adapters

Status: accepted for the investigation.

## Decision

- A worker is a kernel principal (`kind=worker`) plus a profile row in the
  worker provider's own database. It is an ordinary issue assignee.
- Assignment creates at most one active implementation per issue (partial
  unique index), snapshots the base SHA and a deterministic branch name
  `workers/<name>/issue-<n>-a<generation>`.
- Turns run on detached threads. Waiting for review or clarification releases
  execution capacity; `queued` is not "active".
- The runtime interface returns a structured `Result` (`ready_for_review`,
  `clarification_required`, `blocked`, `no_change`, `failed`) plus summary,
  changed paths, session reference and limitations.
- The deterministic fake runtime is the default and works offline. It derives
  scripted edits from the issue text and is explicitly not an LLM.
- The Codex CLI adapter is built from verified `codex-cli 0.177.4` help:
  `codex exec --json -C <ws> --sandbox workspace-write -m <model>`, resume via
  `codex exec resume <session>`. A live call requires
  `ZIGFORGE_ALLOW_LIVE_CODEX=1`; parsing is fixture-tested and marked
  unverified against a real run.
- The publisher validates branch prefix, base SHA, active assignment and
  policy, commits with the worker identity, and pushes only the worker branch
  through the receive policy. The worker cannot merge, approve its own work or
  write the protected branch.

## Deferred

Podman isolation, cgroup limits, turn timeout enforcement, cost metering,
automatic context recovery and CI integration. The local executor is only
acceptable for the trusted deterministic runtime; live Codex execution remains
gated and unverified.
