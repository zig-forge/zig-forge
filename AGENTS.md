# AGENTS.md

Instructions for anyone (human or virtual worker) changing this repository.

## Frontend

`docs/UI_STYLE_GUIDE.md` is the authoritative frontend design and theming
standard. Any change that touches HTML, CSS, templates or client-side code MUST
follow it:

- New components: Web Awesome Core primitives, authored with Lit and
  TypeScript, prefixed `zf-`.
- Use the ZigForge-owned `--zf-*` design tokens; never hardcode colors,
  spacing or typography in a component.
- The only `--wa-*` mappings live in the shared bridge
  (`web/src/tokens.css`). Do not restyle Web Awesome internals directly.
- Reuse the shared SDK for routing, API calls, theme context, icons, dialogs
  and toasts. Do not import another provider's private implementation.
- Client-side permission checks are UX only; the server remains authoritative.
- Apply the guide incrementally when touching a page. Do not start a frontend
  rewrite or design-system project instead of the assigned work.

## Backend

- Zig for the kernel and first-party components; providers are
  language-independent and speak the documented framed JSON-RPC contracts.
- The kernel never opens a provider's database. Cross-domain access goes
  through contracts.
- Follow the ADRs in `docs/adr/` and record material deviations there.
- Build and test with the pinned toolchain in `.zig/`; keep
  `zig build test`, `scripts/demo.sh`, `scripts/resilience_test.sh` and the
  SDK conformance suite passing.
