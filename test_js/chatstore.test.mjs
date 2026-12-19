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
  assert.deepEqual(S.read(st, 7, 42), { since: 1, msgs: [msg(1, "hi"), msg(2, "yo", true)], name: "" });
  // another chat, another account: nothing
  assert.deepEqual(S.read(st, 7, 43), { since: 0, msgs: [], name: "" });
  assert.deepEqual(S.read(st, 8, 42), { since: 0, msgs: [], name: "" });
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
    assert.deepEqual(S.read(st, 7, 42), { since: 0, msgs: [], name: "" });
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
  // (no `now`: an older caller — the rest's copies go, as before)
  S.prune(st, 7, new Set([42, "43"]));
  assert.deepEqual(S.peers(st, 7).sort(), [42, 43]);
  assert.deepEqual(S.peers(st, 8), [41], "another account's untouched");
});

// ---- an ended chat (owner, 2026-12-16/17 "B"): kept APART, read-only,
// ENDED_CHAT_KEEP_MS from its last message — its own copy beside any new
// chat with them, never merged ----

const DAY = 86_400_000;

test("end: the messages kept apart with when and how it ended, and the name — the live copy gone", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [msg(1, "hi", true)], 20, "Dan");
  const k = S.end(st, 7, 42, [msg(2), msg(1, "hi", true)], 5000, "peer");
  assert.equal(k, 2, "known by its last message's id");
  const e = S.readEnded(st, 7, 42, k);
  assert.deepEqual(e.msgs.map((m) => m.id), [1, 2]);
  assert.deepEqual([e.peer, e.key, e.at, e.why, e.unread, e.name], [42, 2, 5000, "peer", 0, "Dan"]);
  assert.deepEqual(S.read(st, 7, 42).msgs, [], "no live copy");
  assert.deepEqual(S.peers(st, 7), [], "no live chat with them");
});

test("end: its unread kept — and lowered as it's read; its how changed (a block)", () => {
  const st = memory();
  const k = S.end(st, 7, 42, [msg(1), msg(2)], 5000, "peer", "Dan", 2);
  assert.equal(S.readEnded(st, 7, 42, k).unread, 2);
  S.updateEnded(st, 7, 42, k, { unread: 0 });
  assert.deepEqual([S.readEnded(st, 7, 42, k).unread, S.readEnded(st, 7, 42, k).why], [0, "peer"]);
  S.updateEnded(st, 7, 42, k, { why: "blocked" });
  const e = S.readEnded(st, 7, 42, k);
  assert.deepEqual([e.why, e.at, e.msgs.length, e.name], ["blocked", 5000, 2, "Dan"], "the rest as it was");
  // (an unknown how: never written)
  S.updateEnded(st, 7, 42, k, { why: "because" });
  assert.equal(S.readEnded(st, 7, 42, k).why, "blocked");
});

test("end: nothing to keep, or an unknown how — nothing kept", () => {
  const st = memory();
  assert.equal(S.end(st, 7, 42, [], 5000, "peer", "Dan"), null);
  assert.equal(S.end(st, 7, 43, [msg(1)], 5000, "because", "Dan"), null);
  assert.equal(S.end(st, 7, 44, [msg(1)], NaN, "peer", "Dan"), null);
  assert.deepEqual(S.kept(st, 7, 0, 1e9), []);
});

test("end: the newest `max` kept", () => {
  const st = memory();
  const k = S.end(st, 7, 42, Array.from({ length: 30 }, (_, i) => msg(i + 1)), 5000, "peer", "Dan", 0, 20);
  assert.deepEqual([S.readEnded(st, 7, 42, k).msgs.length, S.readEnded(st, 7, 42, k).msgs[0].id], [20, 11]);
});

// (owner, 2026-12-17 — B) a new chat with them: a copy of its own — the
// ended one untouched beside it, whatever the new chat does
test("a new chat with them beside an ended one: two copies — the new one's saves never touch the ended one", () => {
  const st = memory();
  const k = S.end(st, 7, 42, Array.from({ length: 20 }, (_, i) => tagged(i + 1)), 5000, "peer", "Dan", 3);
  S.save(st, 7, 42, 100, Array.from({ length: 25 }, (_, i) => tagged(100 + i)), 20, "Dan");
  const e = S.readEnded(st, 7, 42, k);
  assert.deepEqual([e.msgs.length, e.msgs[0].tag, e.unread], [20, "T1", 3], "as it was");
  assert.deepEqual([S.read(st, 7, 42).msgs.length, S.read(st, 7, 42).msgs[0].id], [20, 105]);
  // …and when the new chat ends too: two ended copies, each its own
  const k2 = S.end(st, 7, 42, S.read(st, 7, 42).msgs, 9000, "away", "Dan");
  assert.deepEqual(S.kept(st, 7, 0, 1e9).map((x) => [x.key, x.why, x.msgs.length]), [[k, "peer", 20], [k2, "away", 20]]);
});

test("Remove: one ended copy gone — the other ended one and the live chat stay", () => {
  const st = memory();
  const k1 = S.end(st, 7, 42, [msg(1)], 5000, "peer", "Dan");
  const k2 = S.end(st, 7, 42, [msg(5)], 6000, "peer", "Dan");
  S.save(st, 7, 42, 9, [msg(10)], 20, "Dan");
  S.forgetEnded(st, 7, 42, k1);
  assert.deepEqual(S.kept(st, 7, 0, 1e9).map((x) => x.key), [k2]);
  assert.deepEqual(S.read(st, 7, 42).msgs.map((m) => m.id), [10]);
});

// (owner, 2026-12-17) your own End chat: everything with them gone
test("forgetPeer: the live copy and every ended one of that person — no one else's", () => {
  const st = memory();
  S.end(st, 7, 42, [msg(1)], 5000, "peer", "Dan");
  S.save(st, 7, 42, 9, [msg(10)], 20, "Dan");
  S.end(st, 7, 4, [msg(2)], 5000, "peer", "Eve");
  S.save(st, 7, 420, 0, [msg(3)], 20, "Fay");
  S.end(st, 8, 42, [msg(4)], 5000, "peer", "Dan");
  S.forgetPeer(st, 7, 42);
  assert.deepEqual(S.read(st, 7, 42).msgs, []);
  assert.deepEqual(S.kept(st, 7, 0, 1e9).map((x) => x.peer), [4]);
  assert.deepEqual(S.peers(st, 7), [420]);
  assert.equal(S.kept(st, 8, 0, 1e9).length, 1, "another account's untouched");
});

test("forget: the live copy only — the ended ones stay", () => {
  const st = memory();
  const k = S.end(st, 7, 42, [msg(1)], 5000, "peer", "Dan");
  S.save(st, 7, 42, 9, [msg(10)], 20, "Dan");
  S.forget(st, 7, 42);
  assert.deepEqual(S.peers(st, 7), []);
  assert.ok(S.readEnded(st, 7, 42, k));
});

test("readEnded: none, or not one (hand-edited, another version) — null, never a throw", () => {
  const st = memory();
  assert.equal(S.readEnded(st, 7, 42, 1), null);
  for (const raw of ["{", "null", '{"m":[[1,1,0,"x"]],"a":1,"w":"because"}', '{"m":[[1,1,0,"x"]],"w":"peer"}', '{"m":[],"a":1,"w":"peer"}']) {
    st.setItem(S.endedKey(7, 42, 1), raw);
    assert.equal(S.readEnded(st, 7, 42, 1), null, raw);
  }
  assert.equal(S.readEnded(null, 7, 42, 1), null);
  assert.equal(S.readEnded(st, 7, 42, "1"), null);
});

// (round 12) a save of a chat begun again: what the copy kept of the old
// one is kept apart as an ended chat — never dropped (a reload saved the
// new chat first and the ended one was gone)
test("save with a later `since` over a live copy: what's before it — an ended chat of its own, neutral; the same chat again: nothing moved", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [msg(1), msg(2)], 20, "Dan");
  S.save(st, 7, 42, 10, [msg(12)], 20, undefined, 7000);
  assert.deepEqual(S.read(st, 7, 42).msgs.map((m) => m.id), [12]);
  const out = S.kept(st, 7, 0, 1e9);
  assert.deepEqual(out.map((e) => [e.key, e.msgs.map((m) => m.id), e.why, e.at, e.unread, e.name]), [[2, [1, 2], "neutral", 7000, -1, "Dan"]]);
  // (the same chat saved again: nothing new ended)
  S.save(st, 7, 42, 10, [msg(12), msg(13)]);
  assert.equal(S.kept(st, 7, 0, 1e9).length, 1);
});

// (owner, 2026-12-17) the 14 days count from the chat's LAST message (the
// server's time)
test("kept: each ended copy while its newest message is younger than keepS — past it, gone; live copies untouched", () => {
  const st = memory();
  const at = (id, ts) => msg(id, `m${id}`, false, ts);
  S.end(st, 7, 41, [at(1, 100)], 1, "peer", "Old");
  S.end(st, 7, 42, [at(2, 300), at(3, 500)], 1, "blocked", "New");
  S.end(st, 7, 43, [at(4, 100)], 1, "peer", "Live");
  S.save(st, 7, 43, 5, [at(9, 100)], 20, "Live");
  const out = S.kept(st, 7, 1000, 600);
  assert.deepEqual(out.map((e) => [e.peer, e.key, e.why]), [[42, 3, "blocked"]]);
  assert.equal(S.readEnded(st, 7, 41, 1), null, "gone from storage");
  assert.deepEqual(S.peers(st, 7), [43], "a live copy never expires here");
});

test("prune: a live copy the server no longer has — an ended chat, neutral, at `now`; one it has — stays live; ended copies as they were", () => {
  const st = memory();
  S.save(st, 7, 41, 0, [msg(1)], 20, "Gone");
  const k = S.end(st, 7, 42, [msg(2)], 7, "peer", "Ended");
  S.save(st, 7, 43, 0, [msg(3)], 20, "Here");
  S.prune(st, 7, new Set([43]), 9000);
  assert.deepEqual(S.peers(st, 7), [43]);
  const gone = S.readEnded(st, 7, 41, 1);
  // (its unread not known here: -1 — the app counts it by its read marks)
  assert.deepEqual([gone.at, gone.why, gone.unread, gone.name], [9000, "neutral", -1, "Gone"]);
  assert.deepEqual([S.readEnded(st, 7, 42, k).why, S.readEnded(st, 7, 42, k).at], ["peer", 7], "ended already: as it was");
});

test("prune: a chat the server has, begun again while away — what's before its start: an ended chat of its own", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [msg(1), msg(2), msg(50)], 20, "Dan");
  S.prune(st, 7, new Set([42]), 9000, new Map([[42, 10]]));
  assert.deepEqual(S.read(st, 7, 42).msgs.map((m) => m.id), [50]);
  const e = S.readEnded(st, 7, 42, 2);
  assert.deepEqual([e.msgs.map((m) => m.id), e.why, e.at], [[1, 2], "neutral", 9000]);
  // (nothing before its start: untouched)
  S.save(st, 7, 43, 10, [msg(60)], 20, "Eve");
  S.prune(st, 7, new Set([42, 43]), 9000, new Map([[43, 10]]));
  assert.equal(S.kept(st, 7, 0, 1e9).length, 1);
});

test("forReport: the ended chat's messages marked `e` — the current one's not", () => {
  const out = S.forReport([[tagged(10), tagged(11)]], 20, 48000, [[tagged(1)]]);
  assert.deepEqual(out.map((m) => [m.id, m.e === 1]), [[1, true], [10, false], [11, false]]);
});

// (owner, 2026-12-17) no date: the server takes a real message however old
test("forReport: no date — a chat's messages go however old", () => {
  const old = [{ ...tagged(1), ts: 1 }, { ...tagged(2), ts: 2 }];
  assert.deepEqual(S.forReport([old], 20, 48000).map((m) => m.id), [1, 2]);
  assert.deepEqual(S.forReport([[tagged(10)]], 20, 48000, [old]).map((m) => m.id), [1, 2, 10]);
});

// (owner, 2026-12-18) every ended chat kept goes, each numbered from 1 (the
// oldest) — each its own newest `max`; then the current one's
test("forReport: several ended chats — each numbered, oldest first, each its own newest `max`", () => {
  const one = [tagged(1), tagged(2)];
  const two = Array.from({ length: 25 }, (_, i) => tagged(10 + i));
  const out = S.forReport([[tagged(100)]], 20, 48000, [one, two]);
  assert.deepEqual(out.map((m) => m.e || 0).reduce((a, e) => (a[a.length - 1] === e ? a : [...a, e]), []), [1, 2, 0]);
  assert.equal(out.filter((m) => m.e === 2).length, 20);
  assert.equal(out[out.length - 1].id, 100);
});

test("forReport: an ended chat's own newest `max`, then the current one's — never one flushing the other", () => {
  const earlier = Array.from({ length: 25 }, (_, i) => tagged(i + 1));
  const now = Array.from({ length: 30 }, (_, i) => tagged(100 + i));
  const out = S.forReport([now], 20, 48000, [earlier]);
  assert.equal(out.length, 40);
  assert.deepEqual([out[0].id, out[19].id, out[20].id, out[39].id], [6, 25, 110, 129]);
});

test("trim: at most `max` copies kept, live or ended — the ones with the newest messages", () => {
  const st = memory();
  S.save(st, 7, 1, 0, [msg(50)]);
  S.save(st, 7, 2, 0, [msg(10)]);
  S.end(st, 7, 3, [msg(90)], 1, "peer", "C");
  S.save(st, 7, 4, 0, [msg(30)]);
  S.trim(st, 7, 2);
  assert.deepEqual(S.peers(st, 7), [1]);
  assert.deepEqual(S.kept(st, 7, 0, 1e9).map((e) => e.peer), [3]);
});

test("forgetAccount and forgetAll: ended copies too", () => {
  const st = memory();
  S.end(st, 7, 42, [msg(1)], 1, "peer", "Dan");
  S.end(st, 8, 42, [msg(2)], 1, "peer", "Dan");
  st.setItem("hoodride_view_7", "x");
  S.forgetAccount(st, 7);
  assert.deepEqual(S.kept(st, 7, 0, 1e9), []);
  assert.equal(S.kept(st, 8, 0, 1e9).length, 1);
  S.forgetAll(st);
  assert.deepEqual([...st.m.keys()], ["hoodride_view_7"]);
});

test("storage blocked or full: the ended chat's calls — nothing kept, nothing breaks", () => {
  const boom = () => {
    throw new Error("blocked");
  };
  const st = { getItem: boom, setItem: boom, removeItem: boom, key: boom, get length() {
    return boom();
  } };
  assert.equal(S.end(st, 7, 42, [msg(1)], 1, "peer", "Dan"), null);
  assert.equal(S.readEnded(st, 7, 42, 1), null);
  assert.deepEqual(S.kept(st, 7, 0, 1), []);
  S.updateEnded(st, 7, 42, 1, { unread: 0 });
  S.forgetEnded(st, 7, 42, 1);
  S.forgetPeer(st, 7, 42);
  for (const f of [S.end, S.readEnded, S.kept, S.forgetEnded, S.forgetPeer]) f(null, 7, 42, 1);
});

// (owner, 2026-12-18) one person can't fill this phone's storage with ended
// chats: their messages in all at most ENDED_MESSAGES (60) — the OLDEST
// messages go first (a chat only when it's empty); anyone else's untouched.
// A cheap "hi"-and-end chat costs one message: it never pushes out a long one
test("end: at most 60 ended messages per person — the oldest messages go; a chat only when empty", () => {
  const st = memory();
  const chat = (from, n) => Array.from({ length: n }, (_, i) => msg(from + i));
  S.end(st, 7, 8, [msg(1)], 1, "peer", "Eve");
  for (const [from, n] of [[100, 20], [200, 20], [300, 15], [400, 10]]) S.end(st, 7, 42, chat(from, n), from, "peer", "Max");
  const theirs = S.kept(st, 7, 0, 1e9).filter((e) => e.peer === 42);
  assert.deepEqual(theirs.map((e) => [e.key, e.msgs.length, e.msgs[0].id]), [[119, 15, 105], [219, 20, 200], [314, 15, 300], [409, 10, 400]]);
  assert.equal(theirs.reduce((n, e) => n + e.msgs.length, 0), 60);
  assert.equal(S.kept(st, 7, 0, 1e9).filter((e) => e.peer === 8).length, 1, "another person's untouched");
  // (one more of 20: the oldest chat's 15 go, then 5 of the next)
  S.end(st, 7, 42, chat(500, 20), 500, "peer", "Max");
  const after = S.kept(st, 7, 0, 1e9).filter((e) => e.peer === 42);
  assert.deepEqual(after.map((e) => [e.key, e.msgs.length]), [[219, 15], [314, 15], [409, 10], [519, 20]]);
});

// (round 16) the same chat kept again (a reload's "neutral", then its
// close heard): never counted twice against the budget
test("end: the same chat kept again — never counted twice", () => {
  const st = memory();
  const chat = (from) => Array.from({ length: 20 }, (_, i) => msg(from + i));
  for (const from of [100, 200, 300]) S.end(st, 7, 42, chat(from), from, "peer", "Max");
  S.end(st, 7, 42, chat(300), 999, "neutral", "Max");
  assert.deepEqual(S.kept(st, 7, 0, 1e9).map((e) => e.msgs.length), [20, 20, 20]);
});

// (round 16) a chat trimmed by the budget keeps how it ended and its unread
test("end: a trimmed chat keeps its how and its unread", () => {
  const st = memory();
  const chat = (from) => Array.from({ length: 20 }, (_, i) => msg(from + i));
  S.end(st, 7, 42, chat(100), 1, "blocked", "Max", 3);
  S.end(st, 7, 42, chat(200), 2, "peer", "Max");
  S.end(st, 7, 42, chat(300), 3, "peer", "Max");
  S.end(st, 7, 42, [msg(400)], 4, "peer", "Max");
  const oldest = S.kept(st, 7, 0, 1e9)[0];
  assert.deepEqual([oldest.msgs.length, oldest.why, oldest.unread], [19, "blocked", 3]);
});

// (round 16) more ended messages than the budget given (a page whose rows
// weren't trimmed — storage blocked): the report sends their newest 60
test("forReport: at most 60 ended messages — their newest", () => {
  const chats = [0, 1, 2, 3].map((c) => Array.from({ length: 20 }, (_, i) => tagged(c * 100 + i + 1)));
  const out = S.forReport([[tagged(1000)]], 20, 1e9, chats);
  assert.equal(out.filter((m) => m.e).length, 60);
  assert.equal(out.find((m) => m.e).id, 101);
});

test("end: three 'hi'-and-end chats never push out a long one", () => {
  const st = memory();
  S.end(st, 7, 42, Array.from({ length: 15 }, (_, i) => msg(i + 1)), 1, "peer", "Dan");
  for (const id of [100, 200, 300]) S.end(st, 7, 42, [msg(id, "hi")], id, "peer", "Dan");
  assert.deepEqual(S.kept(st, 7, 0, 1e9).map((e) => e.msgs.length), [15, 1, 1, 1]);
});

// (round 14) a storage that's full: the live copy holds the same messages —
// it goes first, then the ended one is written; never both lost, never the
// ended one missing while room could be made
function quota(limit) {
  const st = memory();
  const set = st.setItem;
  st.setItem = (k, v) => {
    const used = [...st.m].reduce((n, [kk, vv]) => n + (kk === k ? 0 : kk.length + vv.length), 0);
    if (used + k.length + String(v).length > limit) throw new Error("QuotaExceededError");
    set(k, v);
  };
  return st;
}
test("end: storage full — the live copy goes first, the ended one is kept", () => {
  const big = Array.from({ length: 20 }, (_, i) => tagged(i + 1, false, "x".repeat(200)));
  const st = quota(7000);
  S.save(st, 7, 42, 0, big, 20, "Dan");
  assert.equal(S.read(st, 7, 42).msgs.length, 20, "(the live copy fits)");
  const k = S.end(st, 7, 42, big, 5, "peer", "Dan");
  assert.equal(k, 20);
  assert.equal(S.readEnded(st, 7, 42, k).msgs.length, 20, "the ended copy kept");
  assert.deepEqual(S.read(st, 7, 42).msgs, [], "the live copy gone");
});

// (round 15) full, with that person's budget used: their oldest messages go
// BEFORE the new chat is written — the newest kept, never lost for the oldest
test("end: storage full, their budget used — their oldest go first, the new one kept", () => {
  const st = quota(9000);
  const big = (from) => Array.from({ length: 20 }, (_, i) => tagged(from + i, false, "y".repeat(100)));
  for (const from of [100, 200, 300]) S.end(st, 7, 42, big(from), from, "peer", "Max");
  const k = S.end(st, 7, 42, big(400), 400, "peer", "Max");
  assert.equal(k, 419, "the newest kept");
  assert.ok(S.readEnded(st, 7, 42, 419));
});

// (round 15) full, and the retry fails too: the live copy put back — never
// both lost
test("end: storage full and the retry fails — the live copy is put back", () => {
  const st = quota(3000);
  S.save(st, 7, 42, 0, [msg(1, "short")], 20, "Dan");
  const big = Array.from({ length: 20 }, (_, i) => msg(i + 2, "z".repeat(200)));
  assert.equal(S.end(st, 7, 42, big, 5, "peer", "Dan"), null);
  assert.deepEqual(S.read(st, 7, 42).msgs.map((m) => m.text), ["short"], "the live copy back");
});

// (round 14) trim counts ended copies — and drops them too
test("trim: an old ended copy goes before a newer live one", () => {
  const st = memory();
  S.end(st, 7, 1, [msg(5)], 1, "peer", "A");
  S.save(st, 7, 2, 0, [msg(50)]);
  S.save(st, 7, 3, 0, [msg(60)]);
  S.trim(st, 7, 2);
  assert.deepEqual(S.peers(st, 7).sort(), [2, 3]);
  assert.deepEqual(S.kept(st, 7, 0, 1e9), []);
});

// (round 14) past the byte budget the OLDEST go first — the ended chat's,
// before any of the live chat's
test("forReport: past the byte budget, the ended chat's oldest go first — the live chat's newest kept", () => {
  const ended = Array.from({ length: 20 }, (_, i) => tagged(i + 1, false, "\u0001".repeat(300)));
  const live = Array.from({ length: 20 }, (_, i) => tagged(100 + i, false, "\u0001".repeat(300)));
  const out = S.forReport([live], 20, 48000, [ended]);
  assert.ok(out.length < 40);
  assert.deepEqual(out.slice(-20).map((m) => m.id), live.map((m) => m.id), "the live chat whole");
  assert.ok(out[0].e && out[0].id > 1, "the ended chat's oldest left out");
});

// (round 14) a message in both — once, as the live chat's
test("forReport: a message in both the ended chat and the live one — once, unmarked", () => {
  const out = S.forReport([[tagged(5), tagged(6)]], 20, 48000, [[tagged(4), tagged(5)]]);
  assert.deepEqual(out.map((m) => [m.id, m.e === 1]), [[4, true], [5, false], [6, false]]);
});

// (round 14) the boundary: exactly keepS after its last message — gone
test("kept: exactly keepS after the last message — gone", () => {
  const st = memory();
  S.end(st, 7, 42, [msg(1, "m", false, 100)], 1, "peer", "Dan");
  assert.equal(S.kept(st, 7, 699, 600).length, 1);
  assert.equal(S.kept(st, 7, 700, 600).length, 0);
});

test("the copy is small: no photos, no times on this phone's clock — the name only when given", () => {
  const st = memory();
  S.save(st, 7, 42, 3, [{ id: 3, ts: 100, mine: true, text: "hi", at: 99, name: "Ann", photo: "p" }]);
  const raw = st.getItem(S.key(7, 42));
  assert.ok(!raw.includes("Ann") && !raw.includes('"p"') && !raw.includes("99"), raw);
});

// ---- the server's mark (Hoodride.ChatTag — owner, 2026-12-16): kept with
// each message, so a report can carry the chat ----

const tagged = (id, mine = false, text = `m${id}`) => ({ ...msg(id, text, mine), tag: `T${id}` });

test("the mark: saved and read back with its message", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [tagged(1), tagged(2, true)]);
  assert.deepEqual(
    S.read(st, 7, 42).msgs.map((m) => [m.id, m.tag]),
    [
      [1, "T1"],
      [2, "T2"],
    ]
  );
});

test("the mark: a copy saved before the marks (four fields) still reads — no mark", () => {
  const st = memory();
  st.setItem(S.key(7, 42), JSON.stringify({ s: 0, m: [[1, 1001, 0, "old"]] }));
  const [m] = S.read(st, 7, 42).msgs;
  assert.equal(m.text, "old");
  assert.ok(!("tag" in m));
  // (and saved again: still four fields — no empty mark written)
  S.save(st, 7, 42, 0, S.read(st, 7, 42).msgs);
  assert.deepEqual(JSON.parse(st.getItem(S.key(7, 42))).m, [[1, 1001, 0, "old"]]);
});

test("the mark: a copy without one takes it from another copy of the same message", () => {
  // (kept on this phone before the update; the server's copy has the mark)
  const out = S.merge([msg(1)], [tagged(1)], 0, 20);
  assert.equal(out.length, 1);
  assert.equal(out[0].tag, "T1");
});

test("the mark: anything not one (a number, empty, too long) is no mark", () => {
  for (const bad of [5, "", "x".repeat(65), {}, null]) {
    const [m] = S.merge([{ ...msg(1), tag: bad }], [], 0, 20);
    assert.ok(!("tag" in m), String(bad));
  }
});

// ---- forReport: what a report sends ----

test("forReport: marked messages only, both lists, each once, oldest first — the five fields", () => {
  const out = S.forReport([[tagged(3, true), msg(2)], [tagged(1), tagged(3, true)]], 20, 48000);
  assert.deepEqual(out, [
    { id: 1, ts: 1001, mine: false, text: "m1", tag: "T1" },
    { id: 3, ts: 1003, mine: true, text: "m3", tag: "T3" },
  ]);
});

test("forReport: the newest `max` marked ones", () => {
  const many = Array.from({ length: 30 }, (_, i) => tagged(i + 1));
  const out = S.forReport([many], 20, 48000);
  assert.equal(out.length, 20);
  assert.equal(out[0].id, 11);
  assert.equal(out[19].id, 30);
});

// (round 10) unmarked ones among the newest: left out FIRST, then the
// newest `max` of the marked — never fewer for them
test("forReport: the newest `max` of the MARKED ones — unmarked newer ones don't use up places", () => {
  const marked = Array.from({ length: 25 }, (_, i) => tagged(i + 1));
  const unmarked = Array.from({ length: 5 }, (_, i) => msg(26 + i));
  const out = S.forReport([[...marked, ...unmarked]], 20, 48000);
  assert.equal(out.length, 20);
  assert.equal(out[0].id, 6);
  assert.equal(out[19].id, 25);
});

test("forReport: past the byte budget, the oldest left out — never the newest", () => {
  // twenty messages of control characters: six times their size as JSON
  const heavy = Array.from({ length: 20 }, (_, i) => tagged(i + 1, false, "\u0001".repeat(640)));
  const full = new TextEncoder().encode(JSON.stringify(S.forReport([heavy], 20, Infinity))).length;
  assert.ok(full > 65536, `the whole chat: ${full} bytes`);
  const out = S.forReport([heavy], 20, 48000);
  const size = new TextEncoder().encode(JSON.stringify(out)).length;
  assert.ok(size <= 48000, `${size} bytes`);
  assert.ok(out.length > 0 && out.length < 20);
  assert.equal(out[out.length - 1].id, 20);
  // (as few left out as fit: one more would be over)
  const oneMore = heavy.slice(20 - out.length - 1).map((m) => ({ id: m.id, ts: m.ts, mine: m.mine, text: m.text, tag: m.tag }));
  assert.ok(new TextEncoder().encode(JSON.stringify(oneMore)).length > 48000);
});

test("forReport: bytes counted as UTF-8 — not characters", () => {
  // 4-byte characters: a character count would let twice the bytes through
  const emoji = Array.from({ length: 20 }, (_, i) => tagged(i + 1, false, "😀".repeat(160)));
  const out = S.forReport([emoji], 20, 6000);
  assert.ok(new TextEncoder().encode(JSON.stringify(out)).length <= 6000);
  assert.ok(JSON.stringify(out).length <= 6000);
});

test("forReport: nothing marked, or nothing at all — an empty chat", () => {
  assert.deepEqual(S.forReport([[msg(1), msg(2)]], 20, 48000), []);
  assert.deepEqual(S.forReport([[], undefined], 20, 48000), []);
});

// (round 6) the app before the marks reads a copy this one saved — a
// rollback, an old tab: every message still there for it (it kept only
// four-field rows: five-field ones were dropped, then the copy saved over)
test("the mark: a copy saved with marks still reads whole in the app before them", () => {
  const st = memory();
  S.save(st, 7, 42, 0, [tagged(1), tagged(2, true), msg(3)]);
  const v = JSON.parse(st.getItem(S.key(7, 42)));
  // the old reader, as it was: rows of exactly four
  const old = v.m.filter((r) => Array.isArray(r) && r.length === 4).map(([id]) => id);
  assert.deepEqual(old, [1, 2, 3]);
  // and this app reads its marks back
  assert.deepEqual(
    S.read(st, 7, 42).msgs.map((m) => m.tag ?? null),
    ["T1", "T2", null]
  );
});
