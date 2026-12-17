// How a whiteboard is saved: nothing lost, nothing replaced without asking.
import assert from "node:assert/strict";
import { BoardSaver, LOST, NOT_SAVED } from "../src/room/boardSaver.ts";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const make = (over = {}) => {
  const t = { rev: 3, stored: "team", puts: [], said: [], shown: [], down: false, mine: true };
  t.s = new BoardSaver({
    get: over.get ?? (async () => ({ rev: t.rev, data: t.stored })),
    put: over.put ?? (async (d, rev) => {
      if (t.down) throw new Error("offline");
      if (rev !== t.rev) return { theirs: { rev: t.rev, data: t.stored } };
      t.puts.push(d); t.stored = d;
      return { rev: ++t.rev };
    }),
    delay: 30, report: (p) => t.said.push(p), mine: async () => t.mine, show: (d) => t.shown.push(d),
  });
  return t;
};

{ // Closed right after an edit: the request is out at once, one for both
  // edits, and a board opened again shows it.
  const t = make();
  await t.s.load();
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
{ // Closed and opened again while the first load was slow: its answer, a newer
  // board that nobody sees, must not become the one the next save replaces.
  const t = make();
  const slow = t.s.load();
  t.rev = 3;
  const gets = [{ rev: 4, data: "newer" }, { rev: 3, data: "team" }];
  const u = make({ get: () => { const b = gets.shift(); return sleep(b.rev === 4 ? 30 : 1).then(() => b); } });
  await slow;
  const first = u.s.load();
  assert.equal(await u.s.load(), "team");
  await assert.rejects(first);
  u.rev = 4; u.mine = false; u.stored = "newer";
  u.s.push("a"); await sleep(50);
  assert.equal(u.stored, "newer");
}
{ // The question closed without an answer: nothing is replaced, nothing is
  // thrown away, and the next edit asks again.
  const t = make();
  await t.s.load();
  t.rev = 4; t.stored = "theirs"; t.mine = null;
  t.s.push("a"); await sleep(50);
  assert.deepEqual([t.stored, t.shown, t.said], ["theirs", [], [NOT_SAVED]]);
  t.mine = true;
  t.s.push("ab"); await sleep(50);
  assert.equal(t.stored, "ab");
}
{ // A failed save goes with the next edit, and not by itself.
  const t = make();
  await t.s.load();
  t.down = true; t.s.push("a"); await sleep(50);
  assert.deepEqual(t.said, [NOT_SAVED]);
  t.down = false; await sleep(50);
  assert.equal(t.stored, "team");
  t.s.push("b"); await sleep(50);
  assert.equal(t.stored, "b");
}
{ // Failed at closing too: said once, and never sent later over newer work.
  const t = make();
  await t.s.load();
  t.down = true; t.s.push("a"); t.s.close(); await sleep(50);
  assert.equal(t.said.at(-1), LOST);
  t.down = false; t.stored = "teammate"; t.rev++;
  assert.equal(await t.s.load(), "teammate");
  assert.deepEqual(t.puts, []);
}
{ // A slow save never lands after the newer one.
  const order = [];
  const t = make({ put: async (d) => { await sleep(d === "a" ? 40 : 1); order.push(d); return { rev: 1 }; } });
  t.s.push("a"); void t.s.flush(); await sleep(5); t.s.push("b"); t.s.close(); await t.s.load();
  assert.deepEqual(order, ["a", "b"]);
}
for (const mine of [true, false]) { // A teammate saved first: the person chooses.
  const t = make();
  await t.s.load();
  t.mine = mine; t.stored = "teammate"; t.rev++;
  t.s.push("a"); await sleep(50);
  assert.equal(t.stored, mine ? "a" : "teammate");
  assert.deepEqual(t.shown, mine ? [] : ["teammate"]);
  assert.equal(t.said.at(-1), null);
  t.s.push("b"); await sleep(50); // and the next save is an ordinary one
  assert.equal(t.stored, "b");
}
console.log("board saver: 9 checks passed");
