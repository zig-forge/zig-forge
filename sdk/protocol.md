# Zig Forge provider SDK (v1)

Language-independent component protocol. Reference implementations:
`src/providers/issues` and `src/providers/issues_alt` (Zig),
`sdk/examples/issues_minimal.py` (Python).

## Transport and framing

Unix domain socket, one request per connection. Frame = 4-byte unsigned
big-endian payload length + UTF-8 JSON. Maximum control-plane frame: 1 MiB.
Zero-length and oversized frames are rejected. JSON-RPC 2.0-style envelope:

```json
{"jsonrpc":"2.0","id":7,"method":"workitems.get","params":{...}}
{"jsonrpc":"2.0","id":7,"result":{...}}
{"jsonrpc":"2.0","id":7,"error":{"code":1003,"message":"not found"}}
```

The kernel is the client; the provider is the server. A provider never
accepts an actor identity from the payload as proof of authorization: the
kernel authorizes before dispatch and validates repository scope on results.

## Lifecycle

| Method | Purpose |
|---|---|
| `provider.hello` | `{name, version, protocol:{major,minor}, capabilities:[...]}` |
| `provider.describe` | `{provider_id, contract, operations, features}` |
| `provider.health` | `{ready, provider}` |
| `provider.shutdown` | graceful stop |
| `provider.operation_status` | durable outcome of an idempotent mutation (declared, may be unsupported) |

The kernel verifies `protocol.major == 1`, identity consistency with the
installed manifest, and that `capabilities` contains the bound capability
before routing any domain call.

## WorkItems v1

Context on every call:

```json
{"contract":"workitems@1","actor_id":"...","repository_id":"...",
 "correlation_id":"...","idempotency_key":"..."}
```

Operations: `workitems.create/get/list/update/assign/comment.create/
comment.list/close/reopen/export/import`. Numbers are allocated by the kernel
(shared issue/PR namespace) and passed into `create`. Mutations carry
`expected_revision` and return `conflict` on mismatch. Mutating calls are
idempotent per `idempotency_key`.

`export` returns a canonical document (`schema_version`, `provider`,
`repository_id`, `exported_at`, `issues`, `comments`). Any provider may use a
different internal schema as long as it round-trips this document; that is the
substitution boundary.

## Error codes

| Code | Meaning |
|---|---|
| -32700 / -32600 / -32601 / -32602 / -32603 | parse / request / method / params / internal |
| 1001 | unauthenticated |
| 1002 | forbidden |
| 1003 | not found |
| 1004 | conflict |
| 1005 | unsupported |
| 1006 | unavailable |

## Manifests

Strict JSON (`src/kernel/manifest.zig`). `id` is a lowercase dotted identifier
(it cannot contain a path separator). `entrypoint` is a bare executable name;
an operator supplies the resolved executable path at install time. The
manifest is a request, not a grant: approval is recorded in the kernel
registry.

```json
{"manifest_version":1,"id":"example.issues-python","version":"0.1.0",
 "protocol":{"major":1,"minor":0},
 "provides":[{"capability":"workitems","major":1,"minor":0}],
 "entrypoint":"issues_minimal.py","transport":"unix-jsonrpc",
 "permissions":["repo.metadata.read","workitems.own.read","workitems.own.write"],
 "data_schema":1}
```

Install without rebuilding the kernel:

```sh
zigforge provider install --data-dir D \
  --manifest sdk/examples/issues_minimal.manifest.json \
  --exe "$PWD/sdk/examples/issues_minimal.py"
zigforge provider bind --data-dir D --repo admin/demo \
  --capability workitems --provider example.issues-python
```

## Conformance

```sh
python3 sdk/conformance.py \
  --provider zig-out/bin/zigforge-issues \
  --provider zig-out/bin/zigforge-issues-alt \
  --provider sdk/examples/issues_minimal.py
```

The suite starts each executable, runs the same 17 behavioral checks
(lifecycle, CRUD, idempotency, revision conflicts, repository scoping, export
into a fresh instance, malformed/oversized frames) and fails on any error.
