# ADR-0006: Pull request ownership and merge integrity

Status: accepted for the investigation.

## Decision

- Pull requests own their database: head/base refs and SHAs, state, merge SHA,
  reviews, inline review comments and links to work items (typed IDs).
- The first slice uses an in-process trusted PR provider with its own SQLite
  file and a transport-neutral domain API; externalization is a later step.
- Numbers come from the kernel's shared per-repo sequence; the kernel locator
  records `pull_request` entries alongside `work_item` entries.
- Merge is human-only and owner/admin-only in this slice. It requires:
  - the PR open, head SHA and base SHA still current;
  - an approval at the exact current head SHA from a human who is not the PR
    author;
  - no changes-requested review at that head SHA.
- The merge commit is built in a temporary clone, then pushed with
  `--force-with-lease=<base>:<old-sha>`, so the receive hook is the final
  authority and a concurrent base update fails the merge.
- On success the PR is marked merged, the event recorded, the assignment
  completed and linked issues closed through the issue provider. A closed
  unmerged PR is not a successful assignment.

## Limitations

Only merge-commit strategy and single-repository PRs. No merge queue, squash or
rebase. No concurrent-merge stress test yet.
