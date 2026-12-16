/** A live connection to a team you are not looking at.
 *
 *  Every team tab keeps its own socket, so a DM, a mention or a highlight in
 *  another team alerts you as it happens, and its tab's count is live. Each
 *  watcher is a second core: the same rules decide what alerts and what
 *  counts as unread, and bodies are decrypted here on this device like on
 *  the team on screen (the privacy rule in notify.ts holds).
 *
 *  A watcher only listens. It writes nothing but its own team's cache: the
 *  server registry and the session belong to the client on screen, and a
 *  signing key it sets up goes to that client to keep (client.ts).
 */

import { GliphCore } from "./core/gliph_core.js";
import type { AlertEv } from "./client";

type Fx = { kind: string; key?: string; value?: string; store?: string; json?: string } & Record<string, unknown>;

export type Watched = AlertEv & { server: string; where: string };

export class Watcher {
  private core = new GliphCore();
  private ws: WebSocket | null = null;
  private redial: ReturnType<typeof setTimeout> | null = null;
  private retry = 0;
  private stopped = false;
  private live: ReturnType<typeof setTimeout> | null = null;
  private cacheKey: string;
  unread = 0;

  constructor(
    readonly host: string,
    readonly token: string,
    private clientId: string,
    private deviceName: string,
    private onAlert: (a: Watched) => void,
    private onUnread: (host: string, n: number) => void,
    /** The team ended the session (401): its tab needs signing in again. */
    private onEnded: (host: string) => void,
    private onDevice: (blob: string) => void,
  ) {
    this.cacheKey = this.core.cacheKeyFor(host);
  }

  /** A signing key another connection set up: known here before this team
   *  sets up one of its own. Its effects are the other connection's to keep. */
  merge(blob: string) {
    if (!this.stopped) this.core.mergeDevice(blob);
  }

  /** device: this install's device key blob, as the client on screen has it.
   *  group: the teams one gliph account entered, which share a signing key. */
  start(device: string, group: string[]) {
    this.core.setKeyGroup(JSON.stringify(group));
    this.core.restore(
      JSON.stringify({ token: this.token, server: this.host }),
      localStorage.getItem(this.cacheKey) ?? "",
      device,
    );
    this.connect();
  }

  stop() {
    this.stopped = true;
    if (this.redial) clearTimeout(this.redial);
    if (this.live) clearTimeout(this.live);
    this.ws?.close();
    this.ws = null;
    this.core.free();
  }

  private connect() {
    if (this.stopped) return;
    const url = this.host.replace(/^http/, "ws") + `/ws?token=${encodeURIComponent(this.token)}&client=${encodeURIComponent(this.clientId)}`;
    const ws = new WebSocket(url);
    this.ws = ws;
    let opened = false;
    let seen = Date.now();
    const dialAt = Date.now();
    const ping = setInterval(() => {
      // A dial that never answers is dead too (a network change): redial.
      if (ws.readyState === WebSocket.CONNECTING && Date.now() - dialAt > 10_000) ws.close();
      if (ws.readyState !== WebSocket.OPEN) return;
      if (Date.now() - seen > 45_000) ws.close();
      else ws.send('{"t":"ping"}');
    }, 15_000);
    ws.onopen = () => {
      opened = true;
      this.retry = 0;
      this.run(this.core.connected(this.deviceName, Date.now()));
      // Catch-up first, then live: what was waiting does not alert again.
      if (this.live) clearTimeout(this.live);
      this.live = setTimeout(() => { if (!this.stopped && this.ws === ws) this.core.goLive(); }, 2500);
    };
    ws.onmessage = (m) => {
      seen = Date.now();
      this.run(this.core.handleFrame(m.data as string, Date.now()));
    };
    ws.onclose = () => {
      clearInterval(ping);
      if (this.live) { clearTimeout(this.live); this.live = null; }
      if (this.ws !== ws || this.stopped) return;
      this.ws = null;
      // Not live until the next connection's catch-up has landed.
      this.run(this.core.disconnected(Date.now()));
      if (!opened) {
        void fetch(this.host + "/api/me", { headers: { Authorization: `Bearer ${this.token}` } })
          .then((r) => { if (r.status === 401 && !this.stopped) { this.stop(); this.onEnded(this.host); } })
          .catch(() => {});
      }
      this.retry = Math.min(this.retry + 1, 6);
      this.redial = setTimeout(() => this.connect(), 500 * 2 ** this.retry);
    };
    ws.onerror = () => ws.close();
  }

  private run(json: string) {
    let fx: Fx[];
    try {
      fx = JSON.parse(json) as Fx[];
    } catch {
      return;
    }
    let changed = false;
    for (const e of fx) {
      switch (e.kind) {
        case "Send":
          if (this.ws?.readyState === WebSocket.OPEN && e.json) this.ws.send(e.json);
          break;
        case "Persist":
          // Its own cache. The device record (a signing key this connection
          // set up) goes to the client on screen, which writes that record.
          if (e.store === "Secret" && e.key === "gliph.device" && e.value) this.onDevice(e.value);
          else if (e.store !== "Secret" && e.key === this.cacheKey && e.value !== undefined) {
            try { localStorage.setItem(e.key, e.value); } catch { /* quota */ }
          }
          break;
        case "Alert": {
          const ch = this.channelName(String(e["channel"] ?? ""));
          this.onAlert({
            server: this.host,
            id: String(e["id"] ?? ""),
            channel: String(e["channel"] ?? ""),
            nick: String(e["nick"] ?? ""),
            text: String(e["text"] ?? ""),
            isDM: !!e["is_dm"],
            event: e["event"] as AlertEv["event"],
            where: e["is_dm"] ? "" : `#${ch}`,
          });
          break;
        }
        case "Changed":
          changed = true;
          break;
      }
    }
    if (changed) {
      const n = this.snapshot().unread_total ?? 0;
      if (n !== this.unread) {
        this.unread = n;
        this.onUnread(this.host, n);
      }
    }
  }

  private snapshot(): { unread_total?: number; channels?: { id: string; name: string }[] } {
    try {
      return JSON.parse(this.core.snapshot()) as { unread_total?: number; channels?: { id: string; name: string }[] };
    } catch {
      return {};
    }
  }

  private channelName(cid: string): string {
    return this.snapshot().channels?.find((c) => c.id === cid)?.name ?? "";
  }
}
