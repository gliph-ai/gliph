// The two ways a whiteboard used to lose work, and the order of its saves.
import assert from "node:assert/strict";
import { BoardSaver, LOST, NOT_SAVED } from "../src/room/boardSaver.ts";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const make = (over = {}) => {
  const t = { stored: "team", puts: [], said: [], down: false };
  t.s = new BoardSaver(
    over.get ?? (async () => t.stored),
    over.put ?? (async (d) => { if (t.down) throw new Error("offline"); t.puts.push(d); t.stored = d; }),
    30, (p) => t.said.push(p));
  return t;
};

{ // Closed right after an edit: the request is out at once, one for both
  // edits, and a board opened again shows it.
  const t = make();
  t.s.push("a"); t.s.push("b"); t.s.close();
  assert.deepEqual(t.puts, ["b"]);
  assert.equal(await t.s.load(), "b");
  await sleep(50);
  assert.deepEqual(t.puts, ["b"]);
}
{ // A board that cannot be read says so instead of coming up empty.
  const t = make({ get: async () => { throw new Error("room api 500"); } });
  await assert.rejects(t.s.load());
  assert.deepEqual(t.puts, []);
}
{ // A failed save goes with the next edit, and not by itself.
  const t = make();
  t.down = true; t.s.push("a"); await sleep(50);
  assert.deepEqual(t.said, [NOT_SAVED]);
  t.down = false; await sleep(50);
  assert.equal(t.stored, "team");
  t.s.push("b"); await sleep(50);
  assert.equal(t.stored, "b");
}
{ // Failed at closing too: said once, and never sent later over newer work.
  const t = make();
  t.down = true; t.s.push("a"); t.s.close(); await sleep(50);
  assert.equal(t.said.at(-1), LOST);
  t.down = false; t.stored = "teammate";
  assert.equal(await t.s.load(), "teammate");
  assert.deepEqual(t.puts, []);
}
{ // A slow save never lands after the newer one.
  const order = [];
  const t = make({ put: async (d) => { await sleep(d === "a" ? 40 : 1); order.push(d); } });
  t.s.push("a"); void t.s.flush(); await sleep(5); t.s.push("b"); t.s.close(); await t.s.load();
  assert.deepEqual(order, ["a", "b"]);
}
console.log("board saver: 5 checks passed");
