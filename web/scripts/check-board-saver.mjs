// The two ways a whiteboard used to lose work, and the order of its saves.
import assert from "node:assert/strict";
import { BoardSaver } from "../src/room/boardSaver.ts";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const make = (over = {}) => {
  const t = { stored: "team", puts: [], said: [], down: false };
  t.s = new BoardSaver(
    over.get ?? (async () => t.stored),
    over.put ?? (async (d) => { if (t.down) throw new Error("offline"); t.puts.push(d); t.stored = d; }),
    50, (p) => t.said.push(p), 20);
  return t;
};

{ // Closed right after an edit: saved, and a reopened board shows it.
  const t = make();
  t.s.push("a"); t.s.push("b"); void t.s.flush();
  assert.equal(await t.s.load(), "b");
  await sleep(80);
  assert.deepEqual(t.puts, ["b"]);
}
{ // Leaving the page: the request is out before flush() returns.
  const t = make();
  t.s.push("a"); void t.s.flush();
  assert.deepEqual(t.puts, ["a"]);
}
{ // A board that cannot be read says so instead of coming up empty.
  const t = make({ get: async () => { throw new Error("room api 500"); } });
  await assert.rejects(t.s.load());
  assert.deepEqual(t.puts, []);
}
{ // A failed save is tried again, also with the board closed.
  const t = make();
  t.down = true; t.s.push("a"); await t.s.flush();
  assert.equal(await t.s.load(), "a");
  t.down = false; await sleep(60);
  assert.equal(t.stored, "a"); assert.equal(t.said.at(-1), null);
}
{ // Refused by the server: no retry.
  let n = 0;
  const t = make({ put: async () => { n++; throw new Error("room api 413"); } });
  t.s.push("a"); await t.s.flush(); await sleep(80);
  assert.equal(n, 1); assert.equal(t.said.at(-1), "could not save the board");
}
{ // A slow save never lands after the newer one.
  const order = [];
  const t = make({ put: async (d) => { await sleep(d === "a" ? 40 : 1); order.push(d); } });
  t.s.push("a"); void t.s.flush(); await sleep(5); t.s.push("b"); await t.s.flush();
  assert.deepEqual(order, ["a", "b"]);
}
console.log("board saver: 6 checks passed");
