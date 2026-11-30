// Node tests for priv/static/chatstore.js — each chat's history kept on this
// phone (store and forward, 4b, owner 2026-11-30): the server keeps a
// message only until the recipient's phone has it, so the history is the
// phone's. Per account and per chat, the newest 20; gone when the chat
// ends, at sign-out and at account deletion.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const S = require("../priv/static/chatstore.js");

function memory() {
  const m = new Map();
  return {
    m,
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => m.set(k, String(v)),
    removeItem: (k) => m.delete(k),
    key: (i) => [...m.keys()][i] ?? null,
    get length() {
      return m.size;
    },
  };
}

const msg = (id, text = `m${id}`, mine = false, ts = 1000 + id) => ({ id, ts, mine, text });

// ---- merge: what the phone kept + what waited on the server ----

test("merge: both, by id, oldest first — one copy of a message heard twice", () => {
  const kept = [msg(1), msg(3, "mine", true)];
  const waiting = [msg(3), msg(2), msg(4)];
  assert.deepEqual(
    S.merge(kept, waiting, 0, 20).map((m) => m.id),
    [1, 2, 3, 4]
  );
  // (the copy kept first wins: the same message either way)
  assert.equal(S.merge(kept, waiting, 0, 20)[2].text, "mine");
});

test("merge: only the newest `max`", () => {
  const kept = Array.from({ length: 20 }, (_, i) => msg(i + 1));
  const out = S.merge(kept, [msg(21), msg(22)], 0, 20);
  assert.equal(out.length, 20);
  assert.deepEqual([out[0].id, out[19].id], [3, 22]);
});

test("merge: what's from before the chat began (an ended chat's) goes", () => {
  const kept = [msg(5), msg(9), msg(12)];
  assert.deepEqual(
    S.merge(kept, [msg(13)], 10, 20).map((m) => m.id),
    [12, 13]
  );
});

test("merge: the lists given are left as they were", () => {
  const kept = [msg(2), msg(1)];
  const waiting = [msg(3)];
  S.merge(kept, waiting, 0, 20);
  assert.deepEqual(kept.map((m) => m.id), [2, 1]);
  assert.deepEqual(waiting.map((m) => m.id), [3]);
});

test("merge: anything that isn't a message is dropped (no id, a note, bad fields)", () => {
  const out = S.merge(
    [{ id: null, text: "📩 note", mine: false, ts: null }, { id: 1, text: 5, mine: false, ts: 1 }, msg(2)],
    [{ id: "3", text: "x", mine: false, ts: 1 }, { id: 4, text: "ok", mine: "yes", ts: 1 }, { id: 5, text: "y", mine: true, ts: NaN }, null],
    0,
    20
  );
  assert.deepEqual(out.map((m) => m.id), [2]);
});

// ---- the phone's copy ----

test("save and read: per account and per chat; the fields only", () => {
  const st = memory();
  S.save(st, 7, 42, 1, [{ ...msg(1, "hi"), at: 123, bubble: {} }, msg(2, "yo", true)]);
  assert.deepEqual(S.read(st, 7, 42), { since: 1, msgs: [msg(1, "hi"), msg(2, "yo", true)] });
  // another chat, another account: nothing
  assert.deepEqual(S.read(st, 7, 43), { since: 0, msgs: [] });
  assert.deepEqual(S.read(st, 8, 42), { since: 0, msgs: [] });
});

test("save: the newest 20, and nothing from before the chat began", () => {
  const st = memory();
  S.save(st, 7, 42, 5, Array.from({ length: 30 }, (_, i) => msg(i + 1)));
  const { msgs } = S.read(st, 7, 42);
  assert.equal(msgs.length, 20);
  assert.deepEqual([msgs[0].id, msgs[19].id], [11, 30]);
  S.save(st, 7, 42, 25, msgs);
  assert.deepEqual(S.read(st, 7, 42).msgs.map((m) => m.id), [25, 26, 27, 28, 29, 30]);
});

test("save with nothing left: the chat's copy goes", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [msg(1)]);
  S.save(st, 7, 42, 0, []);
  assert.equal(st.m.size, 0);
});

test("read: a copy that isn't one (hand-edited, another version) — nothing, never a throw", () => {
  for (const raw of ["{", "null", "[]", "5", JSON.stringify({ s: "x", m: "y" }), JSON.stringify({ s: 1, m: [[1, 2]] })]) {
    const st = memory();
    st.setItem(S.key(7, 42), raw);
    const r = S.read(st, 7, 42);
    assert.ok(Array.isArray(r.msgs), raw);
    assert.equal(typeof r.since, "number", raw);
  }
});

test("storage blocked or full: nothing kept, nothing breaks", () => {
  const throwing = {
    getItem() {
      throw new Error("SecurityError");
    },
    setItem() {
      throw new Error("QuotaExceededError");
    },
    removeItem() {
      throw new Error("SecurityError");
    },
    key() {
      throw new Error("SecurityError");
    },
    get length() {
      throw new Error("SecurityError");
    },
  };
  for (const st of [null, undefined, throwing]) {
    assert.deepEqual(S.read(st, 7, 42), { since: 0, msgs: [] });
    S.save(st, 7, 42, 0, [msg(1)]);
    S.forget(st, 7, 42);
    S.forgetAccount(st, 7);
    S.forgetAll(st);
    S.prune(st, 7, new Set());
    S.trim(st, 7, 3);
    assert.deepEqual(S.peers(st, 7), []);
  }
});

test("forget: one chat's copy (it ended)", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [msg(1)]);
  S.save(st, 7, 43, 0, [msg(2)]);
  S.forget(st, 7, 42);
  assert.deepEqual(S.peers(st, 7), [43]);
});

test("forgetAccount: every chat of that account (sign-out, deletion) — no other's, nothing else", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [msg(1)]);
  S.save(st, 7, 43, 0, [msg(2)]);
  S.save(st, 70, 42, 0, [msg(3)]);
  st.setItem("hoodride_read_7", "{}");
  S.forgetAccount(st, 7);
  assert.deepEqual(S.peers(st, 7), []);
  assert.deepEqual(S.peers(st, 70), [42]);
  assert.equal(st.getItem("hoodride_read_7"), "{}");
});

test("forgetAll: every account's chats on this device, nothing else", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [msg(1)]);
  S.save(st, 8, 43, 0, [msg(2)]);
  st.setItem("hoodride_view_7", "x");
  S.forgetAll(st);
  assert.deepEqual([...st.m.keys()], ["hoodride_view_7"]);
});

test("prune: the chats the server no longer has go; the rest stay", () => {
  const st = memory();
  for (const p of [41, 42, 43]) S.save(st, 7, p, 0, [msg(p)]);
  S.save(st, 8, 41, 0, [msg(1)]);
  S.prune(st, 7, new Set([42, "43"]));
  assert.deepEqual(S.peers(st, 7).sort(), [42, 43]);
  assert.deepEqual(S.peers(st, 8), [41], "another account's untouched");
});

test("trim: at most `max` chats kept — the ones with the newest messages", () => {
  const st = memory();
  S.save(st, 7, 1, 0, [msg(50)]);
  S.save(st, 7, 2, 0, [msg(10)]);
  S.save(st, 7, 3, 0, [msg(90)]);
  S.save(st, 7, 4, 0, [msg(30)]);
  S.trim(st, 7, 2);
  assert.deepEqual(S.peers(st, 7).sort(), [1, 3]);
});

test("the copy is small: no names, no photos, no times on this phone's clock", () => {
  const st = memory();
  S.save(st, 7, 42, 3, [{ id: 3, ts: 100, mine: true, text: "hi", at: 99, name: "Ann", photo: "p" }]);
  const raw = st.getItem(S.key(7, 42));
  assert.ok(!raw.includes("Ann") && !raw.includes('"p"') && !raw.includes("99"), raw);
});
