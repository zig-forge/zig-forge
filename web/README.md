# ZigForge web frontend

Implements `docs/UI_STYLE_GUIDE.md`: Web Awesome Core primitives, Lit +
TypeScript components, Vite static build, and ZigForge-owned `--zf-*` design
tokens bridged to `--wa-*` in exactly one file (`src/tokens.css`).

## Layout

```text
web/
  package.json      pinned dependencies (lockfile generated on first install)
  tsconfig.json     strict TypeScript
  vite.config.ts    static ES bundle, served by the Zig kernel
  src/
    tokens.css      --zf-* tokens + the only --wa-* bridge
    sdk.ts          shared routing/API/theme/toast surface
    components/     zf-* Lit elements
    index.ts        bundle entry point
```

## Build

```sh
cd web
npm install
npm run typecheck
npm run build      # web/dist/zigforge-ui.js + tokens
```

**Current status:** dependencies (`@awesome.me/webawesome`, `lit`,
`typescript`, `vite`) could not be installed in the development environment
because no package registry is reachable there. The source and the design
contract are established; the bundle is not built yet. The kernel currently
serves server-rendered HTML that consumes the same token names inline.

## Rules

- Components read `--zf-*` only; never hardcode colors, spacing or fonts.
- Extend the `--wa-*` bridge only with tokens verified against the pinned Web
  Awesome release.
- Prefix custom elements with `zf-`; third-party providers use their own
  registered namespace.
- Shadow DOM is style encapsulation, not a security boundary: untrusted
  provider UI must be isolated by origin, not by Lit.
- Apply the guide when you touch a page; do not start a frontend rewrite.
