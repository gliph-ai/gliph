/** The account sign-up page (`/signup.html`).
 *
 *  A gliph account is made here and nowhere else: the web client, the desktop
 *  app and the phone apps all send people to this page. It is the one page
 *  that carries Cloudflare's Turnstile widget, and the control plane refuses
 *  a sign-up without that widget's token (control/http.go), so a script that
 *  posts to the API directly makes nothing.
 */

import { pageBase, pageServer } from "./base";
import "./theme.css";

declare const __GLIPH_SERVER__: string;
declare const turnstile: {
  render(el: HTMLElement, o: { sitekey: string; callback(t: string): void; "expired-callback"(): void }): string;
  reset(id: string): void;
};

document.documentElement.dataset.theme = localStorage.getItem("gliph.theme") ?? "creme";

const server = (__GLIPH_SERVER__ || pageServer()).replace(/\/$/, "");
const app = document.getElementById("app")!;
// A team under an org's host signs in at its own path; a host's front page at /signin.
const signIn = pageBase ? pageBase + "/" : "/signin";

app.innerHTML = `<div class="auth"><div class="panel">
  <h1 class="serif">gliph</h1>
  <div class="sub">create your gliph account</div>
  <form id="signup">
    <label for="su-email">email</label>
    <input id="su-email" name="email" type="email" autocomplete="username" autocapitalize="none" autocorrect="off" spellcheck="false" required>
    <label for="su-password">password</label>
    <input id="su-password" name="password" type="password" autocomplete="new-password" minlength="8" required>
    <div id="su-human" style="margin:14px 0 0;min-height:0"></div>
    <div class="splitwrap"><div class="split"><button class="go" type="submit" disabled>create</button></div></div>
  </form>
  <div class="err" id="su-err" role="alert" hidden></div>
  <div class="alt quiet"><a id="su-in">sign in with an account you have</a></div>
</div></div>`;

app.querySelector<HTMLAnchorElement>("#su-in")!.href = signIn;
const form = app.querySelector<HTMLFormElement>("#signup")!;
const go = form.querySelector<HTMLButtonElement>("button.go")!;
const errBox = app.querySelector<HTMLElement>("#su-err")!;
const say = (msg: string) => { errBox.textContent = msg; errBox.hidden = !msg; };

let control = "";
let token = "";      // the widget's, good for one sign-up
let widget = "";
let needsToken = false;

async function start() {
  const res = await fetch(server + "/api/control").catch(() => null);
  control = res?.ok ? String(((await res.json()) as { url?: string }).url ?? "").replace(/\/$/, "") : "";
  if (!control) return say("this server has no gliph accounts. Ask its admin for an invite.");
  const info = await fetch(control + "/api/signup").then((r) => r.json() as Promise<{ turnstile?: string }>).catch(() => null);
  if (!info) return say("could not reach the account server. Try again in a moment.");
  const key = info.turnstile ?? "";
  if (!key) { go.disabled = false; return; }
  needsToken = true;
  const s = document.createElement("script");
  s.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
  s.onerror = () => say("the check that you are a person did not load. Turn off the content blocker for this page and reload.");
  s.onload = () => {
    widget = turnstile.render(app.querySelector<HTMLElement>("#su-human")!, {
      sitekey: key,
      callback: (t) => { token = t; go.disabled = false; },
      "expired-callback": () => { token = ""; go.disabled = true; },
    });
  };
  document.head.append(s);
}

form.addEventListener("submit", async (e) => {
  e.preventDefault();
  if (needsToken && !token) return;
  const f = new FormData(form);
  go.disabled = true;
  say("");
  const res = await fetch(control + "/api/signup", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ email: String(f.get("email") ?? ""), password: String(f.get("password") ?? ""), turnstile: token }),
  }).catch(() => null);
  const body = (await res?.json().catch(() => null)) as { error?: string } | null;
  if (!res?.ok) {
    // A token is spent by one try, whatever the answer was.
    token = "";
    if (widget) turnstile.reset(widget); else go.disabled = false;
    return say(body?.error ?? "could not create the account. Try again in a moment.");
  }
  const done = document.createElement("div");
  done.className = "alt";
  done.textContent = "We emailed you a code. Sign in with your new account, then enter the code. ";
  const a = document.createElement("a");
  a.href = signIn;
  a.textContent = "sign in";
  done.append(a);
  form.replaceWith(done);
});

void start();
