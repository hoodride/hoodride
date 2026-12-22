// Node tests for priv/static/sw.js — the offline copy of the app. The real
// worker file runs here with a fake network and a fake cache.
// While the server is down Cloudflare answers for it with an error page
// (502/530): the phone is online, so "fall back when offline" never ran and
// people saw Cloudflare's page instead of the app — which says "Can't reach
// Hood Ride — retrying…" and comes back by itself (owner, 2026-10-30).
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const SRC = readFileSync(new URL("../priv/static/sw.js", import.meta.url), "utf8");
const ORIGIN = "https://hoodride.app";

const answer = (status, body = `status ${status}`, headers = {}) => ({
  status,
  ok: status >= 200 && status < 300,
  body,
  headers: new Headers(headers),
  clone() {
    return answer(status, body, headers);
  },
  text: async () => body,
});

// the worker, loaded fresh: `network(url)` → an answer, or throws (no signal)
function worker({ network, saved = {} }) {
  const store = new Map(Object.entries(saved).map(([path, body]) => [ORIGIN + path, answer(200, body)]));
  const listeners = {};
  // the worker's timers, fired only when a test says so (`fire()`)
  const timers = [];
  // (a whole address as written, as the Cache API takes it — round N6)
  const full = (r) => (typeof r === "string" ? (/^https?:/.test(r) ? r : r.startsWith("/") ? ORIGIN + r : ORIGIN + "/" + r) : r.url);
  const cache = {
    put: async (req, res) => void store.set(req.url, res),
    // (as the browser's: every file fetched and saved, or none — one failing)
    addAll: async (list) => {
      const got = await Promise.all(list.map(async (r) => [full(r), await network(full(r))]));
      if (got.some(([, res]) => !res.ok)) throw new Error("not saved");
      for (const [url, res] of got) store.set(url, res);
    },
    match: async (r) => store.get(full(r)),
    add: async (r) => {
      const res = await network(full(r));
      if (!res.ok) throw new Error("not saved");
      store.set(full(r), res);
    },
  };
  const context = {
    self: {
      location: { origin: ORIGIN },
      addEventListener: (type, fn) => (listeners[type] = fn),
      skipWaiting: () => {},
      clients: { claim: async () => {} },
    },
    caches: {
      open: async () => cache,
      // (and the Cache API's ignoreSearch: the address without its query)
      match: async (req, opts) => {
        const u = full(req);
        if (store.has(u) || !(opts && opts.ignoreSearch)) return store.get(u);
        for (const [k, v] of store) if (k.split("?")[0] === u.split("?")[0]) return v;
        return undefined;
      },
      keys: async () => [],
      delete: async () => true,
    },
    fetch: async (req) => network(full(req)),
    Request: class {
      constructor(url) {
        this.url = url;
      }
    },
    URL,
    Promise,
    // (a network error, as the browser makes it; a page made from text)
    Response: Object.assign(function (body) { return answer(200, body); }, { error: () => ({ type: "error", status: 0, ok: false }) }),
    setTimeout: (fn, ms) => timers.push({ fn, ms }),
    clearTimeout: () => {},
  };
  vm.runInNewContext(SRC, context);

  // → the answer the page gets, or null (the worker left it to the browser)
  // `mode`: "navigate" for a page opened, as the browser marks it
  async function get(path, method = "GET", mode = "cors") {
    const responded = start(path, method, mode);
    if (!responded) return null;
    const res = await responded;
    await new Promise((r) => setImmediate(r)); // let a save finish
    return res;
  }
  // the answer's promise itself, not waited for (null: left to the browser)
  function start(path, method = "GET", mode = "cors", referrer = "") {
    let responded = null;
    listeners.fetch({
      request: { url: ORIGIN + path, method, mode, referrer },
      respondWith: (p) => (responded = p),
      waitUntil: () => {},
    });
    return responded;
  }
  const fire = () => timers.splice(0).forEach((t) => t.fn());
  // a new copy of the worker installing (a deploy): its waitUntil awaited
  async function install() {
    let done;
    listeners.install({ waitUntil: (p) => (done = p) });
    await done;
  }
  const savedBody = (path) => store.get(ORIGIN + path)?.body;
  return { get, start, fire, timers, savedBody, install };
}

test("a good answer: shown, and saved as the offline copy", async () => {
  const w = worker({ network: () => answer(200, "new app") });
  assert.equal((await w.get("/")).body, "new app");
  assert.equal(w.savedBody("/"), "new app");
});

test("the server down (Cloudflare's 502/530, a 503): the saved app instead, kept", async () => {
  for (const status of [500, 502, 503, 504, 520, 522, 530]) {
    const w = worker({ network: () => answer(status, "cloudflare error page"), saved: { "/": "saved app" } });
    const res = await w.get("/");
    assert.equal(res.body, "saved app", `status ${status}`);
    assert.equal(w.savedBody("/"), "saved app", `status ${status}: never overwritten`);
  }
});

test("the server down and nothing saved yet: the error itself (nothing better to show)", async () => {
  const w = worker({ network: () => answer(502, "cloudflare error page") });
  const res = await w.get("/app.js");
  assert.equal(res.status, 502);
  assert.equal(w.savedBody("/app.js"), undefined, "an error is never saved");
});

// a 404 is a real answer (that file isn't there): not hidden behind an old copy
test("a 4xx is the server's real answer: passed on, not replaced, not saved", async () => {
  const w = worker({ network: () => answer(404, "not found"), saved: { "/old.js": "saved" } });
  assert.equal((await w.get("/old.js")).status, 404);
  assert.equal(w.savedBody("/old.js"), "saved");
});

test("no signal at all: the saved copy (as before)", async () => {
  const w = worker({
    network: () => {
      throw new TypeError("Failed to fetch");
    },
    saved: { "/": "saved app" },
  });
  assert.equal((await w.get("/")).body, "saved app");
});

// (review round N5; cleanup batch) offline, any of the app's own saved files
// asked for by name — the admin's car or hand failed (app.js ownPicture),
// an icon the app draws (pin, flag, phone…): its saved copy, under its
// versioned address (the Cache API's ignoreSearch). Only the saved list's
// own files: anything else stays an exact match
test("no signal: the app's own files by name — their versioned saved copies; nothing else so", async () => {
  const w = worker({
    network: () => {
      throw new TypeError("Failed to fetch");
    },
    saved: { "/car.png?vsn=abc": "CAR", "/hand-avatar.svg?vsn=def": "HAND", "/pin.svg?vsn=x": "PIN", "/phone.svg?vsn=y": "PHONE", "/other.svg?vsn=z": "OTHER" },
  });
  assert.equal((await w.get("/car.png")).body, "CAR");
  assert.equal((await w.get("/hand-avatar.svg")).body, "HAND");
  assert.equal((await w.get("/pin.svg")).body, "PIN");
  assert.equal((await w.get("/phone.svg")).body, "PHONE");
  // (not in the saved list: never matched by name)
  assert.equal((await w.get("/other.svg")).type, "error");
  // (round C3 — one asked for under a version of its own is never given
  // another build's file: a newer page on a slow signal, an older worker's
  // copy, would run old code in a new page)
  assert.equal((await w.get("/pin.svg?vsn=other")).type, "error");
  assert.equal((await w.get("/car.png?vsn=other")).type, "error");
});

// (owner, 2026-11-19: one phone's sendfilter.js never arrived) "nothing" is
// no answer: the spec makes it a network error, Chrome tries the network
// again, Firefox fails it — one answer for every browser: a network error,
// which the page hears as the file not arriving (HoodLoadCheck)
test("no signal and nothing saved: a network error — never 'nothing'", async () => {
  const w = worker({
    network: () => {
      throw new TypeError("Failed to fetch");
    },
  });
  const res = await w.get("/sendfilter.js?vsn=abc");
  assert.ok(res, "an answer, not nothing");
  assert.equal(res.type, "error");
  // …and a page opened: the same (nothing saved to open)
  const page = await w.get("/", "GET", "navigate");
  assert.equal(page && page.type, "error");
});

test("/api/, /auth/, /avatars/ and non-GETs are left to the browser (never saved)", async () => {
  const w = worker({ network: () => answer(502) });
  for (const path of ["/api/state", "/auth/google", "/avatars/1.jpg"]) assert.equal(await w.get(path), null, path);
  assert.equal(await w.get("/", "POST"), null);
});

// (round 39) the server reads "//api/state" as "/api/state" (Plug drops
// empty parts of an address): a doubled slash must not slip a private
// answer past the rules above into the offline copy — a link opened as
// //api/state kept the signed-in person's state past sign-out
test("a doubled slash is the same address: //api/, //admin, //avatars/ … still never saved", async () => {
  const w = worker({ network: () => answer(200, "private") });
  for (const path of ["//api/state", "///api/chat?with=1", "//auth/google", "//avatars/1.jpg", "//admin", "//admin/log", "/admin//log", "//brand/icon-192.png"]) {
    for (const mode of [undefined, "navigate"]) {
      assert.equal(await w.get(path, "GET", mode), null, `${path} ${mode || ""}`);
      assert.equal(w.savedBody(path), undefined, `${path}: not saved`);
    }
  }
});

// (round 40) the server also decodes each part of an address ("/%61pi/state"
// is /api/state to the router): a percent-escape must not slip a private
// answer past the rules above into the offline copy either
test("a percent-escaped address is the same address: /%61pi/, /%61dmin … still never saved", async () => {
  const w = worker({ network: () => answer(200, "private") });
  for (const path of ["/%61pi/state", "/%61%70%69/state", "/%41pi/state".replace("%41", "%61"), "/%61uth/google", "/%61vatars/1.jpg", "/%61dmin", "/%61dmin/log", "/admin/%6Cog", "/%62rand/icon-192.png", "/%2F%61pi/state"]) {
    for (const mode of [undefined, "navigate"]) {
      assert.equal(await w.get(path, "GET", mode), null, `${path} ${mode || ""}`);
      assert.equal(w.savedBody(path), undefined, `${path}: not saved`);
    }
  }
  // a broken escape: not a private address, and the worker doesn't fail on it
  assert.notEqual(await w.get("/%E0%A4%A"), null);
});

// (round 40) whatever the address looks like: an answer the server marks
// no-store is never put in the offline copy (RFC 9111 §5.2.2.5: a cache
// "MUST NOT store any part of" a no-store answer)
test("an answer marked no-store is passed on, never saved", async () => {
  for (const cc of ["no-store", "No-Store", "max-age=0, no-store", "private, no-store"]) {
    const w = worker({ network: () => answer(200, "secret", { "cache-control": cc }) });
    const res = await w.get("/somewhere/new", "GET", "navigate");
    assert.equal(res && res.body, "secret", cc);
    await new Promise((r) => setImmediate(r));
    assert.equal(w.savedBody("/somewhere/new"), undefined, `${cc}: not saved`);
    assert.equal(w.savedBody("/"), undefined, `${cc}: not saved as home`);
  }
  // a plain answer still is (the rule is only for marked ones)
  const w = worker({ network: () => answer(200, "public", { "cache-control": "public, max-age=60" }) });
  await w.get("/somewhere/new");
  await new Promise((r) => setImmediate(r));
  assert.equal(w.savedBody("/somewhere/new"), "public");
});

// (round 41) "private" is not "no-store": it keeps an answer out of SHARED
// caches only (RFC 9111 §5.2.2.7) — this copy is the person's own. Every
// page carries Plug's default "max-age=0, private, must-revalidate": read as
// "never save", the home page was never kept and the app didn't open offline
test("a page marked private (Plug's default) is still kept for offline", async () => {
  for (const cc of ["max-age=0, private, must-revalidate", "private", "no-cache"]) {
    const w = worker({ network: () => answer(200, "home", { "cache-control": cc }) });
    await w.get("/", "GET", "navigate");
    await new Promise((r) => setImmediate(r));
    assert.equal(w.savedBody("/"), "home", cc);
  }
});

// (review round 3, 2026-12-10) the admin panel: its pages and the error log
// never kept in this browser (a shared phone kept them past "Sign out of
// admin"), never shown stale offline
test("/admin and everything under it is left to the browser (never saved)", async () => {
  const w = worker({ network: () => answer(502) });
  for (const path of ["/admin", "/admin/log", "/admin/dashboard/home"]) assert.equal(await w.get(path), null, path);
});

// ----- each language's own home (owner, 2026-11-05): "/" can be a redirect
// to /ja — a saved redirect can't be shown offline (browsers refuse it), so
// "/" isn't saved at install; the home the person opens is kept as "/" -----
const redirect = () => ({ status: 0, ok: false, type: "opaqueredirect", body: "", clone() { return redirect(); } });
const offline = () => {
  throw new TypeError("Failed to fetch");
};

test("the offline list doesn't download / (it can be a redirect); index.html, the English page, it does", () => {
  const list = SRC.match(/const ASSETS = \[([\s\S]*?)\];/)[1];
  assert.ok(!/"\.\/"/.test(list), "./ in the install list");
  assert.ok(/"index\.html"/.test(list));
});

test("/ answered by a redirect to the visitor's language: passed on, never saved", async () => {
  const w = worker({ network: () => redirect() });
  assert.equal((await w.get("/", "GET", "navigate")).type, "opaqueredirect");
  assert.equal(w.savedBody("/"), undefined);
});

test("a language's home opened: saved as itself and as / (the installed app's start)", async () => {
  const w = worker({ network: () => answer(200, "the app in Japanese") });
  await w.get("/ja", "GET", "navigate");
  assert.equal(w.savedBody("/ja"), "the app in Japanese");
  assert.equal(w.savedBody("/"), "the app in Japanese");
  // other pages: only as themselves
  const v = worker({ network: () => answer(200, "the terms") });
  await v.get("/ja/terms", "GET", "navigate");
  await v.get("/terms", "GET", "navigate");
  assert.equal(v.savedBody("/"), undefined, "a legal page never becomes the home page");
});

test("offline, / opens the home the person last used, in their language", async () => {
  const w = worker({ network: offline, saved: { "/": "the app in Japanese", "/index.html": "English" } });
  assert.equal((await w.get("/", "GET", "navigate")).body, "the app in Japanese");
  // a language's home never opened: that same saved home
  assert.equal((await w.get("/es", "GET", "navigate")).body, "the app in Japanese");
});

test("offline and no home saved yet: the English page (index.html)", async () => {
  const w = worker({ network: offline, saved: { "/index.html": "English" } });
  assert.equal((await w.get("/", "GET", "navigate")).body, "English");
  // a file isn't a page: never answered with the page — a network error
  assert.equal((await w.get("/app.js?vsn=1", "GET", "cors")).type, "error");
});

// ----- a weak signal (server review, 2026-11-13): connected, but nothing
// gets through — the request neither answers nor fails, and the browser
// gives up only after a minute or more: a white screen all that time. The
// network gets a few seconds, then the saved copy is shown (Workbox's
// NetworkFirst "networkTimeoutSeconds") — and the fresh copy, if it ever
// comes, is still saved for next time -----
const settled = (p) => Promise.race([p.then((v) => ({ v })), new Promise((r) => setImmediate(() => r("pending")))]);

test("a weak signal: after a few seconds, the saved copy", async () => {
  let answerLate;
  const w = worker({ network: () => new Promise((r) => (answerLate = r)), saved: { "/": "saved app" } });
  const res = w.start("/", "GET", "navigate");
  assert.equal(await settled(res), "pending", "answered before the network had its chance");
  const limit = w.timers.map((t) => t.ms);
  assert.ok(limit.length === 1 && limit[0] >= 3000 && limit[0] <= 5000, `the wait: ${limit}`);
  w.fire();
  assert.equal((await res).body, "saved app");
  // the network answers in the end: kept for next time
  answerLate(answer(200, "new app"));
  await new Promise((r) => setImmediate(r));
  await new Promise((r) => setImmediate(r));
  assert.equal(w.savedBody("/"), "new app");
});

test("a weak signal and nothing saved: it keeps waiting for the network", async () => {
  let answerLate;
  const w = worker({ network: () => new Promise((r) => (answerLate = r)) });
  const res = w.start("/app.js?vsn=1");
  w.fire();
  assert.equal(await settled(res), "pending", "gave up with nothing to show");
  answerLate(answer(200, "the file"));
  assert.equal((await res).body, "the file");
});

test("a quick answer never waits for the timer", async () => {
  const w = worker({ network: () => answer(200, "new app"), saved: { "/": "saved app" } });
  const res = w.start("/");
  assert.equal((await settled(res)).v.body, "new app");
});

// (round 37) a deploy's new worker keeps the files the home page names —
// the admin's color sheet too (/brand.css?c=…): every page waits for it, so
// missing after a deploy (the old cache wiped), the first launch on a weak
// signal was a white screen until it gave up
test("a new copy installing keeps the color sheet the home page names", async () => {
  const page = `<html lang="en"><head><link rel="stylesheet" href="/brand.css?c=66bb6a"><script src="/app.js?vsn=abc"></script></head></html>`;
  const w = worker({
    saved: { "/": page },
    network: (url) => answer(200, url.endsWith("/") ? page : "file " + url),
  });
  await w.install();
  assert.equal(w.savedBody("/brand.css?c=66bb6a"), "file " + ORIGIN + "/brand.css?c=66bb6a");
  assert.equal(w.savedBody("/app.js?vsn=abc"), "file " + ORIGIN + "/app.js?vsn=abc");
});

// (round 38) the FIRST install — nothing saved before, no "/" to read: the
// English fallback (index.html, saved by the list) names the color sheet
// too, and offline it's that page that opens — so it's kept as well
test("a first install keeps the color sheet the saved index.html names", async () => {
  const page = `<html lang="en"><head><link rel="stylesheet" href="/brand.css?c=66bb6a"></head></html>`;
  const w = worker({
    network: (url) => answer(200, url.endsWith("/index.html") ? page : "file " + url),
  });
  await w.install();
  assert.equal(w.savedBody("/index.html"), page);
  assert.equal(w.savedBody("/brand.css?c=66bb6a"), "file " + ORIGIN + "/brand.css?c=66bb6a");
});

// (round 39: keepNamed's other two ways) a named file already saved isn't
// fetched again; one that fails (a 404, no signal) never fails the install
// — the app's own files are saved all the same
test("install: a named file already saved isn't fetched again; one that fails doesn't fail the install", async () => {
  const page = `<html lang="en"><head><link rel="stylesheet" href="/brand.css?c=66bb6a"><script src="/extra.js?vsn=1"></script></head></html>`;
  const asked = [];
  const w = worker({
    saved: { "/brand.css?c=66bb6a": "saved before" },
    network: (url) => {
      asked.push(url);
      if (url.endsWith("/index.html")) return answer(200, page);
      if (url.includes("/extra.js")) return answer(404, "gone");
      return answer(200, "file " + url);
    },
  });
  await w.install();
  assert.equal(w.savedBody("/index.html"), page, "the install went on");
  assert.equal(w.savedBody("/brand.css?c=66bb6a"), "saved before");
  assert.ok(!asked.some((u) => u.includes("/brand.css")), "the saved one not fetched again");
  assert.ok(asked.some((u) => u.includes("/extra.js")), "the failing one was tried");
  assert.equal(w.savedBody("/extra.js?vsn=1"), undefined, "…and not saved");
});

// (round 37) the admin's color sheet is kept as the app's files are —
// every page waits for it: passed by, a weak signal was a white screen
test("the color sheet: kept, and on a weak signal the saved copy", async () => {
  const w = worker({ network: () => answer(200, ":root{--accent:#66bb6a}") });
  const res = await w.get("/brand.css?c=66bb6a");
  assert.equal(res.body, ":root{--accent:#66bb6a}");
  assert.equal(w.savedBody("/brand.css?c=66bb6a"), ":root{--accent:#66bb6a}");
  const weak = worker({ saved: { "/brand.css?c=66bb6a": "saved" }, network: () => new Promise(() => {}) });
  const p = weak.start("/brand.css?c=66bb6a");
  weak.fire();
  assert.equal((await p).body, "saved");
});

test("the admin's pictures (/brand/…) are left to the browser", async () => {
  const w = worker({ network: () => answer(200, "png") });
  assert.equal(await w.get("/brand/icon-192.png?v=1"), null);
});


// ----- (review round N6 — Workbox's NetworkFirst networkTimeoutSeconds)
// the admin's car and hand (/brand/car…, /brand/hand…): the browser's own
// cache keeps them, never this one — but on a weak or dead signal the
// app's own stands in after the same wait, never a minute's blank; never
// saved here under her picture's address (round 4). Her logo and preview:
// left to the browser as before -----
test("her car on a weak signal: after the wait, the app's own — never saved as hers", async () => {
  let answerLate;
  const w = worker({ network: () => new Promise((r) => (answerLate = r)), saved: { "/car.png?vsn=x": "CAR" } });
  const res = w.start("/brand/car.png?v=abc123abc123");
  assert.equal(await settled(res), "pending", "answered before the network had its chance");
  w.fire();
  assert.equal((await res).body, "CAR");
  answerLate(answer(200, "HERS"));
  await new Promise((r) => setImmediate(r));
  await new Promise((r) => setImmediate(r));
  assert.equal(w.savedBody("/brand/car.png?v=abc123abc123"), undefined, "never kept here");
});

test("her hand with no signal: the app's own at once; her answer when it comes: hers, not saved", async () => {
  const off = worker({
    network: () => {
      throw new TypeError("Failed to fetch");
    },
    saved: { "/hand.svg?vsn=y": "HAND" },
  });
  assert.equal((await off.get("/brand/hand.png?v=abc123abc123")).body, "HAND");
  const on = worker({ network: (u) => answer(200, "HERS " + u), saved: { "/hand.svg?vsn=y": "HAND" } });
  assert.equal((await on.get("/brand/hand.png?v=abc123abc123")).body, "HERS " + ORIGIN + "/brand/hand.png?v=abc123abc123");
  assert.equal(on.savedBody("/brand/hand.png?v=abc123abc123"), undefined);
});

test("her logo and preview picture: still left to the browser", async () => {
  const w = worker({ network: () => answer(200, "x") });
  assert.equal(w.start("/brand/icon-192.png?v=abc123abc123"), null);
  assert.equal(w.start("/brand/preview.jpg?v=abc123abc123"), null);
});

// (review round N7) asked from the admin panel — her Look card, which shows
// what she saved: never the app's own in its place, whatever the signal
test("her car asked from the admin panel: left to the browser — the card shows the truth", async () => {
  const w = worker({ network: () => new Promise(() => {}), saved: { "/car.png?vsn=x": "CAR" } });
  assert.equal(w.start("/brand/car.png?v=abc123abc123", "GET", "no-cors", ORIGIN + "/admin"), null);
  assert.equal(w.start("/brand/hand.png?v=abc123abc123", "GET", "no-cors", ORIGIN + "/admin/approvals"), null);
  // (from the app: the worker's, as before)
  assert.notEqual(w.start("/brand/car.png?v=abc123abc123", "GET", "no-cors", ORIGIN + "/"), null);
});

// (review round N7) her picture answered badly (a 404 after a reset, a 5xx):
// the app's own; nothing saved and no signal: an error, said; a weak
// signal and nothing saved: still waiting for the network
test("her car: a bad answer → the app's own; nothing saved → an error, or still waiting", async () => {
  const bad = worker({ network: () => answer(503, "down"), saved: { "/car.png?vsn=x": "CAR" } });
  assert.equal((await bad.get("/brand/car.png?v=abc123abc123")).body, "CAR");
  const none = worker({
    network: () => {
      throw new TypeError("Failed to fetch");
    },
  });
  assert.equal((await none.get("/brand/car.png?v=abc123abc123")).type, "error");
  let late;
  const weak = worker({ network: () => new Promise((r) => (late = r)) });
  const res = weak.start("/brand/car.png?v=abc123abc123");
  weak.fire();
  assert.equal(await settled(res), "pending", "gave up with nothing to show");
  late(answer(200, "HERS"));
  assert.equal((await res).body, "HERS");
});
