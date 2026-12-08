// The phone's "got" receipts (store and forward, 4b): the server keeps a
// message only until the recipient's phone says it has it. app.js batches
// the receipts (confirmGot → scheduleGot → sendGot) and retries a refused
// or timed-out one with a backoff. app.js is glue Node can't load whole, so
// this runs the got block itself — sliced out of app.js, the real code —
// with a fake clock and a fake channel.
//
// Sign-in review, round 5/6 (2026-12-06):
//  - with more than 30 chats waiting, a refused push rode the 250 ms
//    "next batch" timer instead of its backoff: ~4 pushes a second;
//  - after a connection drop, the backoff built up while offline (up to a
//    minute) still held the receipts once the phone was back — the server
//    kept the messages, the sender's waiting box filled, and she was told
//    "hasn't received your earlier messages yet" though he had them.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { createRequire } from "node:module";
import vm from "node:vm";

const require = createRequire(import.meta.url);
const STATIC = join(dirname(fileURLToPath(import.meta.url)), "../priv/static");
const app = readFileSync(join(STATIC, "app.js"), "utf8");
const HoodSync = require("../priv/static/sync.js");

// the got block, as app.js has it
const start = app.indexOf("const GOT_BATCH_MS");
const end = app.indexOf("// a chat's place in the list");
assert.ok(start > 0 && end > start, "the got block is found in app.js");
const GOT = app.slice(start, end);

// a phone: the got code, a fake clock, a channel that's "up", "down" (every
// push times out after Phoenix's 10 s) or refusing with `reason`
function phone() {
  let now = 0;
  let timers = [];
  let nextId = 1;
  const pushes = [];
  const net = { mode: "up", reason: null };
  const after = (ms, f) => {
    const t = { id: nextId++, at: now + ms, f };
    timers.push(t);
    return t.id;
  };
  const channel = {
    push(event, payload) {
      pushes.push({ at: now, event, payload });
      const cbs = {};
      const chain = {
        receive(status, cb) {
          cbs[status] = cb;
          return chain;
        },
      };
      if (net.mode === "down") after(10_000, () => cbs.timeout && cbs.timeout());
      else if (net.mode === "refuse") after(50, () => cbs.error && cbs.error({ reason: net.reason }));
      else after(50, () => cbs.ok && cbs.ok({}));
      return chain;
    },
  };
  const sandbox = {
    // (the backoff's spread fixed: the same run every time. HoodSync is
    // loaded OUTSIDE this sandbox, so its default random is the real one —
    // pinning only the sandbox's Math left it random: test 3 failed ~1 run
    // in 37, round 7 review, 2026-12-06)
    HoodSync: { ...HoodSync, spreadBackoff: (a, b, c) => HoodSync.spreadBackoff(a, b, c, () => 0.5) },
    DEMO: false,
    CHAT_KEEP: 20,
    userChannel: channel,
    setTimeout: (f, ms) => after(ms, f),
    clearTimeout: (id) => (timers = timers.filter((t) => t.id !== id)),
  };
  const ctx = vm.createContext(sandbox);
  // (the block's `let`/`const` and functions, reachable from outside)
  vm.runInContext(GOT + "\n;globalThis.__got = { confirmGot, gotRejoined: typeof gotRejoined === 'function' ? gotRejoined : null };", ctx);
  const advance = (ms) => {
    const until = now + ms;
    for (;;) {
      timers.sort((a, b) => a.at - b.at || a.id - b.id);
      const t = timers[0];
      if (!t || t.at > until) break;
      timers.shift();
      now = t.at;
      t.f();
    }
    now = until;
  };
  return { ...ctx.__got, pushes, net, advance, now: () => now };
}

const msgs = (ids) => ids.map((id) => ({ id, mine: false }));

test("90 chats waiting, every push refused: the backoff holds — not ~4 pushes a second", () => {
  for (const reason of ["rate_limited", "try_again"]) {
    const p = phone();
    p.net.mode = "refuse";
    p.net.reason = reason;
    for (let peer = 1; peer <= 90; peer++) p.confirmGot(peer, msgs([peer * 100]));
    p.advance(60_000);
    // bounded…
    assert.ok(p.pushes.length <= 8, `${reason}: ${p.pushes.length} pushes in a minute`);
    // …and still retried: the first chat's receipt goes again (a count alone
    // can't tell — the three batches of 30 make three pushes with no retry
    // at all: round 8 review, 2026-12-06)
    const sentFor1 = p.pushes.filter((x) => x.payload.chats.some((c) => c.peer === 1)).length;
    assert.ok(sentFor1 >= 2, `${reason}: chat 1's receipt sent ${sentFor1} time(s) — never retried`);
  }
});

test("back online after a drop: the receipts go at once, not after the backoff built up offline", () => {
  const p = phone();
  assert.equal(typeof p.gotRejoined, "function", "app.js has gotRejoined (called on every join)");
  p.net.mode = "down";
  p.confirmGot(7, msgs([1]));
  // ~90 s offline: each try times out, the backoff grows
  p.advance(90_000);
  const before = p.pushes.length;
  // back: the channel rejoined (its join "ok" runs gotRejoined), the reload
  // brings 15 messages that waited, confirmed at once
  p.net.mode = "up";
  p.gotRejoined();
  p.confirmGot(9, msgs([...Array(15).keys()].map((i) => 200 + i)));
  p.advance(1_000);
  const sent = p.pushes.slice(before);
  assert.ok(sent.length >= 1, "a receipt went within a second of being back");
  const ids = sent.flatMap((x) => x.payload.chats.flatMap((c) => c.ids));
  assert.ok(ids.includes(200) && ids.includes(1), `the new ones and the one from before the drop: ${ids}`);
});

test("refused again after a rejoin: the backoff starts over from its first step", () => {
  const p = phone();
  p.net.mode = "down";
  p.confirmGot(7, msgs([1]));
  // offline long enough that the last try's own timeout has passed too (a
  // push made just before the rejoin times out after it — Phoenix — and
  // counts as one more failure: that is a real later step, not this test's)
  p.advance(120_000);
  p.advance(10_000);
  p.net.mode = "refuse";
  p.net.reason = "try_again";
  p.gotRejoined();
  const before = p.pushes.length;
  p.advance(10_000);
  // 250 ms, then 2 s, 4 s…: three or so in 10 s — not one a minute
  const n = p.pushes.length - before;
  assert.ok(n >= 3 && n <= 5, `${n} pushes in 10 s`);
});
