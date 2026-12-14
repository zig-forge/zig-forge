# ADR-0002: Provider protocol v1

Status: accepted for the investigation.

## Decision

- External domain providers are separate executables speaking length-framed
  UTF-8 JSON over a private Unix domain socket: 4-byte unsigned big-endian
  payload length, then one JSON object. Maximum control-plane frame: 1 MiB.
- JSON-RPC 2.0-style envelope (`jsonrpc`, `id`, `method`, `params` / `result` /
  `error`). This framing is project-specific, not standard JSON-RPC transport.
- Handshake: `provider.hello` (provider → kernel capabilities) then
  `provider.describe`. The kernel is the client; the provider is the server.
- Every mutating command carries a `context` object: `contract`, `actor_id`,
  `repository_id`, `correlation_id`, `idempotency_key`.
- Kernel reserves issue/PR numbers and passes them into `workitems.create`;
  provider object IDs remain opaque. The kernel owns the
  `(repository_id, number) → typed object` locator.
- Providers own their SQLite database. The kernel never opens it.
- Data export/import uses a canonical, versioned JSON document, so a provider
  with a different internal schema can be substituted.

## Deferred

Provider → kernel callbacks (`kernel.authorize`, `kernel.resolve_ref`,
`kernel.blob.*`) are not implemented in the first slice; authorization is
enforced by the kernel before dispatch and repository scope is validated on
every response. Event subscription/checkpoint delivery is replaced by
synchronous kernel-side event recording after successful provider commands.
This is an explicit compatibility gap, not a claim of full protocol support.
