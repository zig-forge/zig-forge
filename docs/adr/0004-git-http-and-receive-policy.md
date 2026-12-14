# ADR-0004: Git smart HTTP and receive policy

Status: accepted for the investigation.

## Decision

- Keep upstream `git` as the object/ref source of truth; no bespoke pack
  implementation.
- Serve smart HTTP through `git http-backend` as a CGI child. The kernel
  authenticates and authorizes before spawning it, maps the repository URL to
  `PATH_INFO=/<repo-id>.git/...`, and forwards only a controlled environment
  (never arbitrary request headers, and never a client-supplied `REMOTE_USER`).
- Parse bounded CGI headers and stream the response; feed the request body on a
  separate thread to avoid pipe deadlock.
- Install a controlled `pre-receive` hook in every bare repository. It forwards
  ref updates over a private Unix socket to the kernel policy service and
  rejects the push if the service is unavailable.
- Policy is enforced in the kernel, not in the hook script. The hook is a
  transport. The same policy applies to HTTP pushes and to local pushes made by
  the worker publisher or merge path (`ZIGFORGE_ACTOR` is set by the trusted
  parent, never by a remote client).
- Forward Git's quarantine `GIT_OBJECT_DIRECTORY` and alternates to the policy
  service so ancestry checks see incoming objects.

## Limitations

Same-UID processes are not a security boundary; provider/hook sockets rely on
filesystem permissions. No SSH transport. Branch protection is a single boolean
for the default branch, not a full rule model.
