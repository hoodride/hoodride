// Node tests for priv/static/turnstile.js — Cloudflare Turnstile on sign-in
// (review 2026-11-14), against a fake Turnstile and a fake server.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const T = require("../priv/static/turnstile.js");

// a module of its own (its loading state too) — for the tests that load
// Cloudflare's script for real, never leaving that state to the others
const freshT = () => {
  const path = require.resolve("../priv/static/turnstile.js");
  delete require.cache[path];
  const fresh = require(path);
  delete require.cache[path];
  return fresh;
};

// a Turnstile that answers as told once rendered (Cloudflare's default mode
// runs at once): "pass", "error", "timeout", or nothing
function fakeTurnstile(answer) {
  const seen = { renders: [], executed: 0, removed: 0, resets: 0 };
  return {
    seen,
    render(_container, opts) {
      seen.renders.push(opts);
      seen.opts = opts;
      setImmediate(() => {
        if (answer === "pass") opts.callback("PASS-TOKEN");
        if (answer === "error") opts["error-callback"]();
        if (answer === "timeout") opts["timeout-callback"]();
      });
      return "w1";
    },
    execute() {
      seen.executed++;
    },
    reset() {
      seen.resets++;
    },
    remove() {
      seen.removed++;
    },
  };
}

const server = (reply) => {
  const posted = [];
  return { posted, post: async (body) => (posted.push(body), reply) };
};

test("no site key (Turnstile off): straight to the provider, no check", async () => {
  const s = server({ go: "/auth/google" });
  assert.deepEqual(await T.start("google", { siteKey: null, post: s.post }), { url: "/auth/google" });
  assert.deepEqual(await T.start("facebook", { siteKey: "", post: s.post }), { url: "/auth/facebook" });
  assert.equal(s.posted.length, 0);
});

test("on: the check runs on the tap, its pass is POSTed, and the server says where to go", async () => {
  const ts = fakeTurnstile("pass");
  const s = server({ go: "/auth/google" });
  const r = await T.start("google", { siteKey: "k", getTurnstile: async () => ts, lang: "es", post: s.post });
  assert.deepEqual(r, { url: "/auth/google" });
  assert.deepEqual(s.posted, [{ provider: "google", token: "PASS-TOKEN" }]);
  // Cloudflare's options as the server expects them
  const o = ts.seen.opts;
  assert.equal(o.sitekey, "k");
  assert.equal(o.action, "signin");
  assert.notEqual(o.execution, "execute", "Cloudflare's default mode");
  assert.equal(o.appearance, "interaction-only");
  assert.equal(o.language, "es");
});

// (owner, 2026-12-12) the check ran and failed, or timed out: "failed" —
// "allow challenges.cloudflare.com" named a cause nobody knew (facts, not
// reasons); "blocked" only when Cloudflare's script itself can't load
test("the check fails or times out: nothing is sent, the person is told it didn't work", async () => {
  for (const answer of ["error", "timeout"]) {
    const s = server({ go: "/auth/google" });
    const r = await T.start("google", { siteKey: "k", getTurnstile: async () => fakeTurnstile(answer), post: s.post });
    assert.deepEqual(r, { error: "failed" });
    assert.equal(s.posted.length, 0);
  }
});

test("Cloudflare's script can't load (a blocker): told, nothing sent", async () => {
  const s = server({ go: "/auth/google" });
  const r = await T.start("google", {
    siteKey: "k",
    getTurnstile: async () => {
      throw new Error("blocked");
    },
    post: s.post,
  });
  assert.deepEqual(r, { error: "blocked" });
});

test("the check never answers: given up after its wait — it didn't work", async () => {
  let fire;
  const r = T.start("google", {
    siteKey: "k",
    getTurnstile: async () => fakeTurnstile("silent"),
    post: async () => ({ go: "/auth/google" }),
    setTimer: (f) => (fire = f),
  });
  await new Promise((ok) => setImmediate(ok));
  fire();
  assert.deepEqual(await r, { error: "failed" });
});

// (round 46) Cloudflare's script loading for ever (a stalled proxy, a
// captive portal: no error, no answer): the tap waited on it with no limit —
// the button busy for good. The same wait as the check's
test("Cloudflare's script never finishes loading: given up after the check's wait, told", async () => {
  const timers = [];
  const s = server({ go: "/auth/google" });
  const r = T.start("google", {
    siteKey: "k",
    getTurnstile: () => new Promise(() => {}),
    post: s.post,
    setTimer: (f, ms) => timers.push({ f, ms }),
  });
  await new Promise((ok) => setImmediate(ok));
  assert.equal(timers.length, 1, "a wait set on the script's load");
  assert.equal(timers[0].ms, T.WAIT_MS);
  timers[0].f();
  assert.deepEqual(await r, { error: "blocked" });
  assert.equal(s.posted.length, 0);
});

// (round 47) the stalled load given up: forgotten, so the NEXT tap fetches
// Cloudflare's script afresh — the dead one was handed back to every tap,
// each waiting its full wait ("a failed fetch is tried again on the tap")
test("a script load given up: the next tap fetches it afresh", async () => {
  const T = freshT();
  const added = [];
  // (round 48: a head that really takes a script out — removeChild — so the
  // check is that it's gone from the page, not a mark on it)
  const head = { children: [], appendChild(s) { s.parentNode = head; head.children.push(s); added.push(s); }, removeChild(s) { head.children = head.children.filter((c) => c !== s); s.parentNode = null; } };
  const doc = { createElement: () => ({}), head };
  const win = {};
  const timers = [];
  const args = { siteKey: "k", getTurnstile: () => T.load(doc, win), post: async () => ({ go: "/auth/google" }), setTimer: (f, ms) => timers.push({ f, ms }) };
  const r = T.start("google", args);
  await new Promise((ok) => setImmediate(ok));
  assert.equal(added.length, 1);
  timers[0].f();
  assert.deepEqual(await r, { error: "blocked" });
  const r2 = T.start("google", args);
  await new Promise((ok) => setImmediate(ok));
  assert.equal(added.length, 2, "fetched again");
  assert.ok(!head.children.includes(added[0]), "the stalled one taken out of the page");
  // (round 48) the given-up one failing late: never the newer load's
  // undoing — the next load() still hands back the one in flight
  added[0].onerror();
  await new Promise((ok) => setImmediate(ok));
  T.load(doc, win);
  assert.equal(added.length, 2, "no third copy: the newer load kept");
  // (that one given up too: nothing left loading for the tests after)
  timers[timers.length - 1].f();
  assert.deepEqual(await r2, { error: "blocked" });
});

// (round 47) the script in time: its wait firing later changes nothing —
// through the real load (round 48: a fake that never loaded proved nothing)
test("the script in time: its wait firing later changes nothing", async () => {
  const T = freshT();
  const added = [];
  const head = { children: [], appendChild(s) { s.parentNode = head; head.children.push(s); added.push(s); }, removeChild(s) { head.children = head.children.filter((c) => c !== s); } };
  const doc = { createElement: () => ({}), head };
  const win = {};
  const timers = [];
  const s = server({ go: "/auth/google" });
  const r = T.start("google", { siteKey: "k", getTurnstile: () => T.load(doc, win), post: s.post, setTimer: (f, ms) => timers.push({ f, ms }) });
  await new Promise((ok) => setImmediate(ok));
  win.turnstile = fakeTurnstile("pass");
  added[0].onload();
  assert.deepEqual(await r, { url: "/auth/google" });
  timers[0].f();
  await new Promise((ok) => setImmediate(ok));
  assert.ok(head.children.includes(added[0]), "the script that loaded: still in the page");
  assert.equal(s.posted.length, 1);
  delete win.turnstile;
});

test("the server refuses the pass, or can't be reached: 'failed'", async () => {
  const refused = await T.start("google", {
    siteKey: "k",
    getTurnstile: async () => fakeTurnstile("pass"),
    post: async () => ({ error: "check_failed" }),
  });
  assert.deepEqual(refused, { error: "failed" });
  const down = await T.start("google", {
    siteKey: "k",
    getTurnstile: async () => fakeTurnstile("pass"),
    post: async () => {
      throw new TypeError("Failed to fetch");
    },
  });
  assert.deepEqual(down, { error: "failed" });
});

// (owner, 2026-12-20) Cloudflare couldn't answer the SERVER, twice: the
// sign-in refused, said as that — "Couldn't check right now — try again in
// a moment" — never "didn't work" (facts: the check wasn't done)
test("the server couldn't reach Cloudflare: 'unavailable', nothing else", async () => {
  const r = await T.start("google", {
    siteKey: "k",
    getTurnstile: async () => fakeTurnstile("pass"),
    post: async () => ({ error: "check_unavailable" }),
  });
  assert.deepEqual(r, { error: "unavailable" });
});

test("Cloudflare's script: loaded once, from Cloudflare only, explicit rendering", async () => {
  assert.equal(T.SCRIPT, "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit");
  const already = { turnstile: { id: 1 } };
  assert.equal(await T.load({}, already), already.turnstile);
});

// (owner, 2026-11-14: the button jumped down and back while the invisible
// check ran) the box takes no room until Cloudflare actually needs a click
test("the box is marked shown only while Cloudflare needs a click", async () => {
  const ts = fakeTurnstile("silent");
  const classes = new Set();
  const container = { classList: { add: (c) => classes.add(c), remove: (c) => classes.delete(c) } };
  const r = T.start("google", { siteKey: "k", getTurnstile: async () => ts, container, post: async () => ({ go: "/auth/google" }) });
  await new Promise((ok) => setImmediate(ok));
  assert.ok(!classes.has("shown"), "invisible: no room taken");
  ts.seen.opts["before-interactive-callback"]();
  assert.ok(classes.has("shown"), "a click needed: shown");
  ts.seen.opts["after-interactive-callback"]();
  assert.ok(!classes.has("shown"), "clicked: hidden again");
  ts.seen.opts.callback("TOK");
  assert.deepEqual(await r, { url: "/auth/google" });
});

// (owner, 2026-11-14: sign-in got slower) Cloudflare's script is fetched
// when the sign-in screen shows — not on the tap
test("preload: fetches Cloudflare's script ahead, quietly (a blocker isn't an error yet)", async () => {
  const added = [];
  const doc = { readyState: "complete", head: { appendChild: (s) => (added.push(s), setImmediate(() => s.onerror())) }, createElement: () => ({}) };
  await T.preload(doc, {});
  assert.equal(added.length, 1);
  assert.equal(added[0].src, T.SCRIPT);
});

// a script added while the page still loads holds up its load event (a
// journey caught it, 2026-11-14): ahead of the tap, but only once loaded
test("preload: waits for the page to finish loading first", async () => {
  const added = [];
  let onLoad = null;
  const doc = { readyState: "interactive", head: { appendChild: (s) => (added.push(s), setImmediate(() => s.onerror())) }, createElement: () => ({}) };
  const win = { addEventListener: (ev, f, opts) => ev === "load" && opts && opts.once && (onLoad = f) };
  const r = T.preload(doc, win);
  await new Promise((ok) => setImmediate(ok));
  assert.equal(added.length, 0, "nothing fetched while the page loads");
  doc.readyState = "complete";
  onLoad();
  await r;
  assert.equal(added.length, 1, "fetched once it has loaded");
});

// (owner, 2026-12-11: the tap waited for the check) Cloudflare's default and
// recommendation: the check runs as the sign-in screen shows ("execution:
// render" — "so that the verification is complete … once the visitor
// attempts an action", developers.cloudflare.com/turnstile/get-started/
// client-side-rendering/), renewed by Cloudflare when it expires
// ("refresh-expired: auto"); the tap uses the pass that's ready
function warmTurnstile() {
  const seen = { renders: [], executed: 0, resets: 0, removed: 0 };
  return {
    seen,
    render(_c, opts) {
      seen.renders.push(opts);
      seen.opts = opts;
      return "w" + seen.renders.length;
    },
    execute() {
      seen.executed++;
    },
    reset() {
      seen.resets++;
    },
    remove() {
      seen.removed++;
    },
  };
}
const loadedDoc = { readyState: "complete" };

test("warm: the check starts as the screen shows — Cloudflare's default mode, renewed by Cloudflare, invisible", async () => {
  const ts = warmTurnstile();
  await T.warm(loadedDoc, { turnstile: ts }, { siteKey: "k2", container: {}, lang: "de" });
  assert.equal(ts.seen.renders.length, 1, "rendered at once, before any tap");
  const o = ts.seen.opts;
  assert.notEqual(o.execution, "execute", "Cloudflare's default (render): runs at once");
  assert.equal(ts.seen.executed, 0);
  assert.equal(o["refresh-expired"], "auto");
  assert.equal(o.appearance, "interaction-only");
  assert.equal(o.action, "signin");
  assert.equal(o.sitekey, "k2");
  assert.equal(o.language, "de");
});

test("warm, the pass ready: the tap posts it at once — no new check", async () => {
  const ts = warmTurnstile();
  const container = {};
  await T.warm(loadedDoc, { turnstile: ts }, { siteKey: "k3", container, lang: "en" });
  ts.seen.opts.callback("READY");
  const s = server({ go: "/auth/google" });
  const r = await T.start("google", { siteKey: "k3", getTurnstile: async () => ts, container, lang: "en", post: s.post });
  assert.deepEqual(r, { url: "/auth/google" });
  assert.deepEqual(s.posted, [{ provider: "google", token: "READY" }]);
  assert.equal(ts.seen.renders.length, 1, "the warm widget, not a new one");
  assert.equal(ts.seen.resets, 0);
});

test("warm, tapped before the pass: waits for it, then posts", async () => {
  const ts = warmTurnstile();
  const container = {};
  await T.warm(loadedDoc, { turnstile: ts }, { siteKey: "k4", container, lang: "en" });
  const s = server({ go: "/auth/google" });
  const r = T.start("google", { siteKey: "k4", getTurnstile: async () => ts, container, lang: "en", post: s.post });
  await new Promise((ok) => setImmediate(ok));
  assert.equal(s.posted.length, 0);
  ts.seen.opts.callback("LATE");
  assert.deepEqual(await r, { url: "/auth/google" });
  assert.deepEqual(s.posted, [{ provider: "google", token: "LATE" }]);
});

test("a pass works once: tapped again (the server refused), a fresh check — never the used one", async () => {
  const ts = warmTurnstile();
  const container = {};
  await T.warm(loadedDoc, { turnstile: ts }, { siteKey: "k5", container, lang: "en" });
  ts.seen.opts.callback("ONE");
  const s = server({ error: "check_failed" });
  const args = { siteKey: "k5", getTurnstile: async () => ts, container, lang: "en", post: s.post };
  assert.deepEqual(await T.start("google", args), { error: "failed" });
  const again = T.start("google", args);
  await new Promise((ok) => setImmediate(ok));
  assert.equal(ts.seen.resets, 1, "Cloudflare asked for a new pass (turnstile.reset)");
  ts.seen.opts.callback("TWO");
  await again;
  assert.deepEqual(s.posted.map((p) => p.token), ["ONE", "TWO"]);
});

test("the check fails before the tap: nothing said then; the tap tries afresh, told only if it fails again", async () => {
  const ts = warmTurnstile();
  const container = {};
  await T.warm(loadedDoc, { turnstile: ts }, { siteKey: "k6", container, lang: "en" });
  ts.seen.opts["error-callback"]();
  const s = server({ go: "/auth/google" });
  const args = { siteKey: "k6", getTurnstile: async () => ts, container, lang: "en", post: s.post };
  const r1 = T.start("google", args);
  await new Promise((ok) => setImmediate(ok));
  assert.equal(ts.seen.resets, 1, "tried afresh on the tap");
  ts.seen.opts.callback("RETRIED");
  assert.deepEqual(await r1, { url: "/auth/google" });
  ts.seen.opts["error-callback"]();
  const r2 = T.start("google", args);
  await new Promise((ok) => setImmediate(ok));
  ts.seen.opts["error-callback"]();
  assert.deepEqual(await r2, { error: "failed" });
});

test("the pass expired while waiting on the screen: the renewed one is posted, never the old", async () => {
  const ts = warmTurnstile();
  const container = {};
  await T.warm(loadedDoc, { turnstile: ts }, { siteKey: "k7", container, lang: "en" });
  ts.seen.opts.callback("OLD");
  ts.seen.opts["expired-callback"]();
  const s = server({ go: "/auth/google" });
  const r = T.start("google", { siteKey: "k7", getTurnstile: async () => ts, container, lang: "en", post: s.post });
  await new Promise((ok) => setImmediate(ok));
  assert.equal(s.posted.length, 0, "the expired one isn't sent");
  ts.seen.opts.callback("NEW");
  await r;
  assert.deepEqual(s.posted.map((p) => p.token), ["NEW"]);
});

test("warm: Cloudflare's script blocked — quiet (said only on the tap)", async () => {
  const doc = { readyState: "complete", head: { appendChild: (sc) => setImmediate(() => sc.onerror()) }, createElement: () => ({}) };
  assert.equal(await T.warm(doc, {}, { siteKey: "k8", container: {}, lang: "en" }), null);
});
