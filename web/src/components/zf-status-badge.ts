import { LitElement, html, css } from "lit";
import { customElement, property } from "lit/decorators.js";

export type StatusTone = "neutral" | "success" | "warning" | "danger" | "merged";

/**
 * Small status label used across issue, PR and worker views.
 *
 * Contract: consumes --zf-* tokens only (docs/UI_STYLE_GUIDE.md §4). Status is
 * always conveyed by text (and an icon slot), never by color alone.
 */
@customElement("zf-status-badge")
export class ZfStatusBadge extends LitElement {
  static override styles = css`
    :host {
      display: inline-flex;
      align-items: center;
      gap: var(--zf-space-1);
      padding: 0 var(--zf-space-2);
      border: var(--zf-border-width) solid var(--zf-color-border);
      border-radius: var(--zf-radius-sm);
      font-family: var(--zf-font-sans);
      font-size: var(--zf-font-size-sm);
      line-height: var(--zf-line-height);
      white-space: nowrap;
    }
    :host([tone="success"]) { border-color: var(--zf-color-success); }
    :host([tone="warning"]) { border-color: var(--zf-color-warning); }
    :host([tone="danger"]) { border-color: var(--zf-color-danger); }
    :host([tone="merged"]) { border-color: var(--zf-color-merged); }
    .dot { width: 0.5em; height: 0.5em; border-radius: 50%; background: var(--zf-color-text-muted); }
    :host([tone="success"]) .dot { background: var(--zf-color-success); }
    :host([tone="warning"]) .dot { background: var(--zf-color-warning); }
    :host([tone="danger"]) .dot { background: var(--zf-color-danger); }
    :host([tone="merged"]) .dot { background: var(--zf-color-merged); }
  `;

  @property({ type: String, reflect: true }) tone: StatusTone = "neutral";
  @property({ type: String }) label = "";

  override render() {
    return html`<span class="dot" aria-hidden="true"></span><span>${this.label}</span>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    "zf-status-badge": ZfStatusBadge;
  }
}
