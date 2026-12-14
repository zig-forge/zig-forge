# ADR-0003: Domain data ownership and the issue/PR split

Status: accepted for the investigation.

## Context

Forgejo stores issues and pull requests in one `issue` table, distinguished by
`IsPull`, with one number sequence per repository (`models/issues/issue.go` in
the pinned reference).

## Decision

- The **kernel** owns the per-repository number sequence and the locator table
  mapping `(repository_id, number)` to a typed object (`work_item` or
  `pull_request`, object ID, provider binding). Numbers are never reused.
- The **issues provider** owns issue content, state, assignees, comments and
  its taxonomy. It has its own SQLite database.
- The **pull request provider** owns PR head/base refs and SHAs, reviews,
  review comments, merge state and links to work items. It has a separate
  SQLite database and never joins the issues database.
- Worker, project and check domains reference typed IDs only.

## Consequences

Replacing the issue provider does not touch PR or worker data. Cross-domain
display requires explicit contract calls, which can fail independently.
