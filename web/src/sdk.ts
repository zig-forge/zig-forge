// Shared frontend SDK surface (routing, API, theme, dialogs, toasts).
// Providers import from here, never from another provider's internals.

export type ApiError = { status: number; code?: number; message: string };

export async function api<T>(path: string, init: RequestInit = {}): Promise<T> {
  const response = await fetch(path, {
    ...init,
    headers: {
      "content-type": "application/json",
      ...(init.headers ?? {}),
    },
    credentials: "same-origin",
  });
  if (!response.ok) {
    const text = await response.text();
    throw { status: response.status, message: text || response.statusText } satisfies ApiError;
  }
  return (await response.json()) as T;
}

/** Applies a theme preference; the shell owns persistence. */
export function setTheme(theme: "light" | "dark" | "system"): void {
  const root = document.documentElement;
  if (theme === "system") root.removeAttribute("data-zf-theme");
  else root.setAttribute("data-zf-theme", theme);
}

/** Minimal toast hook; the shell may replace the implementation. */
export function toast(message: string): void {
  window.dispatchEvent(new CustomEvent("zf-toast", { detail: { message } }));
}
