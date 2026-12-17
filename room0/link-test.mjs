// The Gliph app's side of the game, for `bin/room0 --test-link`: the real web/src/room/game.ts,
// a real server, and a core made of a few lines. Runs room0/link_test.gd.
import { spawn } from "node:child_process";
import { existsSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { createRequire } from "node:module";
import { join } from "node:path";

const { TEST_URL: url, TEST_TOKEN: token, TEST_CHANNEL: channel, TEST_DIR: dir, GODOT, WEB } = process.env;
const esbuild = createRequire(join(WEB, "package.json"))("esbuild");
await esbuild.build({ entryPoints: [join(WEB, "src/room/game.ts")], bundle: true, format: "esm", platform: "node", outfile: join(dir, "game.mjs"), loader: { ".css": "empty" }, logLevel: "error" });
const store = new Map();
globalThis.localStorage = { getItem: (k) => store.get(k) ?? null, setItem: (k, v) => store.set(k, v) };
globalThis.URL.createObjectURL ??= () => "blob:";
const { openGame } = await import(join(dir, "game.mjs"));

const h = { Authorization: `Bearer ${token}`, "Content-Type": "application/json" };
const board = `${url}/api/room/board?channel=${channel}&kind=tasks`;
let log = [{ id: "e_1", kind: "message", actor: "bram", text: "before you came", meta: {} }];
let quiet = false, fails = false, change = () => {}, frames = () => {}, invites = 0;
const add = (actor, text, room) => { log = [...log, { id: `e_${log.length + 1}`, kind: "message", actor, text, meta: { room } }]; change(); };
const me = { id: (await (await fetch(`${url}/api/me`, { headers: h })).json()).user?.id ?? "u_ada", nick: "ada" };
const ctx = {
  api: (p) => (fails ? "http://127.0.0.1:1" : url) + p, token: () => token, user: () => me,
  members: () => [{ user_id: me.id, nick: "ada" }, { user_id: "u_b", nick: "bram" }],
  strip: () => ({ you_quiet: quiet, people: [] }), encrypted: () => false, channelName: () => "general",
  ice: async () => undefined, log: (_c, n) => log.slice(-n), onChange: (f) => { change = f; return () => {}; },
  setFrames: (f) => { frames = f ?? (() => {}); }, notice: (t) => console.log("notice", t),
  say: (_c, text, room) => { add("ada", text, room); setTimeout(() => add("bram", "and from outside", ""), 300); },
  send: (f) => { if (f.d.args === "quiet") { quiet = !quiet; change(); } if (f.d.args.startsWith("invite")) invites++; },
};

// A voice note left earlier.
const form = new FormData();
form.set("channel", channel); form.set("room", "office"); form.set("duration_ms", "2000");
form.set("file", new Blob([new Uint8Array(2000)], { type: "audio/webm" }), "voice-note.webm");
const posted = await fetch(`${url}/api/room/notes`, { method: "POST", headers: { Authorization: h.Authorization }, body: form });
if (!posted.ok) console.log("FAIL  the voice note was refused:", posted.status, await posted.text());

const test = {
  async other_saves() {
    const b = (await (await fetch(board, { headers: h })).json()).board;
    await fetch(board, { method: "PUT", headers: h, body: JSON.stringify({ data: b.data, rev: b.rev }) });
    frames({ t: "room.event", d: { channel, type: "board", kind: "tasks", rev: b.rev + 1 } });
  },
  server_fails: () => { fails = true; },
  server_works: () => { fails = false; },
  restart: () => { if (invites !== 1) console.log("FAIL  the invite went out", invites, "times"); writeFileSync(join(dir, "restart"), ""); },
};
let game;
const opened = await openGame(ctx, channel, {
  async start(line, closed) {
    if (!existsSync(GODOT)) return false;
    game = spawn(GODOT, ["--headless", "--path", ".", "--script", "link_test.gd"], { env: { ...process.env, ROOM0_LINK: "1" }, stdio: ["pipe", "pipe", "inherit"] });
    createInterface({ input: game.stdout }).on("line", (l) => {
      if (!l.startsWith("room0> ")) return console.log(l);
      const raw = l.slice(7), f = JSON.parse(raw);
      if (f.t === "test") test[f.d.do]();
      else line(raw);
    });
    game.on("exit", closed);
    return true;
  },
  send: (l) => game.stdin.write(l + "\n"), stop: () => game.stdin.end(), focus: () => {},
});
if (!opened) { console.log("FAIL  the game did not open"); process.exit(1); }
game.on("exit", (code, signal) => setTimeout(() => process.exit(code ?? (signal ? 1 : 0)), 100));
