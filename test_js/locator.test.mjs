// Node tests for priv/static/locator.js — when location is asked for, when
// GPS runs, and what each reading and error does — against a fake GPS, a
// fake permission and a fake clock. These are the Chrome checks of the
// location build, made permanent.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const h3 = require("../priv/static/h3-js.umd.js");
const rules = require("../priv/static/sendfilter.js");
const { create, WATCH_OPTIONS } = require("../priv/static/locator.js");

const HERE = { lat: 40.7154, lng: -74.0086 };
const flush = () => new Promise((r) => setImmediate(r));

// a phone: GPS you can feed, a permission you can set, a clock you can move,
// and an app that records what it was told
function phone({ perm = "prompt", mode = "rider", platform = "android", appleLocation = false, saidNo } = {}) {
  const t = { now: 1_000_000, perm };
  const watches = new Map();
  const lookups = [];
  let nextId = 0;
  const geolocation = {
    watchPosition(ok, err, opts) {
      watches.set(++nextId, { ok, err, opts });
      return nextId;
    },
    clearWatch: (id) => watches.delete(id),
    getCurrentPosition: (ok, err, opts) => lookups.push({ ok, err, opts }),
  };
  const st = { mode, online: false, ride: null, handRaised: false, typing: false };
  // the locator's timers: fired only when a test says so
  const timers = [];
  const log = [];
  const app = {
    state: () => st,
    onReading: (pos, how) => log.push(["reading", pos, how]),
    onGood: (pos) => log.push(["good", pos]),
    onTrustLost: () => log.push(["trustLost"]),
    setOnline: (on) => {
      st.online = on;
      log.push(["setOnline", on]);
    },
    setHand: (up) => {
      st.handRaised = up;
      log.push(["setHand", up]);
    },
    message: (text) => log.push(["message", text]),
    redrawBanner: () => log.push(["redraw"]),
    refresh: () => log.push(["refresh"]),
    showShare: (text) => log.push(["share", text]),
    hideShare: () => log.push(["hideShare"]),
    reload: () => log.push(["reload"]),
    typing: () => st.typing,
    tapAnswered: () => log.push(["tapAnswered"]),
  };
  const loc = create({
    geolocation,
    // "throws": a browser whose permission check fails; "hangs": one whose
    // check never answers at all (reported on some iPhones)
    queryPermission: async () => {
      if (t.perm === "throws") throw new TypeError("permissions.query is not supported");
      if (t.perm === "hangs") return new Promise(() => {});
      return t.perm;
    },
    setTimer: (fn, ms) => timers.push({ fn, ms }),
    clearTimer: () => {},
    now: () => t.now,
    h3,
    rules,
    platform,
    appleLocation,
    standalone: false,
    ...(saidNo ? { saidNo } : {}),
    app,
  });
  // (stamp: the reading's own time — the phone's; none: not given)
  const reading = (accuracy, at = HERE, stamp) => ({ coords: { latitude: at.lat, longitude: at.lng, accuracy }, ...(stamp === undefined ? {} : { timestamp: stamp }) });
  return {
    t,
    st,
    log,
    loc,
    timers,
    fireTimers: () => timers.splice(0).forEach((x) => x.fn()),
    watches,
    lookups,
    // feed every live watch a reading / an error
    fix: (accuracy, at, stamp) => [...watches.values()].forEach((w) => w.ok(reading(accuracy, at, stamp))),
    fail: (code) => [...watches.values()].forEach((w) => w.err({ code })),
    reading,
    did: (kind) => log.filter((e) => e[0] === kind),
    last: () => log.at(-1),
  };
}

test("opening the app asks nothing; a returning user who allowed it is centred quietly", async () => {
  const p = phone({ perm: "prompt" });
  await p.loc.start();
  assert.equal(p.watches.size + p.lookups.length, 0, "no prompt on open");
  const q = phone({ perm: "granted" });
  await q.loc.start();
  assert.equal(q.lookups.length, 1, "one quiet lookup");
  q.lookups[0].err({ code: 1 }); // e.g. blocked since: nobody tapped anything
  assert.equal(q.did("message").length, 0, "a quiet lookup never complains");
});

test("GO ONLINE waits for a GOOD reading: coarse ones only move the dot", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  assert.equal(p.loc.pending.online, true);
  assert.equal(p.watches.size, 1);
  assert.deepEqual([...p.watches.values()][0].opts, WATCH_OPTIONS);
  assert.equal(WATCH_OPTIONS.enableHighAccuracy, true);
  p.fix(5000);
  p.fix(600);
  assert.equal(p.did("reading").length, 2, "the dot moves");
  assert.equal(p.did("good").length, 0, "nothing trusted");
  assert.equal(p.st.online, false);
  p.fix(12);
  assert.equal(p.did("good").length, 1);
  assert.deepEqual(p.did("setOnline"), [["setOnline", true]], "online once");
  assert.equal(p.loc.pending.online, false);
});

test("the first reading shows the dot; ◎ before any reading centres when it arrives", () => {
  const p = phone();
  assert.equal(p.loc.tapLocate(), false, "nothing to centre on yet");
  assert.equal(p.lookups.length, 1);
  assert.equal(p.lookups[0].opts.enableHighAccuracy, false, "◎ needs no high accuracy");
  p.lookups[0].ok(p.reading(30));
  assert.deepEqual(p.did("reading")[0][2], { first: true, centre: true });
  assert.equal(p.loc.tapLocate(), true, "now it centres at once");
  p.lookups[1].ok(p.reading(30));
  assert.deepEqual(p.did("reading")[1][2], { first: false, centre: false });
});

test("a second tap cancels the wait, and GPS stops", async () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.loc.tapOnline();
  assert.equal(p.loc.pending.online, false);
  assert.equal(p.st.online, false);
  await p.loc.reconcile();
  assert.equal(p.watches.size, 0);
});

test("with a good LIVE reading the tap acts at once; a leftover reading doesn't count", async () => {
  const p = phone({ mode: "rider" });
  p.loc.tapHand();
  p.fix(10); // ✋ placed
  assert.equal(p.st.handRaised, true);
  await p.loc.reconcile(); // a placed ✋ needs no GPS
  assert.equal(p.watches.size, 0);
  assert.equal(p.loc.liveFix(), false, "that reading is from a stopped watch");
  p.st.mode = "driver";
  p.loc.tapOnline();
  assert.equal(p.st.online, false, "waits for a fresh reading");
  p.fix(10);
  assert.equal(p.st.online, true);
  assert.equal(p.loc.liveFix(), true);
  p.st.online = false;
  p.loc.tapOnline();
  assert.equal(p.st.online, true, "live reading: no wait");
  assert.equal(p.watches.size, 1, "and no second watch");
});

test("blocked while waiting: the wait is cancelled, GPS stops, the steps STAY on screen", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fail(1);
  assert.equal(p.loc.pending.online, false);
  assert.equal(p.watches.size, 0);
  assert.equal(p.loc.status, "denied");
  const i = p.log.findIndex((e) => e[0] === "message");
  assert.match(p.log[i][1], /can't get your location.*to drive/);
  assert.equal(p.log.slice(i).filter((e) => e[0] === "redraw").length, 0, "nothing drawn over it");
});

test("blocked mid-shift: trust revoked, GPS stops, and it doesn't restart by itself", async () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fix(10);
  p.fail(1);
  assert.equal(p.did("trustLost").length, 1);
  assert.equal(p.loc.liveFix(), false);
  assert.match(p.did("message")[0][1], /to drive/);
  p.t.perm = "denied";
  await p.loc.reconcile();
  assert.equal(p.watches.size, 0);
  assert.equal(p.did("message").length, 1, "said once");
  assert.match(p.loc.noFixBanner({ haveFix: false, mode: "driver", online: true }), /can't see you.*can't get your location/);
});

// Android Chrome with the PHONE's Location off: "denied" (1), its permission
// check "ask" or "blocked" meanwhile (Chromium). She turns Location on from
// the swipe-down panel — the page never hides, so no reload on return:
// once the check says "allowed", GPS restarts by itself (round AV4, 2026-12-07)
const settle = () => new Promise((r) => setImmediate(r));
async function phoneOffMidShift(permWhileOff) {
  const p = phone({ mode: "driver", perm: "granted" });
  p.loc.tapOnline();
  await settle();
  p.fix(10);
  assert.equal(p.st.online, true);
  p.t.perm = permWhileOff; // the phone's switch goes off
  p.fail(1);
  await settle();
  assert.equal(p.loc.status, "denied");
  assert.equal(p.watches.size, 0, "GPS stopped");
  return p;
}

test("the phone's Location back on: GPS restarts by itself — no tap, no reload", async () => {
  for (const permWhileOff of ["prompt", "denied"]) {
    const p = await phoneOffMidShift(permWhileOff);
    p.loc.tick();
    await settle();
    assert.equal(p.watches.size, 0, `still off (${permWhileOff}): nothing`);
    p.t.perm = "granted"; // switched back on
    p.loc.tick();
    await settle();
    await settle();
    assert.equal(p.watches.size, 1, `back on after ${permWhileOff}: GPS again`);
    assert.notEqual(p.loc.status, "denied");
    p.fix(10);
    assert.equal(p.loc.liveFix(), true, "riders can see him again");
    assert.equal(p.did("reload").length, 0, "no reload");
  }
});

test("'denied' while the check says allowed (iPhone's Safari Websites: Never): no retry loop", async () => {
  const p = await phoneOffMidShift("granted");
  for (let i = 0; i < 3; i++) {
    p.loc.tick();
    await settle();
  }
  assert.equal(p.watches.size, 0, "not restarted: it would only fail again");
  assert.equal(p.did("message").length, 1, "said once");
});

// …and when the CHECK says "denied" before any GPS ask (a reload mid-shift,
// a ride starting — Chrome: site allowed, phone's Location off, its "turn
// on location?" declined lately): the same restart once it says "allowed"
// (round AW1/AW2/AW4 review, 2026-12-07)
test("'denied' from the check alone (reload mid-shift), then allowed: GPS restarts by itself", async () => {
  const p = phone({ mode: "driver", perm: "denied" });
  p.st.online = true;
  await p.loc.resumeAtLoad();
  assert.equal(p.loc.status, "denied");
  assert.equal(p.watches.size, 0);
  p.loc.tick();
  await settle();
  assert.equal(p.watches.size, 0, "still denied: nothing");
  p.t.perm = "granted";
  p.loc.tick();
  await settle();
  await settle();
  assert.equal(p.watches.size, 1, "allowed now: GPS again");
});

// a hidden page gets no readings (Chrome, Safari, Firefox pause the watch):
// back after the phone was put away, the last one is from before — not
// "where you are now" until a new one comes (round AX2 review, 2026-12-07:
// Send sent a spot 500 m back as her exact pickup)
test("back from a hidden page: the reading before isn't live until a new one comes", async () => {
  const p = phone({ mode: "rider", perm: "granted" });
  p.st.reqGps = true; // the request form with "Current location"
  await p.loc.reconcile();
  assert.equal(p.watches.size, 1);
  p.fix(10);
  assert.equal(p.loc.liveFix(), true);
  p.t.now += 1000;
  p.loc.onHidden(); // phone locked, she walks
  p.t.now += 5 * 60_000;
  await p.loc.onVisible();
  assert.equal(p.loc.liveFix(), false, "the old reading isn't where she is now");
  assert.equal(p.watches.size, 1, "the same watch goes on");
  p.fix(10);
  assert.equal(p.loc.liveFix(), true, "a new reading: live again");
});

// …and the first reading after the return may be the phone's REMEMBERED one
// from before (iPhone: Core Location "sometimes returns cached events" —
// Apple): its own time says so — not live; a newer one is (round AY1/AY2/AY4
// review, 2026-12-07). Phone time against phone time: a wrong clock can't
// matter. Phones only: a computer that hasn't moved may only hand back the
// one it has (and it's true)
test("back from a hidden page: a remembered reading (its own time from before) isn't live", async () => {
  const p = phone({ mode: "rider", perm: "granted" });
  p.st.reqGps = true;
  await p.loc.reconcile();
  p.fix(10, HERE, 5_000);
  assert.equal(p.loc.liveFix(), true);
  p.t.now += 1000;
  p.loc.onHidden();
  p.t.now += 5 * 60_000;
  await p.loc.onVisible();
  const goods = p.did("good").length;
  p.fix(10, HERE, 5_000); // the same one, handed back
  assert.equal(p.loc.liveFix(), false, "remembered: not where she is now");
  assert.equal(p.did("good").length, goods, "not taken as where she is");
  p.fix(10, HERE, 4_000); // an even older one
  assert.equal(p.loc.liveFix(), false);
  p.fix(10, HERE, 305_000); // a new one
  assert.equal(p.loc.liveFix(), true, "a new reading: live");
  // a computer: the one it has, handed back, is still where it is
  const c = phone({ mode: "rider", perm: "granted", platform: "other" });
  c.st.reqGps = true;
  await c.loc.reconcile();
  c.fix(10, HERE, 5_000);
  c.loc.onHidden();
  c.t.now += 60_000;
  await c.loc.onVisible();
  c.fix(10, HERE, 5_000);
  assert.equal(c.loc.liveFix(), true, "a computer: taken (it hasn't moved)");
  // no time on a reading at all: taken as before
  const q = phone({ mode: "rider", perm: "granted" });
  q.st.reqGps = true;
  await q.loc.reconcile();
  q.fix(10);
  q.loc.onHidden();
  q.t.now += 60_000;
  await q.loc.onVisible();
  q.fix(10);
  assert.equal(q.loc.liveFix(), true, "no time given: a reading after the return counts");
});

// iPhone/iPad (Core Location): Apple — "the location manager object
// sometimes returns cached events … check the timestamp", its own sample
// throwing away events over 15 s old (Location and Maps Programming Guide:
// https://developer.apple.com/library/archive/documentation/UserExperience/Conceptual/LocationAwarenessPG/CoreLocation/CoreLocation.html).
// WebKit hands the reading's own time through (CLLocation.timestamp). So:
// a reading over 15 s old by its own time isn't where she is now — a form
// opened after unlocking, a reloaded page, back from hidden (round AZ2
// review, 2026-12-07; owner: Apple's rule)
test("iPhone/iPad: a reading over 15 s old by its own time isn't live — Apple's rule", async () => {
  for (const platform of ["ios", "other"]) {
    // (an iPad says it's a Mac: "other", told apart by its touchscreen)
    const p = phone({ mode: "rider", perm: "granted", platform, appleLocation: true });
    p.t.now = 10_000_000;
    p.st.reqGps = true; // the form opened after unlocking: GPS starts now
    await p.loc.reconcile();
    p.fix(10, HERE, p.t.now - 10 * 60_000); // remembered from 10 min ago
    assert.equal(p.loc.liveFix(), false, `${platform}: 10 min old — not live`);
    assert.equal(p.did("good").length, 0, "not taken as where she is");
    p.fix(10, HERE, p.t.now - 16_000);
    assert.equal(p.loc.liveFix(), false, "16 s old — not live");
    p.fix(10, HERE, p.t.now - 3_000);
    assert.equal(p.loc.liveFix(), true, "3 s old: live");
    // back from hidden: the one from before, handed back — old by now
    p.loc.onHidden();
    p.t.now += 5 * 60_000;
    await p.loc.onVisible();
    p.fix(10, HERE, p.t.now - 5 * 60_000 - 3_000);
    assert.equal(p.loc.liveFix(), false, "back: the one from before isn't live");
    p.fix(10, HERE, p.t.now);
    assert.equal(p.loc.liveFix(), true, "a new one: live");
  }
  // no time on the reading: taken as before; a time ahead of the clock: new
  const q = phone({ mode: "rider", perm: "granted", platform: "ios", appleLocation: true });
  q.st.reqGps = true;
  await q.loc.reconcile();
  q.fix(10);
  assert.equal(q.loc.liveFix(), true, "no time given: taken");
  q.t.now += 60_000;
  q.loc.onHidden();
  q.t.now += 60_000;
  await q.loc.onVisible();
  q.fix(10, HERE, q.t.now + 2_000);
  assert.equal(q.loc.liveFix(), true, "a time a little ahead: new");
});

// coming back to the app: the browser resumes the SAME watch (WebKit,
// Chromium, Firefox all do) — none asked for again: a fresh one made
// Firefox Android ask again (owner, 2026-12-07, round BB). A tap waiting
// when he left carries over and completes on its first good reading
test("back from a hidden page: the same watch goes on; a waiting tap carries over", async () => {
  const w = phone({ mode: "driver", perm: "granted" });
  w.loc.tapOnline();
  await new Promise((r) => setImmediate(r));
  assert.equal(w.loc.pending.online, true, "waiting");
  const [kept] = [...w.watches.keys()];
  w.t.now += 1000;
  w.loc.onHidden();
  w.t.now += 60_000;
  await w.loc.onVisible();
  assert.deepEqual([...w.watches.keys()], [kept], "the same watch — none asked for again");
  assert.equal(w.loc.pending.online, true, "still waiting after the return");
  w.fix(10);
  assert.equal(w.st.online, true, "online on its first good reading");
  // nothing running when she left: nothing started on return
  const q = phone({ mode: "rider", perm: "granted" });
  q.loc.onHidden();
  await q.loc.onVisible();
  assert.equal(q.watches.size, 0, "nothing started");
});

// Precise Location off / Android "Approximate": every reading rough — a
// screen waiting on a good one says what to change (round BD4, 2026-12-07)
test("only rough readings: approximateMessage says Precise Location; a good one: none", async () => {
  const p = phone({ mode: "rider", perm: "granted" });
  p.st.reqGps = true;
  await p.loc.reconcile();
  assert.equal(p.loc.approximateMessage("request"), null, "no reading yet: nothing");
  p.fix(5000);
  assert.equal(p.loc.quality, "approximate");
  assert.match(p.loc.approximateMessage("request"), /only approximate.*Precise Location.*so your driver can find you/s);
  p.fix(10);
  assert.equal(p.loc.approximateMessage("request"), null, "a good reading: nothing to change");
});

test("nothing needs GPS: no re-check after 'denied'", async () => {
  const p = await phoneOffMidShift("prompt");
  p.st.online = false;
  p.t.perm = "granted";
  p.loc.tick();
  await settle();
  assert.equal(p.watches.size, 0);
});

test("location off (2) while waiting: says so and keeps waiting; a signal later completes it", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fail(2);
  assert.match(p.did("message")[0][1], /Location is off/);
  assert.equal(p.loc.pending.online, true);
  assert.equal(p.watches.size, 1);
  p.fix(9);
  assert.equal(p.st.online, true);
  assert.equal(p.loc.status, "watching");
});

test("a timeout (3) is just 'not yet': no message, the watch keeps going", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fail(3);
  assert.equal(p.did("message").length, 0);
  assert.equal(p.watches.size, 1);
  assert.equal(p.loc.pending.online, true);
});

// (later list #18, 2026-12-10) at 5 s one line, whatever the browser's
// check says (iPhone's says "prompt" even once allowed): web.dev's nudge
test("the waiting banner: Finding… at once; at 5 s '…If your browser asks, allow it'; at 15 s Precise steps", async () => {
  for (const perm of ["prompt", "granted"]) {
    const p = phone({ mode: "driver", perm });
    p.loc.tapOnline();
    assert.equal(p.loc.banner(), "📍 Finding your location…");
    p.t.now += 5500;
    p.loc.tick();
    await flush();
    assert.equal(p.loc.banner(), "📍 Finding your location… If your browser asks, allow it", perm);
  }
  // (no reading at all, 15 s on: still the nudge — "only approximate"
  // was false there; poor readings for 15 s: the Precise steps)
  const p = phone({ mode: "driver", perm: "prompt" });
  p.loc.tapOnline();
  p.t.now += 16000;
  p.loc.tick();
  await flush();
  assert.equal(p.loc.banner(), "📍 Finding your location… If your browser asks, allow it");
  p.fix(500);
  assert.match(p.loc.banner(), /Precise Location/);
  p.fix(4000);
  assert.match(p.loc.banner(), /only approximate/);
});

test("a ride needs GPS: allowed → starts by itself; not asked yet → the Share button; blocked → said once", async () => {
  const g = phone({ perm: "granted" });
  g.st.ride = { status: "connected" };
  await g.loc.reconcile();
  assert.equal(g.watches.size, 1);
  assert.equal(g.did("share").length, 0);

  const p = phone({ perm: "prompt" });
  p.st.ride = { status: "connected" };
  await p.loc.reconcile();
  assert.equal(p.watches.size, 0, "never prompts without a tap");
  assert.match(p.did("share")[0][1], /ride partner/);
  p.loc.shareTapped();
  assert.equal(p.watches.size, 1);
  assert.equal(p.did("hideShare").length, 1);

  const d = phone({ perm: "denied" });
  d.st.ride = { status: "connected" };
  await d.loc.reconcile();
  await d.loc.reconcile();
  assert.equal(d.watches.size, 0);
  assert.equal(d.did("message").length, 1);
  assert.match(d.did("message")[0][1], /ride partner can find you/);
});

test("blocked earlier (a ◎ tap), then a ride starts: the rider is told — once per ride", async () => {
  const p = phone({ perm: "denied" });
  p.loc.tapLocate();
  p.lookups[0].err({ code: 1 });
  assert.equal(p.did("message").length, 1);
  p.st.ride = { status: "connected" };
  await p.loc.reconcile();
  await p.loc.reconcile();
  assert.equal(p.did("message").length, 2, "said for the ride, once");
  assert.match(p.did("message")[1][1], /ride partner can find you/);
  p.st.ride = null;
  await p.loc.reconcile();
  p.st.ride = { status: "connected" }; // the next ride
  await p.loc.reconcile();
  assert.equal(p.did("message").length, 3, "and again for the next ride");
});

test("the ride ends while the permission is being checked: no GPS left running", async () => {
  const p = phone({ perm: "granted" });
  p.st.ride = { status: "connected" };
  const r = p.loc.reconcile();
  p.st.ride = null;
  await r;
  assert.equal(p.watches.size, 0);
});

test("the ride ends: GPS stops and the Share button goes", async () => {
  const p = phone({ perm: "granted" });
  p.st.ride = { status: "connected" };
  await p.loc.reconcile();
  p.st.ride = null;
  await p.loc.reconcile();
  assert.equal(p.watches.size, 0);
  assert.ok(p.did("hideShare").length >= 1);
});

test("Request ride: checks on the tap (never blocks), warns if approximate or blocked", () => {
  const p = phone();
  p.loc.requestCheck();
  assert.equal(p.lookups.length, 1);
  assert.equal(p.lookups[0].opts.enableHighAccuracy, true);
  p.lookups[0].ok(p.reading(4000));
  assert.match(p.did("message")[0][1], /approximate.*driver can find you/);
  p.loc.requestCheck();
  p.lookups[1].err({ code: 1 });
  assert.match(p.did("message")[1][1], /can't get your location.*driver can find you/);
});

test("◎ with a live watch reuses it; ◎ when blocked says so", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fix(10);
  p.loc.tapLocate();
  assert.equal(p.lookups.length, 0, "the live watch already knows");
  const q = phone();
  q.loc.tapLocate();
  q.lookups[0].err({ code: 1 });
  assert.match(q.did("message")[0][1], /can't get your location.*show where you are/);
});

// (round SJ review) a ◎ tap's answer is said even while a request waits
// (the app's rule) — so the app is told when the tap is OVER: answered at
// once from the live watch, or its own lookup ended (refused, off, timed
// out) — after any message it said, never before
test("◎: the app told when the tap is over — at once, or when its lookup ends", async () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fix(10);
  p.loc.tapLocate();
  assert.equal(p.did("tapAnswered").length, 1, "answered at once from the live watch");
  const q = phone();
  q.loc.tapLocate();
  assert.equal(q.did("tapAnswered").length, 0, "its lookup still out");
  q.lookups[0].err({ code: 3 });
  await flush();
  assert.equal(q.did("tapAnswered").length, 1, "timed out, nothing said: over");
  const r = phone();
  r.loc.tapLocate();
  r.lookups[0].err({ code: 1 });
  await flush();
  const order = r.log.map((x) => x[0]).filter((k) => k === "message" || k === "tapAnswered");
  assert.deepEqual(order, ["message", "tapAnswered"], "refused: said, then over");
});

// (round SK review) the quiet look at the app's opening is not her tap: its
// end leaves a ◎ tap made meanwhile still waiting for its own answer
test("◎: the quiet look at opening doesn't end a tap made meanwhile", async () => {
  const p = phone({ perm: "granted" });
  await p.loc.start();
  p.loc.tapLocate();
  assert.equal(p.lookups.length, 2, "the opening's look, then the tap's");
  p.lookups[0].err({ code: 3 });
  await flush();
  assert.equal(p.did("tapAnswered").length, 0, "the opening's look ended: the tap still out");
  p.lookups[1].err({ code: 3 });
  await flush();
  assert.equal(p.did("tapAnswered").length, 1, "the tap's own look ended: over");
});

test("location off (2) on a plain ◎ lookup that's already centred: no nagging", () => {
  const p = phone();
  p.loc.tapLocate();
  p.lookups[0].ok(p.reading(30));
  p.loc.tapLocate();
  p.lookups[1].err({ code: 2 });
  assert.equal(p.did("message").length, 0);
});

test("a tap after 'blocked' retries (the browser decides), and coming back allowed restarts quietly", async () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fail(1);
  p.loc.tapOnline();
  assert.equal(p.watches.size, 1, "the tap tries again");
  p.fail(1);
  p.st.online = true; // a resumed shift
  p.t.perm = "denied";
  await p.loc.onVisible();
  assert.equal(p.loc.status, "denied", "still blocked: nothing");
  p.t.perm = "granted";
  await p.loc.onVisible();
  assert.equal(p.loc.status, "idle");
  await p.loc.reconcile();
  assert.equal(p.watches.size, 1, "GPS back, no prompt needed");
});

test("switching mode cancels a waiting tap; logout stops GPS", async () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.loc.cancelPending();
  assert.equal(p.loc.pending.online, false);
  p.fix(10);
  assert.equal(p.did("setOnline").length, 0, "the old tap doesn't complete later");
  p.loc.stop();
  assert.equal(p.watches.size, 0);
});

// ── after "blocked": the browser keeps its "no" for the page that's open —
// allowing location in Settings only takes effect after a reload (owner's
// iPhone, Brave, 2026-10-29; Apple Community: "refreshing Safari and now
// geolocation is working"). So coming BACK after a "blocked" message
// reloads once, quietly — never while a message is half-typed.

async function blockedThenAway(p) {
  p.loc.tapHand();
  p.fail(1); // "blocked"
  assert.equal(p.loc.status, "denied");
  p.loc.onHidden(); // off to Settings
}

test("blocked → leave (to Settings) → come back: the page reloads once", async () => {
  const p = phone();
  await blockedThenAway(p);
  await p.loc.onVisible();
  assert.equal(p.did("reload").length, 1);
  await p.loc.onVisible(); // shown again without leaving: no second reload
  assert.equal(p.did("reload").length, 1);
});

test("never without leaving: a 'blocked' that's still on screen doesn't reload", async () => {
  const p = phone();
  p.loc.tapHand();
  p.fail(1);
  await p.loc.onVisible(); // e.g. a pageshow, no trip away
  assert.equal(p.did("reload").length, 0);
});

test("leaving and coming back when nothing was blocked: no reload", async () => {
  const p = phone({ perm: "granted" });
  p.loc.tapHand();
  p.fix(20);
  p.loc.onHidden();
  await p.loc.onVisible();
  assert.equal(p.did("reload").length, 0);
});

test("a half-typed message is never thrown away: no reload, the banner stays", async () => {
  const p = phone();
  await blockedThenAway(p);
  p.st.typing = true;
  await p.loc.onVisible();
  assert.equal(p.did("reload").length, 0);
  assert.equal(p.loc.status, "denied");
});

// ── a shift or ride ALREADY under way when the page loads (a refresh while
// online): GPS starts straight away — the browser's own question, if it
// has one, comes at once (owner, 2026-10-29: iPhones forget an "allow" on
// reload, and the driver had to find the Share button). Also the Share
// button, in case a browser holds the question for a tap. Anything that
// starts LATER (a ride the server starts) still asks only on a tap.

test("a shift under way at page load, not allowed yet: GPS starts AND the Share button shows", async () => {
  const p = phone({ perm: "prompt", mode: "driver" });
  p.st.online = true;
  await p.loc.resumeAtLoad();
  assert.equal(p.watches.size, 1, "started without a tap");
  assert.equal(p.did("share").length, 1, "the button too, in case the browser waits for a tap");
});

test("then a reading arrives: the button goes", async () => {
  const p = phone({ perm: "prompt", mode: "driver" });
  p.st.online = true;
  await p.loc.resumeAtLoad();
  p.fix(20);
  assert.ok(p.did("hideShare").length >= 1);
});

test("tapping the button asks again INSIDE the tap (a browser may have held the first ask)", async () => {
  const p = phone({ perm: "prompt", mode: "driver" });
  p.st.online = true;
  await p.loc.resumeAtLoad();
  const [first] = p.watches.keys();
  p.loc.shareTapped();
  assert.equal(p.watches.size, 1, "one watch");
  assert.notEqual([...p.watches.keys()][0], first, "a fresh one, from the tap");
});

test("a ride under way at page load: the same", async () => {
  const p = phone({ perm: "prompt" });
  p.st.ride = { status: "connected" };
  await p.loc.resumeAtLoad();
  assert.equal(p.watches.size, 1);
  assert.match(p.did("share")[0][1], /ride partner/);
});

test("nothing under way at page load: nothing starts, and a ride starting LATER still waits for a tap", async () => {
  const p = phone({ perm: "prompt" });
  await p.loc.resumeAtLoad();
  assert.equal(p.watches.size, 0);
  p.st.ride = { status: "connected" }; // the server starts it later
  await p.loc.reconcile();
  assert.equal(p.watches.size, 0, "never prompts without a tap");
  assert.equal(p.did("share").length, 1);
});

test("blocked at page load: no GPS, the steps said once", async () => {
  const p = phone({ perm: "denied", mode: "driver" });
  p.st.online = true;
  await p.loc.resumeAtLoad();
  assert.equal(p.watches.size, 0);
  assert.equal(p.did("message").length, 1);
});

test("the race at page load: a check already running when resumeAtLoad comes still resumes", async () => {
  const p = phone({ perm: "prompt", mode: "driver" });
  p.st.online = true;
  const running = p.loc.reconcile(); // hydrate's own check, waiting on the browser
  const resumed = p.loc.resumeAtLoad(); // finds it running: returns at once
  await Promise.all([running, resumed]);
  assert.equal(p.watches.size, 1, "the running check took the resume with it");
});

// owner, 2026-10-30: in a ride, the blocked banner AND the blue "Share your
// location" button showed together. A ride under way at page load asks at
// once and offers the button; the phone then said "blocked" — the banner
// came, the button stayed. Blocked: no tap can ask again, so the button
// goes; the banner's steps are the way out
test("blocked while the Share button is up: the button goes, the steps stay", async () => {
  const p = phone({ perm: "prompt" });
  p.st.ride = { status: "connected" };
  p.loc.resumeAtLoad();
  await flush();
  assert.equal(p.watches.size, 1, "a ride under way asks at once");
  assert.equal(p.did("share").length, 1, "…with the button, in case the phone wants a tap");
  p.fail(1);
  const shownAt = p.log.findIndex((e) => e[0] === "share");
  const hiddenAt = p.log.findIndex((e, i) => i > shownAt && e[0] === "hideShare");
  assert.ok(hiddenAt > shownAt, "the button hidden once blocked");
  assert.match(p.did("message").at(-1)[1], /can't get your location/, "the steps shown");
});

test("blocked from a tap (no button up): still no button", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.fail(1);
  const shares = p.did("share").length;
  assert.equal(shares, 0);
});

// the other way to the same screen: the button is up (location not decided,
// nothing asked yet), then location is blocked in Settings and the next
// re-check finds it — tellBlocked shows the steps; the button must go too
test("blocked found by a re-check while the Share button is up: the button goes", async () => {
  const p = phone({ perm: "prompt" });
  p.st.ride = { status: "connected" };
  await p.loc.reconcile();
  assert.equal(p.watches.size, 0, "nothing asked without a tap");
  assert.equal(p.did("share").length, 1, "the button is up");
  p.t.perm = "denied"; // set to Never in Settings
  await p.loc.reconcile();
  const shownAt = p.log.findIndex((e) => e[0] === "share");
  const hiddenAt = p.log.findIndex((e, i) => i > shownAt && e[0] === "hideShare");
  assert.ok(hiddenAt > shownAt, "the button hidden once blocked");
  assert.match(p.did("message").at(-1)[1], /can't get your location/, "the steps shown");
});


// ----- the gaps a mutation sweep found (Stryker, owner 2026-11-05): what
// happens after something goes wrong, and the banner's wording -----

test("a browser whose permission check fails: treated as 'unknown' — GPS still starts when needed", async () => {
  const p = phone({ perm: "throws" });
  await p.loc.start();
  assert.equal(p.lookups.length, 0, "not 'granted': no quiet lookup on open");
  p.st.mode = "driver";
  p.st.online = true;
  await p.loc.reconcile();
  assert.equal(p.watches.size, 1, "'unknown' → the watch starts (the browser decides)");
});

test("blocked, then a tap: the tap retries — GPS again, the banner says 'Finding…' (never 'blocked' again)", () => {
  const p = phone({ perm: "granted" });
  p.loc.tapHand();
  p.fail(1);
  assert.equal(p.loc.status, "denied");
  assert.equal(p.watches.size, 0);
  p.loc.tapHand();
  assert.equal(p.loc.status, "watching", "the tap retries");
  assert.equal(p.watches.size, 1);
  p.t.now += 6000;
  assert.match(p.loc.banner(), /Finding your location/);
});

test("location off, then a tap: retried the same way; while waiting, the banner says it's off", () => {
  const p = phone({ perm: "granted" });
  p.loc.tapOnline();
  p.fail(2);
  assert.equal(p.loc.status, "unavailable");
  const off = p.loc.banner();
  assert.match(off, /Location is off on this device/);
  assert.match(off, /to drive/);
  assert.doesNotMatch(off, /Finding/);
  p.loc.cancelPending();
  p.loc.tapOnline();
  assert.equal(p.loc.status, "watching", "the tap retries");
});

test("the waiting banner: none when nothing waits; GO ONLINE in driving words, ✋ in ride-request words", () => {
  const p = phone({ perm: "granted" });
  assert.equal(p.loc.banner(), null);
  p.loc.tapOnline();
  p.fix(500);
  p.t.now += 16_000;
  assert.match(p.loc.banner(), /to drive/);
  p.loc.cancelPending();
  assert.equal(p.loc.banner(), null);
  p.loc.tapHand();
  p.fix(500);
  p.t.now += 16_000;
  assert.match(p.loc.banner(), /to ask for a ride/);
});

test("turning off never waits for location: off at once, no GPS asked for", () => {
  const p = phone({ perm: "granted", mode: "driver" });
  p.st.online = true;
  p.loc.tapOnline();
  assert.deepEqual(p.did("setOnline"), [["setOnline", false]]);
  assert.equal(p.watches.size, 0);
  p.st.handRaised = true;
  p.loc.tapHand();
  assert.deepEqual(p.did("setHand"), [["setHand", false]]);
  assert.equal(p.watches.size, 0);
});

test("stopping: GPS released, back to idle, no live reading left", () => {
  const p = phone({ perm: "granted" });
  p.loc.tapOnline();
  p.fix(10);
  assert.ok(p.loc.liveFix());
  p.loc.stop();
  assert.equal(p.watches.size, 0, "clearWatch: the GPS is released");
  assert.equal(p.loc.status, "idle");
  assert.equal(p.loc.liveFix(), false, "an old reading isn't 'live' any more");
});

test("the app's tick redraws the banner only while a tap waits", () => {
  const p = phone({ perm: "granted" });
  p.loc.tick();
  assert.equal(p.did("redraw").length, 0);
  p.loc.tapHand();
  const before = p.did("redraw").length;
  p.loc.tick();
  assert.equal(p.did("redraw").length, before + 1);
});

test("back from Settings: allowed now → a quiet reset; still blocked → stays blocked", async () => {
  const p = phone({ perm: "granted" });
  p.loc.tapHand();
  p.fail(1);
  p.t.perm = "granted";
  await p.loc.onVisible();
  assert.equal(p.loc.status, "idle", "allowed: ready again, no prompt");
  assert.equal(p.last()[0], "refresh");
  const q = phone({ perm: "granted" });
  q.loc.tapHand();
  q.fail(1);
  q.t.perm = "denied";
  await q.loc.onVisible();
  assert.equal(q.loc.status, "denied", "still blocked: unchanged");
});

test("only approximate: Request ride warns at once; a plain ◎ doesn't nag", () => {
  const p = phone({ perm: "granted" });
  p.loc.requestCheck();
  p.lookups[0].ok(p.reading(3000));
  const warned = p.did("message").map((m) => m[1]);
  assert.equal(warned.length, 1);
  assert.match(warned[0], /approximate/);
  const q = phone({ perm: "granted" });
  q.loc.tapLocate();
  q.lookups[0].ok(q.reading(3000));
  assert.equal(q.did("message").length, 0);
});

test("every reading redraws the banner and refreshes the screen", () => {
  const p = phone({ perm: "granted" });
  p.loc.tapHand();
  p.log.length = 0;
  p.fix(500);
  assert.ok(p.did("redraw").length >= 1 && p.did("refresh").length >= 1, JSON.stringify(p.log.map((e) => e[0])));
});

// a ◎ tap that got no reading is over (owner, 2026-11-10): a reading coming
// later — ✋ up, going online, a watch — isn't its answer, and must never
// move the map back, maybe minutes on
test("◎ with no reading, then it times out, location is off, or it's refused: a later reading doesn't centre the map", () => {
  for (const code of [3, 2, 1]) {
    const p = phone({ mode: "driver" });
    assert.equal(p.loc.tapLocate(), false);
    p.lookups[0].err({ code });
    p.loc.tapOnline();
    p.fix(12);
    assert.deepEqual(p.did("reading")[0][2], { first: true, centre: false }, `after error ${code}: not the tap's answer`);
  }
});

test("◎ with no reading, then you move the map yourself (cancelCentre): its reading doesn't move the map back", () => {
  const p = phone();
  assert.equal(p.loc.tapLocate(), false);
  p.loc.cancelCentre();
  p.lookups[0].ok(p.reading(30));
  assert.deepEqual(p.did("reading")[0][2], { first: true, centre: false });
  // …while untouched, it still does (the tap's own answer)
  const q = phone();
  q.loc.tapLocate();
  q.lookups[0].ok(q.reading(30));
  assert.deepEqual(q.did("reading")[0][2], { first: true, centre: true });
});

// only the ◎ tap's OWN request failing ends the tap: the live watch (on
// duty, indoors) timing out every 15 s meanwhile is not the tap failing —
// the tap's reading, when it comes, still centres the map
test("◎ waiting while the live watch times out: the tap still centres when its own reading comes", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  assert.equal(p.watches.size, 1, "(the live watch on)");
  assert.equal(p.loc.tapLocate(), false, "(no reading yet: the tap waits)");
  [...p.watches.values()][0].err({ code: 3 });
  p.lookups[p.lookups.length - 1].ok(p.reading(30));
  assert.deepEqual(p.did("reading")[0][2], { first: true, centre: true }, "the watch's timeout didn't end the tap");
});


// GO ONLINE (and ✋) complete only from a reading taken for them — the live
// watch's — never a one-shot lookup's (◎, the quiet one at open), which may
// be a remembered answer up to 60 s old (owner, 2026-11-10)
test("GO ONLINE completes only from a reading taken for it — never a cached one-shot answer (◎'s, up to 60 s old)", () => {
  const p = phone({ mode: "driver" });
  p.loc.tapOnline();
  p.loc.tapLocate();
  const cached = p.lookups.find((l) => l.opts.maximumAge >= 60000);
  assert.ok(cached, "(◎'s lookup accepts a cached answer)");
  cached.ok(p.reading(12));
  assert.equal(p.st.online, false, "not online from a cached answer");
  p.fix(12);
  assert.equal(p.st.online, true, "the watch's own reading: online");
});

// A permission check that never answers (leftovers review, 2026-11-13;
// reported on some iPhones): the check waited for ever, and every later one
// was skipped while it "ran" — a shift or ride resumed after a reload never
// started GPS, the partner never saw them. Now it's "unknown" after a
// couple of seconds — which starts the watch, as when there's no check at all.
test("a permission check that never answers: after a couple of seconds, 'unknown' — GPS still starts", async () => {
  const p = phone({ perm: "hangs" });
  p.st.ride = { status: "connected" };
  const resumed = p.loc.resumeAtLoad();
  await flush();
  const waits = p.timers.map((x) => x.ms);
  assert.ok(waits.length === 1 && waits[0] >= 1000 && waits[0] <= 5000, `the wait: ${waits}`);
  p.fireTimers();
  await Promise.race([resumed, new Promise((r) => setTimeout(r, 200))]);
  assert.equal(p.watches.size, 1, "GPS started");
});

test("a permission check that answers in time: its answer, the timer cleared", async () => {
  const p = phone({ perm: "denied" });
  p.st.ride = { status: "connected" };
  await p.loc.reconcile();
  p.fireTimers();
  await flush();
  assert.equal(p.watches.size, 0, "blocked stays blocked (the timer's 'unknown' never wins late)");
});

// (round AR1/AR4 review, 2026-12-07) "live" is the live watch's reading
// only: a one-time lookup (it may hand back a reading up to 60 s old)
// arriving after the watch started never makes liveFix() true — the
// request form's exact point, GO ONLINE, a ride's positions
test("a one-time lookup's reading never counts as live, even with the watch running", async () => {
  const p = phone({ perm: "granted" });
  p.st.reqGps = true;
  await p.loc.reconcile();
  assert.equal(p.watches.size, 1, "the form's GPS");
  p.loc.requestCheck();
  assert.equal(p.lookups.length, 1);
  p.lookups[0].ok(p.reading(10));
  assert.equal(p.loc.liveFix(), false, "a lookup's answer: not live");
  p.fix(10);
  assert.equal(p.loc.liveFix(), true, "the watch's own: live");
});

// (round AR2 review, 2026-12-07) Send with "Current location" is a tap:
// it starts GPS itself, asking if it must (as GO ONLINE) — the quiet
// reconcile never asks, and offered only the Share pill
test("the request form's Send starts GPS from its tap, asking if it must", async () => {
  const p = phone({ perm: "prompt" });
  p.st.reqGps = true;
  await p.loc.reconcile();
  assert.equal(p.watches.size, 0, "not asked without a tap");
  p.loc.watchFromTap();
  assert.equal(p.watches.size, 1, "Send: GPS on (the browser asks)");
});

// (round AU2 review, 2026-12-07) once the live watch has answered, a
// one-time lookup's reading (it may be a remembered one, up to 60 s old)
// never replaces the position: the request's exact pickup is the watch's
test("after the watch's good reading, a one-time lookup's reading doesn't replace the position", async () => {
  const p = phone({ perm: "granted" });
  p.st.reqGps = true;
  await p.loc.reconcile();
  p.loc.requestCheck();
  p.fix(10);
  const goods = () => p.did("good").length;
  assert.equal(goods(), 1, "the watch's reading: taken");
  p.lookups[0].ok(p.reading(10, { lat: HERE.lat + 0.01, lng: HERE.lng }));
  assert.equal(goods(), 1, "the lookup's later answer: not taken as where she is");
});

// (round AU2 review) the browser's own permission, as last read: the app
// tells a real block ("denied") from a prompt only dismissed
test("the permission as last read is exposed", async () => {
  const p = phone({ perm: "prompt" });
  p.st.reqGps = true; // (read when something needs GPS: the form)
  await p.loc.reconcile();
  assert.equal(p.loc.permission, "prompt");
});

// (round AU4 review, 2026-12-07) the request form's opening check failing
// with "no signal yet" (code 2, indoors): no "Location is off on this
// device" — false there; the form's live GPS keeps searching and its Send
// waits, saying so itself
test("the request form's opening check: 'no signal' says nothing — the live GPS keeps searching", async () => {
  const p = phone({ perm: "granted" });
  p.st.reqGps = true;
  await p.loc.reconcile();
  p.loc.requestCheck();
  p.lookups[0].err({ code: 2 });
  assert.equal(p.did("message").length, 0, "no 'Location is off' message");
  assert.notEqual(p.loc.status, "unavailable");
});

// (review round 3, 2026-12-10) a poor reading from an EARLIER watch: GPS
// stopped, started again by a tap, no reading since (a question left
// unanswered) — 15 s on it said "only approximate", false: what a new
// watch knows starts empty
test("a new watch: an earlier watch's poor reading doesn't count — 15 s on, still the nudge", async () => {
  const p = phone({ mode: "driver", perm: "granted" });
  p.loc.tapOnline();
  p.fix(500);
  p.loc.cancelPending();
  p.loc.stop();
  p.loc.tapOnline();
  p.t.now += 16000;
  p.loc.tick();
  await flush();
  assert.equal(p.loc.banner(), "📍 Finding your location… If your browser asks, allow it");
});

// ── after a "no" on an iPhone, a page load doesn't ask by itself (owner "go",
// 2026-12-30). Its check says "ask" even when the site is refused, and WebKit
// counts every refused try: asking at each load starts its 24 hours again.
// The tap (Share your location, GO ONLINE) still asks. Google, web.dev
// "permissions best practices": never ask on page load.
function tabNote(value = false) {
  const n = { value };
  return { get: () => n.value, set: (v) => (n.value = v), n };
}
const onShift = (p) => {
  p.st.online = true;
  return p.loc.resumeAtLoad();
};

for (const perm of ["prompt", "throws"]) {
  test(`iPhone, refused before, reload mid-shift (check: ${perm}): the button, no ask by itself`, async () => {
    const p = phone({ perm, mode: "driver", platform: "ios", appleLocation: true, saidNo: tabNote(true) });
    await onShift(p);
    assert.equal(p.watches.size, 0, "nothing asked");
    assert.equal(p.did("share").length, 1, "the button");
    p.loc.shareTapped();
    assert.equal(p.watches.size, 1, "the tap asks");
  });
}

test("iPhone, refused: noted; a reading: forgotten", () => {
  const saidNo = tabNote();
  const p = phone({ mode: "driver", platform: "ios", appleLocation: true, saidNo });
  p.loc.tapOnline();
  p.fail(3);
  p.fail(2);
  assert.equal(saidNo.n.value, false, "no signal is not a no");
  p.fail(1);
  assert.equal(saidNo.n.value, true);
  p.loc.tapOnline();
  p.fix(10);
  assert.equal(saidNo.n.value, false, "allowed now: a later reload resumes by itself again");
});

test("iPhone, never refused: a reload mid-shift still asks at once (owner, 2026-10-29)", async () => {
  const p = phone({ mode: "driver", platform: "ios", appleLocation: true, saidNo: tabNote() });
  await onShift(p);
  assert.equal(p.watches.size, 1);
});

test("iPhone, refused before but the check says allowed: GPS starts by itself", async () => {
  const p = phone({ perm: "granted", mode: "driver", platform: "ios", appleLocation: true, saidNo: tabNote(true) });
  await onShift(p);
  assert.equal(p.watches.size, 1);
});

test("not an iPhone: nothing noted, a reload mid-shift as before", async () => {
  const saidNo = tabNote();
  const p = phone({ mode: "driver", saidNo });
  p.loc.tapOnline();
  p.fail(1);
  assert.equal(saidNo.n.value, false);
  const q = phone({ mode: "driver", saidNo: tabNote(true) });
  await onShift(q);
  assert.equal(q.watches.size, 1);
});
