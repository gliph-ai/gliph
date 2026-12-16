/** Reading the session the core wrote.
 *
 *  The client core owns the session and persists it as one JSON blob under
 *  gliph.session — `{token, server}`, the shape of Session in core/src/client.rs.
 *  It is the only writer.
 *
 *  The two pages that are not the client — the admin console and the device-link
 *  approval page — each had their own idea of where to find it, and both had the
 *  same wrong one: a gliph.token and a gliph.server that nothing has ever
 *  written. The console read them and concluded you were signed out; link.ts
 *  read them and offered to send you to sign in when you already had. They were
 *  wrong in the same way because they were guesses made twice.
 *
 *  So: one reader, named after the thing it reads, next to nothing else. If the
 *  core changes where it keeps a session, this file is the search result.
 */

import { pageBase, pageServer } from "./base";

const KEY = "gliph.session";

export type Session = { token: string; server: string };

export function session(): Session {
  // A page load with no session, storage disabled, or a half-written blob are
  // all the same answer: not signed in. Never a thrown error out of a getter
  // that every page calls before it can paint anything.
  try {
    const raw = localStorage.getItem(KEY);
    if (!raw) return { token: "", server: "" };
    const s = JSON.parse(raw) as Partial<Session>;
    return { token: String(s.token ?? ""), server: String(s.server ?? "") };
  } catch {
    return { token: "", server: "" };
  }
}

/** The session for the team this page belongs to. On a team's page of an
 *  org (acme.gliph.sh/ops) that is the token the server registry holds for
 *  that team, or none: never the session of another team at the same host,
 *  which shares this storage. Elsewhere it is session(). */
export function pageSession(): Session {
  if (!pageBase) return session();
  const host = pageServer();
  try {
    const list = (JSON.parse(localStorage.getItem("gliph.servers") ?? "{}") as { list?: { host?: string; token?: string }[] }).list ?? [];
    const e = list.find((x) => x.host === host);
    return { token: String(e?.token ?? ""), server: host };
  } catch {
    return { token: "", server: host };
  }
}

/** Signing out. The core clears its own copy when it is the one doing the
 *  signing out; this is for the pages that have no core loaded. */
export function clearSession(): void {
  try {
    localStorage.removeItem(KEY);
    // On a team's page the token lives in the server registry too, and
    // pageSession reads it from there: drop this team's entry, or a reload
    // signs straight back in.
    if (pageBase) {
      const host = pageServer();
      const reg = JSON.parse(localStorage.getItem("gliph.servers") ?? "{}") as { list?: { host?: string }[]; active?: string };
      reg.list = (reg.list ?? []).filter((e) => e.host !== host);
      if (reg.active === host) reg.active = "";
      localStorage.setItem("gliph.servers", JSON.stringify(reg));
    }
  } catch { /* storage disabled or unreadable: nothing to clear */ }
}

/** gliph.sh shows its front page at / to a visitor with no session, and the
 *  app to everyone else (server/landing.go). The session lives in localStorage,
 *  which the server cannot see, so the client leaves this cookie as the hint.
 *  It holds no secret: forging it only gets you the sign-in form. */
export function markSignedIn(on: boolean): void {
  if (location.protocol !== "https:" && location.protocol !== "http:") return;
  const secure = location.protocol === "https:" ? "; Secure" : "";
  document.cookie = on
    ? `gliph_in=1; Path=/; Max-Age=31536000; SameSite=Lax${secure}`
    : `gliph_in=; Path=/; Max-Age=0; SameSite=Lax${secure}`;
}
