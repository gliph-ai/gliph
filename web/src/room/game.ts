/** room0 the game (`room0/`), run by the desktop app.
 *
 *  The game is another program in its own window. The app starts it and talks to
 *  it over its standard input and output, one message a line: {"t","d"}. The
 *  account stays here. The game gets a ticket that opens one channel's game and
 *  nothing else, the lines it has to show, and no key and no token.
 *
 *  What needs the account, the channel's keys or the microphone happens here,
 *  when the game asks for it: chat, boards, voice notes and live voice. The
 *  other half is `room0/link.gd` and `_from_app` in `room0/main.gd`. */

import { roomApi, fmtAge, type VoiceNote } from "./roomApi";
import { BoardSaver, LOST } from "./boardSaver";
import { openSketch } from "./sketch";
import { keepMine } from "./keepMine";
import { startVoiceRecording, MAX_NOTE_MS } from "./voiceNotes.js";
import { createVoiceChat, setIceServers } from "./three/voice3d.js";
import type { RoomCtx } from "../client.ts";
import "./room.css";

type D = Record<string, any>;
/** What carries the lines: Tauri in the app, a child process in the check. */
export type Pipe = {
  start: (line: (t: string) => void, closed: () => void) => Promise<boolean>;
  send: (line: string) => void;
  stop: () => void;
  focus: () => void;
};

const PLAYED = "gliph.room0.played"; // notes heard on this computer
let current: ReturnType<typeof play> | null = null;

/** Whether the game opened. False: this computer does not have it. */
export async function openGame(ctx: RoomCtx, channel: string, pipe: Pipe = tauriPipe()): Promise<boolean> {
  if (!channel || !ctx.user()) return false;
  if (current?.channel === channel) { current.front(); return true; }
  if (current && !(await current.leave())) {
    ctx.notice("room0 is still saving a board in another channel");
    current?.front();
    return true;
  }
  const link = play(ctx, channel, pipe);
  current = link;
  const ok = await pipe.start(link.hear, link.closed).catch(() => false);
  if (!ok) link.closed();
  return ok;
}

function play(ctx: RoomCtx, channel: string, pipe: Pipe) {
  const http = roomApi(ctx, channel);
  const me = ctx.user()!;
  const home = ctx.api("");
  // Signed out, or on another server: nothing here may go out with that login.
  const gone = () => ctx.user()?.id !== me.id || ctx.api("") !== home;
  const stops: (() => void)[] = [];
  let over = false;
  let started = false;
  const say = (t: string, d: D = {}) => { if (!over) pipe.send(JSON.stringify({ t, d })); };
  const notice = (text: string) => say("notice", { text });

  const ticket = async () => {
    const res = await fetch(ctx.api(`/api/game/ticket?channel=${encodeURIComponent(channel)}`), {
      method: "POST", headers: { Authorization: `Bearer ${ctx.token()}` },
    });
    if (!res.ok) throw new Error(`ticket ${res.status}`);
    return (await res.json()).ticket as string;
  };

  // ---- what the game shows of the channel ----

  const lines = (n: number) => ctx.log(channel, n)
    .filter((r) => (r.kind === "message" || r.kind === "action") && r.text && !r.id.startsWith("pending-"))
    .map((r) => ({ id: r.id, who: r.actor, text: r.text, place: String(r.meta?.["room"] ?? ""), mine: r.actor === me.nick }));
  const members = () => {
    const at = new Map((ctx.strip(channel)?.people ?? []).map((p) => [p.user_id, p.room]));
    return ctx.members(channel).map((m) => ({ id: m.user_id, name: m.nick, place: at.get(m.user_id) ?? "" }));
  };
  const quiet = () => ctx.strip(channel)?.you_quiet ?? false;
  const last: Record<string, string> = {};
  const tell = (t: string, d: D) => { // only what changed
    const s = JSON.stringify(d);
    if (last[t] !== s) { last[t] = s; say(t, d); }
  };
  stops.push(ctx.onChange(() => {
    if (gone()) return link.close();
    if (!started) return;
    if (!ctx.channelName(channel)) return link.close(); // no longer in it
    tell("lines", { lines: lines(8) });
    tell("members", { members: members() });
    tell("quiet", { on: quiet() });
  }));
  ctx.setFrames((f) => {
    const d = (f.d ?? {}) as D;
    if (f.t !== "room.event" || d["channel"] !== channel) return;
    if (d["type"] === "board") say("board_changed", { kind: d["kind"], rev: d["rev"] });
    if (d["type"] === "vnote" && place) void sendNotes(place);
  });
  stops.push(() => ctx.setFrames(null));

  // ---- boards ----

  let sketch: (() => void) | null = null;
  function openSketchBoard() {
    pipe.focus();
    if (sketch) return;
    const root = document.createElement("div");
    root.className = "overlay r0";
    root.setAttribute("data-overlay-open", "");
    // nosemgrep: javascript.browser.security.insecure-innerhtml, javascript.browser.security.insecure-document-method -- constant markup
    root.innerHTML = `<div class="stage"><div class="boardModal"><div class="board boardMax">
      <div class="boardHead"><span class="boardTitle">✏️ Sketch board</span><span class="boardError" hidden></span>
        <button type="button" class="boardClose" aria-label="Close the board">×</button></div>
      <div class="boardBody"></div></div></div></div>`;
    document.body.append(root);
    const line = root.querySelector<HTMLElement>(".boardError")!;
    const report = (t: string | null) => {
      line.hidden = !t;
      line.textContent = t ?? "";
      if (t === LOST && !root.isConnected) ctx.notice(`${t} to the sketch board in room0`);
    };
    const saver = new BoardSaver({
      get: () => http.board("drawing"),
      put: (data, rev) => http.saveBoard("drawing", data, rev),
      delay: 1200, report, mine: () => keepMine("Sketch board"),
      show: (data) => { if (root.isConnected) s.show(data); },
    });
    const close = () => { root.remove(); sketch = null; s.close(); };
    const s = openSketch(root.querySelector<HTMLElement>(".boardBody")!, () => saver, report, close);
    root.querySelector(".boardClose")!.addEventListener("click", close);
    sketch = close;
  }

  // ---- voice notes: recorded and played here, where the microphone permission is ----

  let place = "";
  let notes: VoiceNote[] = [];
  let playing: { id: string; audio: HTMLAudioElement } | null = null;
  let rec: { ctrl: Awaited<ReturnType<typeof startVoiceRecording>>; place: string; timer: ReturnType<typeof setInterval> } | null = null;
  let takes = 0;  // counts recordings, so a permission that comes too late is for nothing
  let plays = 0;
  const urls = new Map<string, string>();
  const played = (): string[] => JSON.parse(localStorage.getItem(PLAYED) ?? "[]");
  stops.push(() => {
    playing?.audio.pause();
    void recordStop(false);
    for (const u of urls.values()) URL.revokeObjectURL(u);
  });

  async function sendNotes(p: string) {
    const list = await http.notes(p).catch(() => null);
    if (p !== place) return; // walked on meanwhile
    if (!list) return notice("could not load the voice notes");
    notes = list;
    const heard = new Set(played());
    say("notes", { place: p, notes: list.map((n) => ({
      id: n.id, who: n.author_name, ms: n.duration_ms, age: fmtAge(n.created_at), mine: n.author_id === me.id, played: heard.has(n.id),
    })) });
  }
  function noteStop() {
    plays++;
    playing?.audio.pause();
    playing = null;
    say("playing", { id: "" });
  }
  async function notePlay(id: string) {
    noteStop();
    if (!notes.some((n) => n.id === id)) return;
    const n = plays;
    try {
      let url = urls.get(id);
      if (!url) {
        const blob = await http.audio(id);
        if (over || n !== plays) return;
        urls.set(id, url = URL.createObjectURL(blob));
      }
      const audio = new Audio(url);
      playing = { id, audio };
      audio.onended = () => {
        localStorage.setItem(PLAYED, JSON.stringify([...played().filter((x) => x !== id).slice(-299), id]));
        if (playing?.audio === audio) noteStop();
        void sendNotes(place);
      };
      await audio.play();
      say("playing", { id });
    } catch {
      if (over || n !== plays) return;
      noteStop();
      notice("could not play that voice note");
    }
  }
  async function record(p: string) {
    if (rec) return;
    const n = ++takes;
    const ctrl = await startVoiceRecording().catch(() => null);
    if (over || n !== takes) return ctrl?.cancel();
    if (!ctrl) return notice("voice notes need the microphone");
    const from = performance.now();
    rec = { ctrl, place: p, timer: setInterval(() => {
      const ms = performance.now() - from;
      if (ms >= MAX_NOTE_MS) void recordStop(true);
      else say("recording", { secs: ms / 1000 });
    }, 250) };
    say("recording", { secs: 0 });
  }
  async function recordStop(send: boolean) {
    takes++;
    const r = rec;
    if (!r) return;
    rec = null;
    clearInterval(r.timer);
    say("recording", { secs: -1 });
    if (!send) return r.ctrl.cancel();
    const clip = await r.ctrl.stop();
    if (!clip || clip.durationMs < 1000) return notice("too short, a voice note is at least a second");
    try {
      await http.postNote(r.place, clip);
      notice("your voice note is on the wall");
      void sendNotes(place);
    } catch {
      notice("the voice note was not uploaded");
    }
  }

  // ---- live voice ----

  let you = ""; // our session in the game
  let state: D = { active: false, muted: false, connected: 0 };
  const voice = createVoiceChat({
    getSelfKey: () => you,
    sendSignal: (to: string, kind: string, payload: unknown) => say("rtc", { to, kind, payload }),
    onState: (s: { active: boolean; micMuted: boolean; connected: number }) => {
      state = { active: s.active, muted: s.micMuted, connected: s.connected };
      tell("voice", { ...state, speaking: s.active ? voice.speaking() : [] });
    },
    onNotice: notice,
  });
  const mouths = setInterval(() => { if (state["active"]) tell("voice", { ...state, speaking: voice.speaking() }); }, 200);
  stops.push(() => { clearInterval(mouths); voice.dispose(); });
  let joins = 0;
  async function setVoice(on: boolean) {
    const n = ++joins;
    if (!on) return voice.leave();
    const ice = await ctx.ice().catch(() => undefined);
    if (ice) setIceServers(ice);
    if (!over && n === joins) await voice.join();
  }
  let peers = new Set<string>();
  const again = setInterval(() => voice.sync(peers), 5000); // what did not connect
  stops.push(() => clearInterval(again));

  // ---- what the game asks ----

  const asked: Record<string, (d: D) => unknown> = {
    ready: async () => {
      try {
        const t = await ticket();
        if (over) return;
        if (gone()) return link.close();
        started = true;
        say("start", {
          url: ctx.api(""), ticket: t, user: me.id, name: me.nick,
          channel: { id: channel, name: ctx.channelName(channel), encrypted: ctx.encrypted(channel) },
          members: members(), quiet: quiet(), lines: lines(40),
        });
      } catch {
        if (over) return;
        ctx.notice("room0 could not reach the server");
        link.close();
      }
    },
    ticket: () => ticket().then((t) => say("ticket", { ticket: t }), () => { /* it asks again */ }),
    say: (d) => d["place"] && ctx.say(channel, String(d["text"] ?? "").slice(0, 200), String(d["place"] ?? "")),
    quiet: () => ctx.send({ t: "command.run", d: { channel, name: "room0", args: "quiet" } }),
    invite: (d) => {
      const who = d["who"] ? ctx.members(channel).find((m) => m.user_id === d["who"])?.nick : "";
      if (who === undefined) return notice("they left the channel");
      ctx.send({ t: "command.run", d: { channel, name: "room0", args: `invite ${who}`.trimEnd() } });
    },
    board_load: (d) => http.board(d["kind"]).then(
      (b) => say("board", { kind: d["kind"], rev: b.rev, data: b.data }),
      () => say("board_failed", { kind: d["kind"] })),
    board_save: (d) => http.saveBoard(d["kind"], d["data"], d["rev"]).then(
      (r) => "theirs" in r
        ? say("board_conflict", { kind: d["kind"], rev: r.theirs.rev, data: r.theirs.data })
        : say("board_saved", { kind: d["kind"], rev: r.rev }),
      () => say("board_not_saved", { kind: d["kind"] })),
    sketch: openSketchBoard,
    // Walked into another place. `wall`: it has voice notes.
    place: (d) => {
      noteStop();
      void recordStop(false);
      notes = [];
      place = d["wall"] ? String(d["place"] ?? "") : "";
      if (place) return sendNotes(place);
    },
    note_play: (d) => (d["id"] ? notePlay(String(d["id"])) : noteStop()),
    note_delete: (d) => notes.some((n) => n.id === d["id"]) && http.deleteNote(String(d["id"])).then(() => sendNotes(place), () => notice("could not delete the voice note")),
    note_record: (d) => record(String(d["place"] ?? "")),
    note_stop: (d) => recordStop(!!d["send"]),
    voice: (d) => setVoice(!!d["on"]),
    mic: () => voice.toggleMic(),
    voice_peers: (d) => { you = String(d["you"] ?? ""); voice.sync(peers = new Set(d["peers"] as string[])); },
    voice_at: (d) => {
      voice.setListener(d["me"][0], d["me"][1], d["me"][2]);
      for (const [s, p] of Object.entries(d["peers"] as Record<string, number[]>)) voice.setPeerPos(s, p[0]!, p[1]!);
    },
    closed: () => link.close(),
    rtc: (d) => voice.handleSignal({ user_id: d["from"], kind: d["kind"], payload: d["payload"] }),
  };

  const link = {
    channel,
    hear: (raw: string) => {
      if (over) return;
      let f: { t: string; d: D };
      try { f = JSON.parse(raw); } catch { return; }
      if (Object.hasOwn(asked, f.t)) void asked[f.t]!(f.d ?? {});
    },
    /** The game is gone, whoever ended it. */
    closed: () => {
      if (over) return;
      over = true;
      for (const s of stops) s();
      if (current === link) current = null;
    },
    front: () => say("front"),
    close: () => {
      if (over) return;
      link.closed();
      pipe.stop();
    },
    /** Asks it to go the way a person closes it, which saves an open board. */
    leave: async () => {
      say("close");
      for (let i = 0; i < 50 && !over; i++) await new Promise((r) => setTimeout(r, 100));
      return over;
    },
  };
  return link;
}

/** desktop/src-tauri/src/room0.rs. Every run has a number, so nothing from or
 *  to one that is going reaches the next. */
let runs = 0;
const tauriPipe = (): Pipe => {
  const run = ++runs;
  let unlisten = () => {};
  const call = (cmd: string, args: D = {}) =>
    void import("@tauri-apps/api/core").then(({ invoke }) => invoke(cmd, { run, ...args })).catch(() => {});
  return {
    async start(line, closed) {
      const { invoke } = await import("@tauri-apps/api/core");
      const { listen } = await import("@tauri-apps/api/event");
      unlisten = await listen<{ run: number; line: string | null }>("room0:line", (e) => {
        if (e.payload.run !== run) return;
        if (e.payload.line !== null) return line(e.payload.line);
        unlisten();
        closed();
      });
      const ok = await invoke<boolean>("room0_start", { run });
      if (!ok) unlisten();
      return ok;
    },
    send: (line) => call("room0_send", { line }),
    stop: () => call("room0_stop"),
    focus: () => { void import("@tauri-apps/api/window").then(({ getCurrentWindow }) => getCurrentWindow().setFocus()); },
  };
};
