# ADR-0008: HTTP and UI approach

Status: accepted for the investigation.

## Decision

- Use `std.http.Server` over `std.Io.net` TCP streams, one detached thread per
  connection. Request bodies are bounded (64 KiB forms, 1 MiB JSON by default,
  64 MiB for provider export/import, 16 MiB Git handled by streaming).
- No TLS in-process. The server binds loopback by default and is intended
  behind a trusted TLS reverse proxy. This is a deployment gap, not a security
  claim.
- UI is server-rendered, escaped HTML with a small inline stylesheet. A strict
  CSP (`default-src 'none'`, inline style only) and `nosniff`/`DENY` headers are
  sent. No Forgejo templates or remote JavaScript are embedded.
- API and UI call the same kernel/domain functions; hiding a button is not the
  authorization mechanism.
- Markdown is displayed as escaped plain text in `<pre>` for now; no raw HTML
  from user or agent content is rendered.

## Gaps

No CSRF token (SameSite=Lax cookie plus no cross-origin form is the only
mitigation), no rate limiting, no password reset, no OAuth/OIDC/2FA, no
localization, and no browser automation test. These are recorded in
`docs/compatibility.md`.
