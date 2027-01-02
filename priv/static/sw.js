// named after the build when served (HoodrideWeb.PageController): no bumping
const CACHE = "hoodride-dev";
// everything the shell needs to BOOT must be install-time cached — h3,
// phoenix and maplibre are load-bearing, not optional (found by the
// offline-cache audit; maplibre is vendored so this list is complete).
// Served as "app.js?vsn=<fingerprint>" — the page's exact addresses
// (HoodrideWeb.StaticVersions): offline, only an exact match is found — or,
// for one of the list's own files asked for by its name alone, its saved
// copy (SAVED_PATHS below).
// (not "./": the home page can be a redirect to the visitor's language,
// /ja — a saved redirect can't be shown offline. The home page the person
// opens is saved as it's used, below; index.html is the English fallback)
const ASSETS = [
  "index.html",
  "styles.css",
  "app.js",
  "h3-js.umd.js",
  "i18n.js",
  "viewport.js",
  "sync.js",
  "errors.js",
  "sendfilter.js",
  "locator.js",
  "browse.js",
  "rehydrate.js",
  "update.js",
  "session.js",
  "ridepos.js",
  "reveal_queue.js",
  "mapframe.js",
  "msgcopy.js",
  "boot.js",
  "avatarretry.js",
  "distance.js",
  "modestore.js",
  "viewstore.js",
  "readstore.js",
  "chatstore.js",
  "tripstore.js",
  "others.js",
  "requestform.js",
  "car.js",
  "icons.js",
  "avatar.js",
  "msgcount.js",
  "payments.js",
  "chatlist.js",
  "chatmerge.js",
  "chatscroll.js",
  "navlink.js",
  "googlerefresh.js",
  "langswitch.js",
  "nearby.js",
  "turnstile.js",
  "bowser.js",
  "device.js",
  "loadcheck.js",
  "qr-hoodride.svg",
  "translate.svg",
  "phoenix.min.js",
  "maplibre-gl.js",
  "maplibre-gl.css",
  "manifest.json",
  "car.png",
  "car-avatar.png",
  "hand.svg",
  "pin.svg",
  "compass.svg",
  "coin.svg",
  "phone.svg",
  "trips.svg",
  "flag.svg",
  "memo.svg",
  "requests.svg",
  "chat.svg",
  "hand-avatar.svg",
  "person.svg",
  "github-invertocat-white.svg",
  "discord-symbol-white.svg",
  "favicon.ico",
  "icon-180.png",
  "icon-192.png",
  // (a renamed app without a logo: the car alone — round 59)
  "icon-plain-180.png",
  "icon-plain-192.png",
];
// The saved list's own files by their names alone (cleanup batch — round N5
// for the car and hand): one asked for by name, NO version of its own — an
// icon the app draws, the admin's car or hand failed — is found offline
// under its versioned address (the Cache API's ignoreSearch — the first
// saved copy: icons only are asked for by name). One asked for
// under a version is never given another version's file (round C3: a newer
// page on a slow signal, an older worker's copy, would run old code in a
// new page — a missing file is caught and said, HoodLoadCheck). (Read from
// the list itself, which the server stamps with the versions — never a
// second list of names that could miss one)
const SAVED_PATHS = new Set(ASSETS.map((a) => new URL(a, self.location.origin).pathname));

self.addEventListener("install", (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(ASSETS).then(() => keepFallback(c)).then(() => keepHome(c))));
  self.skipWaiting();
});

// the files a page names that the list above doesn't (its language's
// words: i18n-ja.js; the admin's color sheet, /brand.css?c=… — every page
// waits for it: missing, a weak signal was a white screen — round 37)
async function keepNamed(c, html) {
  const files = [...html.matchAll(/(?:src|href)="(\/?[\w.-]+\.(?:js|css|svg|png)(?:\?(?:vsn=[\w-]*|c=[0-9a-fA-F]{6}))?)"/g)].map((m) => m[1]);
  await Promise.all(files.map((f) => c.match(f).then((hit) => hit || c.add(f).catch(() => {}))));
}

// the English fallback (index.html, saved by the list) — what opens offline
// before any home page is kept: the files it names too, from the FIRST
// install on (no old "/" to read then: round 38)
async function keepFallback(c) {
  try {
    const page = await c.match("index.html");
    if (page) await keepNamed(c, await page.clone().text());
  } catch (_) {}
}

// The home page in the person's language, kept by the NEW copy too (U1,
// owner 2026-11-11): the old copy had it only because it was opened —
// after a deploy (the old copy wiped at activate) the app opened offline
// in English. Its language read from the old copy's "/" (still there
// during install), its page and the files it names (its language's words:
// i18n-ja.js) fetched fresh. Never fails the install: at worst, English.
async function keepHome(c) {
  try {
    const home = new Request(self.location.origin + "/");
    const old = await caches.match(home);
    if (!old) return;
    const lang = ((await old.text()).match(/<html[^>]*\slang="([^"]+)"/) || [])[1];
    if (!lang || !/^[A-Za-z]{2,3}(-[A-Za-z0-9]+)?$/.test(lang)) return;
    const address = lang === "en" ? "/" : "/" + lang;
    const res = await fetch(address, { redirect: "manual" });
    if (!res.ok) return;
    const html = await res.clone().text();
    // (a fresh copy: "/" is opened as the app's start — never a redirect)
    const page = () => new Response(html, { headers: res.headers });
    await c.put(home, page());
    if (address !== "/") await c.put(new Request(self.location.origin + address), page());
    await keepNamed(c, html);
  } catch (_) {}
}

// a new CACHE name wipes every older cache — including whatever an older
// worker stored that it shouldn't have (see the fetch rule below)
self.addEventListener("activate", (e) => {
  e.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

// Only OUR OWN app files are cached, never /api/ or /auth/:
// - /api/state (the chat list) and /api/chat (a chat's messages) carry
//   message text — /api/state carried every conversation's, with the
//   ride. Cached, it would outlive logout on a shared
//   device and come back offline as stale "truth".
// - other sites (map tiles, the map style) are left to the browser's own
//   HTTP cache, which follows the provider's headers and its own size
//   limits. Caching them here grew without bound (Workbox warns this is
//   the top cause of quota blow-ups) and kept a record of every area viewed.
// Network first, fall back to cache when offline.
self.addEventListener("fetch", (e) => {
  if (e.request.method !== "GET") return;
  const url = new URL(e.request.url);
  if (url.origin !== self.location.origin) return;
  // (the address as the server reads it: it drops empty parts — "//api/state"
  // is /api/state — and decodes each part — "/%61pi/state" is too — so
  // neither can slip a private answer past the rules below into the offline
  // copy: rounds 39, 40)
  const path = url.pathname
    .split("/")
    .map((part) => {
      try {
        return decodeURIComponent(part);
      } catch {
        return part;
      }
    })
    .join("/")
    .replace(/\/{2,}/g, "/");
  if (path.startsWith("/api/") || path.startsWith("/auth/")) return;
  // profile photos: the browser's own cache keeps them (private, immutable);
  // a copy here would hold others' photos past a sign-out, errors included
  if (path.startsWith("/avatars/")) return;
  // the admin panel: its pages and the error log never kept here (a shared
  // phone kept them past "Sign out of admin"; offline, a stale panel —
  // review round 3, 2026-12-10)
  if (path === "/admin" || path.startsWith("/admin/")) return;
  // the admin's logo, preview picture, car and hand (/brand/…): versioned addresses
  // the browser's own cache keeps — a copy here kept the app's own stand-in
  // picture under a picture's address (round 4). (/brand.css, the color, is
  // kept as the app's files are: a stylesheet every page waits for — passed
  // by, a weak signal held the saved app on a white screen until it gave
  // up, minutes: round 37, weaksignal)
  // (review round N6 — Workbox's NetworkFirst networkTimeoutSeconds) the
  // admin's car and hand: the network, as before — but on a weak or dead
  // signal, after the same wait, the app's own from the offline copy
  // (never saved here under her picture's address: round 4). (The names
  // in backticks: the server stamps quoted ones with their versions)
  const mine = path.match(/^\/brand\/(car|hand)/);
  // (asked from the admin panel — her Look card shows what she saved:
  // never the app's own in its place, whatever the signal — round N7)
  const fromAdmin = (() => {
    try {
      const p = new URL(e.request.referrer || "", url.origin).pathname;
      return p === "/admin" || p.startsWith("/admin/");
    } catch {
      return false;
    }
  })();
  if (mine && fromAdmin) return;
  if (mine) {
    const own = () => caches.match(url.origin + (mine[1] === "car" ? `/car.png` : `/hand.svg`), { ignoreSearch: true });
    const net = fetch(e.request);
    let wait;
    const late = new Promise((r) => (wait = setTimeout(r, NETWORK_WAIT_MS))).then(own).then((hit) => hit || net);
    net.then(() => clearTimeout(wait), () => clearTimeout(wait));
    const answered = net.then(
      (res) => (res.ok ? res : own().then((hit) => hit || res)),
      () => own()
    );
    e.respondWith(Promise.race([answered, late]).then((res) => res || Response.error()));
    return;
  }
  if (path.startsWith("/brand/")) return;

  // the home page in a language (/, /ja, /pt-BR): "/" sends a visitor to
  // theirs, so the one they opened is also kept as "/" — offline, "/" (the
  // installed app's start) opens it, in their language
  const home = path === "/" || /^\/[A-Za-z]{2,3}(-[A-Za-z0-9]+)?$/.test(path);
  const saved = () =>
    caches.match(e.request).then((hit) => {
      // (any file of the saved list asked for by name — an icon the app
      // draws, the admin's car or hand failed offline (app.js ownPicture):
      // its saved copy is under its versioned address — found by the Cache
      // API's ignoreSearch. Each deploy's cache holds its own build (a page
      // still open from before may add its older copies — only icons are
      // asked for by name: harmless). Review round N5; cleanup batch)
      if (!hit && !url.search && SAVED_PATHS.has(path)) return caches.match(e.request, { ignoreSearch: true });
      if (hit || e.request.mode !== "navigate") return hit;
      return caches.match(new Request(url.origin + "/")).then((h) => h || caches.match(new Request(url.origin + "/index.html")));
    });

  const network = fetch(e.request)
    .then((res) => {
      // only a good answer: while the server is down Cloudflare answers
      // with its own error page, which must never replace the good copy.
      // (A redirect is never ok here: never saved)
      // (and never one the server marks no-store — the app's answers about
      // the person all are (Router) — whatever its address: RFC 9111
      // §5.2.2.5, round 40. Not "private": that keeps an answer out of
      // SHARED caches only (§5.2.2.7) and every page carries it (Plug's
      // default) — read as "never save", the app never opened offline: round 41)
      const cc = (res.headers && res.headers.get("cache-control")) || "";
      if (res.ok && !/(^|[\s,])no-store\b/i.test(cc)) {
        const copy = res.clone();
        const again = home ? res.clone() : null;
        caches.open(CACHE).then((c) => {
          c.put(e.request, copy);
          if (again) c.put(new Request(url.origin + "/"), again);
        });
      }
      // the server down (Cloudflare's 502/530 page, a restart's 503): the
      // saved app instead — it says "Can't reach Hood Ride — retrying…" and
      // comes back by itself. A 4xx is a real answer: passed on
      if (res.status >= 500) return saved().then((hit) => hit || res);
      return res;
    })
    .catch(() => saved());

  // A weak signal: connected, but nothing gets through — the request
  // neither answers nor fails, and the browser gives up only after a minute
  // or more: a white screen all that time (server review, 2026-11-13). So
  // the network gets NETWORK_WAIT_MS, then the saved copy is shown (it
  // reconnects by itself, as offline); with nothing saved, it keeps waiting.
  // The standard form: Workbox's NetworkFirst `networkTimeoutSeconds`.
  // (sw.test.mjs "a weak signal")
  let timer;
  const slow = new Promise((r) => (timer = setTimeout(r, NETWORK_WAIT_MS)))
    .then(() => saved())
    .then((hit) => hit || network);
  network.then(() => clearTimeout(timer));

  // the fresh copy, if it comes after all, is still saved for next time
  e.waitUntil(network);
  // nothing at all (no signal, nothing saved): a network error, said so —
  // "nothing" (undefined) is one in the spec, but Chrome tried the network
  // again and Firefox failed it: one answer everywhere. A script the page
  // then hears as not arrived (HoodLoadCheck; owner, 2026-11-19)
  e.respondWith(Promise.race([network, slow]).then((res) => res || Response.error()));
});

// how long the network gets before the saved copy is shown
const NETWORK_WAIT_MS = 4000;
