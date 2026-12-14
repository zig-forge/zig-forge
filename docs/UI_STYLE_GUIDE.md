# ZigForge UI Design & Theming Guide

**Version:** 1.0 (initial design contract)  
**Suggested repository location:** `docs/UI_STYLE_GUIDE.md`  
**Status:** Implementation guidance for all first-party frontend components

## 1. Design direction

**Boring by default, expressive by choice.** ZigForge is a developer tool, not a marketing dashboard. The default interface should be compact, calm, functional and easy to scan, with the familiarity of Forgejo/GitHub and the restrained visual language of IBM Carbon. Web Awesome is the selected toolkit; Carbon is a visual reference, not a second dependency.

The interface must accommodate human and virtual developers in the same workflow. A virtual worker is an ordinary assignable participant with additional execution metadata. Do not invent an alternative issue workflow, separate AI task tracker or unnecessarily prominent AI branding.

All new UI work must follow this guide. Apply it incrementally to existing pages as they are touched; do not delay self-development to rewrite the whole frontend or create a comprehensive design system.

## 2. Technology decisions

| Layer | Standard |
|---|---|
| UI primitives | **Web Awesome Core** (`@awesome.me/webawesome`) |
| Component authoring | Lit, TypeScript, native custom elements |
| Build tooling | Vite; pinned dependencies and lockfile |
| Layout | Native CSS Grid, Flexbox, logical properties |
| Design tokens | ZigForge-owned, versioned `--zf-*` CSS custom properties |
| Toolkit integration | One shared adapter mapping `--zf-*` to documented `--wa-*` tokens |
| Icons | Lucide; one shared local icon registry |
| Markdown | One shared renderer/editor with sanitization |
| Browser tests | Playwright, with real backend workflow tests |
| Deployment | Locally served static assets; no Node.js runtime, public CDN or hosted theme service required |

Use the freely redistributable Core components. Verify availability, licence, API and compatibility of the pinned Web Awesome release before adoption. Do not introduce paid Pro-only components, Carbon, Semantic UI, Material Web or Tailwind as dependencies without a separate approved decision. Use native HTML and small accessible shared components when Core does not provide a suitable control (e.g. complex tables or an advanced searchable selector). Do not build replacements for working toolkit primitives for cosmetic reasons.

Use Web Awesome and Lit for new work. Existing server-rendered pages may remain temporarily and adopt shared tokens and controls progressively. Reuse an existing project build pipeline when practical. Keep dependency versions aligned across provider bundles, load each custom element definition once, and do not bundle multiple conflicting copies of Lit or Web Awesome. Prefix ZigForge custom element names with `zf-`; third-party providers use a registered namespace. Do not rely on private Shadow DOM structure or undocumented vendor APIs.

## 3. Application shell and component composition

The shell owns the global header, navigation, repository context, breadcrumb, main content region, notifications, theme preference, authentication and shared client. Functional providers own their pages and contextual UI. Routes, navigation and extension slots are registered through component manifests (use the actual SDK schema; the names below are proposed conventions).

- Global navigation: repositories, workers and user settings; administrator-only component management.
- Repository navigation: Code, Issues, Pull requests and other enabled provider contributions. Do not display a nonfunctional tab simply because a future feature is planned.
- Main content: full available width for code, diffs and tables; constrained readable text width for Markdown, settings and forms.
- Contextual panels: optional right sidebar on issue/PR detail for assignees, labels, links, review or worker status. Collapse into the main flow on narrow screens.
- Suggested stable slots: `global.navigation`, `repo.navigation`, `repo.overview`, `issue.sidebar`, `pr.sidebar`, `admin.navigation`.

The shell MUST filter navigation by actual provider availability and permissions, preserve deep links and browser history, and provide explicit unavailable/error states. A failed component must not break unrelated repository pages. Client-side permission checks improve UX but never replace server authorization.

Use named UI contributions and a documented shared frontend SDK for routing, API calls, theme context, icons, dialogs, toasts and standard components. Avoid importing another provider's private implementation. Providers may render distinct interfaces for the same capability, but should follow the shared interaction and theme contract. Do not expose secrets or raw privileged API tokens to frontend plugins. Trusted first-party custom elements may run in the shell origin; untrusted third-party UI requires a separately reviewed isolated-origin iframe and a narrow message/API broker. Shadow DOM is style encapsulation, not a security sandbox.

## 4. Visual language

### 4.1 Color and surfaces

- Default light theme: neutral gray application canvas, white content surface, restrained borders, blue primary accent. Default dark theme: neutral charcoal canvas, lighter charcoal surfaces, a lighter blue accent.
- Use color to communicate purpose, not decoration. Green = success/approved/open where semantically appropriate; amber = warning/blocked; red = failure/destructive; neutral = ordinary metadata or inactive state. Merged PRs may use a distinct purple semantic color.
- Pair each meaningful status with text and optionally an icon. Do not rely on hue alone. Reserve high-emphasis backgrounds for actual actions or warnings.
- Prefer thin borders and subtle surface differences over extensive shadows. Use elevation for overlays (dialogs, menus), not every content region.
- No gradients, glassmorphism, gratuitous animation, excessive rounded cards, oversized hero headings or decorative AI motifs in the default theme.

### 4.2 Typography

| Role | Default |
|---|---|
| Body | System UI stack or locally bundled Inter; 14px / 1.5 |
| Secondary metadata | 12–13px / 1.5 |
| Page heading | 24px, weight 600 |
| Section heading | 18px, weight 600 |
| Small section label | 14px, weight 600 |
| Code/diffs/logs | System monospace stack, 13px / 1.5 |

Express sizes in `rem` (values above assume a 16px root). Respect browser zoom and user font preferences. Use sentence case for headings and actions. Use tabular numbers for timings, counters and resource metrics. Keep code, SHAs and paths distinguishable, selectable and copyable. Avoid long paragraphs of centered text.

### 4.3 Spacing, density and shape

Base spacing scale: 4, 8, 12, 16, 24, 32, 48px. Do not introduce arbitrary per-page spacing. Compact is the default desktop density; Comfortable increases control padding and row heights without changing functionality. Suggested compact/comfortable control heights: 32/40px; list rows: minimum 36/44px. Meet accessibility target-size and spacing requirements; increase hit areas for icon controls and touch devices. Default corner radius: 4px for controls, 6px for panels, full radius only for avatars and deliberately pill-shaped status tokens. Use 1px borders and a visible focus ring.

Suggested layout: 48–56px global header, 220–256px navigation where sidebar navigation is used, 16–24px page padding. These are flexible design defaults, not fixed viewport assumptions. Use natural document scrolling; avoid unnecessary nested scrollbars and fixed-height content cards. Horizontal scrolling is acceptable locally for diffs, code and genuinely wide tables, not for the entire page.

## 5. Public Theme API v1

The public theming contract belongs to ZigForge, not Web Awesome. Product components consume semantic `--zf-*` tokens. A centralized integration stylesheet maps them to Web Awesome's documented tokens; upgrading or changing the toolkit must not require every theme or provider to be rewritten.

### 5.1 Required tokens and default values

Use the following as the initial token set. The production implementation should maintain one canonical token registry (CSS plus machine-readable metadata describing type, purpose, default and version). Add tokens as genuine needs arise, not per-screen overrides.

| Token | Light | Dark | Purpose |
|---|---|---|---|
| `--zf-canvas` | `#f5f6f8` | `#15181e` | Page background |
| `--zf-surface` | `#ffffff` | `#1c2028` | Main content |
| `--zf-surface-raised` | `#ffffff` | `#252b35` | Menus and raised panels |
| `--zf-surface-muted` | `#edf0f3` | `#222731` | Secondary regions |
| `--zf-surface-hover` | `#e8edf3` | `#2b3340` | Hovered row/control |
| `--zf-surface-selected` | `#dceaff` | `#263d5c` | Selected item |
| `--zf-text` | `#18212c` | `#e8edf4` | Main text |
| `--zf-text-muted` | `#526072` | `#aebaca` | Metadata |
| `--zf-border` | `#d2d8e0` | `#3a4453` | Dividers and surfaces |
| `--zf-border-control` | `#7d8999` | `#8290a3` | Interactive control boundaries |
| `--zf-primary` | `#1559b7` | `#8ab9ff` | Brand/primary action |
| `--zf-on-primary` | `#ffffff` | `#10233d` | Text on primary fill |
| `--zf-primary-hover` | `#104993` | `#a7caff` | Primary hover |
| `--zf-primary-active` | `#0b3976` | `#c0d8ff` | Primary pressed |
| `--zf-link` | `#1559b7` | `#8ab9ff` | Links |
| `--zf-focus` | `#1559b7` | `#8ab9ff` | Focus indicator |
| `--zf-success` | `#176b3a` | `#78d59a` | Positive text/icon |
| `--zf-success-bg` | `#e7f4eb` | `#193c29` | Positive background |
| `--zf-warning` | `#825300` | `#ffd27b` | Warning text/icon |
| `--zf-warning-bg` | `#fff2d6` | `#493518` | Warning background |
| `--zf-danger` | `#b4232b` | `#ff9b9f` | Error/destructive text/icon |
| `--zf-danger-bg` | `#fce9e9` | `#48252b` | Error background |
| `--zf-info` | `#1559b7` | `#8ab9ff` | Information text/icon |
| `--zf-info-bg` | `#e8f1ff` | `#233a56` | Information background |
| `--zf-merged` | `#6941a5` | `#c4a4ff` | Merged PR state |
| `--zf-merged-bg` | `#f1eafb` | `#37294e` | Merged PR background |
| `--zf-diff-add-bg` | `#e7f4eb` | `#193c29` | Added lines |
| `--zf-diff-del-bg` | `#fce9e9` | `#48252b` | Removed lines |
| `--zf-diff-add-text` | `#176b3a` | `#78d59a` | Add marker |
| `--zf-diff-del-text` | `#b4232b` | `#ff9b9f` | Delete marker |

Typography, spacing and shape tokens:

```css
:root {
  --zf-font-body: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
  --zf-font-code: ui-monospace, "Cascadia Code", Consolas, monospace;
  --zf-font-size-body: .875rem;
  --zf-font-size-small: .8125rem;
  --zf-font-size-code: .8125rem;
  --zf-font-size-title: 1.5rem;
  --zf-font-size-section: 1.125rem;
  --zf-line-height: 1.5;
  --zf-weight-heading: 600;
  --zf-space-1: .25rem;
  --zf-space-2: .5rem;
  --zf-space-3: .75rem;
  --zf-space-4: 1rem;
  --zf-space-5: 1.5rem;
  --zf-space-6: 2rem;
  --zf-space-7: 3rem;
  --zf-radius-control: .25rem;
  --zf-radius-panel: .375rem;
  --zf-border-width: 1px;
  --zf-focus-width: 2px;
  --zf-control-height: 2rem;
  --zf-row-height: 2.25rem;
  --zf-page-padding: var(--zf-space-5);
  --zf-nav-width: 15rem;
  --zf-shadow-overlay: 0 8px 24px rgb(0 0 0 / 16%);
  --zf-motion-fast: 120ms;
}
:root[data-zf-density="comfortable"] {
  --zf-control-height: 2.5rem;
  --zf-row-height: 2.75rem;
}
@media (prefers-reduced-motion: reduce) {
  :root { --zf-motion-fast: 0ms; }
}
```

These colors and dimensions are initial design values; verify actual rendered combinations against accessibility requirements, including toolkit-generated hover/active/disabled states. New semantic needs should extend the registry rather than introducing arbitrary hardcoded colors in a provider. Provider-specific tokens must be namespaced and document their fallback to a semantic `--zf-*` token.

### 5.2 Web Awesome bridge

Web Awesome exposes documented `--wa-*` design tokens, color variants, light/dark classes, custom properties and CSS parts. Use these instead of targeting its shadow internals. Centralize mappings in e.g. `web/ui/styles/web-awesome-bridge.css` and pin the toolkit version.

Example partial bridge (verify against the pinned version's token list):

```css
:root,
.wa-light,
.wa-dark,
.wa-invert {
  --wa-font-family-body: var(--zf-font-body);
  --wa-font-family-heading: var(--zf-font-body);
  --wa-color-surface-default: var(--zf-surface);
  --wa-color-focus: var(--zf-focus);
  --wa-form-control-border-color: var(--zf-border-control);
  --wa-color-brand-fill-normal: var(--zf-primary);
  --wa-color-brand-on-normal: var(--zf-on-primary);
}
```

This is deliberately partial, not a complete Web Awesome theme. Implement all required semantic color roles, emphasis variants, interaction states, typography, spacing and radius mappings using supported tokens/parts from the installed version. Where Web Awesome expects a full palette or derived scale, provide the palette in the adapter rather than assuming a single accent override will style every control. Verify both themes, nested/inverted contexts if supported, and compact/comfortable modes. Keep the Web Awesome light/dark class and `color-scheme` synchronized with the resolved ZigForge mode. Do not introduce a circular dependency between `--zf-*` and `--wa-*` variables.

Product components must use `var(--zf-...)` in their styles. Prefer inheritance through Shadow DOM. If a custom component offers deeper styling, expose documented CSS parts via `part` / `exportparts` where necessary; do not promise private DOM or generated class names as a stable API.

```css
/* Example component styling: no hardcoded theme colors. */
:host {
  display: block;
  color: var(--zf-text);
  font-family: var(--zf-font-body);
}
.issue-row {
  min-block-size: var(--zf-row-height);
  padding: var(--zf-space-2) var(--zf-space-3);
  border-block-end: var(--zf-border-width) solid var(--zf-border);
}
.issue-row:hover { background: var(--zf-surface-hover); }
```

### 5.3 Theme loading and preferences

- Ship built-in `default-light` and `default-dark` modes (one default theme family), plus System preference using `prefers-color-scheme`. Compact/Comfortable is an independent setting.
- Resolve theme from per-user preference, then instance default, then built-in default. Persist user choice; optional local cache applies it before first paint to prevent flash. Follow system changes only in System mode.
- Load toolkit base styles first, ZigForge default tokens second, validated theme overrides third, and toolkit bridge/shared component rules in controlled order. Define layers and specificity consistently. A provider must not reset the global theme or inject conflicting global style rules.
- Switch themes live, without backend component restart, source changes or recompilation. Keep keyboard focus, routes, data and unsaved form state intact. Use a known-good built-in fallback if a theme is unavailable or invalid.
- Publish the token registry, example theme, allowed parts, mode/density behavior, preview fixture and compatibility rules in the frontend SDK. Token meaning is stable within v1; additions are backward-compatible; renames/removals require versioning and migration guidance.

## 6. Installable community themes

Support open, documented theme packages so designers can radically change presentation without writing application code. Start with a declarative token format; allow advanced CSS as an explicit trusted installation tier rather than silently loading arbitrary CSS from untrusted sources.

```text
themes/example-terminal/
  manifest.json
  tokens.light.json
  tokens.dark.json
  theme.css           # optional, trusted advanced overrides
  preview.png         # optional
  LICENSE
```

Proposed manifest (adapt to the existing registry; themes are a separate resource type, not backend executables):

```json
{
  "schema_version": 1,
  "id": "example.terminal",
  "name": "Terminal",
  "version": "1.0.0",
  "theme_api": "1",
  "author": "Example author",
  "license": "MIT",
  "modes": {
    "light": "tokens.light.json",
    "dark": "tokens.dark.json"
  },
  "advanced_css": "theme.css",
  "preview": "preview.png"
}
```

A token file is a JSON object keyed by public token name. Validate names, types, bounded values, local asset references and supported API versions; missing tokens inherit the appropriate built-in default. Reject invalid or incompatible packages and unsafe paths. Require admin approval to install instance-wide packages; users may select among installed themes. No backend executable, JavaScript, remote stylesheet, remote font loading or arbitrary network URL is necessary for token themes. Package local fonts/icons only with redistribution rights. A shared icon registry allows a trusted theme to substitute validated local SVG assets for semantic icon names; never render arbitrary SVG markup without validation.

Advanced CSS can hide security warnings, spoof interface text and cause network requests, even without JavaScript. Treat arbitrary CSS as trusted operator-supplied code; restrict external resource loads with CSP, serve verified local assets, and clearly distinguish advanced themes from validated token-only themes. Provide a reset-to-default path independent of the selected theme (e.g. safe-mode setting or admin CLI). Backend authorization, review gates and other policy must never depend on visual styling. Fundamental changes to page structure, navigation semantics or behavior belong to a frontend component extension, not the stable theme API.

MVP: built-in light/dark, density, documented token contract and a demonstrable third theme loaded from local data. Full package installation UI, icon replacement and advanced CSS support can follow as separate issues. Do not block self-development on a theme marketplace or visual theme editor.

## 7. Standard UI patterns

Use Web Awesome controls where appropriate (`wa-button`, `wa-input`, `wa-select`, `wa-dialog`, `wa-dropdown`, `wa-tooltip`, `wa-badge`, etc.; verify component APIs against the pinned release). Prefer native semantic HTML for headings, links, lists, tables and code. Use toolkit utilities only for documented, shared behavior; avoid turning every page into a collection of ad-hoc utility classes. Create reusable `zf-*` components when a product-specific pattern recurs.

| Pattern | Rule |
|---|---|
| Buttons | One primary action per form or action group; secondary actions neutral; destructive actions clearly labelled and confirmed when necessary. Use links for navigation. |
| Forms | Persistent labels, required/optional indication, sensible defaults, inline field errors and a visible save/cancel path. Placeholders are not labels. Validate on server as well as client. |
| Tables and lists | Compact rows, stable column alignment, readable headings, predictable filters and pagination. Avoid a separate card for every row. Use a semantic table for genuinely tabular data. |
| Status | Short human-readable labels; consistent icons and semantic color roles. Show unknown, unavailable and not-run states explicitly. |
| Dialogs | Use for focused, bounded tasks or confirmation; use full pages for complex configuration. Manage focus, escape and return focus. |
| Feedback | Inline errors near the affected control; concise toast for successful mutations; persistent messages for blockers. Do not lose errors in transient notifications. |
| Loading | Preserve stable layout; show loading text/skeleton where appropriate. Disable duplicate submissions while pending; never display fake success. |
| Empty state | Explain what is absent and provide the relevant action if authorized. Distinguish no results from a failed request. |
| Provider outage | Clear component-specific unavailable state, retry and diagnostic reference where appropriate; retain unrelated navigation. |
| Icons | Consistent Lucide line icons, generally 16–20px. Icon-only controls require accessible names and tooltips where helpful. Decorative icons are hidden from assistive technology. |
| Destructive actions | Explain the actual consequence (e.g. cancel running turn vs delete worker). Require explicit confirmation for irreversible operations; never rely on red alone. |

Use native form semantics with Web Awesome's documented form integration. Preserve edits on validation or network failure. Keep URL query parameters for shareable filters and paging where appropriate. Handle long repository names, paths, usernames, translated strings, and empty data without overlap or truncation of essential controls.

## 8. Forge-specific screens

### Repository and code

- Keep owner/repository context and active branch visible. Show clone URL, file browser, commit history and actions appropriate to permissions.
- Use dense file tables rather than cards, with clear file/folder icons and relative timestamps (exact timestamp available on demand).
- Code and logs use monospace text with selectable content. Offer copy and optional line wrapping; large files and logs must be bounded or paginated.
- Render repository content safely. Do not execute code or HTML from a viewed file.

### Issues

- Header: title, number, open/closed state and primary action. List supports filters, search and pagination where the API supports them.
- Detail: Markdown description and chronological conversation in the main column; assignment, metadata and related PRs in a contextual sidebar.
- Human and worker accounts use the same assignee control. Distinguish a worker with an icon and accessible "Virtual worker" text; show role and runtime on demand. Do not require a separate delegation wizard.
- Worker activity appears as a compact extension panel or linked status, not as a replacement for canonical issue state. Show queued, running, awaiting clarification, awaiting review, blocked, failed, cancelled and completed as applicable to actual backend states.

### Pull requests

- Keep head/base branch, current commit, author, linked issue, review status and checks visible. Explicitly distinguish agent-reported test evidence from independent CI results.
- Diff view: readable line numbers, `+`/`-` markers and themed add/delete backgrounds; allow horizontal scroll or optional wrap. Preserve original anchors for outdated inline comments and mark them accordingly.
- Review actions: comment, approve, request changes; merge control reflects actual server authorization, review and check requirements. Give the reason when unavailable. Never imply that a worker may merge its own implementation.
- If a provider or required check is unavailable, show unknown/unavailable, not green success.

### Worker administration

- List workers in a compact table showing identity, role, runtime, model, reasoning effort, availability and active assignment count. Display actual configured values; do not assume all runtimes expose the same options.
- Create/edit form groups: Identity and role; Runtime (Codex or OpenCode), model and supported reasoning/variant configuration; Capabilities and standing instructions; Repository access; Execution limits and credentials reference; Enable/disable controls.
- Use runtime capabilities to populate valid choices. Never silently downgrade model or reasoning configuration; mark unverified configuration clearly. Do not display stored secrets. Credential entry and rotation follow the backend's actual supported mechanism.
- Assignment detail: issue, branch, PR, current state, elapsed time, latest run, actual tests and errors, logs, cancel/retry controls where supported. Show unknown cost/usage as unknown, not zero. Log display uses escaped text, bounded output, redaction and pause/scroll controls. Preserve context when refreshing live state.
- Use ordinary Forge UI for review and discussion. Worker console is for operational diagnostics, not a second issue tracker.

### Component administration

Use a table showing installed component, interface/version, active binding, health and supported operations. Installation, binding, restart, export/import and upgrade controls must reflect real APIs. Clearly identify unavailable dependencies and state-changing operations. Do not provide a fake marketplace or pretend unimplemented operations work.

## 9. Accessibility and interaction requirements

Target WCAG 2.2 AA for first-party pages and built-in themes. Web Awesome does not automatically make application-level workflows accessible.

- Use semantic landmarks and heading order, a skip-to-content link, visible keyboard focus and complete keyboard navigation. Provide accessible names and labels for controls, including inside Shadow DOM. Ensure dialogs and dynamic navigation manage focus correctly.
- Verify contrast for text (4.5:1 for normal text, 3:1 for qualifying large text) and required non-text UI indicators (3:1 against adjacent colors). Test hover, selected, focused, error and dark states. Provide non-color indicators for diffs, status and errors.
- Respect zoom, narrow screens, reduced-motion preference and system color preference. Do not disable browser zoom. Target at least 24 by 24 CSS px for pointer targets or meet WCAG spacing/exception requirements; favor larger targets for touch.
- Use live regions for meaningful asynchronous updates, but do not announce every token or log line. Preserve focus and reading position during automatic worker progress refreshes.
- Render Markdown through one sanitized implementation; prohibit executable HTML, unsafe URLs and untrusted SVG. Escape code, diffs, comments, worker output and error text. UI must never expose tokens or secret references that include actual credential values.

## 10. Suggested frontend structure

Adapt to the repository's existing conventions rather than forcing a mechanical relocation. Keep shared infrastructure and provider-specific UI separate.

```text
web/
  shell/                  # App shell, routing, navigation, auth context
  ui/
    styles/
      tokens.css          # Theme API defaults and density
      web-awesome-bridge.css
      base.css
    components/           # Shared zf-* patterns, not domain business logic
    icons.ts
    theme.ts
    api.ts
  providers/
    workitems/
    pullrequests/
    workers/
  themes/
    default/
    example-terminal/
  tests/
    browser/
    visual/
sdk/
  frontend.md             # Public route/slot/theme contracts
  theme-tokens.json       # Public token registry
  examples/theme/
docs/
  UI_STYLE_GUIDE.md
```

A provider bundle should register its custom elements and declared contributions through the documented frontend contract. The shell selects the active provider's UI based on repository bindings and permissions. Provider asset paths must be confined to installed, approved local packages. Use stable versioned URLs and cache-busting hashes. Do not allow arbitrary repository content to register executable UI. An existing compatible provider may reuse the default UI bundle; replacement need not imply a different visual design.

## 11. Developer acceptance checklist

For each new or revised page, verify:

- Real backend integration; no mock success or inert production controls. Loading, empty, error, permission-denied and unavailable-provider states are handled.
- Web Awesome Core or semantic native HTML used consistently; no unapproved UI framework, remote CDN or duplicate toolkit runtime.
- Styles use public `--zf-*` tokens and supported toolkit customization hooks; no direct access to private shadow internals.
- Both default light and dark modes and both density settings render correctly. Theme switching preserves active task context and unsaved form data.
- Keyboard, focus, contrast and responsive behavior checked, including code/diff overflow, dialogs and form validation.
- Existing provider isolation, authorization and native issue-to-PR behavior preserved. New UI is not a policy enforcement substitute.
- Playwright smoke tests cover the changed user journey using a disposable real backend; capture representative light/dark screenshots for review. Where practical add accessibility checks and visual regression fixtures at desktop and narrow viewport widths.
- New tokens, slots, CSS parts and public UI APIs documented and versioned. Production image serves compiled local assets without requiring Node.js.

### Initial implementation scope

Do not turn this guide into another large bootstrap blocker. First provide the shared theme tokens, Web Awesome bridge, shell styling and reusable primitives for the repository/issue/PR/worker pages currently needed for self-development. Add built-in light/dark and density controls. Prove an alternate token theme on the same screens. Extend component UI registration and package management as the actual feature work requires. Defer visual theme editors, remote marketplaces, elaborate animations and comprehensive UI abstractions.

## 12. References

- Web Awesome installation and local assets: <https://webawesome.com/docs/>
- Web Awesome themes and color modes: <https://webawesome.com/docs/theming-overview>
- Web Awesome design tokens: <https://webawesome.com/docs/tokens/>
- Web Awesome styling hooks and CSS parts: <https://webawesome.com/docs/customizing>
- Lit component styles: <https://lit.dev/docs/components/styles/>
- Lucide icons: <https://lucide.dev/>
- WCAG 2.2: <https://www.w3.org/TR/WCAG22/>

Pin actual dependency versions and verify toolkit tokens, components and licence terms when implementing. This guide sets a design contract; it does not assert that the current ZigForge UI, theme loader or frontend registry already implements it.
