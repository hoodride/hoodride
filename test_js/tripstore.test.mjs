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

// (step 4, owner 2026-12-06) 💬 Text: the phone's messages app, the number in
test("smsHref: the + and the digits only", () => {
  assert.equal(S.smsHref("+1 (555) 010-2000"), "sms:+15550102000");
  assert.equal(S.smsHref("555.010.2000"), "sms:5550102000");
  assert.equal(S.smsHref("javascript:alert(1)"), null);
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
  S.update(s, 1, ride(1), { name: "Dee", car: "Blue Honda Civic", car_parts: { color: "Blue", make: "Honda", model: "Civic", x: 1 }, payments: ["Cash", "Venmo"] }, 5000);
  S.update(s, 1, ride(1), { phone: "+1 555 010 2000" }, 9000);
  assert.deepEqual(S.read(s, 1), [
    { ride: "r1", at: 1000, role: "rider", peer: 2, name: "Dee", photo: null, car: "Blue Honda Civic", car_parts: { color: "Blue", make: "Honda", model: "Civic" }, payments: ["Cash", "Venmo"], phone: "+1 555 010 2000", pickup: null, dest: null, price: null },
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

// ---- the ride's places (step 4, owner 2026-12-06): kept by BOTH phones,
// everything the rider set — the typed words, the exact pin if she picked
// one, where she was at Send for "Current location" (not a pin) ----

test("a ride's places, as the rider set them", () => {
  const exact = {
    pickup: { lat: 40.75, lng: -73.99, chosen: true },
    dest: { lat: 40.78, lng: -73.97 },
    pickup_text: "12 Elm St, side door",
    dest_text: "Riverside Mall",
  };
  assert.deepEqual(S.placesOf(exact), {
    pickup: { text: "12 Elm St, side door", lat: 40.75, lng: -73.99, pin: true },
    dest: { text: "Riverside Mall", lat: 40.78, lng: -73.97, pin: true },
  });
  // "Current location": where she was when she sent the request — a live
  // reading sent with it, given the driver only on Accept (owner,
  // 2026-12-07): its point kept, NOT a pin (never offered as one); a
  // destination typed only: its words
  assert.deepEqual(S.placesOf({ pickup: { lat: 40.7, lng: -74, chosen: false, live: true }, dest: null, pickup_text: "side door", dest_text: "Pier 9" }), {
    pickup: { text: "side door", lat: 40.7, lng: -74, pin: false },
    dest: { text: "Pier 9", lat: null, lng: null, pin: false },
  });
  assert.deepEqual(S.placesOf({ pickup: { lat: 40.7, lng: -74, chosen: false, live: true }, dest: null, pickup_text: null, dest_text: "Pier 9" }).pickup, { text: "", lat: 40.7, lng: -74, pin: false }, "no words: its point all the same");
  // …but only a LIVE one: an older app sent her block's middle — not where
  // she was (no point kept; her words, if any)
  assert.deepEqual(S.placesOf({ pickup: { lat: 40.7, lng: -74, chosen: false, live: false }, dest: null, pickup_text: "side door", dest_text: "Pier 9" }).pickup, { text: "side door", lat: null, lng: null, pin: false }, "her block's middle: not kept");
  assert.deepEqual(S.placesOf({ pickup: { lat: 40.7, lng: -74, chosen: false }, dest: null, pickup_text: null, dest_text: "Pier 9" }).pickup, null, "no mark, no words: none");
  // no trip (a request from before details): none
  assert.deepEqual(S.placesOf(null), { pickup: null, dest: null });
});

test("kept with the trip; what isn't a place is dropped", () => {
  const s = memory();
  const good = { text: "Riverside Mall", lat: 40.78, lng: -73.97, pin: true };
  S.update(s, 1, ride(1), { role: "driver", peer: 2, pickup: good, dest: { text: "x".repeat(300), lat: 91, lng: 0, pin: true } }, 1000);
  const [t] = S.read(s, 1);
  assert.deepEqual(t.pickup, good);
  assert.deepEqual(t.dest, { text: "x".repeat(200), lat: null, lng: null, pin: false }, "words cut to 200, a point off the globe dropped");
  S.update(s, 1, ride(2), { role: "rider", peer: 3, pickup: { text: "", lat: null, lng: null, pin: false }, dest: "nope" }, 2000);
  assert.deepEqual([S.read(s, 1)[0].pickup, S.read(s, 1)[0].dest], [null, null], "nothing in it: none");
});

test("recent places: her rides as a rider, newest first, no repeats, three", () => {
  const P = (text, lat, pin = true) => ({ text, lat, lng: -73.9, pin });
  const trips = [
    { role: "rider", at: 9, pickup: P("Home", 40.1), dest: P("Gym", 40.2) },
    { role: "driver", at: 8, pickup: P("Someone's door", 40.9), dest: P("Their work", 40.8) },
    { role: "rider", at: 7, pickup: P("Home", 40.1), dest: P("Mall", 40.3) },
    { role: "rider", at: 6, pickup: { text: "", lat: 40.4, lng: -73.9, pin: false }, dest: P("Park", 40.5) },
    { role: "rider", at: 5, pickup: P("", 40.6), dest: P("Airport", 40.7) },
  ];
  const r = S.recentPlaces(trips, 3);
  assert.deepEqual(r.map((p) => p.text), ["Home", "Gym", "Mall"], "newest first (a trip's pickup, then its destination); a driver's never; Home once");
  // "Current location" (no words, no pin) is never offered; a pin with no
  // words is — the day it was set with it
  const all = S.recentPlaces(trips, 10).map((p) => [p.text, p.pin, p.at]);
  assert.deepEqual(all, [["Home", true, 9], ["Gym", true, 9], ["Mall", true, 7], ["Park", true, 6], ["", true, 5], ["Airport", true, 5]]);
});

// a kept point is never wiped by a later write of the ride's places (the
// trip again, at a reload: words only, or none)
test("a kept point: never wiped by a later write", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "driver", peer: 2, pickup: { text: "", lat: 40.7512, lng: -73.9877, pin: false }, dest: { text: "Pier 9", lat: null, lng: null, pin: false } }, 1000);
  S.update(s, 1, ride(1), { pickup: null, name: "Ria" }, 5000);
  assert.deepEqual(S.read(s, 1)[0].pickup, { text: "", lat: 40.7512, lng: -73.9877, pin: false }, "the trip written again: the point stays");
  S.update(s, 1, ride(1), { pickup: { text: "side door", lat: null, lng: null, pin: false } }, 6000);
  assert.deepEqual(S.read(s, 1)[0].pickup, { text: "side door", lat: 40.7512, lng: -73.9877, pin: false }, "words added: the point stays");
});

// the ride's price (owner, 2026-12-07): kept by both phones as the request
// set it — a number, 0 a free ride; an older trip (none kept): no line
test("the ride's price: kept, never wiped by a later write; none on an older trip", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "rider", peer: 2, price: 10 }, 1000);
  assert.equal(S.read(s, 1)[0].price, 10);
  S.update(s, 1, ride(1), { name: "Dan" }, 2000);
  assert.equal(S.read(s, 1)[0].price, 10, "written again without it: kept");
  S.update(s, 1, ride(2), { role: "driver", peer: 3, price: 0 }, 3000);
  assert.equal(S.read(s, 1).find((x) => x.ride === ride(2)).price, 0, "a free ride: 0");
  S.update(s, 1, ride(3), { role: "rider", peer: 4 }, 4000);
  assert.equal(S.read(s, 1).find((x) => x.ride === ride(3)).price, null, "an older trip: none");
  for (const bad of [-1, "10", NaN, Infinity, 1e9]) {
    S.update(s, 1, ride(4), { role: "rider", peer: 5, price: bad }, 5000);
    assert.equal(S.read(s, 1).find((x) => x.ride === ride(4)).price, null, String(bad));
  }
});

// ---------- saved places (owner, 2026-12-08) ----------
// Home, Work and your own — up to 10 in all — on this phone only, per
// account, gone at sign-out with your trips. A place: its kind (home, work,
// own), its name (your own's — Home and Work have none of their own), the
// address as typed, and a pin if you picked one
// (round SE review) a name or address cut at its limit: never through an
// emoji — half of one showed as a broken symbol
test("saved places: cut at the limit by whole characters, never half an emoji", () => {
  const s = memory();
  const name = "x".repeat(39) + "😀"; // 41 UTF-16 units: the emoji doesn't fit in 40
  assert.ok(S.savePlace(s, 1, { kind: "own", name, text: "a".repeat(199) + "👨‍👩‍👧" }).ok);
  const [p] = S.readPlaces(s, 1);
  assert.equal(p.name, "x".repeat(39));
  assert.equal(p.text, "a".repeat(199));
  assert.ok(!/[\uD800-\uDFFF]/.test(p.name + p.text), "no lone half of a character");
});

test("saved places: Home, Work and your own — up to 10, per account, gone at sign-out", () => {
  const s = memory();
  assert.deepEqual(S.readPlaces(s, 1), [], "none yet");
  const home = S.savePlace(s, 1, { kind: "home", text: "12 Elm St", lat: 40.71, lng: -74.0, pin: true });
  assert.ok(home.ok);
  const work = S.savePlace(s, 1, { kind: "work", text: "Pier 9", lat: null, lng: null, pin: false });
  assert.ok(work.ok);
  assert.ok(S.savePlace(s, 1, { kind: "own", name: "Mom's", text: "4 Oak Ave" }).ok);
  // Home and Work first, then your own, oldest first
  assert.deepEqual(S.readPlaces(s, 1).map((p) => [p.kind, p.name, p.text, p.pin]), [
    ["home", "", "12 Elm St", true],
    ["work", "", "Pier 9", false],
    ["own", "Mom's", "4 Oak Ave", false],
  ]);
  // a second Home replaces the first (one each)
  S.savePlace(s, 1, { kind: "home", text: "15 Elm St" });
  assert.deepEqual(S.readPlaces(s, 1).filter((p) => p.kind === "home").map((p) => p.text), ["15 Elm St"]);
  // edited by its id
  const mom = S.readPlaces(s, 1).find((p) => p.name === "Mom's");
  assert.ok(S.savePlace(s, 1, { id: mom.id, kind: "own", name: "Mom", text: "4 Oak Avenue" }).ok);
  assert.deepEqual(S.readPlaces(s, 1).filter((p) => p.kind === "own").map((p) => [p.name, p.text]), [["Mom", "4 Oak Avenue"]]);
  // up to 10 in all: the 11th refused
  for (let i = 0; i < 7; i++) assert.ok(S.savePlace(s, 1, { kind: "own", name: "P" + i, text: "addr " + i }).ok, "place " + i);
  assert.equal(S.readPlaces(s, 1).length, 10);
  assert.deepEqual(S.savePlace(s, 1, { kind: "own", name: "Eleventh", text: "x" }), { ok: false, error: "full" });
  // …but editing one still works at 10
  assert.ok(S.savePlace(s, 1, { id: mom.id, kind: "own", name: "Mom", text: "5 Oak Avenue" }).ok);
  // nothing to save: refused (no words and no pin); your own needs a name
  assert.deepEqual(S.savePlace(s, 2, { kind: "own", name: "X", text: "  " }), { ok: false, error: "empty" });
  assert.deepEqual(S.savePlace(s, 2, { kind: "own", name: " ", text: "somewhere" }), { ok: false, error: "name" });
  // removed by its id
  S.removePlace(s, 1, mom.id);
  assert.equal(S.readPlaces(s, 1).length, 9);
  // per account; gone at sign-out with the trips
  assert.deepEqual(S.readPlaces(s, 2), []);
  S.forgetAccount(s, 1);
  assert.deepEqual(S.readPlaces(s, 1), []);
});

// (owner, 2027-01-01: "anything else with the same bug?") the car was kept
// as the words of the day — "Gray Honda Civic" in Spanish too
test("the car's parts: kept beside its words; an older trip, or anything odd: none", () => {
  const s = memory();
  S.update(s, 1, ride(1), { role: "rider", peer: 2, car: "Blue Honda Civic" }, 1000);
  assert.equal(S.read(s, 1)[0].car_parts, null);
  for (const odd of ["Blue", 7, [], { color: "Blue" }, { color: 1, make: "Honda", model: "Civic" }, { color: "Blue", make: "H".repeat(200), model: "" }]) {
    S.update(s, 1, ride(1), { car_parts: odd }, 2000);
    assert.equal(S.read(s, 1)[0].car_parts, null, JSON.stringify(odd));
  }
  assert.equal(S.read(s, 1)[0].car, "Blue Honda Civic");
});
