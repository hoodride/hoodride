// Node tests for priv/static/tripstore.js — trips and your own phone number,
// kept on this phone only (owner, 2026-12-03): the number is sent to your
// ride partner at ride start and kept in their trips until they sign out.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const S = require("../priv/static/tripstore.js");

function memory(limit = Infinity) {
  const m = new Map();
  const size = () => [...m.values()].reduce((n, v) => n + v.length, 0);
  return {
    m,
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => {
      const old = m.get(k);
      m.set(k, String(v));
      if (size() > limit) {
        if (old == null) m.delete(k);
        else m.set(k, old);
        throw new Error("QuotaExceededError");
      }
    },
    removeItem: (k) => m.delete(k),
    key: (i) => [...m.keys()][i] ?? null,
    get length() {
      return m.size;
    },
  };
}

const ride = (n) => `r${n}`;

// ---- the number ----

test("cleanPhone: digits, a leading +, spaces ( ) - . — at least 4 digits, at most 32 characters", () => {
  assert.equal(S.cleanPhone("  +1 (555) 010-2000 "), "+1 (555) 010-2000");
  assert.equal(S.cleanPhone("555.010.2000"), "555.010.2000");
  assert.equal(S.cleanPhone("+44  20   7946 0000"), "+44 20 7946 0000");
  // (owner, 2026-12-03) Niue's landlines are 4 digits; no digit maximum —
  // a long number written with its 00 / 011 exit code counts those too
  assert.equal(S.cleanPhone("4747"), "4747");
  assert.equal(S.cleanPhone("00 49 30 1234 5678 9012"), "00 49 30 1234 5678 9012");
  assert.equal(S.cleanPhone("1".repeat(32)), "1".repeat(32));
  for (const bad of ["", "   ", "123", "1".repeat(33), "555-CALL-NOW", "1+5550102000", "++15550102000", "call me", "<b>5550102000</b>", null, 5550102000])
    assert.equal(S.cleanPhone(bad), null, String(bad));
});

test("telHref: the + and the digits only", () => {
  assert.equal(S.telHref("+1 (555) 010-2000"), "tel:+15550102000");
  assert.equal(S.telHref("555.010.2000"), "tel:5550102000");
  assert.equal(S.telHref("javascript:alert(1)"), null);
});

test("the number: per account; empty removes it; a bad one isn't saved", () => {
  const s = memory();
  assert.equal(S.readPhone(s, 7), null);
  assert.equal(S.savePhone(s, 7, "+1 555 010 2000"), true);
  assert.equal(S.readPhone(s, 7), "+1 555 010 2000");
  assert.equal(S.readPhone(s, 8), null, "another account's isn't yours");
  assert.equal(S.savePhone(s, 7, "nope"), false);
  assert.equal(S.readPhone(s, 7), "+1 555 010 2000", "a bad one leaves the old");
  assert.equal(S.savePhone(s, 7, ""), true);
  assert.equal(S.readPhone(s, 7), null);
});

// ---- trips ----

test("a trip: written at the ride's start, filled in later — its time stays the first", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "rider", peer: 2, name: "Neighbor" }, 1000);
  S.update(s, 1, ride(1), { name: "Dee", car: "Blue Honda Civic", payments: ["Cash", "Venmo"] }, 5000);
  S.update(s, 1, ride(1), { phone: "+1 555 010 2000" }, 9000);
  assert.deepEqual(S.read(s, 1), [
    { ride: "r1", at: 1000, role: "rider", peer: 2, name: "Dee", photo: null, car: "Blue Honda Civic", payments: ["Cash", "Venmo"], phone: "+1 555 010 2000" },
  ]);
});

test("newest first; a reload's second write of the same ride is one trip", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "rider", peer: 2 }, 1000);
  S.update(s, 1, ride(2), { role: "driver", peer: 3 }, 2000);
  S.update(s, 1, ride(1), { role: "rider", peer: 2 }, 3000);
  assert.deepEqual(S.read(s, 1).map((t) => t.ride), ["r2", "r1"]);
});

test("a number that isn't one is never kept", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "rider", peer: 2, phone: "<script>" }, 1000);
  assert.equal(S.read(s, 1)[0].phone, null);
});

test("no fixed count — up to the ceiling, the oldest go past it", () => {
  const s = memory();
  for (let i = 0; i < S.MAX + 5; i++) S.update(s, 1, ride(i), { role: "rider", peer: 2 }, i);
  const kept = S.read(s, 1);
  assert.equal(kept.length, S.MAX);
  assert.equal(kept[0].ride, ride(S.MAX + 4), "the newest kept");
  assert.equal(kept[kept.length - 1].ride, ride(5), "the oldest five gone");
});

test("storage full: the oldest go until the new trip fits", () => {
  const s = memory(4000);
  for (let i = 0; i < 60; i++) S.update(s, 1, ride(i), { role: "rider", peer: 2, name: "Someone" }, i);
  const kept = S.read(s, 1);
  assert.ok(kept.length > 5 && kept.length < 60, `kept ${kept.length}`);
  assert.equal(kept[0].ride, "r59", "the newest is there");
});

test("a broken copy reads as none; storage that throws breaks nothing", () => {
  const s = memory();
  s.setItem("hoodride_trips_1", "{not json");
  assert.deepEqual(S.read(s, 1), []);
  const bad = { getItem() { throw new Error("blocked"); }, setItem() { throw new Error("blocked"); }, removeItem() { throw new Error("blocked"); }, key: () => null, length: 0 };
  assert.deepEqual(S.read(bad, 1), []);
  assert.equal(S.update(bad, 1, ride(1), { role: "rider", peer: 2 }), false);
  assert.equal(S.readPhone(bad, 1), null);
  assert.equal(S.savePhone(bad, 1, "5550102000"), false);
  S.forgetAccount(bad, 1);
  S.forgetAll(bad);
});

test("sign-out: this account's trips and number go — another account's stay", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "rider", peer: 2 });
  S.savePhone(s, 1, "5550102000");
  S.update(s, 9, ride(2), { role: "rider", peer: 2 });
  S.savePhone(s, 9, "5550109999");
  s.setItem("hoodride_chat_1_2", "kept");
  S.forgetAccount(s, 1);
  assert.deepEqual(S.read(s, 1), []);
  assert.equal(S.readPhone(s, 1), null);
  assert.equal(S.read(s, 9).length, 1);
  assert.equal(S.readPhone(s, 9), "5550109999");
  assert.equal(s.getItem("hoodride_chat_1_2"), "kept", "not other stores'");
});

test("a sign-in found over: every account's go", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "rider", peer: 2 });
  S.savePhone(s, 9, "5550109999");
  s.setItem("hoodride_view_1", "kept");
  S.forgetAll(s);
  assert.deepEqual([...s.m.keys()], ["hoodride_view_1"]);
});

// (review round 2, 2026-12-03) a number copied from Contacts on a Mac comes
// wrapped in invisible direction marks (U+202D … U+202C): still a number
test("cleanPhone: invisible formatting marks around a pasted number are taken out", () => {
  assert.equal(S.cleanPhone("\u202D+1 (555) 010-2000\u202C"), "+1 (555) 010-2000");
  assert.equal(S.cleanPhone("\u200E555 010 2000"), "555 010 2000");
});

// (owner, 2026-12-03) drivers are asked for their number once, after their
// first Go online — Add or Skip, remembered per account on this phone,
// gone with the rest at sign-out
test("asked for the number: remembered per account, wiped at sign-out", () => {
  const s = memory();
  assert.equal(S.askedPhone(s, 1), false);
  S.markAskedPhone(s, 1);
  assert.equal(S.askedPhone(s, 1), true);
  assert.equal(S.askedPhone(s, 2), false, "another account's isn't yours");
  S.forgetAccount(s, 1);
  assert.equal(S.askedPhone(s, 1), false);
  S.markAskedPhone(s, 3);
  S.forgetAll(s);
  assert.equal(S.askedPhone(s, 3), false);
  // storage blocked: never asked as far as it knows — and nothing breaks
  const bad = { getItem() { throw new Error("blocked"); }, setItem() { throw new Error("blocked"); }, removeItem() {}, key: () => null, length: 0 };
  assert.equal(S.askedPhone(bad, 1), false);
  S.markAskedPhone(bad, 1);
});
