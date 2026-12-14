# ADR-0011: Reconciliation from authoritative state

Status: accepted for the investigation.

## Decision

- Durable domain state, not the event stream, is authoritative for recovery.
  The event log records history; restart reconciliation reads assignment and
  PR tables and compares them with actual Git refs.
- On startup the worker engine reconciles every assignment:
  - `queued` → admitted to the scheduler;
  - interrupted/blocked with no PR → attach to an existing PR for the same
    branch if one exists, else requeue when no turn was published, else block
    with an actionable reason;
  - `waiting_review` → completed if the PR merged, cancelled if closed
    unmerged.
- Publication is idempotent: before creating a PR the controller searches for
  an existing PR with the same head branch, so a crash after the PR row was
  written but before the assignment recorded it cannot create a duplicate.
- Immediately before pushing, the controller re-reads the assignment and
  worker: a cancelled assignment or disabled worker is fenced and cannot
  publish.
- Deterministic fault injection (`ZIGFORGE_TEST_FAULTS=1` plus a named fault)
  simulates a lost response after PR creation so this path is tested.

## Limitations

Event replay to external consumers (checkpoints under `events.deliver`) is not
implemented; only kernel-side reconciliation exists. No automatic retry of
ambiguous publication: it blocks for a human, by design.
