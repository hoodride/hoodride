// Node tests for priv/static/session.js — the device you chose last wins.
// A connect is a CHOICE (takes over) only while the tab has no stamp yet:
// a page load, a refresh, "Use here". Once the server gave the tab its
// stamp, every later connect is automatic and carries it: it gets in only
// if no newer choice exists. Our silent update reload is never a choice:
// it hands the old stamp to the reloaded page through a one-time note.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { connectParams, noteQuietReload, takeQuietReload, noteTrip, takeTrip, noteDrafts, takeDrafts, noteOpenChat, takeOpenChat } = require("../priv/static/session.js");

// a stand-in for window.sessionStorage
function storage() {
  const m = new Map();
  return {
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => m.set(k, String(v)),
    removeItem: (k) => m.delete(k),
    size: () => m.size,
  };
}

test("a page load (no stamp yet) is a choice: it takes over", () => {
  assert.deepEqual(connectParams(null), { takeover: "true" });
});

test("once the tab has its stamp, a reconnect is automatic and carries it", () => {
  assert.deepEqual(connectParams(1792937109245123), {
    stamp: "1792937109245123",
    takeover: "false",
  });
});

test("a quiet update reload hands the old stamp over: no takeover", () => {
  const s = storage();
  noteQuietReload(s, 1792937109245123);
  const stamp = takeQuietReload(s);
  assert.equal(stamp, 1792937109245123);
  assert.equal(connectParams(stamp).takeover, "false");
});

test("the note is read ONCE: the page after it (a refresh) is a choice again", () => {
  const s = storage();
  noteQuietReload(s, 77);
  takeQuietReload(s);
  assert.equal(takeQuietReload(s), null);
  assert.equal(s.size(), 0, "nothing left behind (a duplicated tab copies this storage)");
  assert.deepEqual(connectParams(takeQuietReload(s)), { takeover: "true" });
});

test("a quiet reload before the tab ever got a stamp is a plain page load", () => {
  const s = storage();
  noteQuietReload(s, null);
  assert.equal(s.size(), 0, "nothing noted");
  assert.equal(takeQuietReload(s), null);
});

test("storage that throws (private mode, blocked) never breaks the app", () => {
  const broken = {
    getItem() { throw new Error("blocked"); },
    setItem() { throw new Error("blocked"); },
    removeItem() { throw new Error("blocked"); },
  };
  assert.doesNotThrow(() => noteQuietReload(broken, 5));
  assert.equal(takeQuietReload(broken), null);
  assert.equal(takeQuietReload(undefined), null);
});

test("a note that isn't a stamp is ignored", () => {
  for (const junk of ["", "abc", "-4", "1e3", "12.5"]) {
    const s = storage();
    s.setItem("hoodride_quiet_reload_stamp", junk);
    assert.equal(takeQuietReload(s), null, `note ${JSON.stringify(junk)}`);
  }
});

// Sign-in: the Google button used to call /api/dev_login and, when that
// failed (prod), silently enter a FAKE demo profile — nobody could really
// sign in. Now: this machine (where dev_login works) uses dev_login;
// anywhere else goes to Google.
test("sign-in goes to Google anywhere but this machine", () => {
  const { loginRoute } = require("../priv/static/session.js");
  for (const h of ["localhost", "127.0.0.1", "[::1]"]) assert.equal(loginRoute(h), "dev", h);
  for (const h of ["hoodride.app", "192.168.1.20", "abc.trycloudflare.com", "localhost.evil.com"])
    assert.equal(loginRoute(h), "google", h);
});

// (owner, 2026-12-06, "C") back from Settings after "blocked", the page
// reloads to take the new "allow" — her kept trip (memory only) went with
// it. Handed across that one reload in this tab, read and deleted the
// moment the page starts: never kept, never read twice
const TRIP = {
  pickup: { lat: 40.75, lng: -73.99, spot: "892a100d2c3ffff" },
  dest: null,
  values: { "req-pickup-text": "side door", "req-dest-text": "Riverside Mall", "req-note": "2 bags", "req-amount": "10" },
};

// (round AL review, 2026-12-06) each hand-over carries the account it
// came from: restored only into that account (a second tab signed in as
// someone else, the reload landed there with the first's trip and text);
// none without an account (signed out, the demo)
test("her kept trip crosses the app's own reload once, with its account — then gone", () => {
  const st = storage();
  noteTrip(st, TRIP, 77);
  assert.deepEqual(takeTrip(st), { owner: 77, trip: TRIP });
  assert.equal(st.size(), 0, "deleted the moment it's read");
  assert.equal(takeTrip(st), null, "a later load: nothing");
  noteTrip(st, TRIP, null);
  assert.equal(st.size(), 0, "no account: nothing noted");
});

test("no trip, or one that isn't one: nothing handed over", () => {
  const st = storage();
  noteTrip(st, null, 77);
  assert.equal(st.size(), 0);
  const ok = { owner: 77, trip: TRIP };
  for (const bad of ["{", "[]", JSON.stringify({ owner: 77, trip: { values: {} } }), JSON.stringify({ owner: 77, trip: { ...TRIP, values: { "req-note": 5 } } }), JSON.stringify({ owner: 77, trip: { ...TRIP, pickup: { lat: "x" } } }), JSON.stringify({ owner: 77, trip: { ...TRIP, values: { ...TRIP.values, extra: "x" } } }), JSON.stringify({ ...ok, owner: "77" }), JSON.stringify({ ...ok, owner: 0 }), JSON.stringify({ trip: TRIP }), JSON.stringify(TRIP)]) {
    st.setItem("hoodride_trip_across_reload", bad);
    assert.equal(takeTrip(st), null, bad);
    assert.equal(st.size(), 0, "a bad one deleted too");
  }
});

test("storage blocked: no trip, no throw", () => {
  const blocked = { getItem() { throw new Error("no"); }, setItem() { throw new Error("no"); }, removeItem() { throw new Error("no"); } };
  noteTrip(blocked, TRIP, 77);
  assert.equal(takeTrip(blocked), null);
  assert.equal(takeTrip(undefined), null);
});

// (round AJ2 review, 2026-12-06) unsent chat text across the app's own
// reloads (new Terms: she can't send it before agreeing): by the person —
// their name with it (a first message: the chat only on her phone, the
// person unknown after the reload until named — round AL), whether the
// server had the chat — read once, then gone
const D = { 12345: { text: "be there in 5", name: "Dan", server: true }, 678: { text: "are you free?", name: "Eve", server: false } };
test("unsent chat text crosses the app's own reload once, with its account — then gone", () => {
  const st = storage();
  noteDrafts(st, D, 77);
  assert.deepEqual(takeDrafts(st), { owner: 77, drafts: D });
  assert.equal(st.size(), 0, "deleted the moment it's read");
  assert.deepEqual(takeDrafts(st), { owner: null, drafts: {} }, "a later load: nothing");
  noteDrafts(st, D, null);
  assert.equal(st.size(), 0, "no account: nothing noted");
});

test("no text, or what isn't a draft: nothing handed over", () => {
  const st = storage();
  noteDrafts(st, {}, 77);
  assert.equal(st.size(), 0, "nothing typed: nothing noted");
  const none = { owner: null, drafts: {} };
  for (const bad of ["{", "[]", "5", JSON.stringify({ owner: 77, drafts: [] }), JSON.stringify({ owner: "x", drafts: D }), JSON.stringify({ drafts: D })]) {
    st.setItem("hoodride_drafts_across_reload", bad);
    assert.deepEqual(takeDrafts(st), none, bad);
    assert.equal(st.size(), 0, "a bad one deleted too");
  }
  // the good kept, the bad left out
  st.setItem("hoodride_drafts_across_reload", JSON.stringify({ owner: 77, drafts: { 1: { text: "keep", name: "Kim", server: false }, nope: { text: "x", name: "y", server: false }, 2: { text: 7 }, 3: { text: "a".repeat(10001), name: "z", server: true }, 4: { text: "no name", server: true }, 5: { text: "x", name: "n".repeat(201), server: true } } }));
  assert.deepEqual(takeDrafts(st), { owner: 77, drafts: { 1: { text: "keep", name: "Kim", server: false } } });
  const blocked = { getItem() { throw new Error("no"); }, setItem() { throw new Error("no"); }, removeItem() { throw new Error("no"); } };
  noteDrafts(blocked, D, 77);
  assert.deepEqual(takeDrafts(blocked), none);
});

// (later list #15, 2026-12-10) the chat on screen crosses the same reloads:
// the person's id or "list" — read once, then gone
test("the chat on screen crosses the app's own reload once, with its account — then gone", () => {
  const st = storage();
  noteOpenChat(st, 12345, 77);
  assert.deepEqual(takeOpenChat(st), { owner: 77, open: 12345 });
  assert.equal(st.size(), 0, "deleted the moment it's read");
  assert.deepEqual(takeOpenChat(st), { owner: null, open: null }, "a later load: nothing");
  noteOpenChat(st, "list", 77);
  assert.deepEqual(takeOpenChat(st), { owner: 77, open: "list" });
  noteOpenChat(st, 12345, null);
  assert.equal(st.size(), 0, "no account: nothing noted");
});

test("no chat, or what isn't one: nothing handed over", () => {
  const st = storage();
  for (const bad of [null, undefined, 0, -3, 1.5, "12", "lists", {}]) {
    noteOpenChat(st, bad, 77);
    assert.equal(st.size(), 0, `not noted: ${JSON.stringify(bad)}`);
  }
  const none = { owner: null, open: null };
  for (const bad of ["{", "[]", "5", JSON.stringify({ owner: 77, open: "x" }), JSON.stringify({ owner: "x", open: 5 }), JSON.stringify({ open: 5 })]) {
    st.setItem("hoodride_chat_open_across_reload", bad);
    assert.deepEqual(takeOpenChat(st), none, bad);
    assert.equal(st.size(), 0, "a bad one deleted too");
  }
  const blocked = { getItem() { throw new Error("no"); }, setItem() { throw new Error("no"); }, removeItem() { throw new Error("no"); } };
  noteOpenChat(blocked, 5, 77);
  assert.deepEqual(takeOpenChat(blocked), none);
});
