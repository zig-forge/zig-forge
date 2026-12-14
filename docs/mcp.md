# MCP gateway

`POST /mcp` implements the MCP Streamable HTTP transport (JSON-RPC 2.0) in the
kernel. It is enabled by default. It contains no domain logic: every tool calls
the same kernel functions as the REST API and UI, under the authenticated forge
identity, so kernel authorization applies to every operation.

## Authentication

Scoped forge bearer tokens for now:

```sh
zigforge token create --data-dir ./var/instance --login admin --name mcp-client
```

Send it as `Authorization: Bearer <token>`. Requests without a valid token get
`401` with `WWW-Authenticate: Bearer`. The gateway consumes an authenticated
`Principal`, so OAuth 2.1 delegated user authorization can be added at this
boundary later (resource metadata, authorization-server discovery and token
verification) without changing tool implementations. OAuth is **not**
implemented yet.

## Supported methods

- `initialize` (protocol `2025-06-18`, tools capability, server info)
- `notifications/initialized` and other notifications (`202` accepted)
- `ping`
- `tools/list`
- `tools/call`
- `DELETE /mcp` → `204`; `GET /mcp` → `405` (no server-initiated stream yet)

## Tools

Kernel tools (25): repository browsing (`repo_list`, `repo_get`,
`repo_branches`, `repo_tree`, `repo_file`), issues (`issue_list`, `issue_get`,
`issue_create`, `issue_edit`, `issue_comment`, `issue_assign`, `issue_close`),
pull requests (`pull_list`, `pull_get`, `pull_diff`, `pull_reviews`,
`pull_review_submit`, `pull_merge`), and workers/execution (`worker_list`,
`worker_create`, `worker_update`, `assignment_list`, `assignment_turns`,
`assignment_cancel`, `assignment_retry`).

Component tools are registered dynamically from installed component
manifests (`mcp_tools` in the manifest) and appear as
`<component-id>.<tool-name>`. Execution is routed to the owning provider via
the `mcp.tool.call` method; providers that do not implement it return a
structured `unsupported` error rather than a fake success.

`pull_merge` and `worker_create` keep their kernel policy (humans only,
owner/admin) and cannot be escalated through MCP.

## Audit

Every `initialize` and `tools/call` writes a kernel audit record with the
principal ID, tool name, repository ID, allow/deny decision and the calling
application (`User-Agent`; the MCP `clientInfo.name` is recorded at
initialization). Model prompts and tool payloads are not written to the audit
log.

## OpenAI Secure MCP Tunnel / ChatGPT

ChatGPT's connectors and the OpenAI Secure MCP Tunnel reach an MCP server over
HTTPS. This gateway speaks plain HTTP and is meant to sit behind a TLS reverse
proxy.

0. Create a dedicated identity and a scoped token (never reuse a personal
   token):

   ```sh
   zigforge user create --data-dir ./var/instance --login chatgpt-mcp --password "<random>"
   zigforge token create --data-dir ./var/instance --login chatgpt-mcp --name chatgpt-tunnel
   ```

   The token is shown once. Store it only in the tunnel client's secret
   configuration. The current permission model has no per-repository
   collaborator grants: a non-admin identity can read public repositories and
   the ones it owns, so either give `chatgpt-mcp` ownership of a dedicated
   development repository or (documented, broader) make it an admin. OAuth 2.1
   delegated authorization is the planned replacement.

1. Expose the gateway over HTTPS on a host the tunnel can reach, e.g. a
   reverse proxy in front of `http://127.0.0.1:7878/mcp` with a valid
   certificate.
2. Install and configure the tunnel client from OpenAI's documentation
   (<https://platform.openai.com/docs/mcp>), pointing it at the HTTPS MCP URL
   `/mcp`. Tunnel credentials stay in the tunnel client's environment, never
   in this repository.
3. Run the tunnel client with the credentials from the OpenAI platform docs
   and the ZigForge bearer token in its secret store, e.g.:

   ```sh
   OPENAI_TUNNEL_ID=<tunnel-id> \
   OPENAI_API_KEY=<openai-key> \
   ZIGFORGE_MCP_TOKEN=<zigforge-token> \
   <tunnel-client> --mcp-url https://forge.example/mcp \
     --header "Authorization: Bearer $ZIGFORGE_MCP_TOKEN"
   ```

   Exact tunnel-client flags come from the pinned OpenAI documentation; they
   are not guessed here.
4. In ChatGPT, add a custom connector with that MCP URL. Because this
   implementation uses bearer tokens, supply the token through the connector's
   supported header/credential field if the client allows it; otherwise the
   OAuth 2.1 adapter is required (not implemented yet).
4. Verify with `tools/list` from the client and a read-only tool such as
   `repo_list` before granting a token that can write.

The tunnel is optional infrastructure: direct MCP clients on the LAN work
without it.

## Clients

- Codex: `codex mcp add zigforge --url http://127.0.0.1:7878/mcp` (add the auth
  header as supported by the pinned CLI).
- OpenCode: configure the MCP server in `opencode.json` with `"type":
  "remote"`, `"url": "http://127.0.0.1:7878/mcp"` and the bearer header.
- curl:

```sh
curl -sS -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call",
       "params":{"name":"repo_list","arguments":{}}}' \
  http://127.0.0.1:7878/mcp
```

## Limitations

- The gateway runs in the kernel rather than as a separately installable
  provider process: provider-to-provider RPC (needed for an out-of-process
  gateway) is not implemented. The tool registry is component-driven, but the
  gateway itself is not yet replaceable.
- Bearer tokens only; no OAuth 2.1, dynamic client registration or consent.
- No server-initiated SSE stream; responses are returned synchronously.
- Existing repository permission semantics are preserved, including their
  current gaps (for example, any authenticated user may create an issue in a
  public repository).
