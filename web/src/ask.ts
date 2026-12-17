/** A yes/no in the app's own overlay rather than window.confirm, which the
 *  desktop shell renders as a bare OS alert. The question is the title, the
 *  consequence the body, the verb the button. Resolves true only on the verb,
 *  false on the other button, and null when it was dismissed (esc, the
 *  backdrop): also a "no", unless both buttons do something.
 *
 *  data-overlay-open stands the shortcut dispatcher down (shortcuts.ts). Only
 *  one is ever up: a second ask while one is open dismisses the first. */
import { esc } from "./escape.ts";

let open: ((ok: boolean | null) => void) | null = null;

export function ask(title: string, body: string, verb = "ok", no = "cancel"): Promise<boolean | null> {
  open?.(null);
  const root = document.createElement("div");
  root.className = "overlay ask";
  root.setAttribute("data-overlay-open", "");
  // nosemgrep: javascript.browser.security.insecure-innerhtml, javascript.browser.security.insecure-document-method -- every string is esc()'d
  root.innerHTML = `<div class="panel" role="alertdialog" aria-labelledby="ask-t">
    <h2 id="ask-t">${esc(title)}</h2>
    ${body ? `<p class="body">${esc(body)}</p>` : ""}
    <div class="row">
      <button data-ok="0">${esc(no)}</button>
      <button class="go" data-ok="1" autofocus>${esc(verb)}</button>
    </div>
  </div>`;
  document.body.append(root);
  root.querySelector<HTMLButtonElement>(".go")!.focus();
  return new Promise((resolve) => {
    const done = (ok: boolean | null) => { open = null; root.remove(); document.removeEventListener("keydown", key, true); resolve(ok); };
    const key = (e: KeyboardEvent) => {
      if (e.key === "Escape") { e.preventDefault(); done(null); }
      // Enter presses the focused button: cancel when the reader tabbed to it.
      if (e.key === "Enter") { e.preventDefault(); done((document.activeElement as HTMLElement | null)?.dataset["ok"] !== "0"); }
      e.stopPropagation();
    };
    open = done;
    document.addEventListener("keydown", key, true);
    root.addEventListener("click", (e) => {
      const b = (e.target as HTMLElement).closest<HTMLElement>("[data-ok]");
      if (b) return done(b.dataset.ok === "1");
      if (e.target === root) done(null);
    });
  });
}
