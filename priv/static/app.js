// ============================================================
// Hood Ride — PWA frontend.
// Real mode (default): Phoenix channels — geo cells, chat,
// requests, rides. Demo mode (?demo=1, or no backend): mocks.
// ============================================================

// ===== Error reports (owner, 2026-11-10) — FIRST, before anything can throw =====
// An unexpected error: a small report to the server — WHAT broke, never who
// (HoodErrors: scrubbed, each once, at most 5 a minute / 30 a session).
// errors.js caught any error since the page began; from here the app takes
// them. The reporter is made at the first report, from what's already
// loaded — so a crash while this very file is starting is reported too.
let errorReports = null;
function reportError(e, where = "other") {
  if (typeof HoodErrors === "undefined") return; // its file didn't load: no reports
  // a network failure (no signal, a blip, the map's files) is the network,
  // not a bug — not reported (found by its own journey, 2026-11-10)
  if (HoodErrors.isNetwork(e)) return;
  // one of the page's files didn't arrive: what crashes now is its echo —
  // the load check (loadcheck.js) reports the file itself, once (the one
  // phone, 2026-11-19: two crash reports, the cause in neither). Only a
  // language's words or the check missing: the app runs — reported on
  if (HoodErrors.appFileMissing()) return;
  // made during the start, before the load check has looked: it waits for
  // it — an echo of a file that arrived empty is dropped (seventh review)
  if (!HoodErrors.settledYet()) return void HoodErrors.whenSettled(() => reportError(e, where));
  if (!errorReports) {
    // (the device too: an iPad reported as one — round SG review)
    const br = typeof HoodSendFilter !== "undefined" ? HoodSendFilter.browserOf(navigator.userAgent, !!navigator.brave, deviceInfo()) : {};
    errorReports = HoodErrors.create({
      send: (r) => {
        // the demo talks to no server — asked at send time (a visitor's demo
        // starts after the app has); before DEMO exists: not the demo
        let demo = false;
        try {
          demo = DEMO;
        } catch (_) {}
        if (demo) return;
        fetch("/api/client-error", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(r), keepalive: true, credentials: "same-origin" }).catch(() => {});
      },
      now: () => Date.now(),
      build: (document.querySelector('meta[name="hoodride-build"]') || {}).content || "?",
      // ("Samsung Internet" — one word: the server takes no spaces there)
      browser: `${String(br.app || "Browser").replace(/\s+/g, "")}/${br.platform || "other"}`,
    });
  }
  errorReports.report(e, where);
}
if (typeof HoodErrors !== "undefined") HoodErrors.attach((e) => reportError(e));

// every visible message through t("…") with its English as the key
// (i18n.js; `mix hoodride.i18n.extract` collects them). Set when SHOWN,
// never once at load — the language is chosen after the scripts load
const { t, tc, tn } = HoodI18n;


const H3_RES = 8; // cell topics / registration (coarse)
const H3_DISPLAY_RES = 9; // car + hand display fuzz: ~block-level (research's ~200m sweet spot)
const AGG_RESES = [7, 5]; // aggregate-tier ladder, tried in order when markers overflow
// the one watch budget, at every altitude: the cells we ask the server for
// (screen + margin). Below the server's 120 cap (WorldChannel @max_watch)
// with headroom.
const MAX_WATCHED_CELLS = 110;
// the wire protocol this app speaks — must equal the server's
// (HoodrideWeb.WorldChannel @protocol); a mismatch offers a reload
const PROTOCOL = 6;
// messages an open chat keeps: the server's own (Limits.chat_history —
// LimitsTest checks the two agree)
const CHAT_KEEP = 20;
// a chat the other person ended (or a block, or someone away) stays here,
// read-only, this long so it can be reported — then goes: the server's own
// (Limits.ended_chat_keep_ms — LimitsTest; owner, 2026-12-16)
const ENDED_CHAT_KEEP_MS = 1209600000;
// this phone's read marks kept for chats on pages not loaded yet (the
// newest; applyReadState): a few bytes each, ten pages of chats
const READ_KEEP_UNLOADED = 300;

// ===== Auth =====
const auth = {
  devName() {
    let n = localStorage.getItem("hoodride_dev_name");
    if (!n) {
      n = "Tester-" + Math.random().toString(36).slice(2, 6);
      localStorage.setItem("hoodride_dev_name", n);
    }
    return n;
  },

  // The real provider (Google, Facebook) everywhere but this machine
  // (HoodSession.loginRoute → "dev" here). It used to call the dev login
  // and, when that failed (prod), silently enter a FAKE demo profile —
  // nobody could really sign in. Demo mode is ?demo=1 only.
  async signIn(provider) {
    if (HoodSession.loginRoute(location.hostname) !== "dev") {
      // Cloudflare's check first, when it's on (HoodTurnstile; the server
      // allows a start only with a passed one — HoodrideWeb.Turnstile)
      const meta = document.querySelector('meta[name="hoodride-turnstile"]');
      const go = await HoodTurnstile.start(provider, {
        siteKey: meta && meta.content,
        getTurnstile: () => HoodTurnstile.load(document, window),
        container: $("turnstile-box"),
        lang: HoodI18n.lang(),
        post: async (body) =>
          (
            await apiFetch("/auth/start", {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify(body),
            })
          ).json(),
      });
      if (go.url) {
        // (said, before it goes: back from the provider, the page kept by
        // the back/forward cache, its button is ready again — handleLogin;
        // never back from another page mid-check: round 48)
        auth.leaving = true;
        location.href = go.url;
        return new Promise(() => {}); // leaving the page
      }
      return { real: false, reason: go.error };
    }
    try {
      const res = await apiFetch("/api/dev_login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        // no photo: a test account looks like anyone without one (avatar.js)
        body: JSON.stringify({ name: this.devName() }),
      });
      if (res.ok) {
        const st = await (await apiFetch("/api/state?chats=list")).json();
        if (st.user) return { real: true, state: st };
      }
    } catch (_) {}
    return { real: false };
  },

  // the old fake sign-in kept a "hoodride_user" here: gone (it's cleared on
  // load too — a browser that still has one never enters on it)
  signOut() {
    try {
      localStorage.removeItem("hoodride_user");
    } catch (_) {}
  },
};

// The car wherever the app shows one is the owner's picture (car.png) —
// never the emoji, which every phone draws its own way (and red). Text
// that starts with CAR shows the picture, then the words (setIconText).
const CAR = "\u{1F697} ";
// (the admin's own car and raised hand, when set — Hoodride.BrandFiles,
// next batch: the page's meta; else the app's own pictures)
const appIcon = (kind) => (document.querySelector(`meta[name="hoodride-icon-${kind}"]`) || {}).content || null;
const CAR_SRC = appIcon("car") || "car.png";
const HAND_SRC = appIcon("hand") || "hand.svg";
// The admin's car or hand that fails to load — offline, the phone's copy
// gone — shows the app's own (kept by the offline copy), wherever it is.
// On EACH picture (review round N3 — the HTML spec: an image's error is a
// task fired at the image and its ancestors only: a picture not on the page
// yet — a marker drawn before it's shown — never reached a listener on the
// document); where a photo would be, the app's own ROUND car or hand. Never
// a loop: the app's own picture isn't the admin's address
function brandKind(img) {
  let path = "";
  try {
    path = new URL(img.getAttribute("src") || "", location.href).pathname;
  } catch (_) {
    return null;
  }
  return path.startsWith("/brand/car") ? "car" : path.startsWith("/brand/hand") ? "hand" : null;
}
// (review round N5 — negative caching) her picture failed: remembered a
// while — a car or ✋ drawn meanwhile is the app's own at once, never asked
// for again and blank till it fails too
const OWN_PICTURE_FOR_MS = 60_000;
const ownSince = {};
// (the page's own steady clock — a phone's clock set back never stretches
// it: round N6)
const ownFor = (kind) => performance.now() - (ownSince[kind] ?? -Infinity) < OWN_PICTURE_FOR_MS;
function ownPicture(img) {
  const kind = brandKind(img);
  if (!kind) return;
  ownSince[kind] = performance.now();
  if (img.classList.contains("avatar-icon")) {
    img.classList.remove("avatar-icon");
    img.src = kind === "car" ? "car-avatar.png" : "hand-avatar.svg";
  } else img.src = kind === "car" ? "car.png" : "hand.svg";
  // (round D2 — web.dev: an image's own width and height: the app's car's,
  // never the admin's left on it)
  if (kind === "car" && img.hasAttribute("width")) {
    const own = img.getAttribute("src") === "car.png" ? [384, 213] : [96, 96];
    img.width = own[0];
    img.height = own[1];
  }
}
function watchOwnPicture(img) {
  img.addEventListener("error", () => ownPicture(img), { once: true });
  return img;
}
// the page's own (the server's: Drive, Need a ride, I'm here, Your car) —
// one that failed before this script ran (its error long gone: complete,
// no size — the HTML spec) put right now; the rest watched
document.querySelectorAll("img").forEach((img) => {
  if (!brandKind(img)) return;
  if (img.complete && img.naturalWidth === 0) ownPicture(img);
  else watchOwnPicture(img);
});
// (cleanup batch — web.dev: an image's own width and height, so its box is
// kept before it loads: the admin's, from the page's meta; the app's own,
// 384 × 213)
const carMeta = document.querySelector('meta[name="hoodride-icon-car"]');
const CAR_SIZE = carMeta && carMeta.dataset.width ? [Number(carMeta.dataset.width), Number(carMeta.dataset.height)] : null;
function carIcon(cls = "car-icon") {
  const i = document.createElement("img");
  const src = ownFor("car") ? "car.png" : CAR_SRC;
  if (src !== "car.png") watchOwnPicture(i);
  const [w, h] = src !== "car.png" && CAR_SIZE ? CAR_SIZE : [384, 213];
  i.width = w;
  i.height = h;
  i.src = src;
  i.alt = "";
  i.className = cls;
  return i;
}
// the other icons too (✋ 📍 🧭 💬): pictures, wherever the text has the
// emoji (icons.js). Each picture says which emoji it stands for
// (data-emoji) — the car's doesn't, it was always just the car.
function iconImg({ emoji, src }) {
  if (src === "car.png") return carIcon();
  const i = document.createElement("img");
  const hand = ownFor("hand") ? "hand.svg" : HAND_SRC;
  if (src === "hand.svg" && hand !== "hand.svg") watchOwnPicture(i);
  i.src = src === "hand.svg" ? hand : src;
  i.alt = "";
  i.className = "emoji-icon";
  i.dataset.emoji = emoji;
  return i;
}
// text: a string (its emoji shown as pictures), or a list of strings and
// {raw} — words shown exactly as written (what someone typed in a chat)
function setIconText(el, text) {
  // the same words again, still on screen: left as they are — a picture's
  // animation (the 📍 pulsing while finding your location) would start
  // over on every redraw and, redrawn often, never get past its delay
  const key = JSON.stringify(text);
  const nodes = el._iconNodes;
  if (el._iconKey === key && nodes && nodes.length === el.childNodes.length && nodes.every((n, i) => n === el.childNodes[i])) return;
  const items = Array.isArray(text) ? text : [text];
  el.replaceChildren(
    ...items.flatMap((item) =>
      typeof item === "string" ? HoodIcons.parts(item).map((x) => (typeof x === "string" ? x : iconImg(x))) : [item.raw]
    )
  );
  el._iconKey = key;
  el._iconNodes = [...el.childNodes];
}

// ===== Geo helpers =====
const DEFAULT_POS = { lat: 40.7128, lng: -74.006 };

const metersBetween = HoodSendFilter.metersBetween;

function offsetPos(pos, dxMeters, dyMeters) {
  return {
    lat: pos.lat + dyMeters / 111320,
    lng: pos.lng + dxMeters / (111320 * Math.cos((pos.lat * Math.PI) / 180)),
  };
}

function stepToward(from, to, meters) {
  const total = metersBetween(from, to);
  if (total <= meters) return { ...to };
  const frac = meters / total;
  return { lat: from.lat + (to.lat - from.lat) * frac, lng: from.lng + (to.lng - from.lng) * frac };
}

// "0.9 mi away" / "1.4 km away" / "nearby": the drive,
// estimated, in this browser's unit (HoodDistance — why 1.3, what it
// measures to, and how the unit is picked)
const UNIT = HoodDistance.unitOf(navigator.languages || [navigator.language]);
const away = (m) => HoodDistance.away(m, UNIT);

// ===== State =====
const state = {
  mode: "rider",
  me: { ...DEFAULT_POS },
  haveFix: false,
  worldSpawned: false,
  handRaised: false,
  online: false,
  ride: null, // {peer, status, id?, role?}
  pinPos: null,
  pinArmed: false,
  // a request form's place being picked on the map: "pickup" | "dest" | null
  pickArmed: null,
  chatPeer: null,
  chatView: "msgs",
  cardPeer: null,
  pileKey: null, // the pile whose list is open ("type:spot"), if any
  realUser: null,
};

// Google can leave a bare "#" on its redirect back, and the browser carries
// it over our redirect to "/" (hoodride.app/#): tidy it away — same page, same
// ?query; replaceState, so no reload and no extra Back step
if (location.href.endsWith("#")) history.replaceState(null, "", location.pathname + location.search);

let DEMO = new URLSearchParams(location.search).has("demo");

let map, meMarker, pinMarker;

// ----- demo world -----
const drivers = [];
let mockHand = null;
let handPingTimer = null;
let carSheetOpener = null; // set when the car sheet opens
let demandTimer = null;
let requestTimer = null;
let bannerTimer = null;
// the message showing is location's own (transientBanner's fromLoc)
let bannerIsLoc = false;
// "until closed": the longest a browser's timer can be (24 days)
const BANNER_STAYS_MS = 2 ** 31 - 1;
// ◎ tapped: what location says next is its answer — said even while her
// request waits (round DA review, 2026-12-08)
// (until it's answered — the browser's own question can sit 25 s and more;
// a 20 s window dropped a late answer: round SI review. A reading answers
// it too; 2 minutes at most, a tap no reading or message ever answered)
let locTapPendingAt = -Infinity;
const LOC_TAP_ANSWER_MS = 120000;
// what location says by itself ("blocked", "only approximate", …). While
// her request waits, "blocked / off" is left unsaid — "⏳ Waiting for the
// driver…" stays; location says it again itself when the ride starts (it
// matters then — owner (b), later list #13, 2026-12-08). Unless it answers
// her own ◎ tap. Everything else ("only approximate") is said as always —
// held, it was never said (rounds DA/DB review: the hold kept breaking)
function onLocMessage(text) {
  const waiting = state.ride && state.ride.status === "requested";
  const blocked = loc.status === "denied" || loc.status === "unavailable";
  const answersTap = Date.now() - locTapPendingAt <= LOC_TAP_ANSWER_MS;
  // (only a "blocked / off" is the tap's answer here: an "only approximate"
  // said first ended the wait, and the "blocked" after it went unsaid —
  // round SK review)
  if (blocked) locTapPendingAt = -Infinity;
  if (waiting && blocked && !answersTap) return;
  // refused: steps to follow, partly in Settings — they went after 12 s, too
  // soon to read. They stay until closed (✕) — Flutter's messages with
  // something to do stay too — but only where the banner has nothing else to
  // say: a shift, a ride or "Reconnecting…" is never hidden behind them
  // (owner, 2026-12-30)
  const stays = loc.status === "denied" && !contextBanner();
  transientBanner(text, stays ? BANNER_STAYS_MS : 12000, true);
  if (stays) addBannerClose();
}
// her request just sent: a "blocked / off" message still up from before
// (said as she filled the form) gives way — the wait is said now; location
// says it again when the ride starts
function clearBlockedLocMessage() {
  if (!bannerIsLoc || !bannerTimer || !(loc.status === "denied" || loc.status === "unavailable")) return;
  clearTimeout(bannerTimer);
  bannerTimer = null;
  bannerIsLoc = false;
}
// a request/accept on its way: the button's label while waiting, or null
// (startRideAction; here, early, because refreshControls reads it)
let rideActionInFlight = null;
// …and for whom: its "Accepting…" shows in THEIR chat only (the Requests
// list's Accept left another rider's chat reading it: review, 2026-12-04)
let rideActionPeer = null;

// ----- real world -----
let socket = null;
let userChannel = null;
let rideChannel = null;
// the ride's channel set aside by a re-read (resetMirror), for this turn only
let keptRideChannel = null;
// the live connection: "Reconnecting…" while it's down (sync.js), and ✋ /
// Go online refused until it's back — never "they can see you" when the
// server heard nothing (owner, 2026-10-30)
const connWatch = HoodSync.createConnWatch({
  onChange: () => {
    refreshSituation();
  },
  setTimer: (f, ms) => setTimeout(f, ms),
  clearTimer: (timer) => clearTimeout(timer),
});
const liveNow = () => !!userChannel && userChannel.state === "joined";
// anything that needs the server, tapped while not live: refused, and
// nothing changes on screen
const CANT_REACH = () => t("Can't reach {brand} — try again");
// the app's color and the text on it (the admin's — Hoodride.Brand, the
// page's brand.css): for what CSS can't reach, the map's own layers
const cssVar = (name, fallback) => getComputedStyle(document.documentElement).getPropertyValue(name).trim() || fallback;
const accent = () => cssVar("--accent", "#ffc107");
const accentText = () => cssVar("--accent-text", "#111111");
// Option B: ONE world channel multiplexes every map subscription — the
// server holds our watched cells as ~100-byte registry entries instead of
// one process per cell. These sets mirror what the server holds for us.
let worldChannel = null;
// what the app wants to watch lives in worldSync (sync.js), set up below
const aggData = new Map(); // cell → {cell, drivers, hands}
// realEntries: user_id → { peer, type: 'driver'|'hand'|'ridepeer', cell, spot,
// marker (ride partner only) }. Browse markers are drawn per PILE — one per
// (type, spot), HoodBrowse.groupMarkers — cached here by "type:spot" and
// updated in place, never rebuilt per render.
const realEntries = new Map();
const pileMarkers = new Map(); // "type:spot" → { marker, el, type, ids }
const realPeersById = new Map(); // user_id → stable peer object (chat identity)
let zoomedOutWarned = false;

// the chat list in pages (owner, 2026-11-14 — loadOlderChats): where the
// next page starts (null: none), the unread in the chats not loaded yet
// (counted on the server), and the next page's fetch
let chatsMore = null;
let unreadMore = 0;
// …per chat, only those with any (Map<peer id, n>): a chat not loaded that
// gets a new message takes its own over (receiveMsg — owner, 2026-11-14:
// one total stayed after that chat was read)
let unreadRest = new Map();
function setUnreadRest(byPeer) {
  unreadRest = new Map();
  if (byPeer && typeof byPeer === "object")
    for (const [k, n] of Object.entries(byPeer)) {
      if (!(/^\d+$/.test(k) && Number.isFinite(n) && n > 0)) continue;
      // a chat that's HERE counts its own unread: never again apart (the
      // chat on screen came in full AND among the rest — a phantom in the
      // 💬 count after it was read; review of the older chats, 2026-11-20)
      const here = realPeersById.get(Number(k));
      if (here && chats.has(here)) continue;
      unreadRest.set(Number(k), n);
    }
  unreadMore = [...unreadRest.values()].reduce((a, n) => a + n, 0);
}
function takeUnreadRest(peerId) {
  const n = unreadRest.get(peerId) || 0;
  unreadRest.delete(peerId);
  unreadMore -= n;
  return n;
}
let olderLoading = false;
let olderFailed = false;
// (watches the "Loading older chats…" row come into view)
let olderSeen = null;
// chats: Map<peer object, { msgs, unread, replyIdx, server, draft }>
// server: the server holds this conversation (from a reload, or a ride's —
// which exists from ride start even if nobody types), so it's never pruned
// draft: what's typed in it and not sent — each chat its own (opening
// another puts ITS text in the box: never sent to the wrong person), kept
// while you switch, "Draft" in the list (owner, 2026-11-07). Memory only.
const chats = new Map();
// the server's clock minus this phone's (ms), from the last /api/state:
// message times are the server's (HoodChatList.localAt)
let chatSkew = 0;
function chatFor(peer) {
  // lastAt: when its last message came, on this phone's clock (the chat
  // list: newest first, "2m" — HoodChatList). emptyAt: its time with no
  // message in it — when it was started here, or, for one a reload brought,
  // its last activity on the server — what a chat whose every message was
  // refused goes back to
  if (!chats.has(peer)) {
    peer.chatClosed = false; // a chat with them again (chat_closed)
    const now = Date.now();
    // loaded: its messages are here (a chat made on this phone always is;
    // one a reload brought as a summary isn't until it's opened — light
    // reload, owner 2026-11-08). summary: that summary {last, theirs}.
    // since: where the chat begins, the server's (store and forward, 4b) —
    // null for one made on this phone: nothing kept before it is its
    chats.set(peer, { msgs: [], unread: 0, replyIdx: 0, server: false, lastAt: now, emptyAt: now, draft: "", loaded: true, summary: null, since: null });
  }
  return chats.get(peer);
}

// A chat with `peer` that's here now — and, not here while older chats
// aren't all loaded yet (chatsMore), one that may be among them: NOT a new
// empty one — its messages come when it's opened (loadChat), its unread
// counted apart moves to it. `sure`: the server has it (a message just came,
// a ride opened it); else it may be new — opened from someone's card: if the
// server has none, it becomes a new empty chat (loadChat), never "gone".
// A message (owner, 2026-11-14: it opened with only the new message, the
// badge kept its old unread after reading); opened from a card or a ride
// starting (review, 2026-11-20: its history never shown, its unread kept)
function olderChat(peer, sure) {
  const older = !DEMO && !chats.has(peer) && chatsMore !== null;
  const c = chatFor(peer);
  if (older) {
    c.loaded = false;
    c.summary = { last: null, theirs: [] };
    c.restUnread = takeUnreadRest(peer.id);
    c.unread = c.restUnread;
    // (unread counted for it: the server has it for sure — kept, never
    // pruned as empty with its unread gone from the count)
    if (sure || c.restUnread > 0) c.server = true;
    else c.maybeNew = true;
  }
  return c;
}

// every chat's unsent text, and the box's: a reload or an update waits
// while any is there (HoodUpdate.isBusy)
// unsent chat text handed across the app's own reload, waiting to be put
// back (reloadKeepingTrip / putBackDrafts) — {id: {text, name, server}}
let draftsWaiting = {};
function allDrafts() {
  // (…and text waiting to be put back after the app's own reload: round AL)
  const waiting = Object.values(draftsWaiting).map((x) => x.text);
  // (the box of an ended chat on screen: greyed, can't be sent — never
  // holding off an update: round 11)
  const boxText = $("chat-input") && !$("chat-input").disabled ? $("chat-input").value : "";
  return [boxText, ...[...chats.values()].map((c) => (c.ended ? "" : c.draft || "")), ...waiting].join("");
}

// ===== Mock peers (demo) =====
// (payments: as real drivers would write them — owner, 2026-12-03)
const DRIVER_SEEDS = [
  { name: "DeShawn", car: HoodCar.describe({ color: "Gray", make: "Honda", model: "Civic" }), payments: ["Cash", "Venmo"], emoji: "😎", bg: "#4a90d9" },
  { name: "Maria", car: HoodCar.describe({ color: "Red", make: "Toyota", model: "Corolla" }), payments: ["Cash", "Cash App", "Zelle"], emoji: "😊", bg: "#d94a8c" },
  { name: "Tony", car: HoodCar.describe({ color: "Black", make: "Ford", model: "F-150" }), payments: ["Cash"], emoji: "🧢", bg: "#50b86c" },
  { name: "Keisha", car: HoodCar.describe({ color: "White", make: "Nissan", model: "Altima" }), payments: ["Cash", "Venmo", "Cash App"], emoji: "💛", bg: "#b08ae0" },
];
const HAND_RIDER = { name: "Jaylen", emoji: "🙋", bg: "#e0a030" };
const REQUEST_RIDER = { name: "Aaliyah", emoji: "💃", bg: "#d9534a" };

// (functions: in the demo's language when said)
const DRIVER_REPLIES = () => [
  t("yo what's up"),
  t("yea I can grab you"),
  t("omw in a sec 🚗"),
  t("aight bet"),
  t("be there in a few"),
];
const RIDER_REPLIES = () => [
  t("yes please! I'm by the benches 🙏"),
  t("cool, I'll watch for you"),
  t("aight I see you"),
  "👍",
];

// ===== DOM =====
const $ = (id) => document.getElementById(id);

function show(screenId) {
  // a screen chosen: the neutral start is over (PageController.resuming)
  document.documentElement.classList.remove("resuming");
  document.querySelectorAll(".screen").forEach((s) => s.classList.remove("active"));
  $(screenId).classList.add("active");
  // the page doesn't zoom on the map screen (styles.css html.on-map); the
  // sign-in screen stays zoomable
  document.documentElement.classList.toggle("on-map", screenId === "screen-map");
}

// ===== Banner =====
// each showing's own number: a fitting from an earlier one (the same text,
// shown again before it ran) does nothing — the box is measured once a
// showing, never again once narrowed
let bannerShowing = 0;
// Anything that puts its own text up ends a message banner still timed
// there — its tap and its timer too: the situation line replaced "💬 Carol…"
// and, tapped, opened Carol's chat (round P1 review, 2026-12-05).
// transientBanner draws through drawBanner, keeping its own
function setBanner(text) {
  if (bannerTimer) {
    clearTimeout(bannerTimer);
    bannerTimer = null;
    bannerIsLoc = false;
    setBannerPeer(null);
  }
  drawBanner(text);
}
// The situation line redrawn in the BACKGROUND — a timer, a reconnect's
// re-read, the server's news: a message up keeps its time, the line comes
// back when it ends (transientBanner). Her own taps call setBanner and
// replace it at once (owner, 2026-12-05 — the sweep after rounds Q4/R2: a
// background redraw cut "💬 Dan: I'm outside" after a moment)
// (one that stays until closed gives way as soon as there's a line to show)
function refreshSituation() {
  const line = contextBanner();
  if (!bannerTimer || (line && bannerCloses())) setBanner(line);
}
const bannerCloses = () => !!$("banner").querySelector(".banner-close");
// the ✕ of a message that stays; any other text drawn takes it away
function addBannerClose() {
  const x = document.createElement("button");
  x.className = "banner-close";
  x.textContent = "✕";
  x.setAttribute("aria-label", t("Close"));
  x.addEventListener("click", () => setBanner(contextBanner()));
  // (first in the box: it stays at the top while the text scrolls under it)
  $("banner").prepend(x);
  $("banner").classList.add("closes");
}
function drawBanner(text) {
  const b = $("banner");
  if (!text) {
    b.classList.add("hidden");
    bannerFitted(b);
  } else {
    // laid out afresh when the text changes: Safari kept a longer text's
    // balanced wrapping (text-wrap: balance) for the shorter one after it —
    // "✋ … need a ride" went 1 line → 3 with "· nobody nearby yet" → 2 when
    // that went (owner's iPhone, 2026-11-10). Balancing off while the new
    // text goes in, back on two frames later: the browser's own layout in
    // between starts it fresh. NEVER a forced layout here (void offsetWidth):
    // it lays out the WHOLE page at once — with a 1 MB chat open, every
    // banner update took seconds and a reload missed its time
    // (lightreload2, 2026-11-10). Only when the text changes (every tick
    // calls this) and is banner-sized.
    // The box then hugs its lines (fitBanner, a frame after that): wrapped,
    // it stayed as wide as the cap, the balanced lines in its middle (owner,
    // 2026-11-10). Any new text starts unfitted — and isn't drawn until
    // fitted (.fitting): it flashed as wide as the cap for those frames
    // (owner, 2026-11-11). The banner as it was stays on screen meanwhile
    // (holdBanner); the text itself is in place at once (read, measured).
    // (only plain text is fitted: a list — a message's icon + raw text — or
    // a long text is drawn at once as it is; a list never matched its own
    // dataset copy and was kept hidden for its whole time: review, 2026-11-11)
    const fits = typeof text === "string" && text.length <= 300;
    // (shown again, the same text: afresh too — it kept the width fitted to
    // it the time before, and iPhones' engine, laying it out anew at that
    // tight width, wrapped a word more: the demo's ✋, up and down — owner,
    // 2026-11-20, Brave on an iPhone)
    const changed = fits && (b.dataset.text !== text || b.classList.contains("hidden"));
    const showing = changed ? ++bannerShowing : bannerShowing;
    if (changed) {
      holdBanner(b);
      b.classList.add("fitting");
      b.dataset.text = text;
      b.style.textWrap = "wrap";
      b.style.width = "";
    } else if (!fits) {
      // (an earlier text's fitting, still to come: not for this one)
      bannerShowing++;
      b.dataset.text = "";
      b.style.width = "";
      bannerFitted(b);
    }
    setIconText(b, text);
    b.classList.remove("hidden", "closes");
    if (changed)
      requestAnimationFrame(() =>
        requestAnimationFrame(() => {
          if (bannerShowing !== showing) return;
          b.style.textWrap = "";
          requestAnimationFrame(() => {
            if (bannerShowing !== showing) return;
            fitBanner(b, text);
            bannerFitted(b, text);
          });
        })
      );
  }
}

// the banner as it's showing now, copied to #banner-was while its new text
// is fitted. Only a banner on screen and drawn: one mid-fit keeps the copy
// already showing (the last one seen); a hidden one has nothing to keep
function holdBanner(b) {
  const was = $("banner-was");
  if (!was || !was.classList.contains("hidden") || b.classList.contains("hidden") || b.classList.contains("fitting")) return;
  was.replaceChildren(...[...b.childNodes].map((n) => n.cloneNode(true)));
  was.classList.toggle("closes", b.classList.contains("closes"));
  // (a copy never carries listeners — the DOM standard: the admin's car or
  // ✋ in it gets its own fallback, or its own picture if it failed already:
  // review round N4)
  was.querySelectorAll("img").forEach((img) => {
    if (!brandKind(img)) return;
    if (img.complete && img.naturalWidth === 0) ownPicture(img);
    else watchOwnPicture(img);
  });
  was.style.width = b.style.width;
  was.style.textWrap = b.style.textWrap;
  was.classList.remove("hidden");
}

// fitted (or nothing to fit): the banner drawn, the copy gone. For a text
// that's since been replaced, nothing — the newer one's own frames do it
function bannerFitted(b, text) {
  if (text !== undefined && b.dataset.text !== text) return;
  b.classList.remove("fitting");
  const was = $("banner-was");
  if (was && !was.classList.contains("hidden")) {
    was.classList.add("hidden");
    was.replaceChildren();
  }
}

// The banner's box as wide as its widest line. Called ONLY at the start of a
// frame after the browser's own layout of the text — reading it then costs
// nothing (never a forced layout: see setBanner). One reading per text
// change or rotation, never per tick.
function fitBanner(b, text) {
  if (!text || b.dataset.text !== text || b.classList.contains("hidden")) return;
  const range = document.createRange();
  range.selectNodeContents(b);
  const x = b.querySelector(".banner-close");
  if (x) range.setStartAfter(x);
  const lines = range.getBoundingClientRect().width;
  const cs = getComputedStyle(b);
  const sides =
    parseFloat(cs.paddingLeft) + parseFloat(cs.paddingRight) + parseFloat(cs.borderLeftWidth) + parseFloat(cs.borderRightWidth);
  const fitted = Math.ceil(lines + sides) + 1;
  if (lines > 0 && fitted < b.getBoundingClientRect().width) b.style.width = `${fitted}px`;
}

// rotated or resized: the cap changed — the box fitted afresh (once per
// resize burst: cleared now, read two frames on, after the browser's layout).
// Not drawn unfitted meanwhile — the banner as it was shows instead, as for a
// new text. A new text's own fitting under way: left to finish it. (Also
// when the chat docks or undocks as a side sheet: the room beside it is
// the cap then — updateSideSheet)
let bannerRefit = false;
window.addEventListener("resize", refitBanner);
function refitBanner() {
  const b = $("banner");
  if (!b || (!b.style.width && !bannerRefit)) return;
  holdBanner(b);
  b.classList.add("fitting");
  b.style.width = "";
  if (bannerRefit) return;
  bannerRefit = true;
  requestAnimationFrame(() =>
    requestAnimationFrame(() => {
      bannerRefit = false;
      if (b.style.textWrap === "wrap") return;
      fitBanner(b, b.dataset.text);
      bannerFitted(b);
    })
  );
}

// "· 0.4 mi away" for a rider's driver on the way — to the pin, else where
// you are — once their position is fresh, else "" (lastSeen says how old).
// Part of the line itself: written two ways (with it as the driver moved,
// without it by any other redraw — a location reading, a message banner
// ending), the distance flashed away and back (owner, 2026-11-21)
function onTheWayDistance(peer) {
  const meetAt = state.pinPos || (DEMO ? state.me : loc.best);
  const fresh = DEMO ? !!peer.pos : HoodRidePos.fresh(partnerAgeMs());
  if (!meetAt || !peer.pos || !fresh) return "";
  const m = metersBetween(peer.pos, meetAt);
  if (!state.pinPos) return " · " + away(m);
  // (a pickup pin: his distance to IT — said so; her chat header says his
  // distance to her: two "away"s, two numbers — owner (b), later list #22,
  // 2026-12-08)
  const d = HoodDistance.distance(m, UNIT);
  return " · " + (d === t("nearby") ? t("near the pickup") : t("{distance} from the pickup", { distance: d }));
}

function contextBanner() {
  // the server said it's busy (memory short: new people wait — never
  // anyone in a ride; or the sign-in couldn't be checked just now): said
  // until a join gets in, so the tries in between
  // don't flash the usual line (owner, 2026-11-30)
  if (!DEMO && serverBusy) return t("{brand} is busy — trying again…");
  // the connection is down: say so first (the reconnect then re-reads
  // everything) — in a ride after the ride's own line, so who's coming
  // and which car stay on screen
  const lost = !DEMO && connWatch.lost();
  if (lost && !state.ride) return t("Reconnecting to {brand}…");
  const text = situationBanner();
  return lost ? t("{status} · Reconnecting…", { status: text }) : text;
}

function situationBanner() {
  // her request sent, waiting: said first — a location line ("Location is
  // blocked — allow it so your driver can find you") hid that she waits;
  // it matters once the ride starts, and is said then (owner (b), later
  // list #13, 2026-12-08)
  if (state.ride && state.ride.status === "requested" && !state.pickArmed && !state.pinArmed) return t("⏳ Waiting for the driver…");
  // a pin being placed: its hint first — what's on screen (a ✋ tap still
  // finding her location hid it: round SJ review)
  if (state.pickArmed === "place") return t("📍 Move the map to put the pin on this place");
  if (state.pickArmed === "pickup") return t("📍 Move the map to put the pin on your pickup");
  if (state.pickArmed === "dest") return t("🏁 Move the map to put the pin where you're going");
  // a tap waiting on location: what's happening, and (after a while, or if
  // the phone only gives an approximate position) what to change
  const waiting = !DEMO && loc.banner();
  if (waiting) return waiting;
  // on duty with no fix: nothing is sent, so the car isn't on anyone's map
  const noFix = !DEMO && loc.noFixBanner(state);
  if (noFix && !state.ride) return noFix;
  // Meet here / Move pin armed: the hint stays until the pin is placed (any
  // banner redraw — a ride update, the demo's moving driver — keeps it)
  if (state.pinArmed) return t("📍 Tap the map where you want to meet");
  if (state.ride) {
    const peer = state.ride.peer;
    if (state.ride.status === "requested") return t("⏳ Waiting for the driver…");
    if (state.ride.status === "arrived") {
      // a minute of "arrived", then the ride itself (HoodRidePos.arrivedPhase)
      const since = state.ride.arrivedAt == null ? null : performance.now() - state.ride.arrivedAt;
      if (HoodRidePos.arrivedPhase(since) === "riding")
        return CAR + t("Ride with {name}", { name: peer.name }) + (state.mode === "rider" ? HoodCar.inLine(peer.car) : "");
      return state.mode === "rider"
        ? CAR + t("{name} has arrived", { name: peer.name }) + HoodCar.inLine(peer.car)
        : CAR + t("You've arrived · picking up {name}", { name: peer.name });
    }
    // a stale partner position says so (ridepos.js: e.g. a driver in Google
    // Maps — a backgrounded web app gets no GPS)
    const seen = HoodRidePos.lastSeen(partnerAgeMs());
    return state.mode === "rider"
      ? CAR + t("{name} is on the way", { name: peer.name }) + HoodCar.inLine(peer.car) + (seen ? " · " + seen : onTheWayDistance(peer))
      : seen
        ? t("Picking up {name} · {seen} · tap 🧭 to navigate", { name: peer.name, seen })
        : t("Picking up {name} · tap 🧭 to navigate", { name: peer.name });
  }
  // looked around you, nobody yet (findNearest) — until someone shows up
  // (only about whom you look for NOW: a reconnect can make a rider who was
  // told "nobody" an online driver — that line was about cars)
  const nobody = nobodyNear && nobodyType === HoodNearby.lookingFor(state);
  if (state.mode === "driver" && state.online)
    return nobody ? t("🟢 You're online · nobody nearby yet") : t("🟢 You're online");
  if (state.mode === "rider" && state.handRaised)
    return nobody ? t("✋ Nearby drivers can see you need a ride · nobody nearby yet") : t("✋ Nearby drivers can see you need a ride");
  return null;
}

// ms: how long it stays (location steps are long: they get longer)
// `fromLoc`: location's own message ("location is off", "approximate…") —
// the next reading's redraw replaces it, as it always did: a good reading
// a second later must not leave "location is off" up (review, 2026-11-12)
function transientBanner(text, ms = 3500, fromLoc = false, peer = null) {
  clearTimeout(bannerTimer);
  bannerIsLoc = fromLoc;
  setBannerPeer(peer);
  drawBanner(text);
  bannerTimer = setTimeout(() => {
    bannerTimer = null;
    bannerIsLoc = false;
    setBannerPeer(null);
    setBanner(contextBanner());
  }, ms);
}

// A message's banner ("💬 Bob: hey") opens that chat when tapped, while it
// shows (owner, 2026-11-17) — nothing if the chat has gone meanwhile; any
// other banner isn't tappable
// While the request form or the picker is up, a banner only tells — no
// tap (owner, 2026-12-05: a modal sheet blocks what's behind it — Material;
// a tap there threw the form away, or opened the chat already under it:
// round O4 review). Its person is kept: a tap again once the form is gone
let bannerPeer = null;
function setBannerPeer(peer) {
  bannerPeer = peer;
  $("banner").classList.toggle("tappable", !!peer && !chatCovered());
}
$("banner").addEventListener("click", () => {
  const peer = bannerPeer;
  if (!peer || !bannerTimer || !chats.has(peer) || chatCovered()) return;
  setBannerPeer(null);
  openChat(peer);
});

// a ✋ / GO ONLINE tap (or its cancel): the person acting — a message on
// screen gives way to what the tap shows ("Finding your location…"); only a
// location reading's own redraw leaves a message alone (redrawBanner)
function locTap(which) {
  clearTimeout(bannerTimer);
  bannerTimer = null;
  setBannerPeer(null);
  bannerIsLoc = false;
  if (which === "hand") loc.tapHand();
  else loc.tapOnline();
}

// ===== Login wiring =====
// One sign-in at a time: every sign-in button off while one runs —
// Tailscale's and the double-submit guides' way (round 49: a per-tap
// counter left Google's button grayed for good when Facebook was tapped
// meanwhile). Back from the provider, the page kept by the back/forward
// cache: all ready again (web.dev: pageshow, persisted) — only once it has
// left (auth.leaving): back from the Terms page mid-check, it still runs
let signingIn = false;
async function handleLogin(provider, button) {
  if (signingIn) return;
  signingIn = true;
  const buttons = [...document.querySelectorAll("#auth-buttons .btn")];
  const label = button.querySelector("span");
  const original = label.textContent;
  for (const b of buttons) b.disabled = true;
  label.textContent = t("Signing in…");
  const done = () => {
    window.removeEventListener("pageshow", restore);
    if (window.navigation) navigation.removeEventListener("navigateerror", stopped);
    signingIn = false;
    for (const b of buttons) b.disabled = false;
    label.textContent = original;
  };
  const restore = (e) => {
    if (!e.persisted || !auth.leaving) return;
    auth.leaving = false;
    done();
  };
  window.addEventListener("pageshow", restore);
  // (on its way to the provider, the trip stopped — the browser's Stop, a
  // dead link: the page stays and nothing returns. The Navigation API says
  // so — navigateerror, MDN: Stop aborts the navigation — ready again.
  // Without it, older browsers: a reload, as before: round 50)
  const stopped = () => {
    if (!auth.leaving) return;
    auth.leaving = false;
    done();
  };
  if (window.navigation) navigation.addEventListener("navigateerror", stopped);
  try {
    const result = await auth.signIn(provider);
    if (result.real) {
      await startSignedIn(result.state);
    } else if (result.reason === "blocked" || result.reason === "unavailable") {
      // "blocked": Cloudflare's script couldn't load here (a blocker, a
      // strict privacy setting); "unavailable": the server couldn't reach
      // Cloudflare to check (twice, or once when it said "too many"), or
      // Cloudflare's check is paused for a moment after it failed (the
      // circuit breaker) — refused, said as what happened (owner,
      // 2026-12-20)
      label.textContent =
        result.reason === "blocked"
          ? t("Couldn't check your browser — allow challenges.cloudflare.com, or try another browser")
          : t("Couldn't check right now — try again in a moment");
      await new Promise((r) => setTimeout(r, 5000));
    } else {
      label.textContent = t("Couldn't sign in — try again");
      await new Promise((r) => setTimeout(r, 2000));
    }
  } finally {
    // (gone for the provider and back already: done by then)
    if (signingIn) done();
  }
}

// a sign-in button only for a provider that works (the server stamps the
// list on the page — PageController; Facebook once configured, or in dev)
(() => {
  const meta = document.querySelector('meta[name="hoodride-providers"]');
  const offered = meta ? meta.content.split(",") : ["google"];
  $("btn-facebook").classList.toggle("hidden", !offered.includes("facebook"));
})();

// a photo that fails to load (an expired or removed one, any provider) shows
// what everyone without a photo gets — their initial (avatar.js; the <img>
// says whose it is: data-name) — never a broken image. Capture phase:
// image errors don't bubble.
document.addEventListener(
  "error",
  (e) => {
    const img = e.target;
    if (!(img instanceof HTMLImageElement)) return;
    if (!img.classList.contains("avatar") && !img.classList.contains("account-photo")) return;
    // (the admin's car or hand where a photo would be: its own fallback —
    // the app's round car or hand, never the initial: watchOwnPicture)
    if (img.classList.contains("avatar-icon")) return;
    // the same <img> is reused (the peer card): no sticky flag — but never
    // swap the fallback for itself (no loop, even if it failed)
    const failed = img.src;
    const fallback = HoodAvatar.url(img.dataset.name);
    if (img.src !== fallback) img.src = fallback;

    // our own photo (a weak signal, a busy server): try again a little
    // later, at most twice (HoodAvatarRetry) — only if that image is still
    // on screen and still showing the initial (the reused <img> may show someone
    // else by now)
    if (!HoodAvatarRetry.ours(failed)) return;
    const done = Number(img.dataset.avatarRetries || 0);
    const wait = HoodAvatarRetry.retryDelay(done);
    if (wait == null) return;
    img.dataset.avatarRetries = String(done + 1);
    setTimeout(() => {
      if (img.isConnected && img.src === fallback) img.src = HoodAvatarRetry.retryUrl(failed, done + 1);
    }, wait);
  },
  true
);
// one of OUR photos that loaded starts its retry count afresh (the <img> is
// reused) — never the initial: it loads every time, and resetting on it retried
// a missing photo forever (caught in Chrome)
document.addEventListener(
  "load",
  (e) => {
    const img = e.target;
    if (img instanceof HTMLImageElement && HoodAvatarRetry.ours(img.src)) delete img.dataset.avatarRetries;
  },
  true
);

$("btn-google").addEventListener("click", (e) => handleLogin("google", e.currentTarget));
$("btn-facebook").addEventListener("click", (e) => handleLogin("facebook", e.currentTarget));
// ===== Settings (your photo, top left → a drawer from the left) =====
// Sign out sits here, two taps away and far from Drive and the main button,
// so it's never a misclick. More rows (name, avatar…) go in the list as built.

// your sign-in photo; without one, your initial — what everyone else sees
// for you too
function myName() {
  return state.realUser ? nameOf(state.realUser.name) : t("Demo");
}
function myPhoto() {
  return (state.realUser && state.realUser.photo) || HoodAvatar.url(myName());
}

function setAccountButton() {
  $("account-photo").dataset.name = myName();
  $("account-photo").src = myPhoto();
  const name = myName();
  $("btn-account").setAttribute("aria-label", t("Settings ({name})", { name }));
}

// (a declaration, hoisted: refreshControls may run before this line)
function settingsOpen() {
  return $("settings-sheet").classList.contains("open");
}

// Name and photo come ONLY from the sign-in (no changing them in Hood Ride:
// the provider owns and moderates them). Where to change them, by provider
// — Facebook joins here when its sign-in is built.
const PROVIDERS = {
  google: { label: "Google", url: "https://myaccount.google.com/personal-info" },
  facebook: { label: "Facebook", url: "https://accountscenter.facebook.com/profiles" },
};

// Your name and photo (owner, 2026-10-29): a small "Change" under your
// name opens a box — where they come from, "Change on Google ↗", and
// "Refresh from Google". The W3C disclosure pattern: a real button with
// aria-expanded, the box `hidden` while shut.
function renderSource() {
  const p = state.realUser && PROVIDERS[state.realUser.provider];
  const link = $("settings-source-link");
  // only for a known sign-in (none in the demo or for a dev account)
  $("settings-change").classList.toggle("hidden", !p);
  if (p) {
    $("settings-source").textContent = t("Your name and photo come from {provider}", { provider: p.label });
    link.href = p.url;
    link.textContent = t("Change on {provider} ↗", { provider: p.label });
  }
  // Refresh: always in the box for Google (opening it says you came for
  // this) — in a ride a note instead: the round trip reloads the page
  const google = !!state.realUser && state.realUser.provider === "google";
  $("settings-refresh").classList.toggle("hidden", !google || !!state.ride);
  $("settings-refresh-later").classList.toggle("hidden", !google || !state.ride);
}

function setChangeBox(open) {
  const box = $("settings-change-box");
  box.hidden = !open;
  $("settings-change").setAttribute("aria-expanded", String(open));
}

$("settings-change").addEventListener("click", () => {
  const box = $("settings-change-box");
  const open = box.hidden;
  box.hidden = !open;
  $("settings-change").setAttribute("aria-expanded", String(open));
});

// "Change on Google ↗" opens Google's Personal info: a refresh is now due
// (taken the next time you're back — tryGoogleRefresh)
$("settings-source-link").addEventListener("click", () => {
  HoodGoogleRefresh.changeTapped(storageOrNull());
  awayFromApp = false;
});
// the button IS the refresh: nothing left for the automatic one to do
$("settings-refresh-link").addEventListener("click", () => HoodGoogleRefresh.take(storageOrNull()));

// The automatic refresh (googlerefresh.js): due, a Google account, back
// from being away, and nothing in progress — the busy rule app updates
// use (HoodUpdate.isBusy) — then ONE silent Google round trip. "due" is
// cleared first, so a failure can't loop. "Back": the page shown again,
// focus, a restored page, or opening the app (onSignedIn)
// what's in progress, for the busy rule (HoodUpdate.isBusy) — the app
// update's silent reload and the Google refresh's round trip both wipe the
// page: never while any of it is going on. The car form open: what's typed
// in it would go (U2, owner 2026-11-11)
// an account deletion in flight / signed out by a failed one (deleteAccount):
// declared before anything that can read them during the page's start
let deleteInFlight = false;
let refusedWhileDeleting = false;
let deleteSignedOut = false;
// a sign-out in flight (signOutEverywhere). Either one waiting: neither
// account link until it answers (review round 2, 2026-12-03 — the two
// raced, and an answer could land unseen)
let signOutInFlight = false;
function busyView() {
  return {
    mode: state.mode,
    online: state.online,
    handRaised: state.handRaised,
    ride: state.ride,
    draft: allDrafts(),
    // (the request form, or picking a place for it, too: a quiet update
    // reload wiped her trip — round U3 review, 2026-12-05)
    // (…and her trip kept for the next driver, the form closed: round AA4
    // review, 2026-12-06)
    // (…and the payment and phone forms, as the car form: an update reload
    // wiped the tags or number typed — round AJ2 review, 2026-12-06)
    form: carSheetOpen() || paySheetOpen() || phoneSheetOpen() || reqFormOpen() || !!state.pickArmed || draftKept() || placeSheetOpen(),
    deleting: deleteInFlight || deleteSignedOut,
  };
}
let awayFromApp = false;
let googleRefreshing = false;
function tryGoogleRefresh() {
  if (DEMO || !state.realUser || googleRefreshing) return;
  // stepped aside: Google's answer would come back as a new page load
  if (steppedAside()) return;
  // (the banned or waiting screen: never from there — it left mid-appeal or
  // mid-delete, the typing lost: round 24)
  if ($("screen-banned").classList.contains("active")) return;
  const go = HoodGoogleRefresh.shouldRefresh({
    due: HoodGoogleRefresh.isDue(storageOrNull()),
    google: state.realUser.provider === "google",
    away: awayFromApp,
    busy: HoodUpdate.isBusy(busyView()),
  });
  if (!go) return;
  googleRefreshing = true;
  HoodGoogleRefresh.take(storageOrNull());
  location.href = "/auth/google?refresh=silent";
}
function onGoogleRefreshVisibility() {
  if (document.visibilityState === "hidden") awayFromApp = true;
  else tryGoogleRefresh();
}
document.addEventListener("visibilitychange", onGoogleRefreshVisibility);
window.addEventListener("blur", () => (awayFromApp = true));
window.addEventListener("focus", tryGoogleRefresh);
window.addEventListener("pageshow", tryGoogleRefresh);

function renderSettings() {
  $("settings-photo").dataset.name = myName();
  $("settings-photo").src = myPhoto();
  $("settings-name").textContent = myName();
  renderSource();
  // in a ride (or with a request waiting) signing out would vanish on your
  // partner: end it first — either side can, one tap (End ride / Cancel request)
  const requested = state.ride && state.ride.status === "requested";
  const busy = !!state.ride;
  const blocked = requested ? t("Cancel your ride request first") : t("End your ride first");
  // the demo: "Leave demo", any time, and no account to delete (owner,
  // 2026-11-02)
  $("btn-logout").textContent = DEMO ? t("Leave demo") : t("Sign out");
  const waiting = signOutInFlight || deleteInFlight;
  $("btn-logout").disabled = (busy || waiting) && !DEMO;
  $("delete-wrap").classList.toggle("hidden", DEMO);
  // the server refuses it then too (409): the same rule as signing out —
  // the note under the two says why
  $("btn-delete").disabled = busy || waiting;
  $("account-note").textContent = busy && !DEMO ? blocked : "";
  $("account-note").classList.toggle("hidden", !busy || DEMO);
  // a ride started while the confirmation was open: back out of it
  if (busy) hideDeleteConfirm();
  // your car: read when Settings opens, not on every page load. In the
  // demo too (owner, 2026-11-13): kept on the page, never sent (saveCar)
  if (DEMO && state.myCar === undefined) state.myCar = null;
  if (DEMO && state.myPayments === undefined) state.myPayments = [];
  renderCarNote();
  renderPayNote();
  renderNavAppNote();
  renderPhoneNote();
  renderTripsNote();
  // (saved places: riders only — a driver's form has none: the plan,
  // owner 2026-12-08; round SB review)
  $("btn-places").classList.toggle("hidden", state.mode === "driver");
  renderPlacesNote();
  if (!DEMO && state.myCar === undefined)
    loadMyCar().then(() => {
      renderCarNote();
      renderPayNote();
    });
}

// ----- delete account: a second, explicit step -----
// and typed, not just tapped (owner, 2026-11-04): the red button wakes only
// once the box says DELETE — any case, spaces ignored (a phone capitalizes
// the first letter by itself); the server checks the same word. In the
// reader's language (Cloudscape: the confirmation word is localized —
// "ELIMINAR"); DELETE always works too (owner, 2026-11-04)
const deleteWord = () => tc("the word typed to delete the account", "DELETE");
// compared the forgiving way, as the server does (Hoodride.I18n.typed_word):
// no capitals, no accents or dots — "STERGE" for ȘTERGE, "sil" for SİL
// (Turkish's two i's), spaces around ignored (translators, 2026-11-04)
const plainWord = (s) =>
  s.trim().normalize("NFD").replace(/\p{M}/gu, "").toLowerCase().replace(/ı/g, "i");
const deleteTyped = () => {
  const typed = plainWord($("delete-typed").value);
  return typed === "delete" || typed === plainWord(deleteWord());
};

function showDeleteConfirm() {
  if (state.ride || signOutInFlight) return; // (a sign-out waiting: its answer first)
  $("delete-error").classList.add("hidden");
  // every time empty and locked: never left half-typed from last time
  $("delete-typed").value = "";
  $("delete-yes").disabled = true;
  const sheet = $("settings-sheet");
  sheet.dataset.confirm = "delete";
  sheet.classList.add("confirming");
  // the question and its warning first: at the top — sideways the drawer
  // scrolls, you'd come from "Delete account" at its bottom, and focusing
  // Cancel (the last thing) scrolled the question off the top (review,
  // 2026-11-23). Cancel still has focus — the safe choice — without
  // scrolling to it
  sheet.scrollTop = 0;
  $("delete-cancel").focus({ preventScroll: true });
}

// (either confirm step: delete or sign out — back to the drawer)
function hideDeleteConfirm() {
  $("settings-sheet").classList.remove("confirming");
  // signed out by a deletion that then failed: on to the sign-in screen
  if (deleteSignedOut) location.reload();
}

// A deletion in flight: its answer decides, not a refusal meanwhile. The
// server closes this phone's own connection FIRST (it shuts the account down
// before erasing it): the refused reconnect reloaded to the sign-in screen
// before the answer came — a failed erase's "you've been signed out" never
// read, a slow success's clean-up skipped (twenty-first review, 2026-11-19).
// A refusal meanwhile is only noted (refusedReload). Then, signed out by a
// deletion that failed: the message stays until it's closed (Cancel)
// (deleteInFlight, refusedWhileDeleting, deleteSignedOut: declared above busyView, which reads them)

async function deleteAccount() {
  // (one at a time: a second, started while one waits, came back "signed
  // out" at once and reloaded under the first — twenty-third review)
  if (state.ride || !deleteTyped() || deleteSignedOut || deleteInFlight || signOutInFlight) return;
  $("delete-yes").disabled = true;
  const fail = (msg) => {
    $("delete-error").textContent = msg;
    $("delete-error").classList.remove("hidden");
    $("delete-yes").disabled = !deleteTyped();
    renderSettings(); // (the account links back, if the drawer's showing them)
  };
  // (signed out meanwhile — here or elsewhere — and this one didn't sign
  // out: the reload that refusal would have made)
  const refusedMeanwhile = () => refusedWhileDeleting && location.reload();
  let res;
  deleteInFlight = true;
  refusedWhileDeleting = false;
  // its own wait, longer than every other request's (API_TIMEOUT_MS): the
  // server waits on each step (Hoodride.AccountDeletion) — a busy database
  // twice and a stuck map writer already take ~18 s, more if locks are
  // busy too. Given up on, the phone said "couldn't reach" while the
  // deletion went on (twenty-third review, 2026-11-19); past 30 s it still
  // can, and the next refused reconnect shows the sign-in screen
  const stop = new AbortController();
  setTimeout(() => stop.abort(), DELETE_TIMEOUT_MS);
  try {
    res = await apiFetch("/api/account/delete", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ confirm: $("delete-typed").value }),
      signal: stop.signal,
    });
  } catch (_) {
    deleteInFlight = false;
    if (refusedMeanwhile()) return;
    return fail(t("Couldn't reach {brand} — check your connection and try again."));
  }
  if (res.ok) {
    // the same clean-up as signing out, and the remembered mode too: this
    // device keeps nothing of it
    forgetStoredSpot();
    HoodModeStore.forget(storageOrNull(), state.realUser.id);
    HoodViewStore.forget(storageOrNull(), state.realUser.id);
    HoodReadStore.forget(storageOrNull(), state.realUser.id);
    HoodChatStore.forgetAccount(storageOrNull(), state.realUser.id);
    HoodTripStore.forgetAccount(storageOrNull(), state.realUser.id);
    forgetSeenReqs(storageOrNull(), state.realUser.id);
    loc.stop();
    auth.signOut();
    location.reload();
    return;
  }
  const reason = (await res.json().catch(() => ({}))).error;
  deleteInFlight = false;
  // (signed out first, then the erase failed: "try again" alone would be
  // wrong — they're signed out. Shown, and kept: no reload under it)
  if (reason === "failed_signed_out") {
    // (the confirm step closed meanwhile — the drawer shut while it waited:
    // the message would go into a hidden panel and the app stay on, signed
    // out; the sign-in screen instead — twenty-second review)
    // (its OWN step — the sign-out one open instead hid it too: review
    // 2026-12-03)
    const sheet = $("settings-sheet");
    if (!settingsOpen() || !sheet.classList.contains("confirming") || sheet.dataset.confirm !== "delete") return location.reload();
    deleteSignedOut = true;
    $("delete-yes").disabled = true;
    $("delete-error").textContent = t("Couldn't delete your account. You've been signed out — sign in again to try again.");
    $("delete-error").classList.remove("hidden");
    return;
  }
  if (refusedMeanwhile()) return;
  if (reason === "in_ride") return fail(t("End your ride first."));
  if (reason === "request_waiting") return fail(t("Cancel your ride request first."));
  if (res.status === 401) return location.reload(); // already signed out
  if (reason === "confirm") return fail(t("Type {word} to confirm.", { word: deleteWord() }));
  fail(t("Couldn't delete your account — please try again."));
}

$("btn-delete").addEventListener("click", showDeleteConfirm);
$("delete-cancel").addEventListener("click", () => {
  hideDeleteConfirm();
  renderSettings(); // (a deletion still waiting: the links greyed out)
  $("btn-delete").focus();
});
$("delete-yes").addEventListener("click", deleteAccount);
$("delete-typed").addEventListener("input", () => {
  // (signed out by a failed deletion: nothing to delete with — kept locked)
  $("delete-yes").disabled = !deleteTyped() || deleteSignedOut || deleteInFlight;
});
// Enter (the keyboard's "done") deletes only once the word is right
$("delete-typed").addEventListener("keydown", (e) => {
  if (e.key === "Enter") {
    e.preventDefault();
    if (deleteTyped()) deleteAccount();
  }
});

// open/shut by class, so it slides; `inert` while shut keeps its buttons out
// of reach (tab order, screen readers) though it's only moved off screen
function openSettings() {
  closeMapOverlays();
  // the Change box never stays open by surprise
  setChangeBox(false);
  renderSettings();
  const drawer = $("settings-sheet");
  drawer.inert = false;
  // (at its top: it scrolls as one when it doesn't fit — sideways — and
  // kept where you'd left it; opened again halfway down: review, 2026-11-23)
  drawer.scrollTop = 0;
  drawer.classList.add("open");
  $("settings-backdrop").classList.add("open");
  $("btn-account").setAttribute("aria-expanded", "true");
  // the name at the top (the drawer's label), not ✕: code-moved focus on a
  // button can draw a ring after a tap (W3C dialog pattern: a static
  // element at the top, tabindex="-1")
  $("settings-name").focus();
}

// A key (Escape, or Enter/Space on a button: a click with detail 0) — not a
// tap or a click
function byKeyboard(e) {
  return e instanceof KeyboardEvent || (!!e && e.type === "click" && e.detail === 0);
}

// Closing a dialog puts focus back on what opened it (W3C dialog pattern).
// After a tap, without a ring — focus moved by code can inherit one (Safari)
// — focusVisible: false (Safari 18.4+, Firefox 104+, Chrome 145+; older
// browsers ignore it). After a key, the ring, so keyboard users see where
// they are. Never scrolls: an off-screen target would scroll its container
function returnFocus(el, e) {
  el.focus(byKeyboard(e) ? { preventScroll: true } : { focusVisible: false, preventScroll: true });
}

// A sheet closed: shut at once ("hidden" — every check sees it closed),
// and it and its backdrop fade out 0.2 s (.closing, styles.css), the
// backdrop taking taps meanwhile — a double tap's second on Close lands
// there, not on what's under it; then nothing waits. Google's way
// (material-web's dialog: up, its scrim taking taps, while it animates
// away; nothing on opening, no other guard — owner, 2026-12-09: "follow
// the standard"). It replaced a 0.6 s "ignore every tap" after a close,
// which ate a quick tap on the next row. `after`: run once faded, if still
// shut
const SHEET_FADE_MS = 200;
// …and a sheet hidden FOR something else (a pin to place, the editor and
// the list taking each other's place): at once — a fade still running
// from a close just before (reopened meanwhile) ended too: round TC
function hideNow(...els) {
  for (const el of els) {
    clearTimeout(el.__fade);
    // (a fade cut short: what it was to do once faded, done now — the
    // Requests list's rows cleared: round TH)
    const after = el.classList.contains("closing") ? el.__after : null;
    el.__after = null;
    el.classList.remove("closing");
    el.classList.add("hidden");
    if (after) after();
  }
}
function hideSheet(sheet, backdrop, after = null) {
  for (const el of [sheet, backdrop]) {
    // (shut already — or fading: left as it is)
    if (el.classList.contains("hidden")) continue;
    clearTimeout(el.__fade);
    el.classList.add("closing", "hidden");
    el.__after = el === sheet ? after : null;
    el.__fade = setTimeout(() => {
      el.classList.remove("closing");
      const done = el.__after;
      el.__after = null;
      if (done && el.classList.contains("hidden")) done();
    }, SHEET_FADE_MS);
  }
}

// Another sheet coming UP while one fades (Save → the next one): the fade
// ends at once — not two backdrops' darkness, nor drawn over the new one.
// Only one that comes up: one already up under it (Trips under the
// map-app chooser) ends nothing — that one fades as any (a CSS rule
// matching "any sheet up" made it vanish, a double tap's second reaching
// Trips: round TG)
// (seen by its backdrop: every such sheet has one, shown as it opens)
{
  const coming = new MutationObserver((changes) => {
    const up = changes.some((c) => (c.oldValue || "").split(" ").includes("hidden") && !c.target.classList.contains("hidden"));
    if (up) for (const el of document.querySelectorAll(".hidden.closing")) hideNow(el);
  });
  for (const b of document.querySelectorAll(".car-backdrop")) coming.observe(b, { attributes: true, attributeFilter: ["class"], attributeOldValue: true });
}
// (a tap on a fading backdrop: taken there — not its own "close" again)
document.addEventListener(
  "click",
  (e) => {
    if (e.target instanceof Element && e.target.closest(".hidden.closing")) {
      e.preventDefault();
      e.stopPropagation();
    }
  },
  { capture: true }
);

function closeSettings(e) {
  if (!settingsOpen()) return;
  const drawer = $("settings-sheet");
  drawer.classList.remove("open");
  hideDeleteConfirm(); // reopening starts from the drawer, never mid-confirm
  drawer.inert = true;
  $("settings-backdrop").classList.remove("open");
  $("btn-account").setAttribute("aria-expanded", "false");
  returnFocus($("btn-account"), e);
}

// ----- "Your car" (HoodCar; ARCHITECTURE.md "Your car") -----
// What riders look for: color, make, model (no plate). The app asks for it
// before a driver first goes online (riders can't find "Driver"). Read from
// the server only when needed — Settings, becoming a driver — and kept here:
// undefined = not read yet, null = none set.
// one ask at a time: Settings redraws often while the car is unknown —
// offline, every redraw sent another overlapping request (review
// 2026-11-14). A second ask joins the one under way
let carLoading = null;
function loadMyCar() {
  if (carLoading) return carLoading;
  carLoading = (async () => {
    try {
      const res = await apiFetch("/api/car");
      if (!res.ok) return false;
      const body = await res.json();
      state.myCar = body.car;
      // (with the car: "Payment I accept" — none from a server before it)
      state.myPayments = Array.isArray(body.payments) ? body.payments : [];
      return true;
    } catch (_) {
      return false;
    }
  })().finally(() => (carLoading = null));
  return carLoading;
}

function renderCarNote() {
  $("car-note").textContent =
    state.myCar === undefined ? "" : state.myCar ? HoodCar.describe(state.myCar) : t("Add it before you drive");
}

function carSheetOpen() {
  return !$("car-sheet").classList.contains("hidden");
}

// goOnline: opened by Go online (no car yet) — saving then goes online
// From Settings it opens OVER the drawer, which stays (owner, 2026-11-13: as
// the language list does — closing it is back in Settings, not on the map)
function openCarSheet({ goOnline = false } = {}) {
  const car = state.myCar || {};
  $("car-color").value = car.color || "";
  $("car-make").value = car.make || "";
  $("car-model").value = car.model || "";
  hideMakes();
  for (const id of ["car-color", "car-make", "car-model"]) $(id).removeAttribute("aria-invalid");
  $("car-error").classList.add("hidden");
  $("car-title").textContent = goOnline ? t("Add your car") : t("Your car");
  $("car-why").textContent = goOnline
    ? t("Riders look for it when you pick them up. Add it to go online.")
    : t("Riders see this so they can find you");
  $("car-save").textContent = goOnline ? t("Save & go online") : t("Save");
  $("car-save").disabled = false;
  $("car-sheet").dataset.goOnline = goOnline ? "1" : "";
  // where focus goes back on close: Drive (going online), else its row in
  // Settings (still open under it)
  carSheetOpener = goOnline ? $("btn-mode") : $("btn-car");
  $("car-backdrop").classList.remove("hidden");
  $("car-sheet").classList.remove("hidden");
  // the title, not the color dropdown: on iPhone a focused <select> opens
  // its picker at once (WAI-ARIA dialog: a static element at the top is fine)
  $("car-title").focus();
}

function closeCarSheet(e) {
  hideSheet($("car-sheet"), $("car-backdrop"));
  returnFocus(carSheetOpener, e);
  // new Terms came while it was open: asked now (refusedReload)
  if (reloadAfterCarForm && !termsReloadHeld()) reloadKeepingTrip();
}

function carError(msg, fields = []) {
  for (const f of ["color", "make", "model"])
    $("car-" + f).setAttribute("aria-invalid", fields.includes(f) ? "true" : "false");
  $("car-error").textContent = msg;
  $("car-error").classList.remove("hidden");
}

// (functions: translated when shown)
const CAR_FIELD_NAMES = { color: () => t("color"), make: () => t("make"), model: () => t("model") };
function carFieldsMessage(fields) {
  return t("Check the {fields} (up to {max} letters each).", {
    fields: fields.map((f) => CAR_FIELD_NAMES[f]()).join(", "),
    max: HoodCar.MAX,
  });
}

async function saveCar(e) {
  e.preventDefault();
  const car = HoodCar.tidy({ color: $("car-color").value, make: $("car-make").value, model: $("car-model").value });
  const wrong = HoodCar.problems(car);
  if (wrong.length) return carError(carFieldsMessage(wrong), wrong);
  // the demo: the same checks, kept on this page only — no account, no server
  if (DEMO) {
    state.myCar = car;
    const goOnline = $("car-sheet").dataset.goOnline === "1";
    closeCarSheet();
    renderCarNote();
    // (then payments, then online — as the real app's)
    if (goOnline && state.mode === "driver" && !state.online && !state.ride) goOnlineWithCar();
    return;
  }
  $("car-save").disabled = true;
  let res;
  try {
    res = await apiFetch("/api/car", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(car) });
  } catch (_) {
    $("car-save").disabled = false;
    return carError(t("Couldn't reach {brand} — check your connection and try again."));
  }
  $("car-save").disabled = false;
  if (res.status === 401) return location.reload(); // signed out meanwhile
  const body = await res.json().catch(() => ({}));
  if (res.status === 400 && body.fields) return carError(carFieldsMessage(body.fields), body.fields);
  if (!res.ok) return carError(t("Couldn't save right now — try again in a moment."));
  state.myCar = body.car;
  const goOnline = $("car-sheet").dataset.goOnline === "1";
  closeCarSheet();
  renderCarNote();
  // (then the payment methods, if none yet — goOnlineWithCar asks for them)
  if (goOnline && state.mode === "driver" && !state.online && !state.ride) goOnlineWithCar();
}

// ----- "Payment I accept" (owner, 2026-12-02 — HoodPayments) -----
// How riders can pay: tags as on YouTube — typed, Enter or comma makes a
// bubble with ✕, Backspace in the empty box takes the last one off. 1 to
// 5; needed to go online, as the car is (the server refuses "no_payment").
// Read with the car (/api/car), saved on its own (/api/payments). Offered:
// only "Free" and "Cash" (no brand names — a driver's country is unknown).
// undefined = not read yet, [] = none
let payDraft = [];
let paySheetOpener = null;
// the two offered, in the reader's language (literal: the translators'
// list is read from t("…") calls) — kept as "Free" and "Cash" themselves
// (HoodPayments.keep): every list shown goes through payShown
const PAY_WORDS = { Free: () => t("Free"), Cash: () => t("Cash") };
const payWords = () => ({ Free: PAY_WORDS.Free(), Cash: PAY_WORDS.Cash() });
const payShown = (tags) => HoodPayments.shown(tags, payWords());

function renderPayNote() {
  const p = state.myPayments;
  $("pay-note").textContent = p === undefined ? "" : p.length ? payShown(p).join(" · ") : t("Add it before you drive");
}

function paySheetOpen() {
  return !$("pay-sheet").classList.contains("hidden");
}

function openPaySheet({ goOnline = false } = {}) {
  payDraft = HoodPayments.kept(state.myPayments || [], payWords());
  $("pay-input").value = "";
  $("pay-error").classList.add("hidden");
  $("pay-title").textContent = goOnline ? t("How riders can pay") : t("Payment I accept");
  $("pay-why").textContent = goOnline
    ? t("Riders see these on your card. Add one to go online.")
    : t("Riders see these on your card");
  $("pay-save").textContent = goOnline ? t("Save & go online") : t("Save");
  $("pay-save").disabled = false;
  $("pay-sheet").dataset.goOnline = goOnline ? "1" : "";
  paySheetOpener = goOnline ? $("btn-mode") : $("btn-pay");
  renderPayDraft();
  $("pay-backdrop").classList.remove("hidden");
  $("pay-sheet").classList.remove("hidden");
  $("pay-title").focus();
}

function closePaySheet(e) {
  hideSheet($("pay-sheet"), $("pay-backdrop"));
  returnFocus(paySheetOpener, e);
  if (reloadAfterCarForm && !termsReloadHeld()) reloadKeepingTrip();
}

// the bubbles, the count, and what's still offered
function renderPayDraft() {
  $("pay-chips").replaceChildren(
    ...payDraft.map((tag, i) => {
      const chip = document.createElement("span");
      chip.className = "pay-tag";
      const text = document.createElement("span");
      text.dir = "auto";
      text.textContent = payShown([tag])[0];
      const x = document.createElement("button");
      x.type = "button";
      x.className = "pay-tag-x";
      x.textContent = "✕";
      x.addEventListener("click", () => {
        payDraft.splice(i, 1);
        $("pay-error").classList.add("hidden");
        renderPayDraft();
        $("pay-input").focus();
      });
      chip.append(text, x);
      return chip;
    })
  );
  const full = payDraft.length >= HoodPayments.MAX_TAGS;
  $("pay-input").classList.toggle("hidden", full);
  // the hint inside the box: a short example, only while there's no bubble
  // (how to add one is said above the box — owner, 2026-12-03)
  $("pay-input").placeholder = payDraft.length ? "" : t("e.g. {example}", { example: PAY_WORDS.Cash() });
  syncPayAdd();
  $("pay-count").textContent = `${payDraft.length}/${HoodPayments.MAX_TAGS}`;
  $("pay-suggest").replaceChildren(
    ...(full
      ? []
      : HoodPayments.SUGGEST.filter((s) => !payDraft.includes(s)).map((s) => {
            const b = document.createElement("button");
            b.type = "button";
            b.className = "pay-suggest-chip";
            b.textContent = "+ " + PAY_WORDS[s]();
            b.addEventListener("click", () => {
              addPayTag(s);
              $("pay-input").focus();
            });
            return b;
          }))
  );
}

// the words for the server's reasons (HoodPayments / Hoodride.Payments)
function payProblem(why) {
  switch (why) {
    case "short":
      return t("At least {min} characters", { min: HoodPayments.MIN });
    case "long":
      return t("Too long — {max} characters at most", { max: HoodPayments.MAX });
    case "contact":
      return t("Just the name — share links, handles and numbers in chat");
    case "duplicate":
      return t("Already added");
    case "count":
      return t("{max} at most", { max: HoodPayments.MAX_TAGS });
    case "none":
      return t("Add at least one");
    default:
      return t("Couldn't save right now — try again in a moment.");
  }
}

function payError(msg) {
  $("pay-error").textContent = msg;
  $("pay-error").classList.remove("hidden");
}

// one tag (or several pasted with commas): kept as a bubble, or the box
// keeps the text and says why → true when everything typed was added
function addPayTag(text) {
  const pieces = String(text).split(/[,，、]/);
  for (let i = 0; i < pieces.length; i++) {
    const piece = pieces[i];
    if (!HoodPayments.tidy(piece)) continue;
    // full: the rest dropped, and said — never left in a box that's hidden
    // once five are set, which Save then kept refusing (review round 2)
    if (payDraft.length >= HoodPayments.MAX_TAGS) {
      $("pay-input").value = "";
      renderPayDraft();
      payError(payProblem("count"));
      return false;
    }
    const r = HoodPayments.problem(HoodPayments.keep(piece, payWords()), payDraft);
    if (r.problem) {
      // what's kept so far drawn; this piece and the rest left to fix
      // (review 2026-12-02: a paste "Cash, V, Zelle" lost Zelle, Cash unseen)
      renderPayDraft();
      $("pay-input").value = pieces.slice(i).map((p) => p.trim()).filter(Boolean).join(", ");
      syncPayAdd();
      payError(payProblem(r.problem));
      return false;
    }
    payDraft.push(r.ok);
  }
  $("pay-input").value = "";
  $("pay-error").classList.add("hidden");
  renderPayDraft();
  return true;
}

// + Add: shown once something's typed (and there's room for it)
function syncPayAdd() {
  const show = !!$("pay-input").value.trim() && payDraft.length < HoodPayments.MAX_TAGS;
  $("pay-add").classList.toggle("hidden", !show);
}

async function savePayments(e) {
  e.preventDefault();
  // what's still typed counts as a tag (Save without pressing Enter)
  if ($("pay-input").value.trim() && !addPayTag($("pay-input").value)) return;
  if (!payDraft.length) return payError(t("Add at least one"));
  const goOnline = $("pay-sheet").dataset.goOnline === "1";
  // the demo: the same checks, kept on this page only — no account, no server
  if (DEMO) {
    state.myPayments = [...payDraft];
    closePaySheet();
    renderPayNote();
    if (goOnline && state.mode === "driver" && !state.online && !state.ride) goOnlineWithCar();
    return;
  }
  $("pay-save").disabled = true;
  let res;
  try {
    res = await apiFetch("/api/payments", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ payments: payDraft }),
    });
  } catch (_) {
    $("pay-save").disabled = false;
    return payError(t("Couldn't reach {brand} — check your connection and try again."));
  }
  $("pay-save").disabled = false;
  if (res.status === 401) return location.reload(); // signed out meanwhile
  const body = await res.json().catch(() => ({}));
  if (res.status === 400 && Array.isArray(body.tags) && body.tags[0]) return payError(payProblem(body.tags[0].why));
  if (res.status === 400 && body.error) return payError(payProblem(body.error));
  if (!res.ok) return payError(t("Couldn't save right now — try again in a moment."));
  state.myPayments = Array.isArray(body.payments) ? body.payments : [...payDraft];
  closePaySheet();
  renderPayNote();
  if (goOnline && state.mode === "driver" && !state.online && !state.ride) goOnlineWithCar();
}

// (never mid-conversion: Safari sends the Enter that confirms a Japanese or
// Chinese conversion with isComposing false but keyCode 229 — review
// 2026-12-02; WebKit bug 165004)
const composing = (e) => e.isComposing || e.keyCode === 229;
$("pay-input").addEventListener("keydown", (e) => {
  if (composing(e)) return;
  if (e.key === "Enter" || e.key === ",") {
    e.preventDefault();
    if ($("pay-input").value.trim()) addPayTag($("pay-input").value);
  } else if (e.key === "Backspace" && $("pay-input").value === "" && payDraft.length) {
    payDraft.pop();
    $("pay-error").classList.add("hidden");
    renderPayDraft();
  }
});
// a comma typed or pasted (a phone keyboard sends no keydown for it)
// only a comma JUST typed or pasted splits — one already in the box (a
// paste's leftover being fixed) waits for Enter (review round 2: typing a
// letter into "V, Zelle" saved "Ve" and "Zelle")
const COMMA = /[,，、]/;
$("pay-input").addEventListener("input", (e) => {
  syncPayAdd();
  if (e.isComposing) return;
  if (e.inputType === "insertFromPaste" || COMMA.test(e.data || "")) addPayTag($("pay-input").value);
});
// + Add: the typed text, as Enter would; the keyboard stays up (the tap
// never takes the focus from the box)
$("pay-add").addEventListener("pointerdown", (e) => e.preventDefault());
// (review 2026-12-03) a word still being composed — a Korean keyboard is
// always mid-syllable; Japanese or Chinese before converting: the box lets
// go first, so the keyboard finishes the word. Changing the box while it
// composed left iOS Safari's keyboard stuck (WebKit bug 255857)
let payComposing = false;
$("pay-input").addEventListener("compositionstart", () => (payComposing = true));
$("pay-input").addEventListener("compositionend", () => (payComposing = false));
$("pay-add").addEventListener("click", (e) => {
  e.stopPropagation();
  if (payComposing) {
    $("pay-input").blur();
    payComposing = false;
  }
  if ($("pay-input").value.trim()) addPayTag($("pay-input").value);
  $("pay-input").focus();
});
// …and a conversion that ends in a "、" (a Japanese keyboard's comma)
$("pay-input").addEventListener("compositionend", (e) => {
  if (COMMA.test(e.data || "")) addPayTag($("pay-input").value);
});
$("pay-box").addEventListener("click", () => $("pay-input").focus());
$("pay-sheet").addEventListener("submit", savePayments);
$("pay-cancel").addEventListener("click", closePaySheet);
$("pay-backdrop").addEventListener("click", closePaySheet);
$("btn-pay").addEventListener("click", () => openPaySheet());
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && paySheetOpen()) closePaySheet(e);
});

// ===== Your phone number and Trips (owner, 2026-12-03 — HoodTripStore) =====
// Your number: optional, kept on this phone only, never on your card. When
// a ride starts the app sends it over the ride's channel to your partner
// (the server passes it on, keeps no copy). Trips: who you rode with, and
// their number if they added one — for something left behind — kept here
// until you sign out. The demo: on the page only, never sent.
let demoPhone = null;
const demoTrips = [];
function myPhone() {
  if (DEMO) return demoPhone;
  return state.realUser ? HoodTripStore.readPhone(storageOrNull(), state.realUser.id) : null;
}
function myTrips() {
  if (DEMO) return demoTrips.slice().sort((a, b) => b.at - a.at);
  return state.realUser ? HoodTripStore.read(storageOrNull(), state.realUser.id) : [];
}
// saved: true (empty or null: removed)
function setMyPhone(value) {
  if (DEMO) return (demoPhone = value || null), true;
  return !!state.realUser && HoodTripStore.savePhone(storageOrNull(), state.realUser.id, value);
}
function renderPhoneNote() {
  const p = myPhone();
  $("phone-note").textContent = p || t("Not added");
  // (a number reads left to right, in Arabic or Hebrew too)
  $("phone-note").dir = p ? "ltr" : "";
}
function renderTripsNote() {
  const n = myTrips().length;
  $("trips-note").textContent = n ? n.toLocaleString(HoodI18n.lang()) : t("None yet");
}

// this ride's trip, on this phone: the partner as known now (their name may
// come later — the ride channel's "peer"; their number later still)
// — only what's KNOWN: the server's stand-in when its database stalled
// ("Neighbor", no photo, no car — Rides) never writes over what the trip has
// (review round 3, 2026-12-03); a trip that has nothing shows t("Neighbor")
function tripFields(peer, role) {
  // (you rode: they drove — their car and how they take payment)
  const drove = role === "rider";
  const out = { role, peer: peer.id };
  if (peer.name && peer.name !== "…" && nameOf(peer.name) !== t("Neighbor")) out.name = peer.name;
  if (peer.photo) out.photo = peer.photo;
  // (its parts too, or none: never an earlier car's beside these words)
  if (drove && peer.car) Object.assign(out, { car: peer.car, car_parts: peer.carParts || null });
  if (drove && peer.payments && peer.payments.length) out.payments = peer.payments;
  // the ride's places, as she set them — kept by both phones (step 4,
  // owner 2026-12-06): the words, her pins, and for "Current location"
  // where she was at Send (owner, 2026-12-07: sent with the request, the
  // driver given it only on Accept — Hoodride.RequestDetails)
  if (state.ride && state.ride.trip) {
    Object.assign(out, HoodTripStore.placesOf(state.ride.trip));
    // …and its price as the request set it — empty or 0: a free ride
    // (owner, 2026-12-07)
    const a = state.ride.trip.amount;
    out.price = typeof a === "number" && a > 0 ? a : 0;
  }
  return out;
}
function noteTrip(fields) {
  if (DEMO || !state.realUser || !state.ride || !state.ride.id) return;
  HoodTripStore.update(storageOrNull(), state.realUser.id, state.ride.id, fields);
}
// your number to your ride partner — at every (re)join, when they join
// ("partner_here"), and when you add it mid-ride
function sendMyPhone() {
  if (DEMO || !rideChannel || !state.ride || !state.ride.id) return;
  const phone = myPhone();
  if (phone) rideChannel.push("phone", { phone });
}
// the demo's pretend trip: a made-up number — +1 and a 555-01xx line, the
// block kept for fiction (NANPA); with the +1 it can't be dialed as a local
// number anywhere (review: "(555) 010-…" is a Mexico City number's shape)
function noteDemoTrip(peer, role) {
  const n = demoTrips.length;
  demoTrips.push({
    ride: "demo" + n,
    at: Date.now(),
    // (what the store's tidy gives a real trip: every field there)
    name: "",
    photo: null,
    car: null,
    payments: [],
    ...tripFields({ ...peer, id: -1 - n }, role),
    phone: `+1 202-555-01${String(34 + n * 7).padStart(2, "0").slice(-2)}`,
  });
  // (…and on their card during the pretend ride, as the real app's — it
  // was in Trips only: later list #3, 2026-12-08)
  if (state.ride && state.ride.peer === peer) state.ride.partnerPhone = demoTrips[n].phone;
}

// ----- "My phone number" -----
function phoneSheetOpen() {
  return !$("phone-sheet").classList.contains("hidden");
}
let phoneSheetOpener = null;
function openPhoneSheet(opener = $("btn-phone")) {
  phoneSheetOpener = opener;
  const p = myPhone();
  $("phone-input").value = p || "";
  $("phone-error").classList.add("hidden");
  $("phone-remove").classList.toggle("hidden", !p);
  // (as Trips' and Saved places' own lines say: the demo keeps it on the
  // page only; a phone that can't keep anything says so up front — round SS)
  $("phone-kept").textContent = DEMO
    ? t("In the demo: on this page only")
    : canWrite(storageOrNull())
      ? t("Never shown on your card. Kept on this phone until you sign out.")
      : t("Can't save on this phone");
  $("phone-backdrop").classList.remove("hidden");
  $("phone-sheet").classList.remove("hidden");
  $("phone-title").focus();
}
function closePhoneSheet(e) {
  hideSheet($("phone-sheet"), $("phone-backdrop"));
  returnFocus(phoneSheetOpener || $("btn-phone"), e);
  if (reloadAfterCarForm && !termsReloadHeld()) reloadKeepingTrip();
}
function phoneError(msg) {
  $("phone-error").textContent = msg;
  $("phone-error").classList.remove("hidden");
}
function savePhone(e) {
  e.preventDefault();
  const raw = $("phone-input").value;
  const clean = raw.trim() ? HoodTripStore.cleanPhone(raw) : null;
  if (raw.trim() && !clean) return phoneError(t("That doesn't look like a phone number"));
  if (!setMyPhone(clean)) return phoneError(t("Couldn't save it on this phone"));
  // in a ride now: your partner gets it now too
  sendMyPhone();
  renderPhoneNote();
  closePhoneSheet(e);
}
$("phone-sheet").addEventListener("submit", savePhone);
$("phone-remove").addEventListener("click", (e) => {
  if (!setMyPhone(null)) return phoneError(t("Couldn't save it on this phone"));
  renderPhoneNote();
  closePhoneSheet(e);
});
$("phone-input").addEventListener("input", () => $("phone-error").classList.add("hidden"));
$("phone-cancel").addEventListener("click", closePhoneSheet);
$("phone-backdrop").addEventListener("click", closePhoneSheet);
$("btn-phone").addEventListener("click", () => openPhoneSheet());
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && phoneSheetOpen()) closePhoneSheet(e);
});

// ----- a driver's first Go online: asked once for their number (owner,
// 2026-12-03 — optional; riders who leave something in the car can call).
// Add opens the number form; Skip (or closing it) is remembered per
// account on this phone; asked again after signing out. The demo: once
// per page. Never over another form or in a ride. -----
let demoPhoneAsked = false;
// answered on this page — what a phone that keeps nothing (storage
// blocked) still remembers until the page goes (review, 2026-12-03)
let phoneAskedHere = false;
function phoneAskOpen() {
  return !$("phoneask-sheet").classList.contains("hidden");
}
function maybeAskDriverPhone() {
  // (never over a form, a drawer, the chat or a card: it took the focus —
  // and the keyboard — from a message being typed; asked next time)
  if (myPhone() || state.ride || mapOutOfSight() || panelOpen()) return;
  if (DEMO ? demoPhoneAsked : !state.realUser || phoneAskedHere || HoodTripStore.askedPhone(storageOrNull(), state.realUser.id)) return;
  $("phoneask-backdrop").classList.remove("hidden");
  $("phoneask-sheet").classList.remove("hidden");
  $("phoneask-title").focus();
}
// offline again before it was answered (the server refused, or Go
// offline): the question goes, unanswered — asked at the next Go online
function dropPhoneAsk() {
  if (!phoneAskOpen()) return;
  hideNow($("phoneask-sheet"), $("phoneask-backdrop"));
}
function answerPhoneAsk(e, add) {
  phoneAskedHere = true;
  if (DEMO) demoPhoneAsked = true;
  else if (state.realUser) HoodTripStore.markAskedPhone(storageOrNull(), state.realUser.id);
  // (Add: the phone sheet takes its place at once — no fade between)
  if (add) {
    hideNow($("phoneask-sheet"), $("phoneask-backdrop"));
    openPhoneSheet($("btn-online"));
  } else {
    hideSheet($("phoneask-sheet"), $("phoneask-backdrop"));
    returnFocus($("btn-online"), e);
  }
}
$("phoneask-add").addEventListener("click", (e) => answerPhoneAsk(e, true));
$("phoneask-skip").addEventListener("click", (e) => answerPhoneAsk(e, false));
$("phoneask-backdrop").addEventListener("click", (e) => answerPhoneAsk(e, false));
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && phoneAskOpen()) answerPhoneAsk(e, false);
});

// ===== A ride request's details (owner, 2026-12-04 — Hoodride.RequestDetails) =====
// Request ride opens this form: pickup (optional — where you are, or a
// place picked on the map, and/or a typed address), where to (required —
// a pin and/or a typed address, never looked up anywhere), a note and an
// amount (empty or 0: a free ride; no price cap). The server's limits
// (Hoodride.Limits — LimitsTest keeps these equal).
const REQUEST_NOTE_MAX = 100;
const REQUEST_PLACE_TEXT_MAX = 100;
// the money every amount is in: one per Hood Ride (the server's page)
const CURRENCY = (document.querySelector('meta[name="hoodride-currency"]') || {}).content || "USD";
// the form's draft: { peer, pickup: {lat,lng,spot}|null (null: where you
// are), dest: {lat,lng,spot}|null }
let reqForm = null;
// HER TRIP — the request form as she last left it: ONE, whoever she asks
// (owner, 2026-12-05: a driver who can't take it, the next one gets the
// same trip, not retyped — Uber and Lyft keep your trip as you switch).
// Saved on every close (sent, cancelled, tapped away: never silently lose
// what she typed). Gone when she lowers ✋ (she no longer needs a ride — ✋
// up keeps it: she may type first), when she switches mode, when a ride
// starts, with a request gone while the phone was away, and with a reload
// she makes herself (her refresh, signing out). Memory only — the app's
// QUIET update reloads wait while it holds something (draftKept)
// (…and the app's own reloads — back from Settings, new Terms — and her
// tap on "Update available" (offered because it held the quiet one), it
// crosses: reloadKeepingTrip — owner "C", 2026-12-06)
// (…only into the account it came from: startSignedIn — round AL review)
const tripAcrossReload = HoodSession.takeTrip(tabStorage());
let reqDraft = tripAcrossReload ? tripAcrossReload.trip : null;
function saveDraft() {
  if (!reqForm) return;
  const d = { pickup: reqForm.pickup, dest: reqForm.dest, values: {} };
  for (const id of ["req-pickup-text", "req-dest-text", "req-note", "req-amount"]) d.values[id] = $(id).value;
  reqDraft = d;
}
// a kept trip with something in it (typed, or a place picked): the quiet
// reloads wait for it as for the open form — memory only, a reload wiped it
// and the next form came up empty, nothing said (round AA4 review; owner,
// 2026-12-06). An empty one holds nothing back
function draftKept() {
  return !!reqDraft && (!!reqDraft.pickup || !!reqDraft.dest || Object.values(reqDraft.values).some((v) => String(v).trim() !== ""));
}
// a reload of the app's own (back from Settings, new Terms — at once, or
// once the car, payment or phone form closes) or her tap on "Update
// available" (offered because something held the quiet one): her trip
// — the request form open, or kept for the next driver — crosses it in this
// tab (HoodSession.noteTrip/takeTrip), never lost silently. ONE way for
// every such reload: a path that reloaded by itself forgot it (rounds AI4,
// AJ2 review, 2026-12-06). Never on a signed-out reload (not into another
// sign-in)
function reloadKeepingTrip() {
  // (each with her account: put back only into it — round AL review)
  const owner = !DEMO && state.realUser ? state.realUser.id : null;
  if (reqForm) saveDraft();
  if (draftKept()) HoodSession.noteTrip(tabStorage(), reqDraft, owner);
  // …and her unsent chat text, by the person (memory only too: new Terms
  // took it — she can't send it before agreeing; round AJ2 review), with
  // their name: a first message's chat is only on her phone — after the
  // reload nobody knew the person, the text was dropped (round AL review).
  // ("server" is noted but not used: putBackDrafts.) Still waiting from the last such
  // reload (before her chats came): carried on
  // (never an ended row's greyed box: it became a new chat's draft — round 14)
  if (state.chatPeer && chats.has(state.chatPeer) && !chats.get(state.chatPeer).ended) chats.get(state.chatPeer).draft = $("chat-input").value;
  const drafts = { ...draftsWaiting };
  for (const [p, c] of chats)
    if (c.draft && c.draft.trim() && Number.isSafeInteger(p.id) && p.id > 0)
      drafts[p.id] = { text: c.draft, name: String(keptName(p.name) || "").slice(0, 200), server: !!c.server };
  HoodSession.noteDrafts(tabStorage(), drafts, owner);
  // …and the chat on screen, open again after (later list #15, 2026-12-10)
  if (!$("chat").classList.contains("hidden"))
    HoodSession.noteOpenChat(tabStorage(), state.chatView === "list" || isEndedRow(state.chatPeer) ? "list" : state.chatPeer && state.chatPeer.id, owner);
  location.reload();
}
// what crossed such a reload, waiting to be put back once she's signed in
// as the account it came from and her chats are known (startSignedIn) —
// counted as in progress meanwhile (allDrafts: a due Google refresh took it)
const draftsAcross = HoodSession.takeDrafts(tabStorage());
draftsWaiting = draftsAcross.drafts;
// …and the chat that was on screen (reopenChatAcross)
let openChatAcross = HoodSession.takeOpenChat(tabStorage());
// the hand-overs belong to her account: another's — a second tab signed in
// as someone else, the reload landed there — are dropped (round AL review)
function keepHandoversFor(userId) {
  if (tripAcrossReload && tripAcrossReload.owner !== userId && reqDraft === tripAcrossReload.trip) reqDraft = null;
  if (draftsAcross.owner !== userId) draftsWaiting = {};
  if (openChatAcross.owner !== userId) openChatAcross = { owner: null, open: null };
}
// …each into its chat: the person named again if unknown (a first
// message's)
function putBackDrafts() {
  for (const [id, x] of Object.entries(draftsWaiting)) {
    const p = realPeersById.get(Number(id)) || ensurePeer({ id: Number(id), name: x.name });
    // (always as a chat the server may have: one started on her phone and
    // written in keeps "not the server's" — put back as her phone's own,
    // a blank chat past the first page, its history unseen, her next send
    // wrote over it (round AM2 review, 2026-12-06). One the server doesn't
    // have becomes a new chat when it says so (maybeNew); with every chat
    // already here (chatsMore null), a missing one is made as her phone's
    // own (olderChat)
    // (never into an ended chat — greyed, it can't be cleared, and held off
    // updates: round 12)
    const oc = olderChat(p, false);
    if (!oc.ended) oc.draft = x.text;
  }
  draftsWaiting = {};
}
// the chat (or the list) on screen before the app's own reload, open
// again — only one here: the first load asked for it in full (open_peer),
// so it's here past the first page too; one that ended meanwhile isn't
// (unless her unsent text in it brought it back — putBackDrafts, as
// before). A reload that lands signed out, a failed Terms answer, or a
// second reload before this one's start is done may lose it; a new chat
// with nothing sent nor typed isn't the server's — it stays closed, as
// before (review rounds 2-4, 2026-12-10)
function reopenChatAcross() {
  const open = openChatAcross.open;
  openChatAcross = { owner: null, open: null };
  if (open === "list") return chats.size ? openChatList() : undefined;
  const p = open != null ? realPeersById.get(open) : null;
  if (p && chats.has(p)) openChat(p);
}

// a place on the map: the point, and its block (the server has no
// point-to-block math — as for your spot)
function reqPlace(lat, lng) {
  lng = wrapLng(lng);
  return { lat, lng, spot: h3.latLngToCell(lat, lng, H3_DISPLAY_RES) };
}
// a map tap one world over (near the 180° line MapLibre gives e.g. 180.1 —
// its taps aren't wrapped): back to -180…180, which the server takes
// (full review, 2026-12-04: such a place was refused, such a pin dropped)
function wrapLng(lng) {
  return ((((lng + 180) % 360) + 360) % 360) - 180;
}

// "where you are" as a request's pickup: the block the map shows you on
// (the sticky spot — a plain cell leaks at its edges: sendfilter.js) and
// its centre — the `area` the trip's length before Accept is measured
// from, so nothing says more than the block (review, 2026-12-04; round
// AS3, 2026-12-07). Her exact live point goes too, the driver given it
// only on Accept (owner, 2026-12-07)
function blockPlace(here) {
  const spot = (!DEMO && currentSpot()) || h3.latLngToCell(here.lat, here.lng, H3_DISPLAY_RES);
  const [lat, lng] = h3.cellToLatLng(spot);
  return { lat, lng, spot };
}

// the pickup address typed, as a map search — Navigate's last resort
function pickupSearch(trip) {
  return trip && trip.pickup_text ? { query: trip.pickup_text } : null;
}

// where "Navigate to destination" goes: the pin, else the typed address
function destTarget(trip) {
  if (!trip) return null;
  if (trip.dest) return { lat: trip.dest.lat, lng: trip.dest.lng };
  return trip.dest_text ? { query: trip.dest_text } : null;
}

// the driver's view of a request, under its line: the addresses the rider
// typed (a tap copies — owner, 2026-12-04), the trip's rough length, the
// amount or "Free ride", the note. Never an exact point before an Accept
function renderRequestDetails(box, d) {
  box.replaceChildren();
  const line = (text) => {
    const el = document.createElement("div");
    el.dir = "auto";
    setIconText(el, text);
    box.append(el);
  };
  const address = (icon, text) => {
    if (!text) return;
    // (its own line: the address, then its "Copy" chip)
    const row = document.createElement("div");
    row.className = "copy-row";
    row.append(...copyableAddress(icon + " " + text, text));
    box.append(row);
  };
  address("\u{1F4CD}", d.pickup_text);
  address("\u{1F3C1}", d.dest_text);
  if (Number.isFinite(d.trip_m)) line(HoodDistance.toDestination(d.trip_m, UNIT));
  line(amountText(d.amount));
  if (d.note) line("📝 " + d.note);
}

// the details as the ride has them (Hoodride.RequestDetails.exact/1)
function exactTrip(d) {
  return {
    pickup: d.pickup.chosen ? { lat: d.pickup.lat, lng: d.pickup.lng, chosen: true } : { lat: d.pickup.lat, lng: d.pickup.lng, chosen: false, live: d.pickup.live === true },
    dest: d.dest ? { lat: d.dest.lat, lng: d.dest.lng } : null,
    pickup_text: d.pickup_text || null,
    dest_text: d.dest_text || null,
    note: d.note || null,
    amount: d.amount == null ? null : d.amount,
  };
}

// "$10.00" / "10,00 US$" — the reader's own way; 0 or none: "Free ride"
// (HoodRequestForm — test_js/requestform.test.mjs)
const amountText = (amount) => HoodRequestForm.amountText(amount, HoodI18n.lang(), CURRENCY, t("Free ride"));
const parseAmount = (raw) => HoodRequestForm.parseAmount(raw);

// the form and its picking end with what they were for: the chat closed
// or another opened, the mode switched, a ride started (review, 2026-12-04:
// a pick finished later reopened the form, and its Send did nothing)
function endRequestForm() {
  // (a saved place's picking isn't the form's — left alone)
  const formPicking = state.pickArmed === "pickup" || state.pickArmed === "dest";
  if (!reqForm && !formPicking) return;
  // (ended by something else — the chat closed, a mode switch: what she
  // typed kept all the same; a ride's start clears them after)
  saveDraft();
  hideNow($("req-sheet"), $("req-backdrop"));
  const picking = formPicking;
  if (formPicking) state.pickArmed = null;
  syncPickUi();
  reqForm = null;
  stopReqFixWait();
  syncReqGps();
  clearReqMarkers();
  // (ended by something else — often background news, a reload's re-read:
  // a message up keeps its time; her own taps redraw after — round U2)
  if (picking) refreshSituation();
}

function reqFormOpen() {
  return !$("req-sheet").classList.contains("hidden");
}

function openRequestForm(peer) {
  // tapped again while picking a place for THIS form: back to it, as its
  // back button — nothing typed lost (review, 2026-12-04)
  if (reqForm && reqForm.peer === peer) {
    if (state.pickArmed) {
      state.pickArmed = null;
      syncPickUi();
      setBanner(contextBanner());
    }
    return showRequestForm();
  }
  endRequestForm();
  // (a NEW form: her places' row at its start — the last form's scroll
  // carried in, Home and Work off the edge: round SJ review)
  for (const k of Object.keys(savedRowLeft)) delete savedRowLeft[k];
  // a tap: a fresh reading for "where you are" (the last may be old —
  // readRequestForm takes only a recent one)
  if (!DEMO) loc.requestCheck();
  const draft = reqDraft;
  reqForm = { peer, pickup: draft ? draft.pickup : null, dest: draft ? draft.dest : null };
  $("req-title").textContent = t("Ask {name} for a ride", { name: peer.name });
  for (const id of ["req-pickup-text", "req-dest-text", "req-note", "req-amount"]) $(id).value = draft ? draft.values[id] : "";
  for (const which of ["pickup", "dest"]) if (reqForm[which]) showReqMarker(which, reqForm[which].lat, reqForm[which].lng);
  // (an address: Navigate may search it — details go in the note; owner,
  // 2026-12-04)
  $("req-pickup-text").placeholder = t("Address (optional)");
  $("req-dest-text").placeholder = t("Address (needed)");
  $("req-amount").placeholder = "";
  $("req-error").classList.add("hidden");
  renderRequestForm();
  renderRecentPlaces();
  showRequestForm();
  // (a fresh form at its top: left scrolled down, the next opened there —
  // Pickup and Destination out of sight. Back from the place picker keeps
  // her place: not this path — round CD review, 2026-12-08)
  $("req-body").scrollTop = 0;
  $("req-sheet").scrollTop = 0;
}
// her recent places under each box (step 4, owner 2026-12-06): from her
// rides as a rider (HoodTripStore.recentPlaces), newest first, three
const savedRowLeft = {};
function renderRecentPlaces() {
  // (12 looked at, 3 offered in each box: pin-only places, a pickup's only,
  // used Destination's three up — round AQ2 review, 2026-12-07)
  const places = HoodTripStore.recentPlaces(myTrips(), 12);
  // (her saved places first — Home, Work, her own: owner, 2026-12-08 —
  // called by their names HERE only; a tap fills the address and pin)
  const saved = myPlaces();
  // (its words → her saved places with them: a recent place more exact than
  // the saved one — pinned, where she saved words only (SI) — or pinned
  // ELSEWHERE, the back gate 200 m from Home's door (SK), is offered still)
  // (no words — a place saved by its pin alone — keyed "" too: a recent
  // pickup that was its pin matched nothing and came again as "📍 Pinned
  // place" beside its name: round SL review)
  const savedText = new Map();
  for (const p of saved) {
    const k = p.text.trim().toLowerCase();
    savedText.set(k, [...(savedText.get(k) || []), p]);
  }
  for (const which of ["pickup", "dest"]) {
    const box = $(`req-${which}-recent`);
    // a place only pinned (no words): a pickup only — a destination needs
    // words; its tap there emptied hers (round AP2 review, owner 2026-12-07)
    const words = (p) => which === "pickup" || p.text.trim();
    const mine = saved.filter(words);
    // (a recent place that's one of hers already: offered once, by name)
    const same = (p) =>
      (savedText.get(p.text.trim().toLowerCase()) || []).some((s) => (s.pin ? !p.pin || metersBetween(s, p) <= 30 : !p.pin));
    const offered = places.filter(words).filter((p) => !same(p)).slice(0, 3);
    const chip = (label, p) => {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "btn btn-small req-chip";
      b.dir = "auto";
      b.textContent = label;
      b.addEventListener("click", () => useRecentPlace(which, p));
      return b;
    };
    // (her saved places a row of their own, sideways once many; her recent
    // ones wrap under it as before — one sideways row of all hid them past
    // the edge on a small phone: round SC review)
    const row = document.createElement("div");
    row.className = "req-saved-row";
    row.append(
      ...mine.map((p) => {
        const b = chip(placeLabel(p), p);
        b.classList.add("req-chip-saved");
        return b;
      })
    );
    // (where she'd scrolled her places to: kept as the form comes back —
    // noted as she scrolls: a hidden form's row reads 0 — rounds SE/SF)
    row.addEventListener("scroll", () => (savedRowLeft[which] = row.scrollLeft), { passive: true });
    const left = savedRowLeft[which] || 0;
    if (left) requestAnimationFrame(() => (row.scrollLeft = left));
    box.replaceChildren(
      ...(mine.length ? [row] : []),
      ...offered.map((p) => chip(p.text.trim() ? p.text : t("📍 Pinned place · {when}", { when: tripDay(p.at) }), p))
    );
    box.classList.toggle("hidden", mine.length + offered.length === 0);
  }
}
// a tap: that place as she set it — its words, its pin (none: the box's pin
// goes too, as it was then)
function useRecentPlace(which, p) {
  if (!reqForm) return;
  // (her words as set — none for a place she only pinned: the box's words
  // went with it, or the driver read one place and was sent to another —
  // round AO review, 2026-12-06)
  $(`req-${which}-text`).value = p.text;
  // (a waiting Send ends with a change she makes — round AR, 2026-12-07)
  stopReqFixWait();
  if (p.pin) {
    reqForm[which] = reqPlace(p.lat, p.lng);
    showReqMarker(which, p.lat, p.lng);
  } else clearReqPlace(which);
  // (the form changed, as typing does: the last Send's message goes)
  $("req-error").classList.add("hidden");
  renderRequestForm();
}
// the amount box's currency symbol, on the side the currency writes it
// ("$ 10", "10 kr") — the money-field standard: beside the box, never in
// it; and a grey 0, in the language's own digits — empty is a free ride
// (owner, 2026-12-07)
function moneyBox() {
  const lang = HoodI18n.lang();
  let pre = CURRENCY;
  let post = "";
  try {
    const parts = new Intl.NumberFormat(lang, { style: "currency", currency: CURRENCY }).formatToParts(1);
    const cur = parts.findIndex((x) => x.type === "currency");
    const num = parts.findIndex((x) => x.type === "integer");
    if (cur >= 0) [pre, post] = cur < num ? [parts[cur].value, ""] : ["", parts[cur].value];
  } catch (_) {}
  // (right to left, every amount shows its symbol at the LEFT — "$8.00"
  // reads left to right in Persian and Urdu, "8.00 $" right to left in
  // Hebrew and Arabic: the box's end side there — 2026-12-08)
  if (document.documentElement.dir === "rtl" && pre) [pre, post] = ["", pre];
  $("req-cur-pre").textContent = pre;
  $("req-cur-post").textContent = post;
  let zero = "0";
  try {
    zero = new Intl.NumberFormat(lang).format(0);
  } catch (_) {}
  $("req-amount").placeholder = zero;
}
function showRequestForm() {
  // (her saved places as they are NOW: one edited or removed from the drawer
  // while the form waited kept its old chip — Home filled the old address:
  // round SC review)
  if (reqForm) renderRecentPlaces();
  moneyBox();
  hideSharePrompt();
  $("req-backdrop").classList.remove("hidden");
  $("req-sheet").classList.remove("hidden");
  syncPickUi();
  $("req-title").focus();
}
function closeRequestForm(e) {
  // (what she typed kept — her trip, whoever she asks next: Send, Cancel, a
  // tap outside, Escape — owner, 2026-12-05)
  saveDraft();
  hideSheet($("req-sheet"), $("req-backdrop"));
  if (state.pickArmed) {
    state.pickArmed = null;
    setBanner(contextBanner());
  }
  syncPickUi();
  reqForm = null;
  stopReqFixWait();
  syncReqGps();
  clearReqMarkers();
  returnFocus($("btn-ride-action"), e);
}
function renderRequestForm() {
  syncReqGps();
  if (!reqForm) return;
  // (words typed, no pin: not "Current location" — her point isn't sent,
  // the words are the pickup: it offers the pin; emptied, "Current
  // location" again — round CB review, owner 2026-12-08)
  const typedPickup = !!$("req-pickup-text").value.trim();
  setIconText(
    $("req-pickup-pin"),
    reqForm.pickup ? t("📍 Picked on the map — change") : typedPickup ? t("📍 Pin it on the map") : t("📍 Current location — change")
  );
  setIconText($("req-dest-pin"), reqForm.dest ? t("🏁 Picked on the map — change") : t("🏁 Pick on the map"));
  $("req-pickup-clear").classList.toggle("hidden", !reqForm.pickup);
  $("req-dest-clear").classList.toggle("hidden", !reqForm.dest);
  $("req-pickup-hint").classList.toggle("hidden", !$("req-pickup-text").value.trim() || !!reqForm.pickup);
  const n = HoodMsgCount.count($("req-note").value.trim());
  $("req-note-count").textContent = n >= REQUEST_NOTE_MAX * 0.8 ? `${n}/${REQUEST_NOTE_MAX}` : "";
}
function reqError(msg) {
  $("req-error").textContent = msg;
  $("req-error").classList.remove("hidden");
}
// Send with "Current location" and no live reading yet (GPS finding her):
// "Finding your location…", and Send goes again on the first one (onGood) —
// as GO ONLINE waits. None in REQ_FIX_WAIT_MS: "try again, or pick it on
// the map" (owner, 2026-12-07)
// (let: the requestdetails journey checks it's 15 s, then shortens it —
// three real 15 s waits kept that journey at its time limit, 2026-12-09)
let REQ_FIX_WAIT_MS = 15000;
let reqFixWait = null;
// the Precise Location message the form's wait put up (clearLocationError)
let reqApproxText = null;
// no good reading yet at 5 s: "…If your browser asks, allow it" — web.dev's nudge
// ("5 seconds is a good value"), the banner's line; the 15 s above is for
// "Still finding" (later list #18, 2026-12-10). (let: the requestdetails
// journey checks it, then shortens it)
let REQ_NUDGE_MS = 5000;
let reqNudgeWait = null;
function waitForReqFix() {
  // (Send again while it waits: the 5 s line, if up, stays — review of #18)
  if (!(reqFixWait && $("req-error").textContent === t("📍 Finding your location… If your browser asks, allow it")))
    reqError(t("📍 Finding your location…"));
  // (Send is a tap: GPS on now, the browser asking if it must — the quiet
  // start never asks, and only offered a pill: round AR2, 2026-12-07)
  if (!DEMO) loc.watchFromTap();
  if (reqFixWait) return;
  clearTimeout(reqNudgeWait);
  reqNudgeWait = setTimeout(() => {
    reqNudgeWait = null;
    if (reqFixWait && reqFormOpen() && reqForm && !reqForm.pickup && $("req-error").textContent === t("📍 Finding your location…"))
      reqError(t("📍 Finding your location… If your browser asks, allow it"));
  }, REQ_NUDGE_MS);
  reqFixWait = setTimeout(() => {
    reqFixWait = null;
    clearTimeout(reqNudgeWait);
    reqNudgeWait = null;
    if (!(reqFormOpen() && reqForm && !reqForm.pickup)) return;
    // (only rough readings — Precise Location off: "try again" could never
    // work; what to change instead — round BD4/BC2 review, 2026-12-07)
    reqApproxText = (!DEMO && loc.approximateMessage("request")) || null;
    reqError(reqApproxText || t("Still finding where you are — try again in a moment, or tap 📍 and pick it on the map"));
  }, REQ_FIX_WAIT_MS);
}
function stopReqFixWait() {
  clearTimeout(reqFixWait);
  reqFixWait = null;
  clearTimeout(reqNudgeWait);
  reqNudgeWait = null;
  // (its message goes with it: left up, it said "Finding…" with nothing
  // waiting — round AS, 2026-12-07; the 5 s nudge too, as web.dev's: an
  // answer later takes it away)
  const said = $("req-error").textContent;
  if (said === t("📍 Finding your location…") || said === t("📍 Finding your location… If your browser asks, allow it"))
    $("req-error").classList.add("hidden");
}
// a live reading came: the waiting Send goes now (its form as it is then)
function reqFixCame() {
  if (!reqFixWait) return;
  stopReqFixWait();
  if (reqForm && !reqForm.pickup && reqFormOpen() && !state.pickArmed) submitReqForm();
}
// the form's Send, by the app: requestSubmit is Safari 16+ (iOS 13.4+ is
// served — it threw, nothing went: round AR1, 2026-12-07). A submit event
// runs the same handler (it prevents the browser's own)
function submitReqForm() {
  const form = $("req-sheet");
  if (typeof form.requestSubmit === "function") form.requestSubmit();
  else form.dispatchEvent(new Event("submit", { cancelable: true }));
}
// location BLOCKED while a Send waits: no reading will come — said at once
// (it said "Still finding… try again" 15 s on: round AR4). Not "no signal"
// (code 2): that one may come back — the wait is for it
function reqWaitBlocked() {
  if (DEMO || loc.status !== "denied") return;
  // (…and a "Still finding… try again" already up, the wait's 15 s over:
  // true no more — round AU2 review, 2026-12-07)
  const e = $("req-error");
  // (the Precise Location one too: round BE2 review, 2026-12-07)
  const stale =
    !e.classList.contains("hidden") &&
    (e.textContent === t("Still finding where you are — try again in a moment, or tap 📍 and pick it on the map") ||
      (reqApproxText !== null && e.textContent === reqApproxText));
  if (!reqFixWait && !stale) return;
  stopReqFixWait();
  if (reqFormOpen()) reqError(blockedPickupText());
}
// no location and no pin: what's missing — her location, if she typed an
// address ("Set where to pick you up" read as if it didn't count: owner,
// 2026-12-08); else where to pick her up
// (one wording true either way — the browser can't tell "blocked for
// Hood Ride" from "the phone's Location off": Android Chrome, iPhones and
// tablets answer the same; "Location is blocked — allow it" was wrong
// advice there — rounds DC/DD review, owner (a), 2026-12-08)
function blockedPickupText() {
  return $("req-pickup-text").value.trim()
    ? t("📍 {brand} can't get your location — allow it or turn it on, or tap 📍 and pick your pickup on the map")
    : t("Set where to pick you up — tap 📍 and pick it on the map");
}
// GPS while the form is open with "Current location" (gpsNeeded: form) —
// off when it closes, or with a pickup picked on the map
function syncReqGps() {
  const want = !DEMO && !!reqForm && !reqForm.pickup;
  if (state.reqGps === want) return;
  state.reqGps = want;
  refreshControls();
}

// picking a place (owner, 2026-12-05 — the standard picker): the form
// steps aside; a pin stays in the map's middle and the map moves under it
// (a drag, a pinch, a tap — a tap moves the map there); "Set … here" takes
// the pin's spot. Cars, hands and piles hidden meanwhile: nothing to tap by
// mistake (a tap on a car threw the form away — round B3 review)
// the map's view before picking: back to it when picking ends — a far
// destination left the map there, the driver out of view, and Send was
// refused "isn't in view" (found by the picker's journey, 2026-12-05)
let pickView = null;
function armPick(which) {
  // (picking is a change she makes: a waiting Send ends — round AS)
  stopReqFixWait();
  if (!pickView) pickView = { center: map.getCenter(), zoom: map.getZoom() };
  // (a car's card left open under the chat stayed up over the map she
  // picks on — later list #17, 2026-12-08)
  closePeerCard();
  state.pickArmed = which;
  hideNow($("req-sheet"), $("req-backdrop"));
  // (no reading yet: where the map already is — state.me is then only the
  // app's placeholder, New York: a rider in Berlin landed on Manhattan at
  // street level, round E3 review, 2026-12-05)
  const at = (reqForm && reqForm[which]) || (DEMO ? state.me : loc.best) || map.getCenter();
  // (at once — no zoom animation every time it opens: it jumps back out the
  // same way; owner, 2026-12-07)
  map.jumpTo({ center: [at.lng, at.lat], zoom: Math.max(map.getZoom(), PIN_ZOOM) });
  syncPickUi();
  setBanner(contextBanner());
}
// the picking screen follows state.pickArmed — every way in and out
function syncPickUi() {
  const which = state.pickArmed;
  setBannerPeer(bannerPeer);
  document.body.classList.toggle("picking", !!which);
  // (placing a pin is one step: Set or Back, nothing else — the top bar off
  // till then, as Google Maps', Grab's and Uber's pin steps; Settings or
  // Drive opened over a half-placed pin was this week's bugs — owner "go",
  // 2026-12-09)
  $("btn-account").disabled = !!which;
  $("btn-mode").disabled = !!state.ride || !!which;
  // (the counts drawn on the map when zoomed out too — a tap on one dived
  // in: round C2 review, 2026-12-05)
  for (const id of ["agg-fill", "agg-line", "agg-label"])
    if (map.getLayer(id)) map.setLayoutProperty(id, "visibility", which ? "none" : "visible");
  for (const id of ["pick-center", "pick-bar", "req-pick-back"]) $(id).classList.toggle("hidden", !which);
  if (!which) {
    if (pickView) map.jumpTo(pickView);
    pickView = null;
    // (the chat uncovered — unless the form, back over it, still covers it:
    // then once the form closes, the same call)
    chatUncovered();
    return;
  }
  setIconText($("pick-set"), which === "dest" ? t("🏁 Set destination here") : which === "place" ? t("📍 Set the pin here") : t("📍 Set pickup here"));
  // (a saved place's pin: back to its editor — there's no request: round SA)
  $("req-pick-back").textContent = which === "place" ? t("Back") : t("Back to the request");
  $("pick-center").replaceChildren(iconImg(which === "dest" ? { emoji: "\u{1F3C1}", src: "flag.svg" } : { emoji: "\u{1F4CD}", src: "pin.svg" }));
  placePickCenter();
}
// the pin over the map's centre (its padded middle: beside a side sheet)
function placePickCenter() {
  if (!state.pickArmed) return;
  const box = map.getContainer().getBoundingClientRect();
  const p = map.project(map.getCenter());
  $("pick-center").style.left = `${box.left + p.x}px`;
  $("pick-center").style.top = `${box.top + p.y}px`;
}
let reqMarkers = {};
function clearReqMarkers() {
  Object.values(reqMarkers).forEach((m) => m.remove());
  reqMarkers = {};
}
function showReqMarker(which, lat, lng) {
  if (!reqMarkers[which]) {
    const el = document.createElement("div");
    el.className = "marker-pin";
    el.append(iconImg(which === "dest" ? { emoji: "\u{1F3C1}", src: "flag.svg" } : { emoji: "\u{1F4CD}", src: "pin.svg" }));
    reqMarkers[which] = new maplibregl.Marker({ element: el, anchor: "bottom" });
  }
  reqMarkers[which].setLngLat([lng, lat]).addTo(map);
}
// the request form's two "no location yet" messages: a good reading makes
// them false (only them — "Type where you're going" and the rest stay)
function clearLocationError() {
  const e = $("req-error");
  const msg = e.textContent;
  if (
    msg === t("Still finding where you are — try again in a moment, or tap 📍 and pick it on the map") ||
    (reqApproxText !== null && msg === reqApproxText) ||
    msg === t("Set where to pick you up — tap 📍 and pick it on the map") ||
    msg === t("📍 {brand} can't get your location — allow it or turn it on, or tap 📍 and pick your pickup on the map")
  )
    e.classList.add("hidden");
}

function placeReqPick(lat, lng) {
  const which = state.pickArmed;
  state.pickArmed = null;
  syncPickUi();
  if (!reqForm || !which) return;
  reqForm[which] = reqPlace(lat, lng);
  showReqMarker(which, lat, lng);
  stopReqFixWait();
  // a place set changes the form, as typing does: the last Send's message
  // goes ("Set where to pick you up…" stayed once she had — round Z2,
  // 2026-12-06)
  $("req-error").classList.add("hidden");
  setBanner(contextBanner());
  renderRequestForm();
  showRequestForm();
}

// marks stacked on one letter past chat's limit (30 in a row), or one
// character over 100 bytes — Limits.message_stacked_marks/_char_bytes
function stackedMarks(text) {
  if (/\p{M}{31}/u.test(text)) return true;
  // (the character sizes on the text as the server keeps it: its tidy drops
  // invisible format marks but the joiners and tag letters, then makes it
  // standard (NFC) — a hidden word joiner between two runs of marks made one
  // letter of 60 there: round G2 review, 2026-12-05)
  const kept = text.replace(/(?![‌‍\u{E0020}-\u{E007F}])[\p{Cc}\p{Cf}]/gu, "").normalize("NFC");
  try {
    return [...new Intl.Segmenter().segment(kept)].some((g) => new TextEncoder().encode(g.segment).length > 100);
  } catch (_) {
    return false;
  }
}

// the form → the details to send, or a message for what's missing
function readRequestForm() {
  // (where you are: a GOOD reading — accurate to a block — from the LIVE
  // GPS this form runs (gpsNeeded: form), as GO ONLINE's: never one
  // remembered (owner, 2026-12-07). Its EXACT point goes with the request —
  // the server gives the driver only her block until he accepts
  // (RequestDetails.preview); kept in both Trips after)
  const here = DEMO || loc.liveFix() ? state.me : null;
  if (!reqForm.pickup && !(here && Number.isFinite(here.lat))) {
    // (location BLOCKED — the browser's own permission says so: no reading
    // will come — pick it on the map. Not "no signal" (code 2, indoors: GPS
    // still searching), nor a question only dismissed (Chrome: code 1, its
    // permission still "prompt"): Send asks again and waits — rounds
    // AT2/AT4/AU2, 2026-12-07)
    if (DEMO || (loc.status === "denied" && loc.permission === "denied")) return { error: blockedPickupText() };
    // (GPS finding her: Send waits for the first live reading — waitForReqFix)
    return { wait: true };
  }
  // (an address typed, no pin: the words ARE the pickup — her exact point
  // isn't sent: Trips' "Open in maps" went where her phone was, not where
  // she asked to be met. Only her block, as the driver has before Accept.
  // A pin wins over words; the box empty: "Current location", her point —
  // owner, 2026-12-08)
  const typedPickup = !reqForm.pickup && !!$("req-pickup-text").value.trim();
  const pickup = reqForm.pickup
    ? { ...reqForm.pickup, chosen: true }
    : ((b) =>
        typedPickup
          ? { lat: b.lat, lng: b.lng, spot: b.spot, chosen: false, live: false, area: { lat: b.lat, lng: b.lng } }
          : { lat: here.lat, lng: here.lng, spot: b.spot, chosen: false, live: true, area: { lat: b.lat, lng: b.lng } })(blockPlace(here));
  if (!pickup) return { error: t("Set where to pick you up — tap 📍 and pick it on the map") };
  const destText = $("req-dest-text").value.trim();
  // (the address is required; the pin adds the length — owner, 2026-12-04)
  if (!destText) return { error: t("Type where you're going") };
  const pickupText = $("req-pickup-text").value.trim();
  const note = $("req-note").value.trim();
  // (chat's limit for text piling up over the screen — the server's too,
  // round D4 review, 2026-12-05: marks stacked on one letter, one huge
  // character; said first, by name)
  for (const text of [pickupText, destText, note]) if (stackedMarks(text)) return { error: t("Too many marks stacked on one letter") };
  // (each box's own line — "{field}: too long" agreed with no noun in
  // half the languages: round SE review)
  for (const [text, max, tooLong] of [
    [pickupText, REQUEST_PLACE_TEXT_MAX, (n) => t("Pickup: too long — at most {n}", { n })],
    [destText, REQUEST_PLACE_TEXT_MAX, (n) => t("Destination: too long — at most {n}", { n })],
    [note, REQUEST_NOTE_MAX, (n) => t("Note: too long — at most {n}", { n })],
  ])
    // (and the server's byte cap: 4 a counted character — a long emoji
    // family counts 2 but weighs 25: review, 2026-12-04)
    // (which box, by name — "Too long" named none of the three: owner,
    // 2026-12-08)
    if (HoodMsgCount.count(text) > max || new TextEncoder().encode(text).length > max * 4)
      return { error: tooLong(max) };
  const amount = parseAmount($("req-amount").value);
  if (amount === false) return { error: t("Amount: a number, like 10 or 7.50") };
  if (amount === "too_big") return { error: t("Amount: at most {max}", { max: amountText(HoodRequestForm.AMOUNT_MAX) }) };
  const details = { pickup };
  if (reqForm.dest) details.dest = reqForm.dest;
  if (pickupText) details.pickup_text = pickupText;
  if (destText) details.dest_text = destText;
  if (note) details.note = note;
  if (amount != null) details.amount = amount;
  return { details };
}

$("req-sheet").addEventListener("submit", (e) => {
  e.preventDefault();
  if (!reqForm) return;
  const { details, error, wait } = readRequestForm();
  // (no connection: said at once, as any Send — not after a wait for GPS;
  // what she typed kept for the next try — the requestslist journey)
  if (wait && !DEMO && !liveNow()) {
    closeRequestForm(e);
    return transientBanner(CANT_REACH());
  }
  if (wait) return waitForReqFix();
  if (error) return reqError(error);
  const peer = reqForm.peer;
  // (by id: the draft holds no person — peerInUse)
  closeRequestForm(e);
  // the person the form asks ("Ask … for a ride") — whether or not their
  // chat is still the one on screen: a reconnect's reload left none open,
  // and Send saved the draft and sent nothing, with no word (round B3
  // review, 2026-12-04)
  rideAction(details, peer);
});
// the keyboard's Go/Return in a field: on to the next, the last closes the
// keyboard — never Send (it submitted the form from the destination, before
// the note and amount: round H3 review, 2026-12-05). Only Send sends
const REQ_FIELDS = ["req-pickup-text", "req-dest-text", "req-note", "req-amount"];
REQ_FIELDS.forEach((id, i) =>
  $(id).addEventListener("keydown", (e) => {
    // (composing(e): Safari's word-confirming Enter too — isComposing false,
    // keyCode 229, WebKit bug 165004: rounds I1/I3, 2026-12-05)
    if (e.key !== "Enter" || composing(e)) return;
    e.preventDefault();
    const next = REQ_FIELDS[i + 1];
    if (next) $(next).focus();
    else $(id).blur();
  })
);
$("req-pickup-pin").addEventListener("click", () => armPick("pickup"));
$("req-dest-pin").addEventListener("click", () => armPick("dest"));
// a picked place's ✕ (owner, 2026-12-05 — round N4: it could only be picked
// again, and came back in the next form): the pickup back to where you are,
// the destination's pin removed — its address stays. The saved draft too:
// cleared stays cleared
function clearReqPlace(which) {
  if (!reqForm) return;
  stopReqFixWait();
  reqForm[which] = null;
  if (reqMarkers[which]) {
    reqMarkers[which].remove();
    delete reqMarkers[which];
  }
  if (reqDraft) reqDraft[which] = null;
  renderRequestForm();
}
$("req-pickup-clear").addEventListener("click", () => clearReqPlace("pickup"));
$("req-dest-clear").addEventListener("click", () => clearReqPlace("dest"));
$("req-pick-back").addEventListener("click", () => {
  // (a saved place's pin: back to its editor)
  if (state.pickArmed === "place") return placePickBack();
  state.pickArmed = null;
  setBanner(contextBanner());
  showRequestForm();
});
// the pin's spot: the map's centre
$("pick-set").addEventListener("click", () => {
  if (!state.pickArmed) return;
  const c = map.getCenter();
  if (state.pickArmed === "place") return placePicked(c.lat, c.lng);
  placeReqPick(c.lat, c.lng);
});
for (const id of ["req-pickup-text", "req-dest-text", "req-note", "req-amount"])
  $(id).addEventListener("input", () => {
    $("req-error").classList.add("hidden");
    // (a waiting Send ends: it went later with a half-typed form — round AR)
    stopReqFixWait();
    renderRequestForm();
  });
$("req-cancel").addEventListener("click", closeRequestForm);
$("req-backdrop").addEventListener("click", closeRequestForm);
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && (reqFormOpen() || (state.pickArmed && state.pickArmed !== "place"))) closeRequestForm(e);
});

// ----- "Trips" -----
function tripsSheetOpen() {
  return !$("trips-sheet").classList.contains("hidden");
}
function tripWhen(at) {
  try {
    return new Intl.DateTimeFormat(HoodI18n.lang(), { dateStyle: "medium", timeStyle: "short" }).format(at);
  } catch (_) {
    return new Date(at).toLocaleString();
  }
}
function tripDay(at) {
  try {
    return new Intl.DateTimeFormat(HoodI18n.lang(), { dateStyle: "medium" }).format(at);
  } catch (_) {
    return new Date(at).toLocaleDateString();
  }
}
function tripLine(cls, text) {
  const el = document.createElement("span");
  el.className = cls;
  el.dir = "auto";
  el.textContent = text;
  return el;
}
function tripRow(tr) {
  const row = document.createElement("div");
  row.className = "trip-row";
  const img = document.createElement("img");
  img.className = "avatar avatar-mini";
  img.loading = "lazy";
  img.alt = "";
  img.dataset.name = tr.name || "";
  img.src = tr.photo || HoodAvatar.url(tr.name);
  const text = document.createElement("div");
  text.className = "trip-text";
  const name = document.createElement("strong");
  name.dir = "auto";
  name.textContent = tr.name || t("Neighbor");
  const when = tripWhen(tr.at);
  text.append(name, tripLine("trip-when muted", tr.role === "rider" ? t("You rode · {when}", { when }) : t("You drove · {when}", { when })));
  const car = HoodCar.describe(tr.car_parts) || tr.car;
  if (car) text.append(tripLine("trip-car", car));
  if (tr.payments.length) text.append(tripLine("trip-pay muted", payShown(tr.payments).join(" · ")));
  // the ride's places (step 4): the words copy, "Open in maps" — the point
  // (a pin, or where she was at Send for "Current location"), else a
  // search for the words
  for (const [label, p] of [[t("Pickup"), tr.pickup], [t("Destination"), tr.dest]]) if (p) text.append(tripPlaceRow(label, p));
  // the ride's price — just the price, as the driver saw it before
  // accepting (owner, 2026-12-07); an older trip, none kept: no line
  if (tr.price != null) text.append(tripLine("trip-price", amountText(tr.price)));
  const actions = phoneActions(tr.phone);
  if (actions) text.append(actions);
  else text.append(tripLine("trip-nophone muted", t("No phone number")));
  row.append(img, text);
  return row;
}
// a partner's number: the number (a tap calls), 💬 Text, Copy —
// in Trips, and on their card during the ride (step 4, owner 2026-12-06).
// Or null: no number
function phoneActions(phone) {
  const tel = HoodTripStore.telHref(phone);
  if (!tel) return null;
  const box = document.createElement("div");
  box.className = "trip-phone";
  const call = document.createElement("a");
  call.className = "trip-call";
  call.href = tel;
  const num = document.createElement("span");
  num.dir = "ltr";
  num.textContent = phone;
  // (the phone picture: a tap calls)
  call.append(iconImg({ emoji: "\u{1F4F1}", src: "phone.svg" }), num);
  const sms = document.createElement("a");
  sms.className = "trip-sms";
  sms.href = HoodTripStore.smsHref(phone);
  setIconText(sms, t("💬 Text"));
  const copy = document.createElement("button");
  copy.type = "button";
  copy.className = "trip-copy-phone";
  copy.textContent = t("Copy");
  // (it says "Copied ✓" itself, as an address's Copy does — owner, 2026-12-09)
  copy.addEventListener("click", () => copyText(phone, copy));
  box.append(call, sms, copy);
  return box;
}
// the ride partner's number, once it came (this ride's trip) — or null
function partnerPhone() {
  if (!state.ride) return null;
  const tr = state.ride.id ? myTrips().find((x) => x.ride === state.ride.id) : null;
  // (the trip kept on the phone — or, none kept (storage blocked, the
  // demo), the number as it came with the ride)
  return (tr && tr.phone) || state.ride.partnerPhone || null;
}
function tripPlaceRow(label, p) {
  const row = document.createElement("div");
  row.className = "trip-place";
  const name = document.createElement("span");
  name.className = "muted";
  name.textContent = label;
  row.append(name);
  if (p.text.trim()) row.append(...copyableAddress(p.text, p.text));
  const target = p.lat !== null ? { lat: p.lat, lng: p.lng } : { query: p.text };
  const a = document.createElement("a");
  a.className = "trip-open";
  a.rel = "noopener";
  setIconText(a, t("🧭 Open in maps"));
  a.href = "#";
  a.addEventListener("click", (e) => openInMaps(target, e));
  row.append(a);
  return row;
}
function renderTrips() {
  const trips = myTrips();
  if (!trips.length) {
    const p = document.createElement("p");
    p.className = "trips-empty muted";
    p.textContent = t("No trips yet");
    return $("trips-list").replaceChildren(p);
  }
  $("trips-list").replaceChildren(...trips.map(tripRow));
}
function openTripsSheet() {
  renderTrips();
  // (the demo's trips last as long as its page — round SE review)
  // (…and a phone that can't keep them says so — round SF review)
  $("trips-kept").textContent = DEMO ? t("In the demo: on this page only") : tripsKeepable(storageOrNull()) ? t("Kept on this phone until you sign out") : t("Can't save on this phone");
  $("trips-backdrop").classList.remove("hidden");
  $("trips-sheet").classList.remove("hidden");
  $("trips-list").scrollTop = 0;
  $("trips-title").focus();
}
function closeTripsSheet(e) {
  // (a double tap on Close: its second tap on the fading backdrop, not the
  // drawer's row under it — round SE review; hideSheet)
  hideSheet($("trips-sheet"), $("trips-backdrop"));
  returnFocus($("btn-trips"), e);
}
$("trips-close").addEventListener("click", closeTripsSheet);
$("trips-backdrop").addEventListener("click", closeTripsSheet);
$("btn-trips").addEventListener("click", openTripsSheet);
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && tripsSheetOpen()) closeTripsSheet(e);
});

// ===== Saved places (owner, 2026-12-08) =====
// Home, Work and your own — up to 10 in all — kept on this phone only (the
// trip store: HoodTripStore.readPlaces / savePlace / removePlace), gone at
// sign-out with the trips. In the request form they're the first chips
// under each box; a tap fills the words and the pin as a recent place does
// (useRecentPlace) — the driver gets the address and pin, never the name.
// The demo: kept on the page only (a storage of its own)
const demoPlacesStorage = (() => {
  const m = new Map();
  return {
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => m.set(k, String(v)),
    removeItem: (k) => m.delete(k),
    key: (i) => [...m.keys()][i] ?? null,
    get length() {
      return m.size;
    },
  };
})();
function placesStore() {
  return DEMO ? demoPlacesStorage : storageOrNull();
}
function placesOwner() {
  return DEMO ? 0 : state.realUser ? state.realUser.id : null;
}
function myPlaces() {
  const owner = placesOwner();
  return owner == null ? [] : HoodTripStore.readPlaces(placesStore(), owner);
}
// what a place is called on THIS phone (never sent)
function placeLabel(p) {
  return p.kind === "home" ? t("Home") : p.kind === "work" ? t("Work") : p.name;
}
function renderPlacesNote() {
  const places = myPlaces();
  // (its own words: "None yet" was worded for trips — in some languages
  // it agrees with "trip", not "place": round SA review)
  if (!places.length) return void ($("places-note").textContent = t("No places yet"));
  // (each name isolated — a Latin one in an Arabic page reordered the
  // " · +1" around it: round SE review)
  const parts = [];
  for (const p of places.slice(0, 2)) {
    if (parts.length) parts.push(" · ");
    const b = document.createElement("bdi");
    b.textContent = placeLabel(p);
    parts.push(b);
  }
  if (places.length > 2) {
    // (the count isolated too: "1+" in an Arabic page — round SF review)
    const more = document.createElement("bdi");
    more.textContent = "+" + (places.length - 2).toLocaleString(HoodI18n.lang());
    parts.push(" · ", more);
  }
  $("places-note").replaceChildren(...parts);
}
function placesSheetOpen() {
  return !$("places-sheet").classList.contains("hidden");
}
function placeSheetOpen() {
  return !$("place-sheet").classList.contains("hidden");
}
function placeRow(label, p, kind) {
  const row = document.createElement("div");
  row.className = "trip-row place-row";
  const text = document.createElement("div");
  text.className = "trip-text";
  const name = document.createElement("strong");
  name.dir = "auto";
  name.textContent = label;
  text.append(name);
  if (p) {
    const where = document.createElement("span");
    where.className = "muted trip-when";
    where.dir = "auto";
    // (words, or — a place only pinned — the pin)
    setIconText(where, p.text.trim() ? p.text : t("📍 Picked on the map"));
    text.append(where);
  }
  const b = document.createElement("button");
  b.type = "button";
  b.className = "btn btn-small place-edit";
  b.textContent = p ? t("Edit") : t("Add");
  // (a new Home or Work when 10 are kept, or nothing can be kept: off, as
  // "Add a place" — it said so only after she'd filled it in: round SE)
  b.disabled = !p && !placesCanAdd();
  b.addEventListener("click", () => openPlaceEditor(p ? { ...p } : { kind, name: "", text: "", lat: null, lng: null, pin: false }));
  row.append(text, b);
  return row;
}
// room for one more, on a phone that can keep them
function placesCanAdd() {
  return canWrite(placesStore()) && myPlaces().length < HoodTripStore.PLACES_MAX;
}
// a storage that keeps what's written — readable isn't enough: full, or a
// private mode's quota of 0, throws at each write (round SG review)
// trips make room — the oldest dropped for the newest (HoodTripStore): a
// full phone holding data still keeps them; a probe refused with nothing
// stored (a private mode's quota of 0) can't (round SH review)
function tripsKeepable(st) {
  // (HER trips: a phone full of other things makes no room — round SI)
  return canWrite(st) || (!!st && !!state.realUser && HoodTripStore.read(st, state.realUser.id).length > 0);
}
function canWrite(st) {
  if (!st) return false;
  try {
    st.setItem("hoodride_write_check", "1");
    st.removeItem("hoodride_write_check");
    return true;
  } catch (_) {
    return false;
  }
}
function renderPlaces() {
  const places = myPlaces();
  const home = places.find((p) => p.kind === "home") || null;
  const work = places.find((p) => p.kind === "work") || null;
  const rows = [placeRow(t("Home"), home, "home"), placeRow(t("Work"), work, "work")];
  for (const p of places.filter((x) => x.kind === "own")) rows.push(placeRow(p.name, p, "own"));
  $("places-list").replaceChildren(...rows);
  const full = places.length >= HoodTripStore.PLACES_MAX;
  $("places-add").disabled = !placesCanAdd();
  $("places-full").classList.toggle("hidden", !full);
  // (what's true here: the demo's places last as long as its page; a phone
  // that can't keep any says so before she types one — round SE review)
  $("places-kept").textContent = DEMO
    ? t("In the demo: on this page only")
    : canWrite(placesStore())
      ? t("Saved on this phone until you sign out")
      : places.length
        ? // (her places there ARE saved — no change to them can be, a new
          // one, an edit or a removal: "more" said only new ones — rounds
          // SI/SO)
          t("Can't save changes on this phone")
        : t("Can't save on this phone");
  renderPlacesNote();
}
function openPlacesSheet() {
  renderPlaces();
  $("places-backdrop").classList.remove("hidden");
  $("places-sheet").classList.remove("hidden");
  // (once shown: a hidden list's scroll can't be set — it reopened where it
  // was: round SI review)
  $("places-list").scrollTop = 0;
  $("places-title").focus();
}
// (the drawer closed for a pin: the list's Close back to it, as without a
// pin — round SG review)
let placeFromDrawer = false;
function closePlacesSheet(e) {
  if (placeFromDrawer) {
    // (the drawer comes back in its place: at once, not fading over it —
    // round TE)
    hideNow($("places-sheet"), $("places-backdrop"));
    placeFromDrawer = false;
    openSettings();
    // (at the Saved places row, as without a pin — not the drawer's top:
    // round SH review)
    $("btn-places").scrollIntoView({ block: "nearest" });
    $("btn-places").focus({ preventScroll: true });
    return;
  }
  hideSheet($("places-sheet"), $("places-backdrop"));
  returnFocus($("btn-places"), e);
}
// (the drawer can't open while a pin is placed: the top bar is off then —
// 2026-12-09)
$("btn-places").addEventListener("click", openPlacesSheet);
$("places-close").addEventListener("click", closePlacesSheet);
$("places-backdrop").addEventListener("click", closePlacesSheet);
$("places-add").addEventListener("click", () => openPlaceEditor({ kind: "own", name: "", text: "", lat: null, lng: null, pin: false }));

// the editor: one place — its name (your own's), its address, a pin if you
// like (the request form's picker, its own mode: state.pickArmed "place")
let placeDraft = null;
function renderPlaceEditor() {
  const p = placeDraft;
  // (an existing place: its saved name — what's half-typed in the box went
  // into the title across a pin pick, "Add a place" once cleared: SH)
  $("place-title").textContent = p.kind === "home" ? t("Home") : p.kind === "work" ? t("Work") : p.id ? p.savedName || p.name || t("Add a place") : t("Add a place");
  $("place-name-row").classList.toggle("hidden", p.kind !== "own");
  setIconText($("place-pin"), p.pin ? t("📍 Picked on the map — change") : t("📍 Pin it on the map"));
  $("place-pin-clear").classList.toggle("hidden", !p.pin);
  $("place-remove").classList.toggle("hidden", !p.id);
  syncPinOnlyNote();
}
// a pin and no address: "only a pickup" — a destination needs words, so it's
// never offered there (owner, 2026-12-09: it was left out with nothing said)
function syncPinOnlyNote() {
  $("place-pinonly").classList.toggle("hidden", !(placeDraft && placeDraft.pin && !$("place-text").value.trim()));
}
function openPlaceEditor(p) {
  // (each editor its own: a leftover "a ride came" skipped the list — SG)
  placeAfterRide = false;
  // (one place at a time: a pin being picked for one — another opened from
  // the drawer meanwhile dropped the first edit: round SB review)
  if (state.pickArmed === "place") return;
  placeDraft = { ...p, savedName: p.name };
  $("place-name").value = p.name || "";
  $("place-text").value = p.text || "";
  $("place-error").classList.add("hidden");
  renderPlaceEditor();
  hideNow($("places-sheet"), $("places-backdrop"));
  showPlaceEditor();
}
function showPlaceEditor() {
  $("place-backdrop").classList.remove("hidden");
  $("place-sheet").classList.remove("hidden");
  $("place-title").focus();
}
function closePlaceEditor() {
  placeDraft = null;
  hideNow($("place-sheet"), $("place-backdrop"));
  // (new Terms waited for it: now — round SB review, as the car form's)
  if (reloadAfterCarForm && !termsReloadHeld()) return reloadKeepingTrip();
  if (placeAfterRide) {
    placeAfterRide = false;
    placeFromDrawer = false;
    // (…and not Settings either: the drawer stayed open over her ride —
    // round SH review)
    if (settingsOpen()) closeSettings();
    return;
  }
  openPlacesSheet();
}
function placeError(text) {
  $("place-error").textContent = text;
  $("place-error").classList.remove("hidden");
}
$("place-sheet").addEventListener("submit", (e) => {
  e.preventDefault();
  if (!placeDraft) return;
  const p = { ...placeDraft, name: $("place-name").value, text: $("place-text").value.trim() };
  delete p.savedName;
  // (what's first in the form, first: her own place's name — rounds SG/SH)
  if (p.kind === "own" && !p.name.trim()) return placeError(t("Give it a name"));
  // (an address a request couldn't send — said here, not at every Send
  // that uses it: the request form's own limits — round SA review)
  if (HoodMsgCount.count(p.text) > REQUEST_PLACE_TEXT_MAX || new TextEncoder().encode(p.text).length > REQUEST_PLACE_TEXT_MAX * 4)
    return placeError(t("Address: too long — at most {n}", { n: REQUEST_PLACE_TEXT_MAX }));
  // (…and the request form's other check on its words: round SB review)
  if (stackedMarks(p.text) || stackedMarks(p.name)) return placeError(t("Too many marks stacked on one letter"));
  const r = HoodTripStore.savePlace(placesStore(), placesOwner(), p);
  if (r.ok) return closePlaceEditor();
  placeError(
    r.error === "empty"
      ? t("Type an address or pin it on the map")
      : r.error === "name"
        ? t("Give it a name")
        : r.error === "full"
          ? t("Up to 10 places — remove one to add another")
          : // (a change to one of hers: its change can't be kept; a new one
            // beside hers: no more can be — rounds SJ/SK)
            p.id
            ? t("Can't save changes on this phone")
            : myPlaces().length
              ? t("Can't save more on this phone")
              : t("Can't save on this phone")
  );
});
$("place-cancel").addEventListener("click", closePlaceEditor);
$("place-backdrop").addEventListener("click", () => closePlaceEditor());
// (Enter in the name: on to the address — not Save: round SA review)
$("place-name").addEventListener("keydown", (e) => {
  // (not the Enter confirming a Japanese/Chinese word — composing(): round SB)
  if (e.key !== "Enter" || composing(e)) return;
  e.preventDefault();
  $("place-text").focus();
});
$("place-remove").addEventListener("click", () => {
  // (the phone refusing the change: said, the form stays — it closed with
  // the place still there: round SJ review)
  if (placeDraft && placeDraft.id && !HoodTripStore.removePlace(placesStore(), placesOwner(), placeDraft.id))
    return placeError(t("Can't remove it on this phone"));
  closePlaceEditor();
});
// (its error goes with any change — "Type an address or pin it" stayed by
// the pin just set: round SE review, as the request form's)
function clearPlaceError() {
  $("place-error").classList.add("hidden");
}
for (const id of ["place-name", "place-text"]) $(id).addEventListener("input", clearPlaceError);
$("place-text").addEventListener("input", syncPinOnlyNote);
$("place-pin-clear").addEventListener("click", () => {
  if (!placeDraft) return;
  clearPlaceError();
  Object.assign(placeDraft, { lat: null, lng: null, pin: false });
  renderPlaceEditor();
});
// its pin: the picker, as the request form's — back to the editor after
$("place-pin").addEventListener("click", () => {
  if (!placeDraft) return;
  // (picking the request's pickup or destination meanwhile — the drawer
  // over it: that form ended properly first, its words kept for the next
  // "Request ride" (it was dropped, half-open out of sight, GPS on): round SB)
  if (state.pickArmed === "pickup" || state.pickArmed === "dest") endRequestForm();
  // (what's typed so far, kept across the picking)
  placeDraft.name = $("place-name").value;
  placeDraft.text = $("place-text").value;
  if (!pickView) pickView = { center: map.getCenter(), zoom: map.getZoom() };
  // (the Settings drawer under it closed: the picker sits below the drawer,
  // its Set and Back out of reach — round SA review, 2026-12-08)
  if (settingsOpen()) {
    placeFromDrawer = true;
    closeSettings();
  }
  state.pickArmed = "place";
  hideNow($("place-sheet"), $("place-backdrop"));
  const at = (placeDraft.pin && placeDraft) || (DEMO ? state.me : loc.best) || map.getCenter();
  map.jumpTo({ center: [at.lng, at.lat], zoom: Math.max(map.getZoom(), PIN_ZOOM) });
  syncPickUi();
  setBanner(contextBanner());
});
function placePicked(lat, lng) {
  state.pickArmed = null;
  syncPickUi();
  setBanner(contextBanner());
  if (!placeDraft) return;
  // (the map's longitude can run past ±180: wrapped, as the request form's
  // pins are — round SC review)
  Object.assign(placeDraft, { lat, lng: wrapLng(lng), pin: true });
  clearPlaceError();
  renderPlaceEditor();
  showPlaceEditor();
}
function placePickBack() {
  state.pickArmed = null;
  syncPickUi();
  setBanner(contextBanner());
  if (placeDraft) showPlaceEditor();
}
// a ride starting — live, after a reconnect, or the demo's: a place's pin
// being picked ends, back to its editor, what she typed kept (round SE
// review: three paths, one rule)
function placePickForRide() {
  // (once she's done with the place: the map, her ride — not the places list
  // over it: round SF review; the editor open, not pinning, too: round SG)
  if (state.pickArmed === "place") {
    placeAfterRide = true;
    placePickBack();
  } else if (placeSheetOpen()) placeAfterRide = true;
  // (the list open — after a pin from Settings: its Close back to the map,
  // not Settings over the ride: round SI review)
  if (placesSheetOpen()) placeFromDrawer = false;
}
let placeAfterRide = false;
// a driver now (her switch, or the server's re-read): saved places are a
// rider's — their sheets and a pin being picked end (round SC/SE review)
function endPlacesForDriver() {
  // (riders only: the drawer's row gone at once — round SI review)
  $("btn-places").classList.add("hidden");
  // (nothing left over for a later editor: round SG review)
  placeAfterRide = false;
  placeFromDrawer = false;
  if (state.pickArmed === "place") placePickBack();
  if (placeSheetOpen()) {
    placeDraft = null;
    hideNow($("place-sheet"), $("place-backdrop"));
  }
  hideNow($("places-sheet"), $("places-backdrop"));
}
document.addEventListener("keydown", (e) => {
  if (e.key !== "Escape") return;
  if (state.pickArmed === "place") placePickBack();
  else if (placeSheetOpen()) closePlaceEditor();
  else if (placesSheetOpen()) closePlacesSheet(e);
});

// ===== a driver's waiting ride requests (owner, 2026-12-04) =====
// The 📋 Requests button (while any wait; never in a ride) and its list,
// oldest first — requests don't expire, so who asked first is on top. Each:
// photo, name, how long ago, how far, where to, the amount, the note; then
// [Chat] (a count of what they wrote after asking) and [Accept] — the
// chat's own Accept (rideAction)
function waitingRequests() {
  const all = new Set([...realPeersById.values(), ...chats.keys()]);
  return [...all].filter((p) => p.pending === true).sort((a, b) => (a.reqAt || 0) - (b.reqAt || 0));
}
// their messages after the newest request line ("actually we're 3") —
// the chat's own, and, a chat not loaded yet (a summary: its messages come
// when opened), the summary's after the request's message (review,
// 2026-12-04: "Chat" with no count after a reload)
function wroteAfterAsking(peer) {
  const c = chats.get(peer);
  if (!c) return 0;
  const noteText = t("📩 requested a ride");
  let i = -1;
  for (let k = c.msgs.length - 1; k >= 0; k--) {
    const m = c.msgs[k];
    if (!m.mine && m.id == null && m.text === noteText) {
      i = k;
      break;
    }
  }
  // (the line trimmed off a full chat: everything kept came after it)
  const after = i >= 0 ? c.msgs.slice(i + 1) : c.msgs;
  const counted = new Set();
  // (the app's own lines aren't theirs: "(request withdrawn)" counted as a
  // message she wrote — round H3 review, 2026-12-05)
  const withdrawn = t("(request withdrawn)");
  let n = 0;
  for (const m of after)
    if (!m.mine && !(m.id == null && m.text === withdrawn)) {
      n++;
      if (m.id != null) counted.add(m.id);
    }
  const note = i >= 0 ? c.msgs[i] : null;
  if (note && c.loaded === false && c.summary)
    for (const m of c.summary.theirs || []) {
      if (counted.has(m.id)) continue;
      const later = note.afterId !== undefined ? note.afterId == null || m.id > note.afterId : notBefore(HoodChatList.localAt(m.ts, chatSkew), note.at);
      if (later) n++;
    }
  return n;
}
// …of those, the ones still UNREAD — the number on a request's 💬 Chat, as
// the chat button's own count: read anywhere (the map's chat, the list,
// her row), it goes; it stayed "Chat (1)" for a message already read
// (owner, 2026-12-07). The chat's unread counts this phone's own lines too
// ("📩 requested a ride", "(request withdrawn)"): never hers
function unreadAfterAsking(peer) {
  const c = chats.get(peer);
  if (!c || !c.unread) return 0;
  // (the app's lines counted as unread by the chat's own rule: a line put
  // back by a reload and already seen isn't — it took one off hers: round
  // CA review, 2026-12-07. The demo's messages have no ids, hers too: there
  // only the app's own lines by their words — round CD review, 2026-12-08)
  const notes = DEMO ? demoUnreadNotes(c) : unreadNotes(c, state.realUser ? readMarkOf(peer, c) : null);
  return Math.min(wroteAfterAsking(peer), Math.max(0, c.unread - notes));
}
function demoUnreadNotes(c) {
  const own = [t("📩 requested a ride"), t("(request withdrawn)")];
  let seen = 0;
  let notes = 0;
  for (let i = c.msgs.length - 1; i >= 0 && seen < c.unread; i--) {
    const m = c.msgs[i];
    if (m.mine) continue;
    seen++;
    if (m.id == null && own.includes(m.text)) notes++;
  }
  return notes;
}
function requestsSheetOpen() {
  return !$("requests-sheet").classList.contains("hidden");
}
// A row is built once and then updated in place: the app redraws on every
// location reading (about once a second while you drive), and a button
// rebuilt between a finger's down and up loses the tap (review, 2026-12-04)
function requestRow(peer) {
  const row = document.createElement("div");
  row.className = "req-row";
  // (the person itself, not an id: the demo's have none — review, 2026-12-04)
  row.peer = peer;
  const img = document.createElement("img");
  img.className = "avatar avatar-mini";
  img.alt = "";
  img.dataset.name = peer.name || "";
  img.src = peer.photo || HoodAvatar.url(peer.name);
  const text = document.createElement("div");
  text.className = "trip-text";
  const name = document.createElement("strong");
  name.dir = "auto";
  // (owner, 2026-12-07) Decline in the list — small and quiet at the row's
  // top right, far from Accept at the bottom: a slip never declines
  const head = document.createElement("div");
  head.className = "req-row-head";
  const decline = document.createElement("button");
  decline.type = "button";
  decline.className = "btn btn-small btn-quiet req-row-decline";
  decline.textContent = t("Decline");
  const say = (text) => {
    $("requests-error").textContent = text;
    // (put up while offline: it clears itself once back — a refusal while
    // online stays till the next tap: round CE review, 2026-12-08)
    $("requests-error").dataset.offline = liveNow() ? "" : "1";
    $("requests-error").classList.remove("hidden");
  };
  decline.addEventListener("click", () => {
    $("requests-error").classList.add("hidden");
    // (the request declined — a newer one of hers come before the answer
    // is not it: round CA review, 2026-12-07)
    const req = peer.pendingReq;
    declineRequest(peer, {
      say: (text) => text !== t("Request declined") && say(text),
      declined: () => {
        if (peer.pendingReq === req && peer.pending !== true) peer.declinedHere = req ?? true;
        row.update();
      },
    });
  });
  head.append(name, decline);
  const info = document.createElement("div");
  info.className = "req-row-info";
  const buttons = document.createElement("div");
  buttons.className = "req-row-buttons";
  const chat = document.createElement("button");
  chat.type = "button";
  chat.className = "btn btn-small req-row-chat";
  chat.addEventListener("click", () => {
    closeRequestsSheet(null, { now: true });
    openChat(peer);
  });
  const accept = document.createElement("button");
  accept.type = "button";
  accept.className = "btn btn-primary btn-small req-row-accept";
  accept.addEventListener("click", () => {
    if (!peer.pending || state.ride || rideActionInFlight) return;
    // (the list stays as it was, and says it — in the list: the banner is
    // behind the sheet, the tap did nothing visible: round R4 review)
    if (!DEMO && !liveNow()) {
      $("requests-error").textContent = CANT_REACH();
      $("requests-error").dataset.offline = liveNow() ? "" : "1";
      $("requests-error").classList.remove("hidden");
      return;
    }
    closeRequestsSheet();
    // (from the list no chat shows its "Accepting…": the banner says it)
    if (!DEMO) transientBanner(t("Accepting {name}'s ride…", { name: peer.name }), 10000);
    rideAction(null, peer);
  });
  buttons.append(chat, accept);
  text.append(head, info, buttons);
  row.append(img, text);
  row.update = () => {
    const d = peer.reqDetails || {};
    name.textContent = peer.name || t("Neighbor");
    const lines = [];
    const line = (cls, value, icons = false) => {
      if (!value) return;
      const el = document.createElement("span");
      el.className = cls;
      el.dir = "auto";
      if (icons) setIconText(el, value);
      else el.textContent = value;
      lines.push(el);
    };
    const when = peer.reqAt ? HoodChatList.ago(Math.max(0, Date.now() - peer.reqAt)) : "";
    line("req-row-line muted", [when, distanceTo(peer)].filter(Boolean).join(" · "));
    if (d.dest_text) line("req-row-line", "🏁 " + t("to {place}", { place: d.dest_text }), true);
    if (peer.reqDetails) line("req-row-line", amountText(d.amount));
    if (d.note) line("req-row-line muted", "📝 " + d.note, true);
    // (the text lines only: what they say changes, the buttons stay)
    const said = lines.map((el) => el.className + "|" + el.textContent + "|" + el.childElementCount).join("\n");
    if (info.dataset.said !== said) {
      info.dataset.said = said;
      info.replaceChildren(...lines);
    }
    const after = unreadAfterAsking(peer);
    const chatLabel = after ? t("💬 Chat ({count})", { count: after }) : t("💬 Chat");
    if (chat.dataset.label !== chatLabel) {
      chat.dataset.label = chatLabel;
      setIconText(chat, chatLabel);
    }
    // ended while the list is open: it stays where it was, greyed — the
    // rows below never slide up under a thumb (review, 2026-12-04)
    // (a Decline on its way: as it was, both buttons off — round CA)
    const declining = peer.pending !== true && !!peer.declining;
    const ended = peer.pending !== true && !declining;
    row.classList.toggle("req-row-ended", ended);
    // (declined here: said so, in place — owner, 2026-12-07)
    accept.textContent = ended ? (peer.declinedHere != null ? t("Request declined") : t("Request ended")) : t("Accept ride");
    // (gone, its room kept: the rows below never slide up — round CB)
    decline.classList.toggle("req-row-gone", ended || !!rideActionInFlight);
    decline.disabled = declining;
    accept.disabled = ended || declining || !state.online || !!state.ride || !!rideActionInFlight;
  };
  row.update();
  return row;
}
function renderRequests() {
  const list = waitingRequests();
  const box = $("requests-list");
  // (a person forgotten while it stayed open and made anew for a new request:
  // their row rebuilt where it is, for the new one — not a grey row and a
  // live one: round C4 review, 2026-12-05. The demo's have no id)
  if (!DEMO)
    for (const r of box.querySelectorAll(".req-row")) {
      const now = realPeersById.get(r.peer.id);
      if (now && now !== r.peer) r.replaceWith(requestRow(now));
    }
  const rows = [...box.querySelectorAll(".req-row")];
  // the rows shown keep their places while it's open — ended ones too
  // (greyed: requestRow); a new request goes below them all (it's the
  // newest). Opened afresh: oldest first, only those waiting
  rows.forEach((r) => r.update());
  const shown = new Set(rows.map((r) => r.peer));
  const added = list.filter((p) => !shown.has(p)).map(requestRow);
  if (added.length) {
    const empty = box.querySelector(".trips-empty");
    if (empty) empty.remove();
    box.append(...added);
  }
  if (!rows.length && !added.length && !box.querySelector(".trips-empty")) {
    const p = document.createElement("p");
    p.className = "trips-empty muted";
    p.textContent = t("No ride requests waiting");
    box.replaceChildren(p);
  }
}
// (open: its "5m ago"s move on)
let requestsTimer = null;
function openRequestsSheet() {
  $("requests-error").classList.add("hidden");
  // (opened again while still fading out: its rows not cleared yet — built
  // fresh all the same: round TA review)
  $("requests-list").replaceChildren();
  renderRequests();
  $("requests-list").scrollTop = 0;
  $("requests-backdrop").classList.remove("hidden");
  $("requests-sheet").classList.remove("hidden");
  $("requests-title").focus();
  clearInterval(requestsTimer);
  requestsTimer = setInterval(() => requestsSheetOpen() && renderRequests(), 30000);
}
function closeRequestsSheet(e, { now = false } = {}) {
  clearInterval(requestsTimer);
  requestsTimer = null;
  if (!requestsSheetOpen()) return;
  // (no rows kept while it's shut: they'd hold people who may be gone by
  // the next opening — built fresh then; review, 2026-12-04 — once it's
  // faded out, not while it fades. `now`: the chat takes its place — no
  // fade over it: round TC)
  if (now) {
    hideNow($("requests-sheet"), $("requests-backdrop"));
    $("requests-list").replaceChildren();
  } else hideSheet($("requests-sheet"), $("requests-backdrop"), () => $("requests-list").replaceChildren());
  returnFocus($("btn-requests"), e);
}
$("requests-close").addEventListener("click", closeRequestsSheet);
$("requests-backdrop").addEventListener("click", closeRequestsSheet);
$("btn-requests").addEventListener("click", openRequestsSheet);
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && requestsSheetOpen()) closeRequestsSheet(e);
});
// a request arriving: its own banner — who, how far, where to, the amount;
// longer than a message's (owner, 2026-12-04). What they typed stays text
function requestBanner(peer) {
  const d = peer.reqDetails;
  const parts = [t("{name} wants a ride", { name: peer.name }), distanceTo(peer)];
  if (d && d.dest_text) parts.push(t("to {place}", { place: d.dest_text }));
  if (d) parts.push(amountText(d.amount));
  return ["📩 ", { raw: parts.filter(Boolean).join(" · ") }];
}

HoodCar.COLORS.forEach((c) => $("car-color").add(new Option(HoodCar.colorName(c), c)));
// ----- the Make suggestions (HoodCar.suggest): our own list under the box -----
let makeActive = -1;
function makeOptions() {
  return [...$("car-make-list").children];
}
function showMakes() {
  const list = $("car-make-list");
  const found = HoodCar.suggest($("car-make").value);
  list.replaceChildren(
    ...found.map((m, i) => {
      const li = document.createElement("li");
      li.id = "car-make-" + i;
      li.setAttribute("role", "option");
      li.textContent = m;
      li.setAttribute("aria-selected", "false");
      // pointerdown, not click: the box keeps focus (no blur closing the list first)
      li.addEventListener("pointerdown", (e) => {
        e.preventDefault();
        pickMake(m);
      });
      return li;
    })
  );
  makeActive = -1;
  $("car-make").removeAttribute("aria-activedescendant");
  list.classList.toggle("hidden", found.length === 0);
  $("car-make").setAttribute("aria-expanded", String(found.length > 0));
}
function hideMakes() {
  $("car-make-list").classList.add("hidden");
  $("car-make").setAttribute("aria-expanded", "false");
  $("car-make").removeAttribute("aria-activedescendant");
  makeActive = -1;
}
function pickMake(m) {
  $("car-make").value = m;
  hideMakes();
  $("car-model").focus();
}
function moveMake(step) {
  const opts = makeOptions();
  if (!opts.length) return;
  makeActive = (makeActive + step + opts.length) % opts.length;
  opts.forEach((o, i) => o.setAttribute("aria-selected", String(i === makeActive)));
  $("car-make").setAttribute("aria-activedescendant", opts[makeActive].id);
}
$("car-make").addEventListener("input", showMakes);
$("car-make").addEventListener("blur", hideMakes);
$("car-make").addEventListener("keydown", (e) => {
  const open = !$("car-make-list").classList.contains("hidden");
  if (e.key === "ArrowDown") {
    e.preventDefault();
    if (!open) showMakes();
    moveMake(1);
  } else if (e.key === "ArrowUp" && open) {
    e.preventDefault();
    moveMake(-1);
  } else if (e.key === "Enter" && open && makeActive > -1) {
    e.preventDefault(); // pick it, don't submit the form
    pickMake(makeOptions()[makeActive].textContent);
  } else if (e.key === "Escape" && open) {
    e.stopPropagation(); // close the list, not the whole form
    hideMakes();
  }
});
$("car-sheet").addEventListener("submit", saveCar);
$("car-cancel").addEventListener("click", closeCarSheet);
$("car-backdrop").addEventListener("click", closeCarSheet);
$("btn-car").addEventListener("click", () => openCarSheet());
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && carSheetOpen()) closeCarSheet(e);
});

$("btn-account").addEventListener("click", () => {
  // (a pin being placed: Set or Back first — 2026-12-09)
  if (state.pickArmed) return;
  openSettings();
});
$("settings-close").addEventListener("click", closeSettings);
// (a double tap on a sheet's Close: its second tap, sideways, on the
// sheet's fading backdrop — not this: round SF review; hideSheet)
$("settings-backdrop").addEventListener("click", closeSettings);
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && settingsOpen()) closeSettings(e);
});

// a swipe left (back the way it came) closes it
(() => {
  let start = null;
  const drawer = $("settings-sheet");
  drawer.addEventListener("pointerdown", (e) => (start = { x: e.clientX, y: e.clientY }));
  drawer.addEventListener("pointerup", (e) => {
    if (!start) return;
    const dx = e.clientX - start.x;
    const dy = Math.abs(e.clientY - start.y);
    start = null;
    if (dx < -60 && dy < Math.abs(dx)) closeSettings();
  });
  drawer.addEventListener("pointercancel", () => (start = null));
})();

$("btn-logout").addEventListener("click", () => {
  // the demo has no account: this leaves it, for the sign-in page — no
  // server, nothing to forget (owner, 2026-11-02: it did nothing here)
  if (DEMO) {
    location.href = "/";
    return;
  }
  if (state.ride) return; // (disabled then; belt and braces)
  showSignOutConfirm();
});

// Sign out asks first, like Delete account (owner, 2026-12-03: the big red
// row invited it): the facts, Cancel the safe choice
function showSignOutConfirm() {
  // (a deletion waiting — up to ~30 s: its answer decides; a sign-out
  // beside it raced it and hid its message — review 2026-12-03)
  if (state.ride || deleteInFlight) return;
  $("signout-error").classList.add("hidden");
  $("signout-yes").disabled = signOutInFlight;
  const sheet = $("settings-sheet");
  sheet.dataset.confirm = "signout";
  sheet.classList.add("confirming");
  // the question at the top (as delete's — sideways the drawer scrolls)
  sheet.scrollTop = 0;
  $("signout-cancel").focus({ preventScroll: true });
}
$("signout-cancel").addEventListener("click", () => {
  hideDeleteConfirm();
  renderSettings();
  $("btn-logout").focus();
});
$("signout-yes").addEventListener("click", signOutEverywhere);

async function signOutEverywhere() {
  if (state.ride || signOutInFlight || deleteInFlight) return;
  const fail = (msg) => {
    $("signout-yes").disabled = false;
    $("signout-cancel").disabled = false;
    renderSettings(); // the links back
    // (review 2026-12-03) Settings closed while it waited: said on the map —
    // never into a hidden panel, still signed in with no word why
    const sheet = $("settings-sheet");
    if (!settingsOpen() || !sheet.classList.contains("confirming") || sheet.dataset.confirm !== "signout")
      return transientBanner(msg);
    $("signout-error").textContent = msg;
    $("signout-error").classList.remove("hidden");
  };
  $("signout-yes").disabled = true;
  // (Cancel waits for the answer too: back in the drawer it landed unseen)
  $("signout-cancel").disabled = true;
  $("signout-error").classList.add("hidden"); // (a retry: the last error goes)
  // the server signs out first; only then does this phone forget anything.
  // If it couldn't, NOTHING changed (still signed in everywhere): say so,
  // never reload into a half-signed-out app
  let res;
  signOutInFlight = true;
  try {
    res = await apiFetch("/api/logout", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
  } catch (_) {
    signOutInFlight = false;
    return fail(t("Couldn't reach {brand} — try again"));
  }
  signOutInFlight = false;
  if (!res.ok && res.status !== 401) {
    // refused by the server too (409): a ride or a request this phone hadn't heard of yet
    const reason = (await res.json().catch(() => ({}))).error;
    if (reason === "in_ride") return fail(t("End your ride first"));
    if (reason === "request_waiting") return fail(t("Cancel your ride request first"));
    return fail(t("Couldn't sign out — try again"));
  }
  forgetStoredSpot(); // a shared phone: the next person doesn't inherit it
  HoodGoogleRefresh.forget(storageOrNull());
  HoodViewStore.forget(storageOrNull(), state.realUser.id); // privacy page: signing out removes it
  HoodReadStore.forget(storageOrNull(), state.realUser.id); // and which messages you've read
  HoodChatStore.forgetAccount(storageOrNull(), state.realUser.id); // and the chats kept here
  HoodTripStore.forgetAccount(storageOrNull(), state.realUser.id); // and the trips, your number, your saved places
  forgetSeenReqs(storageOrNull(), state.realUser.id); // and the ride requests you'd seen
  loc.stop();
  auth.signOut();
  location.reload();
}

// "Before you start": the Terms, agreed once (clickwrap; Hoodride.Terms).
// Resolves when the server has saved it; a failure says so and the button
// stays, to try again
function agreeToTerms() {
  show("screen-terms");
  return new Promise((resolve) => {
    const btn = $("btn-agree");
    const err = $("terms-error");
    btn.onclick = async () => {
      btn.disabled = true;
      err.classList.add("hidden");
      let res = null;
      try {
        res = await apiFetch("/api/terms/accept", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
      } catch (_) {}
      if (res && res.status === 401) return location.reload(); // signed out meanwhile
      if (res && res.ok) {
        btn.onclick = null;
        return resolve();
      }
      btn.disabled = false;
      err.textContent = res ? t("Couldn't save that — try again") : t("Couldn't reach {brand} — try again");
      err.classList.remove("hidden");
    };
  });
}

// ===== Banned (admin batch 2 — Hoodride.Moderation) =====
// A banned account's /api/state is `banned: {reason, appeal}` and nothing
// else; the server refuses the rest (HoodrideWeb.BannedGate). This screen
// only: the admin's reason (as written, set as text — never as markup),
// one appeal (none yet → the button; "waiting"; "kept": the decision
// stands), delete the account (typed, as in Settings), sign out. Never
// the map, never a connection. (Limits: LimitsTest keeps APPEAL_MAX equal
// to Hoodride.Limits.appeal_chars.)
const APPEAL_MAX = 500;

// Looked at again when the app comes back to the front (no timer: a ban
// lasts): lifted — the app; the appeal decided — said here (never while
// one is being written). (Review round 1: it never looked again.)
// an appeal or the delete form being typed in, on the banned or waiting
// screen: a decision meanwhile (lifted, approved) holds its reload until
// she's done — it wiped what she typed (round 25); the minute's check and
// Cancel look again
// …looked at again (Cancel) only as the timer does: never over a delete or
// sign-out under way, nor over "signed out" said (round 26)
function gateLookAgain() {
  if (gateCheck && !bannedLeaving && !bannedSignedOut && !gateReloading) gateCheck();
}
// The screen's actions locked while one is being sent — a delete, a sign-out,
// an appeal: nothing else starts meanwhile (the standard: WHATWG `inert`,
// web.dev "disable the whole UI while a form is submitting"; overlaps kept
// turning up one by one — rounds 24–29). The texts stay readable; the
// flags (bannedLeaving…) stay as a second guard.
function gateLock(on) {
  for (const el of [$("appeal-open"), $("appeal-form"), $("banned-delete"), document.querySelector(".banned-leave")]) {
    el.inert = on;
    el.classList.toggle("gate-locked", on);
  }
}
function gateTyping() {
  return !$("appeal-form").classList.contains("hidden") || !$("banned-delete").classList.contains("hidden");
}

// the banned screen's appeal as the server last said ("waiting", "kept", null)
let bannedKnownAppeal = null;
function showBanned(data) {
  clearTimeout(gateTimer);
  show("screen-banned");
  $("banned-reason").textContent = data.banned.reason || "";
  $("appeal-text").maxLength = APPEAL_MAX;
  bannedAppeal(data.banned.appeal);
  bannedKnownAppeal = data.banned.appeal || null;
  gateCheck = async () => {
    // (what was known BEFORE asking: a Send settling it meanwhile wins over
    // this older answer — round 12)
    const was = bannedKnownAppeal;
    const body = await gateState();
    // (a delete or sign-out begun meanwhile, or "signed out" said: dropped —
    // round 30)
    if (bannedLeaving || bannedSignedOut) return;
    if (body && !body.banned) return gateTyping() ? undefined : location.reload();
    if (!body || bannedKnownAppeal !== was) return;
    // (known even while an appeal is being written: Cancel shows it — round 11)
    bannedKnownAppeal = body.banned.appeal || null;
    if (bannedKnownAppeal !== was && $("appeal-form").classList.contains("hidden")) bannedAppeal(bannedKnownAppeal);
  };
  document.addEventListener("visibilitychange", gateVisible);
}

// the account's state for these screens: null when it couldn't be read;
// signed out meanwhile — the reload (the sign-in screen)
async function gateState() {
  try {
    const res = await apiFetch("/api/state?chats=list");
    if (res.status === 401) {
      // (a delete or sign-out under way, or "signed out" said: its own answer
      // decides — never a reload over it: round 29)
      if (bannedLeaving || bannedSignedOut) return null;
      answerReload();
      return null;
    }
    return res.ok ? await res.json() : null;
  } catch (_) {
    return null;
  }
}

// The same screen with approvals "Everyone" on (Hoodride.Approvals): not
// approved yet — "Waiting for approval", looked at again every minute (and
// when the app comes back to the front) until an admin decides; turned
// down — "Not approved", the reason if they wrote one, looked at again when
// the app comes back to the front (an admin may approve them later from
// People: review round 1). No appeal (as Mastodon servers); delete the
// account or sign out.
// (jittered: every waiting phone of a server asked at once — round of
// timers.test.mjs; one listener however often the screen is shown)
const GATE_POLL_MS = 60_000;
let gateTimer = null;
let gateCheck = null;
function gateTick() {
  gateTimer = setTimeout(() => (gateCheck && !bannedLeaving && !bannedSignedOut && gateCheck(), gateTick()), HoodSync.jittered(GATE_POLL_MS, 0.2, Math.random));
}
function gateVisible() {
  // (and "you've been signed out" stays to be read — no reload under it, as
  // Settings: round 8)
  if (document.visibilityState === "visible" && gateCheck && !bannedLeaving && !bannedSignedOut) gateCheck();
}
// gateState started a reload (signed out): nothing after it acts (round 8)
let gateReloading = false;
// a delete or sign-out under way on these screens: one at a time, and the
// screen's own look (timer, coming back to the front) waits — its reload cut
// the answer off, the phone kept the account's data (round 6)
let bannedLeaving = false;
// signed out by a delete whose erase failed: Delete stays off (round 7)
let bannedSignedOut = false;
function showWaiting(data) {
  clearTimeout(gateTimer);
  gateCheck = null;
  show("screen-banned");
  const { status, reason } = data.approval;
  const rejected = status === "rejected";
  $("gate-title").textContent = rejected ? t("Not approved") : t("Waiting for approval");
  $("gate-lead").textContent = rejected ? "" : t("An admin will look at your account. This screen updates by itself.");
  $("gate-lead").classList.toggle("hidden", rejected);
  $("banned-label").classList.toggle("hidden", !(rejected && reason));
  $("banned-reason").classList.toggle("hidden", !(rejected && reason));
  $("banned-reason").textContent = (rejected && reason) || "";
  $("appeal-open").classList.add("hidden");
  $("appeal-status").classList.add("hidden");
  // decided meanwhile (approved: the app; turned down: said here)
  gateCheck = async () => {
    const body = await gateState();
    // (a delete or sign-out begun meanwhile, or "signed out" said: this
    // answer is older than that — dropped: round 30)
    if (bannedLeaving || bannedSignedOut) return;
    if (body && !body.approval) return gateTyping() ? undefined : location.reload();
    if (body && body.approval.status !== status) return showWaiting(body);
  };
  if (!rejected) gateTick();
  document.addEventListener("visibilitychange", gateVisible);
}

// ===== Driving with approvals "Drivers only" (Hoodride.Approvals) =====
// /api/state's `drive` ({status, reason}) where it stands — absent: no
// approvals. Drive doesn't switch until "approved"; the server refuses
// going online too ("not_approved").
const driveApproved = () => !state.drive || state.drive.status === "approved";
// Drive's ask in flight (the btn-mode handler)
let driveAsking = false;
function openDriveSheet() {
  const st = (state.drive && state.drive.status) || "none";
  $("drive-error").classList.add("hidden");
  $("drive-title").textContent =
    st === "rejected" ? t("Not approved to drive") : st === "waiting" ? t("Waiting for approval") : t("Driving needs an admin's approval");
  $("drive-desc").textContent =
    st === "rejected"
      ? (state.drive && state.drive.reason) || ""
      : st === "waiting"
        ? t("Your application is waiting for an admin.")
        : t("An admin sees your name and photo, and approves or rejects your application.");
  $("drive-desc").classList.toggle("hidden", !$("drive-desc").textContent);
  $("drive-apply").classList.toggle("hidden", st !== "none");
  $("drive-apply").disabled = false;
  $("drive-backdrop").classList.remove("hidden");
  $("drive-sheet").classList.remove("hidden");
  $("drive-title").focus({ preventScroll: true });
}
// (fading as every sheet does — review round 1)
function closeDriveSheet() {
  hideSheet($("drive-sheet"), $("drive-backdrop"));
}
// approved: the sheet goes and Drive switches, as a tap on it would
function driveNow() {
  closeDriveSheet();
  if (state.mode === "rider") $("btn-mode").click();
}
$("drive-close").addEventListener("click", closeDriveSheet);
$("drive-backdrop").addEventListener("click", closeDriveSheet);
$("drive-apply").addEventListener("click", async () => {
  $("drive-apply").disabled = true;
  // (a new try: the last one's message gone while it runs — round 36)
  $("drive-error").classList.add("hidden");
  let res = null;
  try {
    res = await apiFetch("/api/apply", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
  } catch (_) {}
  // signed out meanwhile: the sign-in screen (round 3) — as every such answer
  // (round 31)
  if (res && res.status === 401) return answerReload();
  // (the app's own refusal — banned, waiting for approval now: the page
  // again, to that screen; never "try again" — round 19)
  if (res && refusedReload(await ownRefusal(res))) return;
  const body = res && res.ok ? await res.json().catch(() => null) : null;
  if (body && body.status) {
    // (with the admin's reason when turned down — round 2)
    state.drive = { status: body.status, reason: body.reason || null };
    // the sheet closed meanwhile: noted, nothing reopened or switched
    // (round 4)
    if ($("drive-sheet").classList.contains("hidden")) return;
    // approved meanwhile (or approvals turned off): drive — never a sheet
    // with nothing left to tap (review round 1)
    if (driveApproved()) return driveNow();
    return openDriveSheet();
  }
  $("drive-apply").disabled = false;
  $("drive-error").textContent = res ? t("Couldn't save that — try again") : t("Couldn't reach {brand} — try again");
  $("drive-error").classList.remove("hidden");
});

function bannedAppeal(status) {
  const status_el = $("appeal-status");
  $("appeal-form").classList.add("hidden");
  $("appeal-open").classList.toggle("hidden", status != null);
  status_el.classList.toggle("hidden", status == null);
  status_el.textContent =
    status === "kept"
      ? t("Your appeal was reviewed. The decision stands.")
      : status === "waiting"
        ? t("Appeal sent — waiting for review.")
        : "";
}

$("appeal-open").addEventListener("click", () => {
  $("appeal-open").classList.add("hidden");
  $("appeal-error").classList.add("hidden");
  $("appeal-form").classList.remove("hidden");
  $("appeal-text").focus({ preventScroll: true });
});
// (Cancel: the appeal as last known — one sent meanwhile from another
// device shows, not the button again: round 11)
$("appeal-cancel").addEventListener("click", () => {
  bannedAppeal(bannedKnownAppeal);
  // (a change held while she typed: looked at now — round 25)
  gateLookAgain();
});
$("appeal-send").addEventListener("click", async () => {
  const text = $("appeal-text").value.trim();
  const err = $("appeal-error");
  // (a delete or sign-out under way, or signed out: not sent — round 29)
  if (bannedLeaving || bannedSignedOut) return;
  if (!text) return $("appeal-text").focus();
  $("appeal-send").disabled = true;
  err.classList.add("hidden");
  // (Send back only once the whole answer is in — "already one" asks the
  // server again first: a second tap meanwhile sent it again — round 13)
  gateLock(true);
  try {
    await sendAppeal(text, err);
  } finally {
    gateLock(false);
    $("appeal-send").disabled = false;
  }
});
async function sendAppeal(text, err) {
  let res = null;
  try {
    res = await apiFetch("/api/appeal", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ message: text }),
    });
  } catch (_) {}
  // signed out meanwhile — but a delete or sign-out under way (or "signed
  // out" said) decides itself: no reload over it (round 29)
  if (res && res.status === 401) return bannedLeaving || bannedSignedOut ? undefined : location.reload();
  const body = res ? await res.json().catch(() => ({})) : {};
  if (res && res.ok) return bannedAppeal((bannedKnownAppeal = "waiting"));
  // one was already (another device) — waiting, or decided: what the server
  // says now, never a guess (review round 2: "waiting" for a kept one)
  if (res && body.error === "exists") {
    const now = await gateState();
    if (now && !now.banned) return location.reload();
    // (what the server said — none: the button again; nothing read: try
    // again, never a guess — round 3)
    if (now) return bannedAppeal((bannedKnownAppeal = now.banned.appeal || null));
    // (signed out — reloading: nothing said over it, round 10)
    if (gateReloading) return;
    // (the server has one; only now couldn't be read: said as that — round 5)
    err.textContent = t("Couldn't reach {brand} — try again");
    return err.classList.remove("hidden");
  }
  // lifted meanwhile: the app again
  if (res && body.error === "not_banned") return location.reload();
  err.textContent = res ? t("Couldn't save that — try again") : t("Couldn't reach {brand} — try again");
  err.classList.remove("hidden");
}

// the page on its way elsewhere (a reload, the provider) — and the trip
// stopped: the browser's Stop, a weak signal. The page stays and nothing
// returns; what was locked for the trip stayed locked for good. The
// Navigation API says so — navigateerror (MDN; Stop aborts the
// navigation): `restore` runs, once. Older browsers without it: a reload by
// hand, as before (rounds 50–52; the one place for it — round 52)
function whenLeavingStopped(restore) {
  if (!window.navigation) return;
  const stopped = () => {
    navigation.removeEventListener("navigateerror", stopped);
    restore();
  };
  navigation.addEventListener("navigateerror", stopped);
}

// leaving: delete (typed, as in Settings) or sign out — the server first,
// then this phone forgets the account (as signOutEverywhere)
function bannedLeft() {
  const id = state.realUser && state.realUser.id;
  if (id != null) {
    forgetStoredSpot();
    HoodModeStore.forget(storageOrNull(), id);
    HoodViewStore.forget(storageOrNull(), id);
    HoodReadStore.forget(storageOrNull(), id);
    HoodChatStore.forgetAccount(storageOrNull(), id);
    HoodTripStore.forgetAccount(storageOrNull(), id);
    forgetSeenReqs(storageOrNull(), id);
  }
  HoodGoogleRefresh.forget(storageOrNull());
  auth.signOut();
  location.reload();
}
function bannedFail(msg) {
  $("banned-error").textContent = msg;
  $("banned-error").classList.remove("hidden");
}
$("banned-delete-open").addEventListener("click", () => {
  // (signed out, the erase failed: why Delete stays off stays said — round 28)
  if (!bannedSignedOut) $("banned-error").classList.add("hidden");
  $("banned-delete-typed").value = "";
  $("banned-delete-yes").disabled = true;
  $("banned-delete").classList.remove("hidden");
  $("banned-delete-typed").focus({ preventScroll: true });
});
$("banned-delete-cancel").addEventListener("click", () => {
  $("banned-delete").classList.add("hidden");
  // (a change held while she typed: looked at now — round 25)
  gateLookAgain();
});
$("banned-delete-typed").addEventListener("input", () => {
  const typed = plainWord($("banned-delete-typed").value);
  $("banned-delete-yes").disabled = bannedLeaving || bannedSignedOut || !(typed === "delete" || typed === plainWord(deleteWord()));
});
$("banned-delete-yes").addEventListener("click", async () => {
  if (bannedLeaving) return;
  bannedLeaving = true;
  gateLock(true);
  $("banned-delete-yes").disabled = true;
  // (a new try: the last one's message gone while it runs — round 36)
  $("banned-error").classList.add("hidden");
  const stop = new AbortController();
  setTimeout(() => stop.abort(), DELETE_TIMEOUT_MS);
  let res = null;
  try {
    res = await apiFetch("/api/account/delete", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ confirm: $("banned-delete-typed").value }),
      signal: stop.signal,
    });
  } catch (_) {}
  if (res && (res.ok || res.status === 401)) {
    // (the reload stopped: unlocked, Delete on again for the word still
    // typed — a second tap's 401 reloads again: round 52)
    whenLeavingStopped(() => {
      bannedLeaving = false;
      gateLock(false);
      $("banned-delete-typed").dispatchEvent(new Event("input"));
    });
    return bannedLeft();
  }
  // (its reason read BEFORE unlocking — unlocked first, a check or a second
  // tap slipped in while the body was read: round 30)
  const why = res ? (await res.json().catch(() => ({}))).error : null;
  bannedLeaving = false;
  gateLock(false);
  // (signed out first, then the erase failed: said as Settings says it —
  // "try again" was untrue, and the next try's 401 read as done: round 5)
  if (why === "failed_signed_out") {
    // (off for good here: a next try's 401 read as done — round 7)
    bannedSignedOut = true;
    // (nothing offered that can't work now: no Appeal, no "updates by
    // itself" — its checks stop: round 29)
    // (…nor Delete account: it can't work from here — Delete stayed off, a
    // dead control: round 33)
    for (const id of ["appeal-open", "appeal-form", "gate-lead", "banned-delete-open", "banned-delete"]) $(id).classList.add("hidden");
    return bannedFail(t("Couldn't delete your account. You've been signed out — sign in again to try again."));
  }
  // (back on only for the word still typed — round 7)
  $("banned-delete-typed").dispatchEvent(new Event("input"));
  bannedFail(res ? t("Couldn't delete your account — please try again.") : t("Couldn't reach {brand} — check your connection and try again."));
});
$("banned-signout").addEventListener("click", async () => {
  if (bannedLeaving) return;
  // (signed out already — the delete did it: nothing to ask the server; the
  // phone cleared, the sign-in screen. Asking, offline, put "Couldn't reach"
  // over the reason: round 33)
  if (bannedSignedOut) return bannedLeft();
  bannedLeaving = true;
  gateLock(true);
  // (a new try: the last one's message gone while it runs — round 36)
  $("banned-error").classList.add("hidden");
  $("banned-signout").disabled = true;
  let res = null;
  try {
    res = await apiFetch("/api/logout", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" });
  } catch (_) {}
  bannedLeaving = false;
  gateLock(false);
  $("banned-signout").disabled = false;
  if (res && (res.ok || res.status === 401)) return bannedLeft();
  // (the delete word typed meanwhile: Delete on again — round 28)
  $("banned-delete-typed").dispatchEvent(new Event("input"));
  bannedFail(res ? t("Couldn't sign out — try again") : t("Couldn't reach {brand} — try again"));
});

// ===== App entry =====
// signed in — the ONE way in, for a page load and for the test login's
// button alike: the Terms of Use first, once per account (and again for a
// new version), never the map before — the server gives no connection token
// until then. (The button used to open the map straight away; the refused
// token then reloaded the page into the Terms — owner, 2026-11-04)
async function startSignedIn(data) {
  state.realUser = data.user;
  // (what another account left here — Switch accounts at /admin)
  HoodOthers.forget(storageOrNull(), data.user.id);
  keepHandoversFor(data.user.id);
  // banned: its screen only — no map, no connection ("banned": the callers
  // start nothing more)
  if (data.banned) {
    showBanned(data);
    return "banned";
  }
  // approvals "Everyone", not approved: its waiting screen only
  if (data.approval) {
    showWaiting(data);
    return "banned";
  }
  if (data.terms_agreed === false) await agreeToTerms();
  // (no map possible here: said so, nothing more — enterApp)
  if (!(await enterApp())) return;
  hydrate(data);
  // her unsent chat text from before the app's own reload (reloadKeepingTrip)
  putBackDrafts();
  reopenChatAcross();
}

// → false when this browser can't draw the map (initMap): nothing more then
async function enterApp() {
  // (the demo: never a real account's trip or text — round AL review)
  if (!state.realUser) {
    DEMO = true;
    keepHandoversFor(null);
  }
  show("screen-map");
  setAccountButton();
  // the map FIRST: it needs no connection. Made after it, the map was blank
  // for as long as the connection's pass took (up to 15 s on a weak
  // signal), and a ◎ tap meanwhile lost the blue dot (crash review
  // 2026-11-14; test_browser/mapstart.mjs). Once the world channel joins it
  // asks for what's on the map (joinWorldChannel).
  if (!map && !initMap()) return false;
  if (state.realUser && !socket) await connectSocket();
  requestWakeLock();
  return true;
}

// ===== Real peers =====
function ensurePeer(profile) {
  let peer = realPeersById.get(profile.id);
  if (!peer) {
    peer = {
      kind: "person",
      id: profile.id,
      name: nameOf(profile.name) || "…",
      photo: profile.photo || null,
      pos: null,
      pending: false,
    };
    realPeersById.set(profile.id, peer);
  }
  if (profile.name) peer.name = nameOf(profile.name);
  if (profile.photo) peer.photo = profile.photo;
  // mentioned again: its quiet minute starts over (forgetUnusedPeers)
  peer.unusedSince = null;
  // a driver's car, as their rider sees it (only riders are sent one)
  if ("car" in profile) setCar(peer, profile);
  // …and how they take payment (riders only are sent it, with the car)
  if ("payments" in profile) peer.payments = paymentsOf(profile);
  return peer;
}

// a car as the reader reads it: from its parts, in their language's order
// ("Nissan Altima blanco" — HoodCar.describe); a server from before sends
// only the English description
function carOf(x) {
  return x.car_parts ? HoodCar.describe(x.car_parts) : x.car;
}
// (the parts kept too: a trip says them again in the language of the day
// it's read — tripRow)
function setCar(peer, x) {
  peer.car = carOf(x);
  peer.carParts = x.car_parts || null;
}

// the server's stand-in for a name it hasn't (Accounts.first_name, Rides):
// said in the reader's language (owner, 2027-01-01)
function nameOf(name) {
  return name === "Neighbor" ? t("Neighbor") : name;
}
// …and kept on this phone (a chat, a draft) as itself: the word of the day
// would stay after a change of language
function keptName(name) {
  return name === t("Neighbor") ? "Neighbor" : name;
}

// a driver's payment methods as sent (owner, 2026-12-02): text only, at most
// the server's five
function paymentsOf(x) {
  return Array.isArray(x.payments) ? x.payments.filter((p) => typeof p === "string").slice(0, HoodPayments.MAX_TAGS) : [];
}

// ===== Socket + user channel =====
// THE DEVICE YOU CHOSE LAST WINS (session.js, Hoodride.SessionStamp). This
// tab's stamp: null until the server gives it one, so the page load's
// connect is a choice; every later (automatic) connect carries it. Our
// silent update reload hands it over — it never takes over.
let sessionStamp = HoodSession.takeQuietReload(tabStorage());

function tabStorage() {
  try {
    return window.sessionStorage;
  } catch (_) {
    return undefined; // blocked storage: every page load is a choice
  }
}

// the session moved to another device or tab: stop auto-reconnecting FIRST
// (otherwise the two would keep kicking each other), then offer a way back.
// Told live on the user channel, or as the answer to any join of a socket
// that came back after a newer choice.
function onSessionMoved() {
  // (nothing looks on behind the cover)
  stopFindNearest();
  // a deletion waiting: not left marked "deleting" behind the cover. Its
  // answer may never come (when it's the delete's own answer that brought
  // the cover up, apiFetch stops there), or may still come and be acted on
  // behind it — either way "Use here" reloads (twenty-fourth and
  // twenty-fifth reviews, 2026-11-19)
  deleteInFlight = false;
  refusedWhileDeleting = false;
  if (socket) socket.disconnect();
  showSessionMoved();
}
// the "Use here" cover is up: this tab stepped aside — nothing reloads or
// navigates on its own until the person taps "Use here"
const steppedAside = () => !!document.getElementById("session-moved");

// One account per tab (owner, 2026-11-08). Every tab of a browser shares one
// sign-in: when the browser becomes another account (another tab signed out
// and in…) while this tab still shows the first, its requests used to act on
// the other one — delete account, save car, sign out — and draw its data as
// this one's. Every /api request now says which account this tab shows
// (HoodrideWeb.SameUser); another account signed in → refused, nothing done,
// and this tab steps aside under the "Use here" cover IN PLACE (no reload:
// "Use here" reloads as whoever is really signed in). Checked on the HEADER —
// logout's own 409s carry a body its caller reads. The answer never comes
// (the caller shows no error, and builds no socket). window.fetch looked up
// at each call: the journeys wrap it.
// EVERY request gives up after API_TIMEOUT_MS (owner, 2026-11-13): fetch has
// no time limit of its own, and on a phone a connection can die silently
// (wifi to mobile data, a lift) — a request then waited for ever, and
// whatever waited on it with it: the loading screen (its retries wait on the
// first try), Save greyed out, a reconnect that never caught up. Given up,
// it fails like any network failure and the usual "try again" takes over
// (test_browser/hungrequest.mjs). An AbortController and a timer — not
// AbortSignal.timeout/any: those need iOS 16 / 17.4. A caller with its own
// signal (the chat's load) keeps its own deadline. The timer is never
// cleared: an abort after the answer has been read does nothing, and one
// mid-body (a body still trickling in at the limit) is a failure too.
const API_TIMEOUT_MS = 15_000;
// the ask after "access changed" spread over up to this long (its handler)
const ACCESS_CHANGED_SPREAD_MS = 1000;
// …but deleting the account: it shuts the account down before erasing it,
// and waits on each step (deleteAccount)
const DELETE_TIMEOUT_MS = 30_000;
function apiFetch(url, opts = {}) {
  const headers = new Headers(opts.headers || {});
  if (state.realUser) headers.set("x-hood-user", String(state.realUser.id));
  let signal = opts.signal;
  if (!signal) {
    const stop = new AbortController();
    setTimeout(() => stop.abort(), API_TIMEOUT_MS);
    signal = stop.signal;
  }
  return window.fetch(url, { ...opts, headers, signal }).then((res) => {
    if (res.headers.get("x-hood-other-account") !== "1") return res;
    onSessionMoved();
    return new Promise(() => {});
  });
}
const sessionMovedReply = (e) => !!e && e.reason === "session_moved";

// A join refused "signed_out": the sign-in this connection was made from is
// gone (signed out on another device, or the account deleted —
// HoodrideWeb.SessionGate). Stop reconnecting, then ask the server: really
// signed out → the sign-in screen; still signed in (the pass came from an
// older sign-in) → connect again with a fresh pass. Never a reload loop.
const signedOutReply = (e) => !!e && e.reason === "signed_out";
let signedOutCheck = null;
function onJoinSignedOut() {
  if (signedOutCheck) return;
  socket.disconnect();
  signedOutCheck = (async () => {
    try {
      const res = await apiFetch("/api/socket_token");
      if (refusedReload(await ownRefusal(res))) return;
      if (res.ok) {
        socketToken = (await res.json()).token;
        socketTokenAt = performance.now();
      }
    } catch (_) {}
    signedOutCheck = null;
    socket.connect();
  })();
}

// Hood Ride's OWN "not signed in" / "Terms first" / "banned" / "waiting for
// approval" answer — never just any 401/403 (a proxy's challenge page must
// not reload the app). The reload shows the right screen (approvals
// "Everyone" turned on while connected: the connection pass refused
// "approval" — the waiting screen, never "Reconnecting…" for ever: review
// round 1). → which, or false
const OWN_REFUSALS = ["unauthenticated", "terms", "banned", "approval"];
async function ownRefusal(res) {
  if (res.status !== 401 && res.status !== 403) return false;
  try {
    const body = await res.json();
    return !!body && OWN_REFUSALS.includes(body.error) ? body.error : false;
  } catch (_) {
    return false;
  }
}

// refused (ownRefusal's answer): the reload shows the sign-in screen or asks
// for the Terms. New Terms with the car form open: the moment the form
// closes — saved or cancelled — not before (what's typed in it would go;
// saving it still works: the car save doesn't ask for the Terms — owner,
// 2026-11-11). Signed out: at once (nothing can be saved). → refused?
let reloadAfterCarForm = false;
// new Terms' reload held while something typed here can't cross it: one of
// these forms open, or a saved place's pin being picked — asked again as each
// closes (closing one form while a place's pin was picked reloaded over it:
// round SD review)
function termsReloadHeld() {
  return carSheetOpen() || paySheetOpen() || phoneSheetOpen() || placeSheetOpen() || state.pickArmed === "place";
}
// A reload the server's answer calls for (signed out, banned, waiting for
// approval) — by the same rules as refusedReload: a tab stepped aside reloads
// nothing; a delete under way decides (its answer reloads after); else now.
// One way for every such answer: they kept turning up one by one, each its
// own check (review rounds 30–31). (gateReloading: leaving — nothing more
// drawn over it)
function answerReload() {
  gateReloading = true;
  if (steppedAside()) return;
  if (deleteInFlight || deleteSignedOut) return void (refusedWhileDeleting = true);
  location.reload();
}

function refusedReload(why) {
  if (!why) return false;
  // (this tab stepped aside — "Opened on another device": nothing reloads
  // on its own; "Use here" decides. A refusal answering something asked
  // before it stepped aside reloaded it — later list #20, 2026-12-08)
  if (steppedAside()) return true;
  // a deletion's answer decides (deleteAccount); its "signed out" message
  // stays until closed
  if (deleteInFlight || deleteSignedOut) refusedWhileDeleting = true;
  // (the payment form too — review 2026-12-02: its tags were lost)
  // (…and the phone form: round AJ2 review, 2026-12-06)
  // (…and a saved place being typed or pinned: round SB review)
  else if (why === "terms" && termsReloadHeld()) reloadAfterCarForm = true;
  // new Terms: her trip crosses the reload (reloadKeepingTrip — round AI4).
  // Signed out: a plain reload — never into another sign-in
  else if (why === "terms") reloadKeepingTrip();
  else location.reload();
  return true;
}

// browsers authenticate the socket with a signed token (session-cookie
// websocket auth requires a CSRF token our static page doesn't have)
// The socket's token: sent in the WebSocket protocol header (Phoenix
// authToken), never the URL — so never in a proxy's access log. It lives a
// day and dies at sign-out (HoodrideWeb.Auth): after a failed connect a fresh
// one is fetched (at most once a minute); "signed out" → back to the login.
let socketToken = null;
let socketTokenAt = -Infinity;
// failed connects since the socket was last open (onError)
let failsSinceOpen = 0;
// "access changed"'s one timed ask for a pass, while it waits
let accessAskTimer = null;
// {min, max} ms after the server says "restarting" (a deploy), until connected
// — or "busy" at a join (memory short, or the sign-in couldn't be checked
// just now — HoodrideWeb.SessionGate): the next reconnect lands inside it
let restartNotice = null;
// the server said "busy" at a join (Hoodride.Admission): it closes this
// connection, and the app comes back at a moment inside its window — until a
// join gets in
let serverBusy = false;

function onServerBusy(notice) {
  restartNotice = notice;
  serverBusy = true;
  refreshSituation();
}

function onJoinedIn() {
  if (!serverBusy) return;
  serverBusy = false;
  refreshSituation();
}

async function refreshSocketToken() {
  socketTokenAt = performance.now();
  try {
    const res = await apiFetch("/api/socket_token");
    // signed out (here or elsewhere), or new Terms of Use while the app was
    // open: the reload shows the sign-in screen or asks for the Terms
    if (refusedReload(await ownRefusal(res))) return;
    if (res.ok) {
      const body = await res.json();
      socketToken = body.token;
      // the second way to hear of a new version (the first is the map join
      // reply): a tab that CAN'T connect still gets "Update available"
      if (body.build) {
        serverBuild = body.build;
        checkForUpdate();
      }
    }
  } catch (_) {}
}

async function connectSocket() {
  await refreshSocketToken();

  // jittered reconnect/rejoin (sync.js reconnectBackoff). Phoenix calls these
  // fresh for every attempt (counting from 1) and resets once connected.
  socket = new Phoenix.Socket("/socket", {
    // read for EVERY connect attempt (functions): the stamp and token may be new
    params: () => HoodSession.connectParams(sessionStamp),
    authToken: () => socketToken || "",
    // a planned restart announced (restartNotice): the first reconnect
    // lands inside the server's window, not the growing backoff
    reconnectAfterMs: (attempt) => HoodSync.restartWait(attempt, restartNotice),
    rejoinAfterMs: (attempt) => HoodSync.reconnectBackoff(attempt),
  });
  // connected again: the restart (if any) is over
  socket.onOpen(() => {
    failsSinceOpen = 0;
    restartNotice = null;
    connWatch.up();
    // (a NEW connection: its news is fresh, never a frozen page's held burst
    // — the gap across the loss is lostFrom's: review, 2026-11-25)
    socketLiveAt = Date.now();
    heldUntil = 0;
  });
  socket.onClose(() => {
    connWatch.down();
    connectionLost();
  });
  // live news a state snapshot could be overtaken by (softReload)
  socket.onMessage((m) => {
    if (HoodRehydrate.countsAsLive(m)) liveNews++;
    // (silence past the heartbeat: the page was frozen — iOS suspends a
    // background tab — or the connection stalled: we knew nothing since)
    const now = Date.now();
    if (now - socketLiveAt > SOCKET_SILENT_MS) heldBurst(provenLive(), now);
    socketLiveAt = now;
    // (a held burst's messages say nothing of now: only one after it does)
    if (now >= heldUntil) provenLiveAt = now;
    // (the catch-up after a loss: done once the map's settled — looked at
    // after each message, the sync's own answers included)
    if (lostFrom != null) queueMicrotask(caughtUp);
  });
  // a refused or dropped connect: the token may have expired or been revoked.
  // The FIRST failure after being connected asks at once (signed out on
  // another device → the sign-in screen in seconds, not after a minute of
  // "Reconnecting…"); after that at most once a minute (a server down for a
  // while isn't asked by every phone every few seconds)
  socket.onError(() => {
    // a try that didn't reach the server: "busy" was its word for an
    // earlier one, not this — the line goes (the server closing after
    // "busy" is a close, never an error: review 2026-12-01)
    if (serverBusy) {
      serverBusy = false;
      refreshSituation();
    }
    connWatch.down();
    connectionLost();
    const since = performance.now() - socketTokenAt;
    if ((failsSinceOpen++ === 0 && since > 5_000) || since > 60_000) refreshSocketToken();
  });
  socket.connect();
  joinWorldChannel(); // its join callback runs the first subscription sync
  // (the protocol: this app confirms each message it's sent — "got";
  // an older one, joined without it, has them counted delivered on push)
  userChannel = ownNews(socket.channel(`user:${state.realUser.id}`, { v: PROTOCOL }));

  // (next batch, owner OK 2026-12-20) the server says this account's access
  // changed — banned, deleted, signed out elsewhere, or no longer allowed by
  // the approvals setting — just before it closes the connection: ask at
  // once whether it may still connect (the refusal shows its screen), never
  // retry the pass it was told is stale. The outage rule in onError (a
  // fresh pass retried, then once a minute) stays for every other close
  // (review round N1 — AWS's backoff and jitter: approvals turned on cuts
  // off many at once — each asks a random moment later, up to
  // ACCESS_CHANGED_SPREAD_MS, never all at the same instant)
  // (review round N2 — single flight: ONE ask, the timed one) marked asked
  // now: the close's own failed reconnect leaves it to this (onError's
  // rule: a pass just asked for isn't asked again at once); more words
  // meanwhile add no second ask
  userChannel.on("access_changed", () => {
    if (accessAskTimer) return;
    socketTokenAt = performance.now();
    accessAskTimer = setTimeout(() => {
      accessAskTimer = null;
      refreshSocketToken();
    }, Math.random() * ACCESS_CHANGED_SPREAD_MS);
  });

  // the server is about to restart (a deploy): reconnect inside its window
  userChannel.on("restarting", ({ min_ms, max_ms }) => {
    restartNotice = { min: min_ms, max: max_ms };
  });

  // (an admin turned her reporting off, or on again: told at once — "off"
  // said on tap after it was turned back on, until a reload: round 63)
  userChannel.on("reports_off", ({ off }) => {
    state.reportsOff = off === true;
  });

  // ended_by: someone tapped End chat (the chat fix, 2026-11-12) — else the
  // server ended it (someone away past grace)
  userChannel.on("chat_closed", ({ peer_id, ended_by, reason }) => {
    // a chat past the first page (not loaded yet): its unread, counted
    // apart, goes with it — it stayed in the 💬 count for a chat gone
    // (review of the block journeys, 2026-11-20). closeChatWith redraws it
    takeUnreadRest(peer_id);
    // (and a page of older chats on its way must not bring it back)
    if (endedWhileLoading) endedWhileLoading.add(peer_id);
    const peer = realPeersById.get(peer_id);
    // (closed by your own block — HoodBlocks: yours, nothing to tell you)
    const mine = peer && peer.blocking;
    // what this phone kept of a chat not here (store and forward, 4b): gone
    // when you ended it (here or on another device); else kept, read-only,
    // as ended — shown after a reload (owner, 2026-12-16). One here:
    // closeChatWith
    // (your End chat — here or on another device: everything with them
    // gone, their ended rows too — closeChatWith, with or without a chat
    // here: owner, 2026-12-17)
    if (!(peer && chats.has(peer))) {
      if (!mine && ended_by != null && ended_by === state.realUser.id) {
        // (the person not in memory — rows don't hold them: their rows here
        // go too, not only the copies — round 14)
        if (!peer && !DEMO) {
          HoodChatStore.forgetPeer(storageOrNull(), state.realUser.id, peer_id);
          if (isEndedRow(state.chatPeer) && state.chatPeer.id === peer_id) state.chatView = "list";
          endedRowsOf(peer_id).forEach(forgetEndedRow);
        }
      } else {
        // (its unread: theirs past this phone's read mark, as at a reload —
        // the count kept apart may name messages the server drops with it:
        // round 11)
        endKeptCopy(peer_id, mine ? "blocked" : reason === "ended" ? "neutral" : ended_by == null ? "away" : ended_by === peer_id ? "peer" : "neutral", peer ? peer.name : "");
        if (chatListShown()) renderChat();
      }
    }
    // (he ended it with her request: its decline said it — kept: round SQ)
    const declined = !!declinedJustNow && declinedJustNow.id === peer_id && ended_by === peer_id && Date.now() - declinedJustNow.at < 5000;
    if (declined) declinedJustNow = null;
    closeChatWith(
      peer,
      mine
        ? "blocked"
        : declined
          ? "declined"
        : reason === "ended"
          ? "neutral"
          : ended_by == null
            ? null
            : ended_by === peer_id
              ? "peer"
              : ended_by === state.realUser.id
                ? "me"
                : null
    );
  });

  userChannel.on("msg", (m) => {
    const peer = ensurePeer(m.from);
    if (m.spot) rememberOwnSpot(peer, { spot: m.spot, age_ms: 0 });
    receiveMsg(peer, m.text, { ts: m.ts, id: m.id, tag: m.tag });
    refreshChatDistance();
  });

  userChannel.on("request", ({ from, spot, req, after_id, details }) => {
    const peer = ensurePeer(from);
    // (a request already withdrawn, heard late: a cancel between its save
    // and its announce goes out first — Requests.announce says it again
    // after. Not shown again: review, 2026-11-25)
    if (typeof req === "number" && peer.withdrawnReq === req) return;
    // where from, where to, the note, the amount (before Accept: the typed
    // addresses and areas — never an exact point)
    // — after that check: a late announce of a withdrawn request replaced
    // the waiting one's details (round I4 review, 2026-12-05)
    peer.reqDetails = details || null;
    // (the pickup's block when they gave one: the distance is to it)
    // (live: the block as text, sent just now)
    rememberPickup(peer, details, typeof spot === "string" ? { spot, age_ms: 0 } : null);
    // the same request a reload already brought (saved, then announced: a
    // state read between the two lists it — its note is back already;
    // review, 2026-11-24)
    const known = peer.pending === true && typeof req === "number" && peer.pendingReq === req;
    peer.pending = true;
    // (a new request: not "declined here" — that was the last one)
    peer.declinedHere = null;
    peer.declining = false;
    // which request: a Decline names it, so a late one never ends a newer
    // request from the same rider (Requests.decline/3; 2026-11-22)
    peer.pendingReq = typeof req === "number" ? req : null;
    if (!known) {
      // (when: the Requests list, oldest first)
      peer.reqAt = Date.now();
      receiveMsg(peer, t("📩 requested a ride"));
      // (which request the note is: "seen" is about it — readSeen)
      const c = chats.get(peer);
      const note = c && c.msgs[c.msgs.length - 1];
      if (note && note.id == null && !note.mine) {
        note.req = peer.pendingReq;
        // (its place: right after that message — a chat not loaded yet
        // merges it there, and its messages that came since go below it:
        // review, 2026-11-24)
        if (after_id !== undefined) {
          note.afterId = after_id;
          if (c.loaded === false) note.after = after_id;
        }
      }
    }
    refreshControls();
  });

  // only for a request this app shows: the server also says it of one
  // withdrawn as it was saved, which a state load may have listed — never
  // shown here, no "withdrawn" line (2026-11-22)
  userChannel.on("request_cancelled", ({ from_id }) => {
    const peer = realPeersById.get(from_id);
    // (…a Decline of his on its way too: the request isn't "waiting" on his
    // screen then, but it's hers to withdraw — ignored, a timed-out Decline
    // put it back: later list #1, 2026-12-08)
    if (peer && (peer.pending || peer.declining)) {
      peer.pending = false;
      peer.withdrawnReq = peer.pendingReq;
      // (at the bottom, as it happens — like any new message, the chat to
      // the top of the list: the same whether the chat was open or merged
      // later. Owner, 2026-11-25: it went under its note when merged, above
      // messages she wrote before cancelling)
      receiveMsg(peer, t("(request withdrawn)"));
      refreshControls();
    }
  });

  // about ONE driver's request (by_id): a late one for an older request
  // never wipes a newer (HoodrideWeb.RideGuardsWiringTest)
  userChannel.on("request_declined", ({ by_id, with_chat_end } = {}) => {
    if (!state.ride || state.ride.status !== "requested") return;
    if (by_id != null && state.ride.peer.id !== by_id) return;
    // (his End chat declines it first, then closes the chat: that close
    // says nothing — "ended the chat" replaced this line, the one telling
    // her to try another: round SQ review. Only End chat's own decline —
    // the server says so; a Decline he tapped, then End chat: his, said —
    // round SR)
    declinedJustNow = with_chat_end ? { id: state.ride.peer.id, at: Date.now() } : null;
    state.ride = null;
    transientBanner(t("Driver can't take this one — try another"));
    refreshControls();
  });

  // your request withdrawn by your own block of that driver (BlockEffects)
  // or your own End chat with him (Requests.end_with_chat, 2026-12-08):
  // quietly — "Blocked." says it — and only that driver's (review,
  // 2026-11-24: a late block answer left it "Waiting for the driver…")
  userChannel.on("request_withdrawn", ({ driver_id } = {}) => {
    if (!state.ride || state.ride.status !== "requested" || state.ride.peer.id !== driver_id) return;
    state.ride = null;
    refreshSituation();
    refreshControls();
  });

  // her Cancel, answered "accepted" (an Accept at work), done after all —
  // that Accept failed (Requests: the Cancel's mark): the request gone, said
  // once (round 18)
  userChannel.on("cancel_done", ({ driver_id } = {}) => {
    // (only while her cancel of that driver is on: a new request since —
    // its tap clears the wish — isn't what was cancelled: round 20)
    if (!cancelIntent || cancelIntent.peer.id !== driver_id) return;
    if (state.ride && state.ride.status === "requested" && state.ride.peer.id === driver_id) {
      state.ride = null;
      // (server news: a message up stays its time — round T2 review)
      refreshSituation();
    }
    if (!cancelIntent.said) {
      cancelIntent.said = true;
      transientBanner(t("Request cancelled"));
    }
    refreshControls();
  });

  userChannel.on("request_expired", () => {
    if (state.ride && state.ride.status === "requested") state.ride = null;
    // (no timer since 2026-12-04: it ended while you were away — the fact,
    // as on coming back; "expired" said why, wrongly)
    transientBanner(t("Your ride request ended — ask again if you still need a ride"));
    refreshControls();
  });

  userChannel.on("request_expired_driver", ({ from_id, req }) => {
    const peer = realPeersById.get(from_id);
    // (only the request it names: a rider back at once and asking again —
    // a late word for the old one left the new one hidden, the rider
    // waiting for good: server-races review, 2026-12-04)
    if (peer && !(typeof req === "number" && typeof peer.pendingReq === "number" && peer.pendingReq !== req)) peer.pending = false;
    refreshControls();
  });

  userChannel.on("ride_started", (r) => startRealRide(r));

  // this account was opened somewhere else (another device or tab)
  userChannel.on("session_moved", onSessionMoved);

  // EVERY join reloads, the first one too: the page load's /api/state was
  // fetched BEFORE this channel listened, so anything in between (a driver
  // accepting right then) was never heard. Listen first, then snapshot.
  userChannel
    .join()
    .receive("ok", (reply) => {
      onJoinedIn();
      gotRejoined();
      // this tab's stamp: from now on its connects are automatic
      if (reply && reply.stamp) sessionStamp = reply.stamp;
      if (hydrated) softReload();
      else reloadWhenHydrated = true; // the page's first hydrate is still to come
    })
    .receive("error", (e) => {
      if (signedOutReply(e)) onJoinSignedOut();
      else if (sessionMovedReply(e)) onSessionMoved();
      // this browser signed in as another account meanwhile: step aside
      // (one account per tab — the "retrying" loop it used to be)
      else if (e && e.reason === "not_yours") onSessionMoved();
      else if (HoodSync.busyNotice(e)) onServerBusy(HoodSync.busyNotice(e));
      else transientBanner(t("Connection problem — retrying"));
    });
}

// UPDATE AFTER DEPLOY (rules: update.js). The page was stamped with its
// build as it was served; every map join tells us the server's. A newer
// one: reload silently if the app is hidden and nothing is in progress,
// otherwise offer the button. Checked on every (re)join and whenever the
// app is hidden or shown again (a resumed tab often runs stale code
// without asking the server anything).
const LOADED_BUILD = (document.querySelector('meta[name="hoodride-build"]') || {}).content || null;
let serverBuild = null;

// what to do about a newer build NOW: "reload" (quietly), "offer", or none
function updateDecision() {
  return HoodUpdate.decide({
    loadedBuild: LOADED_BUILD,
    serverBuild,
    hidden: document.visibilityState === "hidden",
    busy: HoodUpdate.isBusy(busyView()),
  });
}

function checkForUpdate() {
  const action = updateDecision();
  if (action === "offer") showUpdateAvailable();
  else if (action === "reload") reloadForUpdate();
}

// let the browser fetch the new service worker first, then reload (the
// worker is network-first, so the page and its files come fresh anyway)
function reloadForUpdate() {
  // stepped aside ("Use here"): no reload of its own — checked again just
  // before reloading, the cover may have come up while the worker updated
  if (steppedAside()) return;
  // not a choice: the reloaded page keeps this tab's stamp (session.js)
  HoodSession.noteQuietReload(tabStorage(), sessionStamp);
  // (in a try: Firefox with cookies blocked THROWS on reading
  // navigator.serviceWorker — the update never reloaded nor was offered;
  // nineteenth review's note, owner 2026-11-19: fix it)
  let sw = Promise.resolve(null);
  try {
    if ("serviceWorker" in navigator) sw = navigator.serviceWorker.getRegistration();
  } catch (_) {
    // no offline worker to update: reload all the same
  }
  sw.then((r) => r && r.update())
    .catch(() => {})
    .finally(() => {
      // decided again: the update can finish once the person is BACK and
      // using the page (a hidden phone freezes the page mid-update) — it
      // reloaded under them, what they'd typed lost (review 2026-11-14).
      // Still right: reload; else the offer, their tap
      if (!steppedAside() && updateDecision() === "reload") return location.reload();
      // no stamp left behind for a later page load
      HoodSession.takeQuietReload(tabStorage());
      if (!steppedAside() && updateDecision() === "offer") showUpdateAvailable();
    });
}

// The server runs a newer build, or speaks a newer wire protocol, than this
// (cached, long-open) app. A reload fetches the new app.
function showUpdateAvailable() {
  if (document.getElementById("update-available")) return;
  const btn = document.createElement("button");
  btn.id = "update-available";
  btn.textContent = t("Update available — tap to reload");
  btn.style.cssText =
    "position:fixed;left:50%;transform:translateX(-50%);" +
    "top:calc(12px + env(safe-area-inset-top));z-index:9998;padding:12px 22px;border:0;" +
    "border-radius:999px;background:var(--accent);color:var(--accent-text);font:700 15px system-ui,sans-serif;" +
    "box-shadow:0 4px 16px rgba(0,0,0,.4);cursor:pointer;max-width:calc(100% - 32px)";
  // (offered because something was in progress — her kept trip among them:
  // it, and unsent chat text, cross her tap's reload — round AK4 review)
  btn.addEventListener("click", () => reloadKeepingTrip());
  document.body.appendChild(btn);
}

// back from Settings after "blocked": the open page keeps the browser's
// "no" — a reload (this tab's session kept, everything restored). Her kept
// trip (memory only) crosses it in this tab — read and deleted as the page
// starts (HoodSession.takeTrip): a pill offering the reload instead kept
// breaking — gone on the next screen update, over the form's Send (rounds
// AC/AD, owner "C", 2026-12-06)
function locationReload() {
  if (steppedAside()) return; // "Use here" is the person's own choice
  HoodSession.noteQuietReload(tabStorage(), sessionStamp);
  reloadKeepingTrip();
}

function showSessionMoved() {
  if (document.getElementById("session-moved")) return;
  const el = document.createElement("div");
  el.id = "session-moved";
  el.style.cssText =
    "position:fixed;inset:0;z-index:9999;display:flex;flex-direction:column;" +
    "align-items:center;justify-content:center;gap:16px;padding:24px;text-align:center;" +
    "background:rgba(17,17,17,.94);color:#fff;font:16px system-ui,sans-serif";
  const msg = document.createElement("div");
  msg.textContent = t("{brand} was opened on another device");
  const btn = document.createElement("button");
  btn.id = "btn-use-here";
  btn.textContent = t("Use here");
  btn.style.cssText =
    "padding:12px 28px;border:0;border-radius:999px;background:var(--accent);" +
    "color:var(--accent-text);font-weight:700;font-size:16px;cursor:pointer";
  // a fresh page reconnects on purpose and becomes the newest session
  btn.addEventListener("click", () => location.reload());
  el.append(msg, btn);
  document.body.appendChild(el);
}

// ===== A chat ended, kept (owner, 2026-12-16/17 — "B") =====
// Ended by the other person — End chat, a block either way, someone away,
// an account gone or banned, a restart — it stays, read-only, so it can be
// reported: a ROW OF ITS OWN in the list, never merged into a new chat with
// them (owner, 2026-12-17: rounds 11–13 kept finding what merging broke).
// Its last line says how (HoodBrowse.endedLine), the box greyed, End chat
// becomes Remove (this phone only, that row). A new chat with them is a
// row of its own beside it. Ended by your own End chat: gone at once — with
// every ended row of theirs (owner, 2026-12-17: "she wants it all gone").
// Kept ENDED_CHAT_KEEP_MS from its LAST message (the server's time).
const KEEP_S = ENDED_CHAT_KEEP_MS / 1000;
const serverNowS = () => (Date.now() + chatSkew) / 1000;
const lastTsOf = (msgs) => (msgs.length ? msgs[msgs.length - 1].ts : -Infinity);
const stillKept = (msgs) => lastTsOf(msgs) + KEEP_S > serverNowS();
const withAt = (m) => ({ ...m, at: HoodChatList.localAt(m.ts, chatSkew) });

// an ended chat's row: its own key in `chats` (the person's live chat is
// keyed by the person) — the same object for the same ended chat (`k`: its
// last message's id, HoodChatStore), so a reload keeps it on screen. Its
// name and photo: the person's now; nothing else of theirs is its (a
// request, a place on the map, a ride)
const endedRows = new Map();
const isEndedRow = (p) => !!p && p.endedKey != null;
function endedRow(peerId, k, name) {
  const id = `${peerId}_${k}`;
  let row = endedRows.get(id);
  if (!row) {
    const given = nameOf(name) || "";
    row = {
      kind: "person",
      id: peerId,
      endedKey: k,
      pos: null,
      chatClosed: true,
      get name() {
        const p = realPeersById.get(peerId);
        return (p && p.name && p.name !== "…" ? p.name : given) || "…";
      },
      set name(_) {},
      get photo() {
        const p = realPeersById.get(peerId);
        return p ? p.photo : null;
      },
      set photo(_) {},
    };
    endedRows.set(id, row);
  }
  return row;
}
// the person an ended row is with (Report, Block: theirs — never the row's)
const liveOf = (p) => (isEndedRow(p) ? ensurePeer({ id: p.id, name: p.name }) : p);
// their ended rows here, newest first
const endedRowsOf = (peerId) =>
  [...chats.keys()].filter((p) => isEndedRow(p) && p.id === peerId).sort((a, b) => b.endedKey - a.endedKey);

// the chat's messages the server sent (an id each), here and kept on this
// phone — one list, the newest CHAT_KEEP
function endedMsgs(peer, c) {
  const kept = HoodChatStore.read(storageOrNull(), state.realUser.id, peer.id).msgs;
  // (a chat not loaded yet holds what came live meanwhile — real
  // messages, marked: kept with it — round 14)
  const here = c.msgs.filter((m) => m.id != null);
  return HoodChatStore.merge(here, kept, 0, CHAT_KEEP).map(withAt);
}
// theirs past this phone's read mark (a chat whose own count isn't here)
function unreadByMarks(peerId, msgs) {
  const mark = (HoodReadStore.read(storageOrNull(), state.realUser.id) || {})[peerId];
  return msgs.filter((m) => !m.mine && (!mark || HoodReadStore.newer(m, mark))).length;
}
// an ended chat kept here (HoodChatStore.readEnded's), in the list: its
// row. Its unread not known (ended while away, -1): theirs past this
// phone's read mark — kept so
function showEnded(e) {
  // (a row kept only on this page holding this copy's last message: the
  // same chat — storage was full when it ended, an older copy of it made
  // ended since (a reconnect's prune). The page's row is the whole of it:
  // that one, never a second; the older copy gone — round 18)
  const here = endedRowsOf(e.peer).find((r) => chats.get(r).onlyHere && chats.get(r).msgs.some((m) => m.id === e.key));
  if (here) {
    const c = chats.get(here);
    if (here.endedKey === e.key) {
      c.onlyHere = false;
      HoodChatStore.updateEnded(storageOrNull(), state.realUser.id, e.peer, e.key, { why: c.ended.why });
    } else HoodChatStore.forgetEnded(storageOrNull(), state.realUser.id, e.peer, e.key);
    return here;
  }
  const row = endedRow(e.peer, e.key, e.name);
  if (chats.has(row)) return row;
  const msgs = e.msgs.map(withAt);
  let unread = e.unread;
  if (unread < 0) {
    unread = unreadByMarks(e.peer, msgs);
    HoodChatStore.updateEnded(storageOrNull(), state.realUser.id, e.peer, e.key, { unread });
  }
  const last = msgs[msgs.length - 1];
  chats.set(row, {
    msgs,
    unread: Math.min(unread, msgs.filter((m) => !m.mine).length),
    replyIdx: 0,
    server: false,
    lastAt: last ? last.at : e.at,
    emptyAt: e.at,
    draft: "",
    loaded: true,
    summary: null,
    since: null,
    ended: { at: e.at, why: e.why },
  });
  return row;
}
// the live chat with `peer` ended here — `msgs` (an id each, at least one)
// kept as an ended row of its own; the chat on screen stays on screen, as
// that row. → the row
function endHere(peer, c, why, msgs, isOpen) {
  // (a chat not loaded here: its count was the server's — what it drops
  // with the chat isn't here; theirs past the read mark instead: round 11)
  const unread = c.loaded === false ? unreadByMarks(peer.id, msgs) : Math.min(c.unread || 0, msgs.filter((m) => !m.mine).length);
  const at = Date.now();
  // (on screen: where you were reading — drawn again at the newest it lost
  // the place and the "New messages" line: round 14)
  const reading = isOpen && c.loaded !== false ? readingPlace() : null;
  // (closed by the server — what a send failing afterwards needs to know)
  peer.chatClosed = true;
  chats.delete(peer);
  // (storage blocked: on this page all the same — known by its last message)
  const stored = HoodChatStore.end(storageOrNull(), state.realUser.id, peer.id, msgs, at, why, keptName(peer.name), unread, CHAT_KEEP);
  const k = stored ?? msgs[msgs.length - 1].id;
  const row = endedRow(peer.id, k, peer.name);
  // (unsent text: never a draft of a chat that can't be written in — it
  // held off updates for 14 days: round 11. On screen it stays, greyed)
  chats.set(row, { msgs, unread, replyIdx: 0, server: false, lastAt: c.lastAt, lastId: c.lastId, emptyAt: c.emptyAt, draft: "", loaded: true, summary: null, since: null, ended: { at, why }, place: c.place, onlyHere: stored == null });
  if (state.chatPeer === peer) state.chatPeer = row;
  // ("Tap again to end" armed for the live chat: never a Remove of the row)
  if (endArmed === peer) disarmEndChat();
  // (their other rows as this phone keeps them now — its budget took their
  // oldest messages: HoodChatStore.ENDED_MESSAGES; not kept — storage
  // blocked or full: the budget here, on this page)
  syncEndedRows(peer.id, row, stored != null);
  if (isOpen) {
    if (document.activeElement === $("chat-input")) $("chat-input").blur();
    chatLineMsg = reading && reading.lineId != null ? msgs.find((m) => m.id === reading.lineId) || null : null;
    renderChat();
    if (reading && !reading.stuck) backToReadingPlace(reading, msgs);
  }
  return row;
}
// a chat not here (a page not loaded yet) ended: what this phone kept of
// it, an ended row — its unread counted by the read marks
function endKeptCopy(peerId, why, name) {
  if (DEMO) return;
  const s = storageOrNull();
  const k = HoodChatStore.read(s, state.realUser.id, peerId);
  const key = HoodChatStore.end(s, state.realUser.id, peerId, k.msgs, Date.now(), why, keptName(name) || k.name, -1, CHAT_KEEP);
  const e = key == null ? null : HoodChatStore.readEnded(s, state.realUser.id, peerId, key);
  if (e) syncEndedRows(peerId, showEnded(e), true);
}
// their ended rows as this phone keeps them after a new one (owner,
// 2026-12-18: at most HoodChatStore.ENDED_MESSAGES of a person's, their
// oldest messages gone first — a row only when it's empty; round 15: the
// list showed what storage no longer had). `fresh`: the row just made —
// kept as it is. `stored`: its copy written — the rows as storage has them;
// not (storage blocked or full — round 16: a row only on this page
// vanished, and the budget held nowhere): the same budget, here. The row
// on screen trimmed: drawn again where you were reading; gone: the list
function syncEndedRows(peerId, fresh, stored) {
  const s = storageOrNull();
  if (DEMO) return;
  const shown = isEndedRow(state.chatPeer) && !$("chat").classList.contains("hidden") && state.chatView !== "list" ? state.chatPeer : null;
  const trim = (row, msgs) => {
    const c = chats.get(row);
    if (!msgs.length) return forgetEndedRow(row);
    if (msgs.length >= c.msgs.length) return;
    const reading = row === shown ? readingPlace() : null;
    c.msgs = msgs;
    c.unread = Math.min(c.unread, c.msgs.filter((m) => !m.mine).length);
    if (row !== shown) return;
    // (the "New messages" line's message trimmed away: above the first of
    // theirs left, as a dropped one — round 17)
    if (reading && reading.lineId != null) chatLineMsg = c.msgs.find((m) => m.id === reading.lineId) || (c.unread > 0 ? c.msgs.find((m) => !m.mine) || null : null);
    renderChat();
    if (reading && !reading.stuck) backToReadingPlace(reading, c.msgs);
  };
  // (a row kept only on this page — storage full or blocked when it ended:
  // never read back from storage as gone — round 17)
  if (stored && s) {
    endedRowsOf(peerId).forEach((row) => {
      if (row === fresh || chats.get(row).onlyHere) return;
      const e = HoodChatStore.readEnded(s, state.realUser.id, peerId, row.endedKey);
      trim(row, e ? e.msgs.map(withAt) : []);
    });
  }
  {
    // (the budget here too — storage's leaves out what only this page has:
    // oldest first, their oldest messages go)
    const rows = endedRowsOf(peerId).reverse();
    let over = rows.reduce((n, row) => n + chats.get(row).msgs.length, 0) - HoodChatStore.ENDED_MESSAGES;
    for (const row of rows) {
      if (over <= 0 || row === fresh) break;
      const msgs = chats.get(row).msgs;
      const cut = Math.min(over, msgs.length);
      over -= cut;
      trim(row, msgs.slice(cut));
    }
  }
  if (shown && !chats.has(shown)) {
    state.chatView = "list";
    renderChat();
  }
}
// a reload: the ended chats kept here, back in the list (the server has
// none of them) — the ones past their time gone
function restoreEnded() {
  if (DEMO) return;
  const kept = HoodChatStore.kept(storageOrNull(), state.realUser.id, serverNowS(), KEEP_S);
  kept.forEach(showEnded);
  // (round 19: read back whole, with a row kept only on this page — the
  // person's budget here too, as at an end)
  new Set(kept.map((e) => e.peer)).forEach((peerId) => {
    if (endedRowsOf(peerId).some((r) => chats.get(r).onlyHere)) syncEndedRows(peerId, null, false);
  });
}
// an ended row gone — here and on this phone
function forgetEndedRow(row) {
  chats.delete(row);
  if (!DEMO) HoodChatStore.forgetEnded(storageOrNull(), state.realUser.id, row.id, row.endedKey);
  if (state.chatPeer === row) state.chatPeer = null;
  if (endArmed === row) disarmEndChat();
}
// past its time — from its last message: gone (opening the list, closing
// the chat)
function dropExpiredEnded() {
  chats.forEach((c, p) => {
    if (c.ended && !stillKept(c.msgs)) forgetEndedRow(p);
  });
}
// how their ended rows ended, said again — your block ("You blocked"), or
// your unblock (not so now: the neutral line — round 11) — here and kept
function endedWhyNow(peerId, why, onlyIf = null) {
  endedRowsOf(peerId).forEach((row) => {
    const c = chats.get(row);
    if (c.ended.why === why || (onlyIf && c.ended.why !== onlyIf)) return;
    c.ended.why = why;
    if (!DEMO) HoodChatStore.updateEnded(storageOrNull(), state.realUser.id, row.id, row.endedKey, { why });
  });
}
// Remove (an ended row, tapped twice): gone from this phone — the list
// after it, as your End chat; nothing left: closed
function removeEnded(row) {
  forgetEndedRow(row);
  if (document.activeElement === $("chat-input")) $("chat-input").blur();
  state.chatPeer = null;
  if (chats.size) {
    state.chatView = "list";
    renderChat();
  } else closeChat();
  refreshControls();
}
// an ended chat's lines: how it ended, and — if it can be — until when it
// can be reported (its last message + ENDED_CHAT_KEEP_MS; only messages
// with the server's mark can go: none — nothing promised)
// the ended line with the name in its own <bdi> — a name ending in
// punctuation ("Sam Jr.") flipped it across an Arabic sentence: round 12
function endedLineNodes(why, name) {
  const mark = "\u0001";
  const [before, after = ""] = HoodBrowse.endedLine(why, mark).split(mark);
  const bdi = document.createElement("bdi");
  bdi.textContent = name;
  return [before, bdi, after];
}
function endedNote(peer, why, msgs, gone = false) {
  const el = document.createElement("div");
  el.className = "chat-ended-note";
  const line = document.createElement("p");
  line.append(...endedLineNodes(why, peer.name || ""));
  el.append(line);
  if (!gone && msgs.some((m) => m.tag != null) && stillKept(msgs)) {
    const until = document.createElement("p");
    until.className = "muted";
    until.textContent = t("You can report it until {date} — then it's deleted.", { date: tripDay(HoodChatList.localAt(lastTsOf(msgs) + KEEP_S, chatSkew)) });
    el.append(until);
  }
  return el;
}

// ===== Rehydration =====
// the server deleted a conversation (the other person has been gone past
// grace) — or a chat's opening found it gone (loadChat): cleared here too,
// instead of leaving a chat that can't be used. `peer` may be unknown (a
// person — an ended row is never closed: only its Remove takes it)
function closeChatWith(peer, endedBy = null) {
  // on screen: their chat itself — not the list you went back to from it
  // (that closed the whole list, other chats and all — owner, 2026-11-07)
  const isOpen = !!peer && state.chatPeer === peer && !$("chat").classList.contains("hidden") && state.chatView !== "list";
  // a request's form (or its picking) for them ends with their chat —
  // End chat, Block, closed by the server (app-state review, 2026-12-04:
  // the picking stayed armed, the next map tap reopened a form whose Send
  // did nothing)
  if (reqForm && reqForm.peer === peer) endRequestForm();
  // your End chat: everything with them gone — their ended rows too (owner,
  // 2026-12-17: "she wants it all gone"); your block: theirs say so now
  if (peer && endedBy === "me") {
    // (one of them on screen — ended on another device: the list after it)
    if (isEndedRow(state.chatPeer) && state.chatPeer.id === peer.id) state.chatView = "list";
    endedRowsOf(peer.id).forEach(forgetEndedRow);
    if (!DEMO) HoodChatStore.forgetPeer(storageOrNull(), state.realUser.id, peer.id);
  }
  if (peer && endedBy === "blocked") endedWhyNow(peer.id, "blocked");
  const had = !!peer && chats.get(peer);
  // its messages the server sent (an id each) — on screen and kept here
  const keptMsgs = had && !DEMO ? endedMsgs(peer, had) : [];
  const a = HoodBrowse.chatClosedActions({
    hasChat: !!had,
    isOpen,
    name: peer ? peer.name : "",
    endedBy,
    others: chats.size - (had ? 1 : 0),
    messages: keptMsgs.length > 0,
  });
  const made = a.keep ? endHere(peer, had, a.keep, keptMsgs, isOpen) : null;
  if (a.remove) {
    chats.delete(peer);
    // (the demo keeps nothing — and has no signed-in person)
    if (!DEMO) HoodChatStore.forget(storageOrNull(), state.realUser.id, peer.id);
    // closed by the server — what a send failing afterwards needs to know
    // (a chat missing after a reload isn't closed: unsay)
    peer.chatClosed = true;
  }
  if (a.toList) {
    // you ended it (End chat, Block): the list (HoodBrowse.chatClosedActions)
    if (document.activeElement === $("chat-input")) $("chat-input").blur();
    state.chatPeer = null;
    state.chatView = "list";
    renderChat();
  } else if (a.close) {
    state.chatPeer = null;
    closeChat();
  } else if (!$("chat").classList.contains("hidden") && state.chatView === "list") {
    // the list: drawn again — or, nothing left in it, closed (not an empty
    // "Chats" panel; a reload does the same — softReload)
    if (chats.size) renderChat();
    else closeChat();
  } else if (endedBy === "blocked" && !!peer && isEndedRow(state.chatPeer) && state.chatPeer !== made && state.chatPeer.id === peer.id && chatOnScreen(state.chatPeer)) {
    // (an ended row of theirs on screen: your block changes its line — drawn
    // again where you were reading; nothing else changes it: round 15 —
    // every close of theirs sent you to the newest)
    redrawKeepingPlace();
  }
  if (a.banner) transientBanner(a.banner);
  refreshControls();
}

// a message from the server, as this app keeps it (a reload, and a chat's
// messages when it's opened)
function fromServer(m) {
  return {
    text: m.text,
    mine: m.from === state.realUser.id,
    at: HoodChatList.localAt(m.ts, chatSkew),
    // the server's time and id: what "read up to" compares (HoodReadStore)
    ts: m.ts,
    id: m.id,
    // the server's mark: a report sends it (Hoodride.ChatTag)
    tag: m.tag,
  };
}

// ===== The history on this phone (store and forward, 4b — owner, 2026-11-30) =====
// The server keeps a message only until this phone has it; each chat's
// history is kept here (HoodChatStore): its newest CHAT_KEEP, gone when the
// chat ends, at sign-out and at account deletion. What waited on the server
// is kept here FIRST, then confirmed ("got") — the server's copy goes only
// then, so nothing is lost to a connection that looked open.

// what this phone kept of the chat with `peer` and what waited for it
// (`waiting`, as fromServer gives) — one list, oldest first, the newest
// CHAT_KEEP; nothing kept from before `since` (an ended chat's)
function withKept(peer, waiting, since) {
  const kept = DEMO ? [] : HoodChatStore.read(storageOrNull(), state.realUser.id, peer.id).msgs;
  return HoodChatStore.merge(kept, waiting, since, CHAT_KEEP).map((m) => ({ ...m, at: HoodChatList.localAt(m.ts, chatSkew) }));
}

// the chat's messages, kept on this phone as they are now — with what's
// kept when the chat began on the server (`since`); one made on this phone
// (since null) is new: nothing kept before is its
function keepHistory(peer, c) {
  if (DEMO || !c || c.loaded === false || c.ended) return;
  const s = storageOrNull();
  const kept = c.since == null ? [] : HoodChatStore.read(s, state.realUser.id, peer.id).msgs;
  const since = c.since ?? 0;
  // (the name too: an ended chat shown after a reload by it — round 11)
  HoodChatStore.save(s, state.realUser.id, peer.id, since, HoodChatStore.merge(c.msgs, kept, since, CHAT_KEEP), CHAT_KEEP, keptName(peer.name));
}

// your message, answered "sent" after a reload rebuilt its chat: back among
// the chat's messages by its id (once), the list and the screen redrawn — a
// chat not loaded here has it in what this phone keeps, for its loading
function putBackSent(peer, c, m) {
  if (DEMO || c.msgs.some((x) => x.id === m.id)) return;
  if (c.loaded === false) {
    const s = storageOrNull();
    const k = HoodChatStore.read(s, state.realUser.id, peer.id);
    HoodChatStore.save(s, state.realUser.id, peer.id, k.since, HoodChatStore.merge(k.msgs, [m], k.since, CHAT_KEEP), CHAT_KEEP, keptName(peer.name));
    return;
  }
  // (on screen: drawn again where you were reading — renderChat alone went
  // to the newest, every unread message above taken as read unseen: review
  // of 4b, round 4 — as a reload keeps it, softReload)
  const reading = chatOnScreen(peer) ? readingPlace() : null;
  const i = c.msgs.findIndex((x) => x.id != null && x.id > m.id);
  if (i < 0) c.msgs.push(m);
  else c.msgs.splice(i, 0, m);
  keepChat(c);
  settleLast(c);
  if (!reading) return chatListShown() && renderChat();
  renderChat();
  if (!reading.stuck) backToReadingPlace(reading, c.msgs);
  backToUnread();
}

// a page's chat already here, not loaded yet: its preview and its partner's
// messages for the list — from what waits and what's kept
function summaryOf(peer, c) {
  if (!Array.isArray(c.messages)) return { last: c.last || null, theirs: c.theirs || [] };
  const all = withKept(peer, c.messages.map(fromServer), Number.isFinite(c.since) ? c.since : 0);
  const last = all[all.length - 1];
  return {
    last: last ? { id: last.id, ts: last.ts, mine: last.mine, preview: last.text } : null,
    theirs: all.filter((m) => !m.mine).map((m) => ({ id: m.id, ts: m.ts })),
  };
}

// a reload's answer names every chat the server has with me: its page in
// full, the rest by their ids (`rest`) — what this phone kept of any other
// goes: it ended while the phone was away. At most CHATS_KEPT chats' copies
// anyway (the newest)
const CHATS_KEPT = 300;
function pruneKept(st) {
  if (DEMO || !Array.isArray(st.rest)) return;
  const ids = [
    ...(st.conversations || []).map((c) => c.peer && c.peer.id),
    ...st.rest.map((r) => Array.isArray(r) && r[0]),
    // (and any chat here now: begun since the answer was made — an ended
    // row is no chat the server has)
    ...[...chats.keys()].filter((p) => !isEndedRow(p)).map((p) => p.id),
  ].filter((id) => Number.isSafeInteger(id));
  const s = storageOrNull();
  // (one the server no longer has: kept as ended — owner, 2026-12-16; one
  // begun again while away: what's before its start, the earlier chat —
  // 2026-12-17)
  const sinceOf = new Map();
  (st.conversations || []).forEach((c) => c.peer && Number.isFinite(c.since) && sinceOf.set(c.peer.id, c.since));
  st.rest.forEach((r) => Array.isArray(r) && Number.isFinite(r[1]) && sinceOf.set(r[0], r[1]));
  HoodChatStore.prune(s, state.realUser.id, new Set(ids), Date.now(), sinceOf);
  HoodChatStore.trim(s, state.realUser.id, CHATS_KEPT);
}

// the unread in each chat past the pages loaded, `rest` ([peer, since,
// waiting ids] — the server's): what this phone kept of it past its read
// mark (from where the chat began), and what still waits on the server
// that isn't kept here — each message once, never past what a chat keeps
function restUnread(rest) {
  const out = {};
  if (DEMO || !Array.isArray(rest)) return out;
  const s = storageOrNull();
  const note = HoodReadStore.read(s, state.realUser.id) || {};
  for (const r of rest) {
    if (!Array.isArray(r) || !Number.isSafeInteger(r[0]) || !Array.isArray(r[2])) continue;
    const [peer, since, waiting] = r;
    const mark = note[peer];
    const kept = HoodChatStore.merge(HoodChatStore.read(s, state.realUser.id, peer).msgs, [], Number.isFinite(since) ? since : 0, CHAT_KEEP).filter((m) => !m.mine);
    const keptIds = new Set(kept.map((m) => m.id));
    const unread = new Set(kept.filter((m) => !mark || HoodReadStore.newer(m, mark)).map((m) => m.id));
    waiting.forEach((id) => Number.isSafeInteger(id) && !keptIds.has(id) && unread.add(id));
    if (unread.size) out[peer] = Math.min(unread.size, CHAT_KEEP);
  }
  return out;
}

// "got": these messages of `peerId`'s are on this phone — the server's
// copies go. Batched (a reload brings every chat's at once, a busy chat a
// stream): one push for many chats — one each spent the account's event
// burst — at most GOT_CHATS chats of GOT_MAX ids each (the server's own
// caps); refused (the events budget spent) or unanswered, tried again a
// while later (HoodSync.spreadBackoff). Offline it waits — and the reload
// the reconnect makes brings what still waits
const GOT_BATCH_MS = 250;
const GOT_MAX = CHAT_KEEP;
const GOT_CHATS = 30;
const GOT_RETRY_MS = 2000;
const GOT_RETRY_MAX_MS = 60000;
const gotWaiting = new Map();
let gotTimer = null;
let gotTries = 0;
function confirmGot(peerId, msgs) {
  if (DEMO) return;
  const ids = msgs.filter((m) => !m.mine && m.id != null).map((m) => m.id);
  if (!ids.length) return;
  if (!gotWaiting.has(peerId)) gotWaiting.set(peerId, new Set());
  ids.forEach((id) => gotWaiting.get(peerId).add(id));
  scheduleGot(GOT_BATCH_MS);
}
function scheduleGot(ms) {
  if (gotTimer) return;
  gotTimer = setTimeout(sendGot, ms);
}
// the user channel (re)joined: back on the line — what waits goes at once,
// not after a backoff built up while offline (every try timed out): the
// server kept those messages meanwhile, the sender's waiting box filled,
// and she was told "hasn't received your earlier messages yet" though he
// had them on screen (sign-in review round 6, 2026-12-06). Refused again
// after this: the backoff starts over from its first step
function gotRejoined() {
  gotTries = 0;
  clearTimeout(gotTimer);
  gotTimer = null;
  if (gotWaiting.size) scheduleGot(GOT_BATCH_MS);
}
function sendGot() {
  gotTimer = null;
  if (!userChannel || !gotWaiting.size) return;
  const batch = [];
  for (const [peerId, set] of gotWaiting) {
    if (batch.length === GOT_CHATS) break;
    const ids = [...set].slice(0, GOT_MAX);
    ids.forEach((id) => set.delete(id));
    if (!set.size) gotWaiting.delete(peerId);
    batch.push({ peer: peerId, ids });
  }
  // (more than one push holds: the rest next)
  if (gotWaiting.size) scheduleGot(GOT_BATCH_MS);
  const again = () => {
    batch.forEach(({ peer, ids }) => {
      if (!gotWaiting.has(peer)) gotWaiting.set(peer, new Set());
      ids.forEach((id) => gotWaiting.get(peer).add(id));
    });
    gotTries++;
    // (the "next batch" timer first: the backoff rode it otherwise — ~4 a
    // second with more than 30 chats waiting — round 5, 2026-12-06)
    clearTimeout(gotTimer);
    gotTimer = null;
    scheduleGot(HoodSync.spreadBackoff(gotTries, GOT_RETRY_MS, GOT_RETRY_MAX_MS));
  };
  userChannel
    .push("got", { chats: batch })
    .receive("ok", () => (gotTries = 0))
    // (refused for good — "invalid": nothing to send again; "try_again": the
    // server couldn't check the sign-in just now — round 1, 2026-12-06)
    .receive("error", (e) => e && (e.reason === "rate_limited" || e.reason === "try_again") && again())
    .receive("timeout", again);
}

// a chat's place in the list: its last message's time and id — else, not
// opened since a reload, its summary's last message — else when it began
function settleLast(c) {
  const last = c.msgs[c.msgs.length - 1];
  const s = c.summary && c.summary.last;
  // (a request's note put back by a reload, older than the summary's last
  // message: that message is the chat's last — restoreRequestNote)
  if (last && !(last.behind && s)) {
    c.lastAt = last.at;
    c.lastId = last.id ?? null;
  } else if (s) {
    c.lastAt = HoodChatList.localAt(s.ts, chatSkew);
    c.lastId = s.id;
  } else {
    c.lastAt = c.emptyAt;
    c.lastId = null;
  }
}

// the chat list's last row while there are older chats: "Loading…", or
// after a failure "tap to try again"; fetches the next page in view
function olderChatsRow() {
  const row = document.createElement("div");
  row.className = "chat-more muted";
  row.textContent = olderFailed ? t("Couldn't load older chats — tap to try again") : t("Loading older chats…");
  row.addEventListener("click", () => loadOlderChats());
  if (olderSeen) olderSeen.disconnect();
  if (!olderFailed && "IntersectionObserver" in window) {
    olderSeen = new IntersectionObserver(
      (seen) => {
        if (seen.some((e) => e.isIntersecting)) loadOlderChats();
      },
      { root: $("chat-messages"), rootMargin: "200px" }
    );
    olderSeen.observe(row);
  }
  return row;
}

// one chat from the server (/api/state, or a page of /api/chats)
function applyConversation(c) {
  const peer = ensurePeer(c.peer);
  const chat = chatFor(peer);
  chat.server = true;
  chat.emptyAt = HoodChatList.localAt(c.last_activity, chatSkew);
  if (Array.isArray(c.messages)) {
    // what waited for me there (store and forward, 4b), put together with
    // what this phone kept of it — kept, then confirmed ("got")
    const waiting = c.messages.map(fromServer);
    chat.since = Number.isFinite(c.since) ? c.since : 0;
    chat.msgs = withKept(peer, waiting, chat.since);
    chat.loaded = true;
    chat.summary = null;
    keepHistory(peer, chat);
    confirmGot(peer.id, waiting);
  } else {
    // a summary (light reload): its messages come when it's opened
    // (loadChat); meanwhile what arrives is held in msgs, not drawn
    chat.msgs = [];
    chat.loaded = false;
    chat.summary = { last: c.last || null, theirs: c.theirs || [] };
  }
  // its place in the list: the last message's time and server id (which
  // of two same-second chats is newer)
  settleLast(chat);
  // (an older page of chats may come while their request waits: its
  // picked place kept — rememberOwnSpot)
  if (c.peer_spot) rememberOwnSpot(peer, c.peer_spot);
}

// the chat the last /api/state asked for in full (open_peer)
let askedOpenId = null;

// the chat list's next page (owner, 2026-11-14): fetched when its last row
// comes into view; one at a time
// a chat ENDED while a page is on its way (chat_closed): the page, answered
// before, brought it back — the chat, or its unread into the 💬 count
// (review of the block journeys, 2026-11-20)
let endedWhileLoading = null;
// counts the list's restarts (resetMirror): a page asked for before one
// isn't the new list's next — its cursor can be the same (page 1 unchanged),
// and it brought back a chat that ended while away (review, 2026-11-20)
let listEpoch = 0;

async function loadOlderChats() {
  if (DEMO || !chatsMore || olderLoading) return;
  olderLoading = true;
  olderFailed = false;
  const cursor = chatsMore;
  const epoch = listEpoch;
  const ended = new Set();
  endedWhileLoading = ended;
  try {
    const res = await apiFetch("/api/chats?before=" + encodeURIComponent(cursor));
    if (!res.ok) throw new Error(`chats ${res.status}`);
    const body = await res.json();
    // a reload meanwhile started the list again: this page is not its next
    // — dropped (and the list drawn again below, as always: returning here
    // left "Loading older chats…" stuck — its row was drawn while this load
    // still ran, so its watcher's first look was ignored)
    if (chatsMore === cursor && listEpoch === epoch) {
      // a chat already HERE is never touched by a page — news since, the one
      // on screen, one opened from a card (olderChat): its messages are its
      // own (loadChat); the page only says the server has it. Replacing it
      // emptied one opened from a card — a live message lost — or left it
      // "Loading…" with Send doing nothing (review, 2026-11-20)
      (body.conversations || []).forEach((c) => {
        if (c.peer && ended.has(c.peer.id)) return;
        const known = c.peer && realPeersById.get(c.peer.id);
        if (known && chats.has(known)) {
          const here = chats.get(known);
          here.server = true;
          // (the server has it: not a new one — a "none" later means it ended)
          here.maybeNew = false;
          // one not loaded yet (opened from a card, its load slow or failed):
          // the page's preview and time for the list — its messages untouched
          if (here.loaded === false) {
            if (!(here.summary && here.summary.last)) {
              here.summary = summaryOf(known, c);
              // the summary's own messages now count its unread (applyReadState):
              // the count it took over (olderChat) counted them AGAIN — twice
              // (review, 2026-11-20)
              here.restUnread = 0;
            }
            if (typeof c.last_activity === "number") here.emptyAt = HoodChatList.localAt(c.last_activity, chatSkew);
            // a request's note put back before this page came: behind the
            // page's newer last message, if it is (as restoreRequestNote —
            // the note took the chat's time and line: review, 2026-11-24)
            const sl = here.summary && here.summary.last;
            if (sl) here.msgs.forEach((m) => (m.restored || (m.id == null && m.afterId !== undefined)) && (m.behind = isBehind(m, sl)));
            settleLast(here);
          }
        } else applyConversation(c);
      });
      chatsMore = typeof body.more === "string" ? body.more : null;
      // …and its unread isn't counted apart again: a chat here counts its own
      // (one opened from a card took it over — a page fetched after still
      // carried it: counted twice; review, 2026-11-20)
      const rest = restUnread(body.rest);
      ended.forEach((id) => delete rest[id]);
      for (const k of Object.keys(rest)) {
        const here = realPeersById.get(Number(k));
        if (here && chats.has(here)) delete rest[k];
      }
      setUnreadRest(rest);
      applyReadState();
    }
  } catch (_) {
    // (only for the list it was asked for: a reload since started a new one
    // — it said "Couldn't load older chats" for that; review, 2026-11-20)
    if (listEpoch === epoch) olderFailed = true;
  } finally {
    olderLoading = false;
    if (endedWhileLoading === ended) endedWhileLoading = null;
  }
  if (!$("chat").classList.contains("hidden") && state.chatView === "list") renderChat();
  refreshControls();
}

let rideKnown = null;
// this load switched a driver to rider for approvals (hydrate): the reload
// then never says "tap GO ONLINE" — only that line dropped; the rest of
// what was lost said ("Your ride ended" was wiped with it: round 55)
let switchedForApprovals = false;
function hydrate(st) {
  switchedForApprovals = false;
  // (the ride this phone already knew — round SF review; cleared by a soft
  // reload's resetMirror just before: what it noted — round SG)
  const rideBefore = state.ride ? (state.ride.status !== "requested" ? state.ride.id : null) : rideKnown;
  rideKnown = null;
  loadStoredSpot();
  // the mode last picked on this device (HoodModeStore) — the server's
  // state below (a ride, an online shift, riders waiting) overrides it.
  // The mode only: a driver comes back OFFLINE unless the server says
  // they're on the map.
  const savedMode = HoodModeStore.read(storageOrNull(), state.realUser.id);
  if (savedMode && !state.ride) state.mode = savedMode;
  // where driving stands with approvals on (absent: none) — a saved driver
  // mode not approved (yet, or any more) comes back as a rider
  state.drive = st.drive || null;
  state.reportsOff = st.reports_off === true;
  // (never mid-ride: a ride goes on as it is — the owner's "never cut a
  // ride"; the server checks again when it ends. Review round 1: a driver
  // reloading mid-ride was made a rider, the sheet over the ride)
  // (…nor while the server still has her on the map: its state stands —
  // her next update's "not_approved" switches her, the sheet then; never
  // the sheet over an online driver: round 19)
  if (state.mode === "driver" && !driveApproved() && !st.ride && !st.on_map) {
    // (approvals turned on while she drove — the server took her off the
    // map: a rider now, told why, never "tap GO ONLINE" — journey
    // adminapprove; the save follows the switch, as a tap's does)
    state.mode = "rider";
    HoodModeStore.save(storageOrNull(), state.realUser.id, "rider");
    switchedForApprovals = true;
    // (the line redrawn as a rider's — a message up keeps its time: never
    // a blank over "Your ride ended" or her ✋'s line: round 55)
    queueMicrotask(() => {
      refreshSituation();
      openDriveSheet();
    });
  }
  if (state.mode === "driver" && state.myCar === undefined) loadMyCar();
  // message times are the server's; this phone's clock may be off
  chatSkew = HoodChatList.skew(st.now, Date.now());
  (st.conversations || []).forEach(applyConversation);
  // the chat list in pages (owner, 2026-11-14): where the next page starts
  // (loadOlderChats), and the unread in the chats not loaded yet — the 💬
  // badge counts them too
  chatsMore = typeof st.more === "string" ? st.more : null;
  setUnreadRest(restUnread(st.rest));
  // (every chat the server has now: this page and the rest — the copies of
  // any other go, they ended while this phone was away)
  pruneKept(st);
  // (…and the ended ones kept here, back: owner, 2026-12-16)
  restoreEnded();
  applyReadState();

  (st.pending_requests || []).forEach((r) => {
    const peer = ensurePeer(r.rider);
    peer.reqDetails = r.details || null;
    // (the pickup's block when they gave one: the distance is to it)
    // — "where she was" (her own spot) keeps its real age; a place she
    // picked doesn't age (review, 2026-12-04: hours old read as just now)
    rememberPickup(peer, r.details, r.spot);
    peer.pending = true;
    peer.declinedHere = null;
    peer.declining = false;
    peer.pendingReq = typeof r.req === "number" ? r.req : null;
    peer.reqAt = typeof r.ts === "number" ? HoodChatList.localAt(r.ts, chatSkew) : Date.now();
    // a pending request implies a driver context
    state.mode = "driver";
    restoreRequestNote(peer, typeof r.ts === "number" ? HoodChatList.localAt(r.ts, chatSkew) : Date.now(), peer.pendingReq, "after_id" in r ? r.after_id : undefined, r.answered === true);
  });
  pruneSeenReqs((st.pending_requests || []).map((r) => ({ id: r.rider.id, req: r.req })));

  if (st.open_request) {
    const peer = ensurePeer(st.open_request.driver);
    // (a form opened meanwhile — a Send that timed out had landed after
    // all: its Send would do nothing, with no word — round S4 review)
    endRequestForm();
    state.ride = { peer, status: "requested" };
    // asking for a ride is a rider's (whatever mode was saved)
    state.mode = "rider";
  }

  if (st.ride) {
    const peer = ensurePeer(st.ride.peer);
    // as a live start (startRealRide): the form and its draft end with a
    // ride — one started while this phone was away came back here, the
    // draft kept, and pre-filled the next request (round C4 review)
    endRequestForm();
    reqDraft = null;
    rideTakesTheMap(peer, st.ride.role);
    state.mode = st.ride.role === "driver" ? "driver" : "rider";
    state.ride = {
      peer,
      status: st.ride.arrived ? "arrived" : "connected",
      id: st.ride.id,
      role: st.ride.role,
      trip: st.ride.trip || null,
    };
    // (its trip: written at its start — kept as it was, filled in if not)
    noteTrip(tripFields(peer, st.ride.role));
    if (st.ride.pin) applyRemotePin(st.ride.pin);
    joinRideChannel();
  }

  // a reload RESUMES live map presence instead of orphaning it:
  // your ✋ stays yours, your shift stays on duty
  // (…a ✋ through a request too, as live: the server keeps it — forgotten,
  // a decline after left "✋ Need a ride" on her button while every driver
  // still saw her ✋: final review, 2026-11-26, handrequest)
  if (st.hand && (!state.ride || state.ride.status === "requested")) {
    state.handRaised = true;
    state.mode = "rider"; // a ✋ is a rider's (it may be from another device)
    refreshSituation();
  }

  if (st.on_map && !state.ride) {
    state.mode = "driver";
    state.online = true;
    requestWakeLock();
    refreshSituation();
    // Due at once: the first good reading sends (never before one — no fix,
    // nothing sent: HoodSendFilter.gpsAllows). Nothing went while the
    // connection was down (pushDriverUpdate), so after a reconnect the
    // server's row is as old as the outage — a heartbeat more could take it
    // past 3 min and off the map as frozen (final review, 2026-11-19). (It
    // used to be SEEDED, not sent: every page's first join reloads anyway,
    // so the seed never outlived it — one rule now.)
    lastGeoSent = null;
  }

  // (a ride NEW to this phone, or a driver now: a saved place's picking ends
  // as at a live start or the Drive switch — round SE review; not the same
  // ride or request again: every reconnect threw her out — round SF)
  if (state.ride && state.ride.status !== "requested" && state.ride.id !== rideBefore) placePickForRide();
  if (state.mode === "driver") {
    endPlacesForDriver();
    // (new Terms held for that place: now — round SF review)
    if (reloadAfterCarForm && !termsReloadHeld()) reloadKeepingTrip();
  }

  // the re-read left you offline (the car taken off the map while the
  // connection was down): a question about going online goes with it —
  // asked at the next Go online (review, 2026-12-03)
  if (!state.online) dropPhoneAsk();

  refreshControls();
  hydrated = true;
  // the first reading came before this (its search couldn't know you were
  // looking): looked now, as it would have — unless you've moved the map
  // yourself or a search is under way (findnearestdriving journey)
  const early = firstBeforeHydrate;
  firstBeforeHydrate = null;
  if (early && HoodNearby.lookingFor(state) && !movedByYou && !nearLooking) findNearest(early);
  checkRoleAgreement();
  if (reloadWhenHydrated) {
    reloadWhenHydrated = false;
    softReload();
  }
}

// ===== Geo subscriptions =====
// Which cells to watch is decided by viewport.js (HoodViewport) — pure
// functions shared with the Node test suite (test_js/viewport.test.mjs).

function screenRect() {
  const b = map.getBounds();
  return { n: b.getNorth(), s: b.getSouth(), e: b.getEast(), w: b.getWest() };
}

// THE MARGIN (padded rectangle, hysteresis): we WATCH every cell touching a
// rectangle about one cell wider than the screen on each side, and remember
// that rectangle. A later map move whose screen still lies inside it (same
// zoom) needs NO recompute at all: any cell touching the screen also touches
// a rectangle containing the screen, so it is already watched — true by the
// definition of "overlaps", no hex geometry assumed. Same pattern as geOps
// ("a bounding box bigger than what the user sees", resend only when the view
// leaves it), Leaflet keepBuffer, OpenLayers renderBuffer.
// The rect comparison is exact only because the map is flat and north-up
// (maxPitch 0, rotation disabled in initMap) — revisit if that changes.
// Resizes and phone rotation fire moveend, so a wider screen is re-checked.
let plannedArea = null; // {rect, zoom} the current wish was computed for

function screenInsidePlan() {
  if (!plannedArea || map.getZoom() !== plannedArea.zoom) return false;
  return HoodViewport.rectContains(plannedArea.rect, screenRect());
}

function syncGeoSubscriptions() {
  if (!worldChannel) return;

  // mid-ride the browse layer is torn down entirely — the only people who
  // matter are on the ride channel, so no cell subscriptions, no traffic
  if (state.ride && ["connected", "arrived"].includes(state.ride.status)) {
    plannedArea = null;
    setWanted(new Set(), new Set());
    return;
  }

  // an offline driver sees nothing on the map, so asks for nothing (the
  // server would only send what the app then hides)
  if (state.mode === "driver" && !state.online) {
    plannedArea = null;
    setWanted(new Set(), new Set());
    return;
  }

  // a pure pan inside the watched area: everything visible is already watched
  if (screenInsidePlan()) return;

  // the ladder (markers → agg7 → agg5 → floor), one budget at every level
  const plan = HoodViewport.planWatch(
    h3,
    screenRect(),
    [H3_RES, ...AGG_RESES],
    MAX_WATCHED_CELLS
  );
  if (plan) {
    plannedArea = { rect: plan.rect, zoom: map.getZoom() };
    zoomedOutWarned = false;
    if (plan.res === H3_RES) setWanted(plan.cells, new Set());
    else setWanted(new Set(), plan.cells);
    return;
  }

  // below even the coarsest rung — the floor
  plannedArea = null;
  setWanted(new Set(), new Set());
  if (!zoomedOutWarned) {
    zoomedOutWarned = true;
    transientBanner(t("Zoom in to see who's around"));
  }
}

// ===== world sync: rules in sync.js (HoodSync); this is only the glue =====
let aggRedrawQueued = false;
const worldSync = HoodSync.createWorldSync({
  push: (event, payload) => worldChannel.push(event, payload),
  setTimeout: (fn, ms) => setTimeout(fn, ms),
  clearTimeout: (id) => clearTimeout(id),
  random: Math.random,
  // a cell left the wish: its markers / counts go now (no more updates come)
  onDropGeo: (cell) => {
    [...realEntries.entries()].forEach(([id, e]) => {
      if (e.type !== "ridepeer" && e.cell === cell) dropEntry(id);
    });
    renderRealMarkers();
  },
  // drops arrive with the server's reply (after it let the cells go), not
  // when the wish changes: redraw then — once for the whole batch — or the
  // last count hexes stay painted over the markers after zooming in
  onDropAgg: (cell) => {
    aggData.delete(cell);
    if (aggRedrawQueued) return;
    aggRedrawQueued = true;
    queueMicrotask(() => {
      aggRedrawQueued = false;
      renderAggLayer();
    });
  },
  onSnapshot: ({ geo, agg }) => {
    // a snapshot is the whole truth for its cell: drop what it doesn't list
    // (the ghost fix — see browse.js), then add or refresh what it does
    HoodBrowse.staleInSnapshot(realEntries, geo).forEach((id) => dropEntry(id));
    // (after this snapshot's own drops — dated to the loss — and its cars)
    queueMicrotask(caughtUp);
    geo.forEach((s) => {
      (s.drivers || []).forEach((d) => upsertBrowseEntry(d, "driver"));
      (s.hands || []).forEach((h) => upsertBrowseEntry(h, "hand"));
    });
    renderRealMarkers();
    agg.forEach((counts) => aggData.set(counts.cell, counts));
    if (agg.length) renderAggLayer();
  },
});

function setWanted(geo, agg) {
  worldSync.setWanted(geo, agg);
  // (only what the view wants now is drawn: redrawn as the wish changes)
  renderMarkersSoon();
  renderAggSoon();
}

// an update for a cell we no longer want (e.g. still in flight from before
// the server processed our latest sync) must not create a ghost marker
function wantsDriverAt(d) {
  return worldSync.wantsGeo(d.cell);
}

// one browse entry gone (its marker is its pile's: redrawn by the caller)
function dropEntry(id) {
  const e = realEntries.get(id);
  if (!e) return;
  if (e.marker) e.marker.remove();
  realEntries.delete(id);
  // a car shown till now: gone NOW — not at the next redraw, which waits for
  // a screen frame (none in a background tab: the age counted from when you
  // came back — review, 2026-11-24) — and at its block NOW (it may have
  // moved since its last draw, unseen: review). Shown, or showable and not
  // drawn: a car that moved cells in a background tab came back in its new
  // cell, never drawn; a car in a cell the view left but the server still
  // sends — its distance read live meanwhile, and now goes on from its
  // latest block, not jump back to where it left the view (review)
  if (e.type === "driver" && (drawnCars.has(id) || carsKnown()))
    carGone(id, e.peer.pos, e.peer, lastKnownAt());
}

function joinWorldChannel() {
  worldChannel = socket.channel("world");
  // every cell event arrives multiplexed on this one channel; payloads
  // carry (or imply via lat/lng) their cell, so the handlers are global
  // live updates change the data at once and draw on the next screen frame
  // (HoodMapFrame): one redraw however many arrive. A server "batch" feeds
  // its items, in order, to these same handlers.
  // (who's where: HoodBrowse.mapMessageAction — an update elsewhere takes
  // the stale entry off; a "left" only where the app has them)
  const applyMapMessage = (kind, msg, type, wanted) => {
    const act = HoodBrowse.mapMessageAction(realEntries.get(msg.id), kind, msg, type, wanted);
    if (act === "keep") return;
    if (act === "upsert") upsertBrowseEntry(msg, type, { render: false });
    else removeBrowseEntry(msg.id, type, { render: false });
    renderMarkersSoon();
  };
  const mapHandlers = {
    driver_update: (d) => applyMapMessage("update", d, "driver", wantsDriverAt(d)),
    driver_left: (d) => applyMapMessage("left", d, "driver", true),
    hand_update: (h) => applyMapMessage("update", h, "hand", worldSync.wantsGeo(h.cell)),
    hand_left: (h) => applyMapMessage("left", h, "hand", true),
    agg_update: (p) => {
      if (!worldSync.wantsAgg(p.cell)) return;
      aggData.set(p.cell, p);
      renderAggSoon();
    },
  };
  for (const [event, handle] of Object.entries(mapHandlers)) worldChannel.on(event, handle);
  worldChannel.on("batch", ({ items }) => HoodMapFrame.unbatch(items, mapHandlers));
  // the server's role for us changed (it already dropped the old layer)
  worldChannel.on("role", ({ role }) => onServerRole(role));
  worldChannel.onClose(() => worldSync.onLeft());
  // (a connection that died silently — no close, a heartbeat timeout
  // replacing it — never reaches socket.onClose: Phoenix drops a late close
  // event. Its channels are always errored, so the loss is noted here too,
  // or a car found gone at the reconnect reads "just left" — review,
  // 2026-11-25, laststall. A channel crash on a live connection only dates
  // drops to the last message until the catch-up: harmless)
  worldChannel.onError(() => {
    connectionLost();
    worldSync.onLeft();
  });
  // runs on the first join AND every automatic rejoin; the reply says
  // which role the server holds us in
  worldChannel.join().receive("ok", (reply) => {
    onJoinedIn();
    // a tab left open across a deploy: its code can't read the new messages
    if (reply && HoodBrowse.versionMismatch(reply.v, PROTOCOL)) showUpdateAvailable();
    if (reply && reply.build) serverBuild = reply.build;
    // the tab's stamp (as the user join's reply): kept even if that one is lost
    if (reply && reply.stamp) sessionStamp = reply.stamp;
    checkForUpdate();
    if (map && state.worldSpawned) syncGeoSubscriptions();
    if (reply && reply.role) onServerRole(reply.role, { rejoin: true });
    worldSync.onJoined();
  }).receive("error", (e) => {
    if (signedOutReply(e)) onJoinSignedOut();
    else if (sessionMovedReply(e)) onSessionMoved();
    else if (HoodSync.busyNotice(e)) onServerBusy(HoodSync.busyNotice(e));
  });
}

// The SERVER decides what we receive, from what we are (viewer → cars,
// online driver → hands, mid-ride → nothing). When that changes, the layer
// we no longer receive must go: its *_left events will never come, so
// anything kept would be a ghost. Then ask again with the same wish — the
// server subscribes the new layer only when asked.
let serverRole = null;
function onServerRole(role, { rejoin = false } = {}) {
  const changed = role !== serverRole;
  serverRole = role;
  if (changed) {
    const keep = role === "viewer" ? "driver" : role === "driver" ? "hand" : null;
    [...realEntries.entries()].forEach(([id, e]) => {
      if (e.type !== "ridepeer" && e.type !== keep) dropEntry(id);
    });
    renderRealMarkers();
    // a card or list for a layer we no longer receive would point at ghosts
    closeMapOverlays();
    // counts carry one side per role: start the tier afresh
    aggData.clear();
    renderAggLayer();
    if (!rejoin) worldSync.resync();
  }
  checkRoleAgreement();
}

// Our "go offline" can be dropped (fire-and-forget under the rate limit):
// the server still sees a car we think is parked. Say it again. Only once
// hydrated — before that the app doesn't yet know it's resuming a shift.
// (The reverse — we're on duty, the server says viewer — is just the first
// GPS fix not sent yet: nothing to fix.)
let hydrated = false;
// the first location reading, when it came before hydrate (onReading)
let firstBeforeHydrate = null;
let reloadWhenHydrated = false; // the user channel joined before the first hydrate
let liveNews = 0; // live news received (HoodRehydrate.countsAsLive)
let reloading = false; // one softReload at a time…
let reloadAgain = false; // …and one more if another join asked meanwhile
// a reload that FAILED (no answer, 5xx, 429) is tried again with the
// reconnect backoff — it used to wait for the next rejoin, which a live
// connection may not have for hours
let reloadFailures = 0;
let reloadRetry = null;

// A RECONNECT IS A RELOAD. The server is the truth and the app its mirror,
// so after any reconnect the app rebuilds the mirror exactly as a page load
// does: clear it, then hydrate from fresh /api/state. (A rejoin used to
// re-sync only the map: after a server restart the app still showed a
// raised ✋ no driver could see, and a request waited forever.) Cleared
// first because hydrate only ADDS what the server has — it never removes
// what the server lost. The map, its position, the socket and the map sync
// stay as they are (the world channel resyncs itself). A short wifi blip
// loses nothing, and messages sent meanwhile now appear; after a restart
// the user is told what was lost (HoodRehydrate).
// her cancel wish (endRide): said "Request cancelled" yet? Only on the
// server's word — the cancel's ok, or "cancel_done"
let cancelIntent = null;
// the driver a Request ride went to whose answer never came (its push
// timed out): the next reload counts him as asked (softReload)
let askingPeer = null;
async function softReload() {
  if (DEMO || !hydrated) return;
  clearTimeout(reloadRetry);
  reloadRetry = null;
  if (reloading) {
    reloadAgain = true;
    return;
  }
  reloading = true;
  let st;
  try {
    // a snapshot that live news overtook while it was fetched is taken
    // again (HoodRehydrate.freshState): applying an older one would wipe
    // what that news already showed — e.g. a ride that just started
    st = await HoodRehydrate.freshState({
      // the same verdict as opening the app (HoodBoot.classify): a failure
      // is a failure, never "signed out"
      fetchState: async () => {
        // the chat list (light reload); the chat on screen comes in full, so
        // it stays where you were reading (asked again on each try)
        // (an ended row: no chat the server has — never asked for)
        const onScreen = !$("chat").classList.contains("hidden") && state.chatView === "msgs" && !isEndedRow(state.chatPeer) && state.chatPeer;
        // (remembered: only the chat ASKED for can be judged ended by the answer)
        askedOpenId = onScreen ? onScreen.id : null;
        const res = await apiFetch("/api/state?chats=list" + (onScreen ? `&open_peer=${encodeURIComponent(onScreen.id)}` : ""));
        const body = await res.json().catch(() => null);
        const verdict = HoodBoot.classify({ status: res.status, body });
        if (verdict === "retry") throw new Error(`state ${res.status}`);
        return verdict === "in" ? body : { user: null };
      },
      liveCount: () => liveNews,
    });
  } catch (_) {
    st = null;
  }
  reloading = false;
  if (reloadAgain) {
    reloadAgain = false;
    return softReload();
  }
  if (!st) {
    // failed: again after the reconnect backoff (a rejoin meanwhile runs it sooner)
    reloadRetry = setTimeout(softReload, HoodSync.reconnectBackoff(++reloadFailures));
    return;
  }
  reloadFailures = 0;
  if (!st.user) return; // logged out meanwhile: the socket's refusal handles it
  // banned or waiting for approval meanwhile: the page again, to its screen —
  // that answer holds no app to draw (round 13)
  // (as refusedReload: a tab stepped aside reloads nothing; a delete under
  // way decides — its answer reloads after: rounds 30–31)
  if (st.banned || st.approval) return answerReload();

  const before = HoodRehydrate.summarize(state);
  // the driver this phone had asked (or was asking: its answer may be lost)
  const asked = (state.ride && state.ride.status === "requested" && state.ride.peer) || askingPeer;
  // (the server HAD it — not a Send whose answer never came: the server may
  // never have had that one, and its form is what she typed — round S4)
  const knewOf = state.ride && state.ride.status === "requested" ? state.ride.peer : null;
  askingPeer = null;
  // (an ended row open: its own — restored from this phone, the same row)
  const openRow = !$("chat").classList.contains("hidden") && isEndedRow(state.chatPeer) ? state.chatPeer : null;
  const openChatPeerId = !$("chat").classList.contains("hidden") && state.chatPeer && !openRow ? state.chatPeer.id : null;
  // a chat on screen: where you were reading it — drawing it again sent you
  // to the newest, the "New messages" line and ↓ gone (owner, 2026-11-08)
  const reading = (openChatPeerId || openRow) && state.chatView !== "list" ? readingPlace() : null;
  // …if it was drawn: one still loading has no reading place to keep
  const wasLoaded = !!openChatPeerId && !!chats.get(state.chatPeer) && chats.get(state.chatPeer).loaded !== false;
  // …and whether it was a real chat (the server's, or with a message of its
  // own) — a new one nothing was sent in yet stays open through a reload
  const openNow = openChatPeerId && chats.get(state.chatPeer);
  const openWasReal = !!openNow && (openNow.server || openNow.msgs.some((m) => m.id != null));
  const openCardPeerId = !$("peer-card").classList.contains("hidden") && state.cardPeer ? state.cardPeer.id : null;
  // (a pile is remembered only while its list shows; the panel open with no
  // chat in it is the list)
  const openPileKey = state.pileKey;
  const pileScroll = openPileKey ? $("pile-list").scrollTop : 0; // (its place: below)
  const panelOpen = !$("chat").classList.contains("hidden");
  // what the server doesn't hold: the drafts, and the not-yet-written chats
  // while the window is open (HoodChatList.carried)
  const carried = HoodChatList.carried(
    [...chats].filter(([p]) => !isEndedRow(p)).map(([p, c]) => ({ id: p.id, server: c.server, msgs: c.msgs, draft: c.draft })),
    !$("chat").classList.contains("hidden")
  );
  // where you were in chats you'd left (keepPlace): by the server's id, to
  // the chats made afresh — a phone locked a minute reconnects, and every
  // kept place was lost (review, 2026-11-20)
  // (an ended row's: kept on its own row — the same object after the reload)
  const places = [...chats]
    .filter(([p, c]) => !isEndedRow(p) && c.place && c.place.id != null)
    .map(([p, c]) => ({ id: p.id, place: { msg: null, offset: 0, id: c.place.id, idOffset: c.place.idOffset } }));
  // 📍 Meet here tapped, the map tap not yet: the server doesn't know
  const armedRide = state.pinArmed && state.ride ? state.ride.id : null;
  resetMirror();
  hydrate(st);
  // The request this phone knew of is gone: answered while it was away — a
  // whole ride (request → ride → end, none of it seen), or a decline, or a
  // request that ended. The server keeps no ride history to tell them apart (owner,
  // 2026-11-25), so his car's block from when she asked is dropped either
  // way: a blank distance, not where he was before a ride. His car on the
  // map fills it in again. (A ride under way now: hydrate's rideTakesTheMap)
  // …and the form she sent him goes too: it came back pre-filled with a
  // trip that may already be over (round R4 review, 2026-12-05) — unless
  // she cancelled it herself: her Cancel's answer slow, the push timed out
  // and this reload found it gone — her trip kept, as with a quick answer
  // (round AH4 review, 2026-12-06)
  if (asked && !(state.ride && state.ride.peer && state.ride.peer.id === asked.id)) {
    forgetLastSeen(asked);
    const herCancel = !!cancelIntent && cancelIntent.peer.id === asked.id;
    if (knewOf === asked && !herCancel) reqDraft = null;
  }
  // (a chat not among the first page's: its place waits for it — applied
  // when it's opened; review, 2026-11-20)
  places.forEach(({ id, place }) => {
    const p = realPeersById.get(id);
    if (p && chats.has(p)) chats.get(p).place = place;
    else placesWaiting.set(id, place);
  });
  // (an older chat's draft: its chat made as one not loaded yet — not an
  // empty shell, which a page never fills: its history was gone — olderChat;
  // review, 2026-11-20)
  carried.forEach(({ id, draft }) => {
    const p = realPeersById.get(id);
    if (p) {
      // (never into an ended chat: round 12)
      const oc = olderChat(p, false);
      if (!oc.ended) oc.draft = draft;
    }
  });
  // …so it stays armed, if it's still that ride: a reload in between left
  // "Tap the map where you want to meet" on screen, and the tap did nothing
  // (owner, 2026-11-07). (Still yours to pin: only a connected or arrived
  // ride's rider has Meet here, and a ride that ends is gone)
  if (armedRide && state.ride && state.ride.id === armedRide) state.pinArmed = true;

  // what's gone since, said as a fact — "your ride request ended", "your
  // ride ended": never WHY (a decline, her own cancel or block, a ride, a
  // restart — a snapshot can't tell, and the guesses kept being wrong:
  // owner, 2026-11-26)
  let lostKinds = HoodRehydrate.lost(before, HoodRehydrate.summarize(state));
  if (switchedForApprovals) lostKinds = lostKinds.filter((k) => k !== "shift");
  const msg = HoodRehydrate.lostBanner(lostKinds);
  // a message on screen keeps it (it restores the banner itself when it
  // ends): this runs right after start-up connects, and wiped e.g. the
  // "Couldn't refresh automatically" note (Chrome check, 2026-10-29)
  refreshSituation();
  if (msg) transientBanner(msg);
  // (never "Request cancelled" from here: the request gone from a snapshot
  // doesn't say how — a decline, an Accept at work holding it, a ride; it
  // said so falsely twice — rounds 18–19, cancelguess. Only the server's
  // word says it: the cancel's ok, or "cancel_done")

  // the chat that was open comes back — one the server has, or a new one
  // nothing was sent in yet (the server decides at Send whether they can
  // be messaged); if it's the one on screen (not the list), it's read
  const reopen = openChatPeerId && realPeersById.get(openChatPeerId);
  // …unless it was a real chat and the server no longer has it: it ended
  // while we were away — closed, with a line that gives no reason (we can't
  // know it: owner, 2026-11-15). It used to come back EMPTY, unexplained
  // (only judged so when it was ON SCREEN — asked for by name: fetchState's
  // open_peer — or every page of chats is here: with the list showing, one
  // from a later page is simply not among page 1's. It said "Chat with …
  // ended" for a chat still there; review, 2026-11-20)
  // (and only the chat ASKED for: one opened while the answer was on its
  // way wasn't asked — closed as "ended" though it was there; review of the
  // older chats, 2026-11-20)
  const judged = chatsMore === null || (state.chatView !== "list" && askedOpenId === (reopen && reopen.id));
  // (that chat's row — its last message one it had: never an older ended row of theirs)
  const goneRow = reopen && openWasReal && !chats.has(reopen) && judged && state.chatView !== "list" ? endedRowsOf(reopen.id).find((r) => openNow.msgs.some((m) => m.id === r.endedKey)) || null : null;
  if (goneRow) {
    // (on screen, found gone — kept to report, as an ended row: it stays on
    // screen as that row, its line saying so, where you were reading — as a
    // live end does: round 14)
    state.chatPeer = goneRow;
    if (reading && reading.lineId != null) chatLineMsg = chatFor(goneRow).msgs.find((m) => m.id === reading.lineId) || null;
    renderChat();
    if (reading && !reading.stuck) backToReadingPlace(reading, chatFor(goneRow).msgs);
    readSeenSoon();
  } else if (reopen && openWasReal && !chats.has(reopen) && judged) {
    state.chatPeer = null;
    // the list showing (‹ from that chat): the list stays, the other chats in
    // it — not the whole panel closed (as closeChatWith: owner, 2026-11-07;
    // review, 2026-11-20)
    if (state.chatView === "list" && chats.size > 0) renderChat();
    else closeChat();
    transientBanner(t("Chat with {name} ended", { name: reopen.name }));
  } else if (reopen && !chats.has(reopen) && state.chatView === "list") {
    // the list showing, that chat on a later page: it comes with its page
    state.chatPeer = null;
    renderChat();
  } else if (reopen && !chats.has(reopen) && openWasReal) {
    // on screen, not asked for: its messages fetched now — a chat really
    // gone says so then (loadChat's "none")
    olderChat(reopen, true);
    openChat(reopen);
  } else if (reopen && state.chatView !== "list" && !(wasLoaded && chatFor(reopen).loaded)) {
    // on screen but not drawn before (it was still loading), or back only as
    // a summary: opened as a tap opens it — "Loading…", then the line and
    // read (or at once, if the reload brought it in full)
    openChat(reopen);
  } else if (reopen) {
    state.chatPeer = reopen;
    // read only if it's the one ON SCREEN: with the list showing (‹ from
    // that chat) its news was marked read unseen — no unread, and saved as
    // read (owner, 2026-11-07)
    // (as seen: readSeen, once it's drawn and placed — owner, 2026-11-20)
    if (state.chatView !== "list") readSeenSoon();
    // the "New messages" line: above the same message (the reload rebuilt
    // them all — the same server id)
    if (reading && reading.lineId != null) chatLineMsg = chatFor(reopen).msgs.find((m) => m.id === reading.lineId) || null;
    renderChat();
    // scrolled up reading: back where you were — what came in meantime
    // counts on ↓ (at the newest: it stays there, as renderChat leaves it)
    if (reading && !reading.stuck) backToReadingPlace(reading, chatFor(reopen).msgs);
    // (at the bottom — or put there, the place not found: only this phone's
    // notes from the top of the screen down, which a reload drops — what
    // came while it was down, at its line, not read unseen as scrolled past:
    // backToUnread, which does nothing unless at the bottom with unread)
    if (state.chatView !== "list") backToUnread();
    // (always someone the app knows: the open chat holds them — peerInUse)
  } else if (openRow && chats.has(openRow)) {
    // an ended row on screen: the same row, back where you were reading it
    // (restoreEnded made it again from this phone)
    state.chatPeer = openRow;
    if (reading && reading.lineId != null) chatLineMsg = chatFor(openRow).msgs.find((m) => m.id === reading.lineId) || null;
    renderChat();
    if (state.chatView !== "list") {
      if (reading && !reading.stuck) backToReadingPlace(reading, chatFor(openRow).msgs);
      readSeenSoon();
    }
  } else if (openRow && state.chatView !== "list") {
    // (gone meanwhile — past its time: the list, or closed)
    state.chatView = "list";
    if (chats.size) renderChat();
  } else if (panelOpen) {
    // the chat list, opened from 💬 Chat before any chat was: drawn again
    // from what the reload brought — it showed the old rows (no new
    // message, no unread) though the 💬 button counted it (owner, 2026-11-07)
    renderChat();
  }
  // the list with nothing left in it (everyone you talked to has gone) —
  // however it was opened, from 💬 Chat or ‹ from a chat: closed, as 💬 Chat
  // does, not an empty "Chats" panel (owner, 2026-11-07)
  // (a chat on screen is never empty here: drawing it keeps it)
  if (!$("chat").classList.contains("hidden") && chats.size === 0) closeChat();
  syncGeoSubscriptions();
  refreshControls();
  refreshWorldMarkers();
  // the card that was open comes back too, if they're still on the map
  // (this runs right after start-up connects: it closed silently, so a tap
  // in the first seconds lost its card — 2026-11-04)
  const cardBack = openCardPeerId && realPeersById.get(openCardPeerId);
  if (cardBack && realEntries.has(openCardPeerId)) openPeerCard(cardBack);
  // …and the list of who's in one block, if that pile's still there: it
  // closed under your finger (owner, 2026-11-07). (Gone, or down to one:
  // openPileSheet refuses)
  if (openPileKey) openPileSheet(openPileKey, { again: false });
  // …where you were in it: a long list (a busy block) went back to the top
  // under your finger (owner, 2026-11-08)
  if (state.pileKey) $("pile-list").scrollTop = pileScroll;
}

// everything hydrate rebuilds, back to a fresh page's state (the map, the
// peer objects behind map markers, and the socket are kept)
function resetMirror() {
  // (ended rows kept only on this page — storage full or blocked when they
  // ended: nothing brings them back, so they stay — round 17)
  const onlyHere = [...chats].filter(([k, c]) => isEndedRow(k) && c.onlyHere);
  chats.clear();
  onlyHere.forEach(([k, c]) => chats.set(k, c));
  // (a page of older chats asked for before this is not the new list's)
  listEpoch++;
  // (and the chat list's pages: hydrate sets them again)
  chatsMore = null;
  setUnreadRest(null);
  state.chatPeer = null;
  realPeersById.forEach((p) => {
    p.pending = false;
    p.pin = null;
    p.posExact = false;
    p.posRx = null;
  });
  // an open card or pile list would point at the old mirror
  closeMapOverlays();

  // the ride's channel: kept aside, not left — the snapshot just read is
  // applied in this same turn (softReload: resetMirror(); hydrate(st)); the
  // same ride there takes it back (joinRideChannel). Left, an End ride tapped
  // while it was still joining went with it: just after a reload, the tap
  // did nothing (journey ridejoin, 2026-12-03). Anything else: left, once
  // this turn is over
  if (rideChannel) {
    const kept = rideChannel;
    keptRideChannel = kept;
    rideChannel = null;
    queueMicrotask(() => {
      if (keptRideChannel === kept) keptRideChannel = null;
      if (rideChannel !== kept) kept.leave();
    });
  }
  if (state.ride && state.ride.peer) {
    const entry = realEntries.get(state.ride.peer.id);
    if (entry && entry.type === "ridepeer") {
      entry.marker.remove();
      realEntries.delete(state.ride.peer.id);
    }
  }
  // (the ride this phone knew, for hydrate just after: a soft reload clears
  // it first — a reconnect in a ride threw her out of a place's pin: SG)
  rideKnown = state.ride && state.ride.status !== "requested" ? state.ride.id : null;
  state.ride = null;
  state.pinArmed = false;
  state.pinPos = null;
  if (pinMarker) {
    pinMarker.remove();
    pinMarker = null;
  }

  state.handRaised = false;
  clearTimeout(handPingTimer);
  // hydrate puts the shift back if the server still has the car
  state.online = false;
}
function checkRoleAgreement() {
  if (!hydrated || DEMO) return;
  if (serverRole === "driver" && !(state.mode === "driver" && state.online) && !state.ride) {
    pushDriverOffline();
  }
}

function ensureAggLayers() {
  if (map.getSource("agg-src")) return true;
  if (!map.isStyleLoaded()) {
    map.once("idle", renderAggLayer);
    return false;
  }
  map.addSource("agg-src", {
    type: "geojson",
    data: { type: "FeatureCollection", features: [] },
  });
  map.addLayer({
    id: "agg-fill",
    type: "fill",
    source: "agg-src",
    paint: {
      "fill-color": accent(),
      "fill-opacity": ["interpolate", ["linear"], ["get", "total"], 1, 0.15, 8, 0.45],
    },
  });
  map.addLayer({
    id: "agg-line",
    type: "line",
    source: "agg-src",
    paint: { "line-color": accent(), "line-width": 1.5, "line-opacity": 0.8 },
  });
  // labels go on a POINT source — polygons get tile-clipped and would render
  // one label per fragment (duplicate numbers, worst on the biggest hexes)
  map.addSource("agg-label-src", {
    type: "geojson",
    data: { type: "FeatureCollection", features: [] },
  });
  map.addLayer({
    id: "agg-label",
    type: "symbol",
    source: "agg-label-src",
    layout: {
      "text-field": ["get", "label"],
      "text-size": 16,
      "text-font": ["Noto Sans Bold"],
      "text-allow-overlap": true,
    },
    paint: {
      "text-color": accentText(),
      "text-halo-color": accent(),
      "text-halo-width": 2,
    },
  });
  // tap a hex → dive toward it (back down the ladder)
  map.on("click", "agg-fill", (e) => {
    if (state.pickArmed) return;
    map.easeTo({ center: e.lngLat, zoom: map.getZoom() + 2.5 });
  });
  // (made while she picks a place — zooming out for a far destination:
  // hidden as the picker hides them, 2026-12-05)
  if (state.pickArmed) for (const id of ["agg-fill", "agg-line", "agg-label"]) map.setLayoutProperty(id, "visibility", "none");
  return true;
}

function renderAggLayer() {
  if (!map || !ensureAggLayers()) return;
  const hexes = [];
  const labels = [];
  aggData.forEach((p, cell) => {
    // same visibility rules as the marker tier, at altitude:
    // riders see supply, on-duty drivers see demand, offline drivers see nothing
    const count =
      state.mode === "rider" ? p.drivers || 0 : state.online ? p.hands || 0 : 0;
    if (count <= 0) return; // a hex never renders a zero — or an impossible negative
    // a hex the view no longer wants (its counts kept while the server
    // holds it): not drawn — never count hexes over the markers of a view
    // zoomed in meanwhile
    if (!DEMO && !worldSync.wantedAggHas(cell)) return;
    hexes.push({
      type: "Feature",
      geometry: { type: "Polygon", coordinates: [h3.cellToBoundary(cell, true)] },
      properties: { total: count },
    });
    const [lat, lng] = h3.cellToLatLng(cell);
    labels.push({
      type: "Feature",
      geometry: { type: "Point", coordinates: [lng, lat] },
      properties: { label: String(count) },
    });
  });
  map.getSource("agg-src").setData({ type: "FeatureCollection", features: hexes });
  map.getSource("agg-label-src").setData({ type: "FeatureCollection", features: labels });
}

// A car or ✋ arrives anonymous: {id, cell, spot} — drawn at its spot's
// centre (block-level), filed under its topic cell. Who it is comes on tap.
// `render: false` when the caller redraws once for a whole batch.
function upsertBrowseEntry(data, type, { render = true } = {}) {
  if (state.realUser && data.id === state.realUser.id) return;
  // mid-ride, the partner is EXACT (their ride position): a late map update
  // must change nothing of theirs — checked before anything is touched (it
  // used to set their block centre first: their marker vanished, "on the
  // way" measured from the block)
  const entry = realEntries.get(data.id);
  if (entry && entry.type === "ridepeer") return;

  const peer = ensurePeer(data);
  peer.kind = type === "driver" ? "driver" : "rider";
  const spot = data.spot || data.cell;
  const [lat, lng] = h3.cellToLatLng(spot);
  peer.pos = { lat, lng };
  peer.posExact = false; // a block centre, never someone's position

  realEntries.set(data.id, { peer, type, cell: data.cell, spot });
  if (render) renderRealMarkers();
}

function removeBrowseEntry(id, type, { render = true } = {}) {
  const entry = realEntries.get(id);
  if (entry && entry.type === type) {
    dropEntry(id);
    if (render) renderRealMarkers();
  }
}

// Tapping a car or ✋: the card opens AT ONCE; a name we don't know yet comes
// from the map channel's `reveal`, which answers only the role that sees
// that marker, and only while it's on their screen — there is no
// lookup-anyone-by-id. Message stays disabled until the name is in (a chat
// opened before it would be titled "…" for good).
function openMarkerCard(peer, type) {
  closePileSheet();
  openPeerCard(peer);
  if (!HoodBrowse.needsReveal(peer)) return;
  revealPeer(peer, (result) => {
    if (state.cardPeer !== peer) return; // the card moved on meanwhile
    if (result === "ok") {
      openPeerCard(peer);
      return;
    }
    closePeerCard();
    transientBanner(
      result === "rate_limited"
        ? t("⏳ Slow down a sec")
        : result === "timeout"
          ? t("Couldn't reach the server — try again")
          : type === "hand"
            ? t("That rider isn't looking anymore")
            : t("That driver isn't around anymore")
    );
  });
}

// done("ok" | "rate_limited" | "unavailable" | "timeout")
function revealPeer(peer, done) {
  if (!worldChannel) return done("timeout");
  worldChannel
    .push("reveal", { id: peer.id })
    .receive("ok", (u) => {
      peer.name = nameOf(u.name);
      peer.photo = u.photo;
      if ("car" in u) setCar(peer, u);
      if ("payments" in u) peer.payments = paymentsOf(u);
      done("ok");
    })
    // "busy": the database couldn't answer — the person isn't gone, so say
    // what the timeout says ("couldn't reach the server — try again")
    .receive("error", (e) =>
      done(e && e.reason === "rate_limited" ? "rate_limited" : e && e.reason === "busy" ? "timeout" : "unavailable")
    )
    .receive("timeout", () => done("timeout"));
}

function browseVisible(type) {
  if (type === "driver") return state.mode === "rider" && !state.ride;
  return state.mode === "driver" && state.online && !state.ride; // hand
}

// live map updates draw at most once per screen frame (HoodMapFrame)
const renderMarkersSoon = HoodMapFrame.createFrameRender(() => renderRealMarkers(), (f) => requestAnimationFrame(f));
const renderAggSoon = HoodMapFrame.createFrameRender(() => renderAggLayer(), (f) => requestAnimationFrame(f));

function renderRealMarkers() {
  // the ride partner: its own marker, shown only once an EXACT ride
  // position came in (a block centre would look like "they're here")
  realEntries.forEach((entry) => {
    if (entry.type !== "ridepeer") return;
    const p = entry.peer;
    if (state.ride && p.posExact && p.pos) entry.marker.setLngLat([p.pos.lng, p.pos.lat]).addTo(map);
    else entry.marker.remove();
  });

  // everyone else: one marker per pile (same type, same spot)
  // (only cells the view wants now: one it left keeps its people's data
  // while the server holds it, not their markers — never markers under
  // the count hexes of a view zoomed out meanwhile)
  const shown = new Map([...realEntries].filter(([, e]) => e.type !== "ridepeer" && browseVisible(e.type) && worldSync.wantedGeoHas(e.cell)));
  noteCarsGone(shown);
  const live = new Set();
  HoodBrowse.groupMarkers(shown).forEach((g) => {
    live.add(g.key);
    let pm = pileMarkers.get(g.key);
    if (!pm) {
      pm = makePileMarker(g);
      pileMarkers.set(g.key, pm);
    }
    pm.ids = g.ids;
    drawPile(pm);
  });
  pileMarkers.forEach((pm, key) => {
    if (!live.has(key)) {
      pm.marker.remove();
      pileMarkers.delete(key);
    }
  });
  if (state.pileKey) renderPileSheet();
  nearbyArrived();
  // the open chat's distance follows the map at once (a car gone or back —
  // not at the 30 s timer: review, 2026-11-24)
  refreshChatDistance();
}

// A car leaving the map — the driver gone offline, out of view, or hidden
// by your request or ride — keeps its last block and the moment it left:
// the chat with them still says "0.5 mi away · 3 min ago" (owner,
// 2026-11-22: it went blank). Cars only: they're public on the map; a
// rider's ✋ isn't kept (what a rider shares is the block sent with each
// message). No expiry — the age says it; forgotten with the peer.
// (`drawnCars`: the cars the last draw showed, with their blocks)
let drawnCars = new Map();
// what browseVisible last read (refreshControls redraws when it changes)
let lastSeenKey = "";
// When this phone last KNEW the map (review, 2026-11-24). Every socket
// message — Phoenix's heartbeat answers too, every 30 s — says the
// connection was live then (socketLiveAt). Two kinds of gap:
// - the SAME connection silent past the heartbeat (a frozen page: iOS
//   holds a background tab's messages and hands them over when it wakes):
//   what comes in the burst right after is old news — dated to the
//   silence's start (heldFrom, till heldUntil). Phoenix runs a channel's
//   handlers before the socket's onMessage, so the burst's FIRST message
//   sees socketLiveAt still old: lastKnownAt checks that too.
// - the connection LOST (onClose/onError): a new one brings fresh news;
//   only what the reconnect's snapshots find missing left in the gap —
//   dated to its start (lostFrom, for the catch-up's half minute).
// "Last seen" is when we last knew a car was there — not when we found out
// it wasn't (an age read "0 min ago" for a driver gone 25).
const SOCKET_SILENT_MS = 45_000;
const HELD_BURST_MS = 2_000;
let socketLiveAt = Date.now();
// the last moment we KNOW we were live: as socketLiveAt, but never moved by
// a held burst — a frozen page whose connection then dropped took the
// wake-up as its loss (review, 2026-11-25)
let provenLiveAt = socketLiveAt;
// …and once a wake's burst is over with the connection still up, its last
// message too: the page caught up then, even if nothing came after it
// before the next freeze (a glance between two short freezes: the second
// was dated to the FIRST one's start — review, 2026-11-25). Not for a
// close (connectionLost: strict)
function provenLive() {
  return Date.now() >= heldUntil ? Math.max(provenLiveAt, socketLiveAt) : provenLiveAt;
}
let heldFrom = null;
let heldUntil = 0;
let lostFrom = null;
function heldBurst(from, now) {
  heldFrom = from;
  heldUntil = now + HELD_BURST_MS;
}
// (a loss before the last one's catch-up finished: still known only till
// the first — kept)
function connectionLost() {
  // (strict: a wake's burst then a close — the connection was dead all
  // along, the burst only its backlog: dated to before the freeze)
  if (lostFrom == null) lostFrom = provenLiveAt;
}
// the catch-up done — connected, the map's snapshots in (worldSync
// settled): what's missing was dropped, dated to the loss; from here news
// is news. Not a timer: a slow catch-up dated its drops "now", a flapping
// connection kept the first loss's time for good (review, 2026-11-25)
function caughtUp() {
  if (lostFrom != null && socket && socket.isConnected() && worldSync.settled()) lostFrom = null;
}
// when news handled now was true: now, or — handled in a held burst — the
// silence's start
function lastKnownAt() {
  // (not caughtUp() here: a snapshot is handled with the map already
  // settled — its own drops would be dated "now". It runs AFTER them, and
  // after each message: below and in onMessage)
  const now = Date.now();
  let at = now;
  if (now - socketLiveAt > SOCKET_SILENT_MS) at = provenLive();
  else if (heldFrom != null && now < heldUntil) at = heldFrom;
  // (the connection down, or back but its catch-up not done: nothing known
  // since the loss — whatever drops a car then, a snapshot, a cell the
  // rejoin let go, the map torn down for a ride that started meanwhile:
  // reviews, 2026-11-25. It caps the silence's and the burst's answers too:
  // a wake's backlog then a dead connection isn't "live" — lastfrozen)
  if (lostFrom != null) at = Math.min(at, lostFrom);
  return at;
}

function noteCarsGone(shown) {
  const now = new Map();
  shown.forEach((e, id) => {
    if (e.type === "driver" && e.peer.pos) now.set(id, { peer: e.peer, lat: e.peer.pos.lat, lng: e.peer.pos.lng });
  });
  drawnCars.forEach((c, id) => {
    if (now.has(id)) return;
    const e = realEntries.get(id);
    carGone(id, e && e.type === "driver" ? e.peer.pos : null);
  });
  drawnCars = now;
}

// A ride starting takes the map (the browse layer torn down): the other
// cars you knew, kept at their LATEST block, now (else a car that moved
// while you waited kept its block from when you asked — review,
// 2026-11-25); your driver's block from before the ride, gone — he's on
// his way, his ride position is what counts (it read "1.2 mi away · 8 min
// ago" till then; a reload already cleared it)
function rideTakesTheMap(partner, role) {
  if (DEMO) return;
  if (carsKnown())
    realEntries.forEach((e, id) => {
      if (e.type === "driver" && e.peer !== partner) carGone(id, e.peer.pos, e.peer, lastKnownAt());
    });
  if (role === "rider") forgetLastSeen(partner);
}

// their car's last block from before a ride with them: gone — and none
// older than now taken again (a snapshot dropping their stale entry later)
function forgetLastSeen(peer) {
  peer.lastSeen = null;
  peer.lastSeenFloor = Date.now();
  drawnCars.delete(peer.id);
}

// a rider's app still gets the cars: browsing, or waiting on a request
// (hidden then, still sent — the map stays subscribed till a ride starts)
function carsKnown() {
  return state.mode === "rider" && (!state.ride || state.ride.status === "requested");
}
// (at: by default when this phone last knew the map — cars hidden while
// the connection's down are as old as that, not "now": review)
function carGone(id, pos, peerGiven = null, at = lastKnownAt()) {
  const c = drawnCars.get(id);
  const peer = c ? c.peer : peerGiven;
  const where = pos || c;
  drawnCars.delete(id);
  if (!peer || !where) return;
  // (never a block from before a ride with them that we know of — a late
  // snapshot dropping their old hidden entry after the reload cleared it:
  // review, 2026-11-24)
  if (peer.lastSeenFloor != null && at < peer.lastSeenFloor) return;
  peer.lastSeen = { lat: where.lat, lng: where.lng, at };
}

function makePileMarker(g) {
  const el = document.createElement("div");
  el.className = "marker-bubble" + (g.type === "hand" ? " hand" : "");
  el.setAttribute("role", "button");
  el.tabIndex = 0;
  const pm = { el, type: g.type, ids: g.ids, key: g.key };
  const tap = (e) => {
    e.stopPropagation();
    onPileTap(pm);
  };
  el.addEventListener("click", tap);
  el.addEventListener("keydown", (e) => {
    if (e.key === "Enter" || e.key === " ") tap(e);
  });
  const [lat, lng] = h3.cellToLatLng(g.spot);
  pm.marker = new maplibregl.Marker({ element: el }).setLngLat([lng, lat]).addTo(map);
  return pm;
}

// a visible pile, not a number: up to three overlapped icons, then +N
function drawPile(pm) {
  const n = pm.ids.length;
  // its look depends on the count alone: redraw only when that changes (a
  // crowd re-rendered every pile ~14×/s — wasted work, and it swapped the
  // icons under a finger mid-click)
  if (pm.drawnN === n) return;
  pm.drawnN = n;
  const look = HoodBrowse.pileLook(n);
  const car = pm.type === "driver";
  pm.el.classList.toggle("pile", n > 1);
  pm.el.replaceChildren(
    ...Array.from({ length: look.icons }, (_, i) => {
      const s = car ? carIcon() : iconImg({ emoji: "✋", src: "hand.svg" });
      s.className = "pile-icon pile-icon-" + i;
      return s;
    })
  );
  if (look.more) {
    const m = document.createElement("span");
    m.className = "pile-more";
    m.textContent = `+${look.more}`;
    pm.el.append(m);
  }
  pm.el.setAttribute(
    "aria-label",
    pm.type === "driver" ? tn("{count} car here", "{count} cars here", n) : tn("{count} person here", "{count} people here", n)
  );
}

// A person tapped on the map, a chat (or the list) open: one panel at a
// time — the chat goes (kept, with its draft; 💬 brings it back) and their
// card shows in front, not behind it (owner, 2026-11-17: as map apps — a
// tap on the map replaces the sheet). Only a TAP: a card redrawn in place
// (a reconnect, a name arriving) leaves the chat alone
function tappedOnMap() {
  if (!$("chat").classList.contains("hidden")) closeChat();
}

function onPileTap(pm) {
  tappedOnMap();
  if (pm.ids.length === 1) {
    const e = realEntries.get(pm.ids[0]);
    if (e) openMarkerCard(e.peer, pm.type);
  } else {
    openPileSheet(pm.key);
  }
}

// ----- the pile list: who is in this block -----
// again: false — reopened by a reload, not by you (below)
function openPileSheet(key, { again = true } = {}) {
  // only a pile of two or more has a list: one person is their card (a
  // tap opens it), none is nothing — refused here, whoever asks (owner,
  // 2026-11-07: an empty sheet otherwise)
  const pm = pileMarkers.get(key);
  if (!pm || pm.ids.length < 2) return;
  closePeerCard();
  // an explicit open asks again for anyone refused before — a reload's
  // reopen doesn't: on a flaky connection every reload asked again, each
  // ask spending a name lookup (owner, 2026-11-07)
  if (again)
    pm.ids.forEach((id) => {
      const e = realEntries.get(id);
      if (e) e.peer.revealGone = false;
    });
  state.pileKey = key;
  renderPileSheet();
  $("pile-sheet").classList.remove("hidden");
}

function closePileSheet() {
  state.pileKey = null;
  pileRowsOnScreen.clear();
  $("pile-sheet").classList.add("hidden");
}

// both map overlays: whenever what they point at may be gone (a ride
// starts, going offline, a mode switch, a role change, a reconnect)
function closeMapOverlays() {
  closePeerCard();
  closePileSheet();
}

function renderPileSheet() {
  const pm = pileMarkers.get(state.pileKey);
  if (!pm || pm.ids.length < 2) {
    // the pile shrank to one or dissolved: the list has nothing to choose
    closePileSheet();
    return;
  }
  const n = pm.ids.length;
  $("pile-title").textContent =
    pm.type === "driver"
      ? tn("{count} car around here", "{count} cars around here", n)
      : tn("{count} person needs a ride here", "{count} people need a ride here", n);
  const list = $("pile-list");
  list.replaceChildren();
  pileRowWatch.disconnect();
  pm.ids.forEach((id) => {
    const e = realEntries.get(id);
    if (!e) return;
    const peer = e.peer;
    const row = document.createElement("button");
    row.className = "pile-row";
    const img = document.createElement("img");
    img.className = "avatar avatar-mini";
    img.alt = "";
    img.dataset.name = peer.name || "";
    // (no photo: the app's own round picture — or the admin's car or hand,
    // in the round as the map's markers: styles.css .avatar-icon)
    const own = ownFor(pm.type === "driver" ? "car" : "hand") ? null : pm.type === "driver" ? appIcon("car") : appIcon("hand");
    if (!peer.photo && own) watchOwnPicture(img);
    img.src = peer.photo || own || (pm.type === "driver" ? "car-avatar.png" : "hand-avatar.svg");
    img.classList.toggle("avatar-icon", !peer.photo && !!own);
    const name = document.createElement("span");
    name.className = "pile-name";
    name.textContent = peer.revealGone ? t("Not available") : peer.name;
    row.append(img, name);
    // a tap asks at once, ahead of the queue (openMarkerCard)
    row.addEventListener("click", () => openMarkerCard(peer, pm.type));
    row.dataset.id = id;
    list.append(row);
    pileRowWatch.observe(row);
  });
}

// The names in the list: only rows on screen, one request for the rows of
// one moment, and on "not yet" the server's exact wait (reveal_queue.js).
// Each render re-observes the rows; the observer reports each one's
// visibility, and the queue ignores names already asked for.
const pileRowsOnScreen = new Set();
const pileNames = HoodRevealQueue.create({
  send: (ids, reply) => {
    if (!worldChannel) return reply(null);
    worldChannel
      .push("reveal", { ids })
      .receive("ok", reply)
      .receive("error", () => reply(null))
      .receive("timeout", () => reply(null));
  },
  wanted: (id) => {
    const pm = state.pileKey && pileMarkers.get(state.pileKey);
    const e = realEntries.get(id);
    return !!pm && pm.ids.includes(id) && pileRowsOnScreen.has(id) && !!e &&
      HoodBrowse.needsReveal(e.peer) && !e.peer.revealGone;
  },
  onUser: (u) => {
    const e = realEntries.get(u.id);
    if (e) {
      e.peer.name = nameOf(u.name);
      e.peer.photo = u.photo;
      if ("car" in u) setCar(e.peer, u);
      if ("payments" in u) e.peer.payments = paymentsOf(u);
    }
  },
  // they're leaving; their marker goes with driver_left / hand_down
  onGone: (id) => {
    const e = realEntries.get(id);
    if (e) e.peer.revealGone = true;
  },
  onChange: () => {
    if (state.pileKey) renderPileSheet();
  },
});
const pileRowWatch = new IntersectionObserver(
  (seen) =>
    seen.forEach(({ target, isIntersecting }) => {
      const id = Number(target.dataset.id);
      if (isIntersecting) {
        pileRowsOnScreen.add(id);
        pileNames.want(id);
      } else {
        pileRowsOnScreen.delete(id);
        pileNames.drop(id);
      }
    }),
  { root: $("pile-list") }
);

$("pile-close").addEventListener("click", closePileSheet);

function ensureRidePeerEntry(peer) {
  let entry = realEntries.get(peer.id);
  if (entry && entry.marker) entry.marker.remove();
  entry = {
    peer,
    type: "ridepeer",
    marker: makeBubbleMarker(state.mode === "rider" ? CAR : "🙋", () => openPeerCard(peer)),
  };
  realEntries.set(peer.id, entry);
  renderRealMarkers();
  return entry;
}

// ===== My broadcasts =====
// On the browse map a car and a ✋ are a SPOT (a res-9 hex) — never a
// point; exact positions go only to a ride partner. The spot is sticky
// (HoodSendFilter.stickySpot) so an edge can't leak by flip-flopping, and
// remembered on this device per user so a home on an edge shows in the same
// block every day. Only the spot is sent: the server works out the
// neighborhood and the zoomed-out count areas from it (Hoodride.H3 — it
// used to take our word for them, step 5).
let mySpot = null;

// localStorage, or null where touching it throws (some private modes)
function storageOrNull() {
  try {
    return window.localStorage;
  } catch (_) {
    return null;
  }
}

function spotKey() {
  return state.realUser ? `hoodride_spot_${state.realUser.id}` : null;
}
function loadStoredSpot() {
  try {
    mySpot = (spotKey() && localStorage.getItem(spotKey())) || null;
  } catch (_) {
    mySpot = null; // storage blocked (private mode): stickiness within the session only
  }
}
function forgetStoredSpot() {
  try {
    if (spotKey()) localStorage.removeItem(spotKey());
  } catch (_) {}
}
// signed out with no account known (expired, signed out on another device):
// every account's block goes — a rough home or work area, left on a shared
// phone (leftovers review, 2026-11-13; test_browser/signedout.mjs)
function forgetAllSpots(storage) {
  if (!storage) return;
  try {
    const spots = [];
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (k && k.startsWith("hoodride_spot_")) spots.push(k);
    }
    spots.forEach((k) => storage.removeItem(k));
  } catch (_) {}
}
// the spot to broadcast now, or null at a placeholder location (no GPS fix)
function currentSpot() {
  if (!state.haveFix) return null;
  const spot = HoodSendFilter.stickySpot(mySpot, state.me, h3, H3_DISPLAY_RES);
  if (spot !== mySpot) {
    mySpot = spot;
    try {
      if (spotKey()) localStorage.setItem(spotKey(), spot);
    } catch (_) {}
  }
  return spot;
}

// when to send our position: sendfilter.js (HoodSendFilter) — on the browse
// map a new SPOT or the jittered heartbeat; in a ride a distance filter.
// The 1.5 s tick re-checks it.
let lastGeoSent = null;
let lastRidePosSent = null;

function pushDriverUpdate() {
  if (!userChannel || state.mode !== "driver" || !state.online || state.ride) return;
  // at a placeholder location (no fix yet) nothing is said: a car there
  // would be in the wrong city (the server drops a silent car in 3 min)
  if (!HoodSendFilter.gpsAllows(state.haveFix, "send")) return;
  const spot = currentSpot();
  // not connected: nothing queued — Phoenix holds every push until the
  // rejoin, ~180 an hour on shift (growth review, 2026-11-19); the next
  // tick after the rejoin sends where we are (lastGeoSent untouched)
  if (!liveNow()) return;
  const now = Date.now();
  if (!HoodSendFilter.shouldSend(lastGeoSent, now, state.me, spot, HoodSendFilter.BROWSE_MIN_METERS))
    return;
  const sent = (lastGeoSent = HoodSendFilter.stamp(state.me, spot, now, Math.random));
  // not placed (the server busy, the answer lost): sent again soon — the
  // next one waited for the heartbeat (16–24 s), the car hidden that long
  // while the app said online (precommit, 2026-11-26: the rare "rider never
  // sees the car" — the server had none; journey onlinebusy). "busy": when
  // the server says; anything else but "no car" (asked for at the tap): the
  // next tick
  const again = () => {
    if (lastGeoSent === sent) lastGeoSent = null;
  };
  userChannel
    .push("driver_update", { spot })
    .receive("error", (e) => {
      const reason = e && e.reason;
      if (reason === "no_car") return;
      // approvals on and not approved (turned on while driving, say): off
      // the map, a rider again, told why — Apply there
      if (reason === "not_approved") {
        // (where it stands, as the server says — turned down: why; round 2)
        if (e.drive && e.drive.status) state.drive = { status: e.drive.status, reason: e.drive.reason || null };
        else if (!state.drive || state.drive.status === "approved") state.drive = { status: "none", reason: null };
        if (state.online) setOnline(false);
        if (state.mode === "driver" && !state.ride) $("btn-mode").click();
        openDriveSheet();
        return;
      }
      // the server has no payment methods for us though this page thought
      // so: never "online" with no car on the map — offline, and asked
      // (review 2026-12-02)
      if (reason === "no_payment") {
        state.myPayments = [];
        if (state.online) setOnline(false);
        refreshControls();
        if (!paySheetOpen()) openPaySheet({ goOnline: true });
        return;
      }
      if (reason === "busy") return void setTimeout(again, Math.max(500, Number(e.retry_ms) || 1000));
      again();
    })
    .receive("timeout", again);
}

function pushDriverOffline() {
  if (userChannel) userChannel.push("driver_offline", {});
  // the server just declined everyone waiting on us — mirror it locally so
  // no stale Accept resurfaces when we come back online
  // — everyone: a request whose chat you'd ended waits too (the Requests
  // list showed it on; review, 2026-12-04)
  for (const p of new Set([...realPeersById.values(), ...chats.keys()])) if (p.pending) p.pending = false;
  refreshControls();
}

// What YOU do is news too: a reload whose snapshot was taken just before
// it reached the server would put things back as they were — a ✋ down on
// your screen while every driver still sees it, a message gone from your
// chat though it was delivered (both found 2026-11-07, owner). Anything
// you send while a reload is loading makes it ask again
// (HoodRehydrate.freshState). Every push on your own channel and your
// ride's counts — except the position updates, sent every ~1.5 s (a reload
// would never settle): going online is counted where it's tapped, and "I'm
// here" (said again with each update at the pickup) once per ride, where
// it's said (sayArrived). (Accept,
// the pin, End ride: the server already answers them with news of its own
// — ride_started, pin, ride_ended — so for them this is a second safety net,
// for any later action it doesn't answer; test_browser/tapreload.mjs.)
const QUIET_PUSHES = new Set(["driver_update", "pos", "arrived"]);

function tapNews() {
  liveNews++;
}

function ownNews(channel) {
  const push = channel.push.bind(channel);
  channel.push = (event, ...rest) => {
    if (!QUIET_PUSHES.has(event)) tapNews();
    return push(event, ...rest);
  };
  return channel;
}

function pushHand(up) {
  if (!userChannel) return;
  if (up) {
    const spot = currentSpot();
    if (!spot) return; // no fix: the tap was already refused
    userChannel.push("hand_up", { spot });
  } else {
    userChannel.push("hand_down", {});
  }
}

// how old the partner's position is (ms), on this device's steady clock;
// null before any (ridepos.js)
function partnerAgeMs() {
  const p = state.ride && state.ride.peer.posRx;
  return p ? HoodRidePos.ageMs(p, performance.now()) : null;
}

function pushRidePos() {
  if (!rideChannel || !state.ride) return;
  // only in a live ride, with a good reading from the CURRENT watch: never
  // the placeholder, a coarse reading, or one left over from placing a ✋
  if (!HoodRidePos.mayAnnounce(state.ride, loc.liveFix())) return;
  // auto-arrival runs EVERY tick — it's local math and must fire the moment
  // we're close, never wait for the send gate. It aims only at the pin or an
  // EXACT and FRESH ride position: never a block centre, never one the
  // partner's phone stopped updating (HoodRidePos.arrivalTarget).
  if (state.ride.status === "connected" && state.ride.role === "driver") {
    const target = HoodRidePos.arrivalTarget(state.ride.peer, partnerAgeMs());
    // (the ride channel down: not said — it's said every tick until the
    // answer, and ~40 a minute piled up offline, all sent at the rejoin;
    // the first tick after says it — review, 2026-11-19)
    const joined = !rideChannel || rideChannel.state === "joined";
    if (joined && target && metersBetween(state.me, target) < 35) sayArrived();
  }
  // (the ride channel not joined: nothing queued — up to ~2,400 an hour
  // moving mid-ride; sent again from the next tick after its rejoin)
  if (rideChannel.state !== "joined") return;
  const now = Date.now();
  if (!HoodSendFilter.shouldSend(lastRidePosSent, now, state.me, "", HoodSendFilter.RIDE_MIN_METERS))
    return;
  lastRidePosSent = HoodSendFilter.stamp(state.me, "", now, Math.random);
  rideChannel.push("pos", { lat: state.me.lat, lng: state.me.lng });
}

// the "I'm here" tap. Told "try again" only when nothing can carry it — the
// ride channel not joined AND the user channel not either (truly
// disconnected) — as every tap that needs the server; never silently
// dropped. The ride channel only rejoining (every reload leaves and joins
// it again), the user channel up: the one tap waits for the join and goes,
// as it always did. The ride channel up: it goes, whatever the user
// channel is doing.
function declareArrived() {
  if (rideChannel && rideChannel.state !== "joined" && !liveNow()) {
    if (state.ride && state.ride.status === "connected") transientBanner(CANT_REACH());
    return;
  }
  sayArrived();
}

// "I've arrived", said: by the tap, and by the 1.5 s tick at the pickup —
// which checks the ride channel itself (pushRidePos) and never shows a
// banner (it used to go through the tap's check: with the user channel
// down and the ride channel up, "try again" flashed every tick though
// nobody tapped — review, 2026-11-19)
function sayArrived() {
  if (!state.ride || state.ride.status !== "connected") return;
  if (rideChannel) {
    // news once per ride: at the pickup it's said again with every update
    // (~1.5 s) until the server's answer comes — counted each time, a
    // reload loading meanwhile threw its answer away and asked again, over
    // and over (owner, 2026-11-07). Remembered on the ride itself (its id
    // may come again after a server restart; a reload counts one more)
    if (!state.ride.arrivedNews) {
      state.ride.arrivedNews = true;
      tapNews();
    }
    rideChannel.push("arrived", {});
    // status flips when the "arrived" broadcast comes back — one source of truth
  } else {
    markArrived(); // demo mode: local only
  }
}

// the ride is now "arrived", as of now on this device: "You've arrived" for
// a minute, then "Ride with X" (HoodRidePos.arrivedPhase) — redrawn then
let arrivedTimer = null;
function markArrived() {
  state.ride.status = "arrived";
  state.ride.arrivedAt = performance.now();
  clearTimeout(arrivedTimer);
  arrivedTimer = setTimeout(() => {
    if (state.ride && state.ride.status === "arrived") refreshSituation();
  }, HoodRidePos.ARRIVED_SHOW_MS);
  setBanner(contextBanner());
  refreshControls();
}

// a message's own id (the server dedupes a retry by it): random, unguessable
function newMessageId() {
  if (self.crypto && crypto.randomUUID) return crypto.randomUUID();
  return Math.random().toString(36).slice(2) + Date.now().toString(36) + Math.random().toString(36).slice(2);
}

// ===== Real ride =====
function startRealRide(r) {
  // already in this ride (a reload's snapshot had it, and the live news
  // arrived after): joining its channel again would only churn it
  if (state.ride && state.ride.id === r.ride_id && rideChannel) return;
  const peer = ensurePeer(r.peer);
  peer.pending = false;
  // a driver's ride starting: the server declined everyone else waiting on
  // him (Requests.decline_all_for_driver, told only to them) — mirrored
  // here, as going offline does: no stale Accept for them after the ride
  // (owner, 2026-11-10: tapping it said "Too late — the request was withdrawn")
  if (r.role === "driver") realPeersById.forEach((p) => p !== peer && p.pending && (p.pending = false));
  closeMapOverlays();
  rideTakesTheMap(peer, r.role);
  endRequestForm();
  reqDraft = null;
  // (trip: the accepted request's details, as sent — or null)
  state.ride = { peer, status: "connected", id: r.ride_id, role: r.role, trip: r.trip || null };
  // (her picked pickup, the 📍 pin, at once — it came only with the ride
  // channel's join reply: round M4 review, 2026-12-05)
  if (r.pin) applyRemotePin(r.pin);
  // a trip on this phone, from now (Trips — HoodTripStore)
  noteTrip(tripFields(peer, r.role));
  state.handRaised = false;
  syncGeoSubscriptions(); // tears down the browse layer for the ride
  ensureRidePeerEntry(peer);
  joinRideChannel();
  // the server opened this pair's conversation at ride start: keep it in
  // the inbox after the ride, even if nobody typed (the lost-phone case)
  olderChat(peer, true).server = true;
  // accepting takes both of you to the MAP (the car coming, Navigate, the
  // countdown); the chat is one tap away on 💬 Chat, and the partner's
  // messages still show as a banner
  closeChat();
  // (a saved place's pin being picked: back to its editor — the picker hid
  // the ride's start: round SB review)
  placePickForRide();
  setBanner(contextBanner());
  refreshControls();
  refreshWorldMarkers();
}

function joinRideChannel() {
  if (!state.ride || !state.ride.id || !socket) return;
  // a re-read of the same ride while its channel is still JOINING: taken
  // back as it is — what waits on it (an End ride) goes on with it, and its
  // join still hands over the partner's last position. One already joined
  // holds nothing back: it's left and joined anew, as before — only a join
  // hands the partner back after the rebuild cleared them (review,
  // 2026-12-03: kept, the partner was gone from the map until they sent)
  const kept = keptRideChannel;
  keptRideChannel = null;
  if (kept && !rideChannel && kept.topic === `ride:${state.ride.id}` && kept.state === "joining") {
    rideChannel = kept;
    return;
  }
  lastRidePosSent = null; // a fresh ride always announces immediately
  // one ride channel at a time: an old one left open could clean up THIS
  // ride with its "ended" or its join error (HoodrideWeb.RideGuardsWiringTest)
  if (rideChannel) rideChannel.leave();
  rideChannel = ownNews(socket.channel(`ride:${state.ride.id}`));

  // live, or — right after we (re)join — the partner's LAST position with
  // its age (age_ms), kept by the server for exactly this
  rideChannel.on("peer_pos", (p) => {
    const { from, lat, lng } = p;
    if (!state.ride || from === state.realUser.id) return;
    state.ride.peer.pos = { lat, lng };
    state.ride.peer.posExact = true; // the only source of an exact position
    state.ride.peer.posRx = HoodRidePos.received(p, performance.now());
    let entry = realEntries.get(state.ride.peer.id);
    if (!entry || entry.type !== "ridepeer") entry = ensureRidePeerEntry(state.ride.peer);
    entry.marker.setLngLat([lng, lat]);
    // the entry may have been created before any position was known —
    // attach the marker to the map on the first real fix
    if (!entry.marker._map) entry.marker.addTo(map);
    // rider's live countdown while the driver approaches
    // (not over a message that's up, e.g. "location is blocked")
    // (a stale hand-over shows "last seen" instead: contextBanner)
    // (and not over "📍 Tap the map where you want to meet" while you place
    // the pin: it was gone within a second of a moving driver's update —
    // owner, 2026-11-07; placing it brings the distance back)
    // (the line itself carries the distance: onTheWayDistance)
    if (state.ride.status === "connected" && state.ride.role === "rider" && !bannerTimer && !state.pinArmed)
      setBanner(contextBanner());
  });

  rideChannel.on("pin", ({ pin }) => applyRemotePin(pin));

  // the partner's real name, when the ride started without it (the server's
  // database couldn't answer then: "Neighbor") — the same peer object the
  // banner, chat and card use, so each follows
  rideChannel.on("peer", (p) => {
    const { id, name, photo } = p;
    if (!state.ride || state.ride.peer.id !== id) return;
    const peer = state.ride.peer;
    peer.name = nameOf(name);
    peer.photo = photo;
    if ("car" in p) setCar(peer, p);
    if ("payments" in p) peer.payments = paymentsOf(p);
    noteTrip(tripFields(peer, state.ride.role));
    refreshSituation();
    // their chat on screen: its heading; the list (however it was opened):
    // their row — the heading is "Chats" there, and stays so (owner,
    // 2026-11-08)
    if (!$("chat").classList.contains("hidden")) {
      if (state.chatView === "list") renderChat();
      else if (state.chatPeer === peer) {
        // (not renderChat: it would send a reader scrolled up to the bottom)
        $("chat-name").textContent = peer.name;
        $("chat-photo").dataset.name = peer.name || "";
        $("chat-photo").src = peer.photo || HoodAvatar.url(peer.name);
      }
    }
    // their card, if it's showing (Message hides it, keeping cardPeer: it
    // popped back up over the chat — owner, 2026-11-08)
    if (state.cardPeer === peer && !$("peer-card").classList.contains("hidden")) openPeerCard(peer);
    refreshControls();
  });

  // their phone number, if they added one (owner, 2026-12-03): into this
  // ride's trip on this phone, for something left behind
  rideChannel.on("peer_phone", ({ from, phone }) => {
    if (!state.ride || state.ride.peer.id !== from) return;
    const clean = HoodTripStore.cleanPhone(phone);
    // (kept with the ride too: storage blocked — Safari "Block all
    // cookies" — keeps no trip, and her card showed no number: later list
    // #2, 2026-12-08)
    if (clean) state.ride.partnerPhone = clean;
    if (clean) noteTrip({ phone: clean });
    // (their card open: the number on it now — step 4)
    if (clean && state.cardPeer === state.ride.peer && !$("peer-card").classList.contains("hidden")) openPeerCard(state.ride.peer);
  });
  // they've (re)joined: ours again — what went before may have reached nobody
  rideChannel.on("partner_here", ({ from }) => {
    if (state.ride && state.ride.peer.id === from) sendMyPhone();
  });

  // arrival is driver-declared (auto or button), announced to both phones
  rideChannel.on("arrived", () => {
    if (!state.ride) return;
    markArrived();
  });

  rideChannel.on("ended", ({ by }) => {
    const mine = state.realUser && by === state.realUser.id;
    if (!mine) transientBanner(t("Ride ended"));
    realRideCleanup();
  });

  rideChannel
    .join()
    .receive("ok", (st) => {
      if (st.pin) applyRemotePin(st.pin);
      // (a missed broadcast while reconnecting: it just happened)
      if (st.arrived && state.ride && state.ride.status === "connected") markArrived();
      // every (re)join, not only the first: the partner hears us at once
      lastRidePosSent = HoodRidePos.afterJoin();
      pushRidePos();
      sendMyPhone();
      if (!realEntries.get(state.ride.peer.id)) ensureRidePeerEntry(state.ride.peer);
    })
    .receive("error", (e) => {
      if (signedOutReply(e)) return onJoinSignedOut();
      if (sessionMovedReply(e)) return onSessionMoved();
      // over the join budget: the ride is fine — Phoenix retries this join
      // by itself (HoodRehydrate.rideJoinLost)
      if (!HoodRehydrate.rideJoinLost(e)) return;
      // the ride is gone (a server restart, or it ended while we couldn't
      // hear "ended"). This runs before the reconnect's soft reload, which
      // would then see no ride to report — so say it here.
      // ("your ride ended": a fact, never why — owner, 2026-11-26)
      if (state.ride) transientBanner(HoodRehydrate.lostBanner(["ride"]));
      realRideCleanup();
    });
}

function makePinEl() {
  const el = document.createElement("div");
  el.className = "marker-pin";
  el.append(iconImg({ emoji: "\u{1F4CD}", src: "pin.svg" }));
  el.title = t("Tap to remove");
  el.addEventListener("click", (e) => {
    e.stopPropagation();
    clearPin();
  });
  return el;
}

// the inverse gesture of tap-to-place: tapping your own pin removes it,
// and the driver goes back to targeting your live position
function clearPin() {
  const isRider = DEMO ? state.mode === "rider" : state.ride && state.ride.role === "rider";
  if (!state.pinPos || !isRider) return;

  if (!DEMO) {
    if (rideChannel) rideChannel.push("clear_pin", {});
    // rendering happens on the "pin" broadcast (both sides, consistent)
    transientBanner(t("📍 Pin removed — your driver will come to you"));
    return;
  }

  applyRemotePin(null);
  transientBanner(t("📍 Pin removed — your driver will come to you"));
  if (state.ride) receiveMsg(state.ride.peer, t("aight, coming to you then"));
}

// the partner's card, open: its trip block follows the pin (its Pickup
// link is the pin — gone, back, moved: round D3 review, 2026-12-05)
function refreshTripBlock() {
  if (state.ride && state.cardPeer === state.ride.peer && !$("peer-card").classList.contains("hidden"))
    renderTripBlock($("peer-trip"), state.ride.trip);
}
function applyRemotePin(pin) {
  if (!pin) {
    state.pinPos = null;
    if (state.ride) state.ride.peer.pin = null;
    if (pinMarker) {
      pinMarker.remove();
      pinMarker = null;
    }
    refreshTripBlock();
    refreshControls();
    return;
  }
  state.pinPos = { lat: pin.lat, lng: pin.lng };
  if (state.ride) state.ride.peer.pin = state.pinPos;
  if (!pinMarker) {
    pinMarker = new maplibregl.Marker({ element: makePinEl(), anchor: "bottom" });
  }
  pinMarker.setLngLat([pin.lng, pin.lat]).addTo(map);
  refreshTripBlock();
  refreshControls();
}

function realRideCleanup() {
  // the conversation survives — only the ride dies
  if (rideChannel) {
    rideChannel.leave();
    rideChannel = null;
  }
  const peer = state.ride ? state.ride.peer : null;
  state.ride = null;
  state.pinArmed = false;
  state.pinPos = null;
  if (pinMarker) {
    pinMarker.remove();
    pinMarker = null;
  }
  if (peer) {
    const entry = realEntries.get(peer.id);
    if (entry && entry.type === "ridepeer") {
      entry.marker.remove();
      realEntries.delete(peer.id);
    }
    peer.pin = null;
    // nothing exact outlives the ride, here either
    peer.pos = null;
    peer.posExact = false;
    peer.posRx = null;
    // …nor the block their car was on when you asked: they've driven since
    // ("0.4 mi away · 25 min ago" next to you — review, 2026-11-24)
    peer.lastSeen = null;
  }
  // a finished ride leaves the driver OFFLINE — back on the map only via an
  // explicit GO ONLINE tap, once the actual trip is really over
  state.online = false;
  // ("Ride ended" / "Your ride ended" just put up stays its time — the
  // situation line comes back after it: it was replaced the same moment,
  // the ride vanished without a word — round Q4 review, 2026-12-05)
  refreshSituation();
  syncGeoSubscriptions(); // ride over — the browse layer comes back
  refreshControls();
  refreshWorldMarkers();
}

// ===== Map setup =====
// a pan or pinch of yours: the first location reading then leaves the map
// where you put it (onReading)
let movedByYou = false;

// the area on screen, remembered on this device (HoodViewStore) so the map
// opens where you were — real accounts only
function rememberView() {
  if (DEMO || !state.realUser) return;
  // (the screen's middle — not getCenter(): with the chat a side sheet the
  // map's middle is the part beside it (its padding), and the view would
  // open half a chat's width off: updateSideSheet)
  const box = map.getContainer();
  const c = map.unproject([box.clientWidth / 2, box.clientHeight / 2]);
  HoodViewStore.save(storageOrNull(), state.realUser.id, { lng: c.lng, lat: c.lat, zoom: map.getZoom() });
}

// your blue dot on the map, drawn UNDER everyone else's marker (owner,
// 2026-11-09): markers stack in the order they're added, and the dot comes
// with your first reading — after cars already drawn; so it goes in first,
// straight after the map's own picture. A car right by you is never hidden
// by it (find the nearest counts what you can see).
function showMe() {
  meMarker.addTo(map);
  map.getCanvas().after(meMarker.getElement());
}

function initMap() {
  // the phone's own edges the page is drawn under (find the nearest counts
  // them as covers — nearCovers): read from this element's padding
  if (!document.getElementById("safe-probe")) {
    const probe = document.createElement("div");
    probe.id = "safe-probe";
    probe.setAttribute("aria-hidden", "true");
    document.body.appendChild(probe);
    // (a notch on the FAR side moves the map's end beside the chat's side
    // sheet — --map-shift — and changes no other size: updateSideSheet)
    new ResizeObserver(updateSideSheet).observe(probe, { box: "border-box" });
  }
  // where it opens: the area you last used here, else the placeholder (a
  // location reading then centres it on you — onReading)
  const start = HoodViewStore.startView(
    DEMO || !state.realUser ? null : HoodViewStore.read(storageOrNull(), state.realUser.id),
    DEFAULT_POS
  );
  // a browser that can't draw the map (WebGL off or blocked: hardware
  // acceleration off, some privacy browsers, old Android) throws here.
  // Everything after it used to be skipped — a blank screen, no word, the
  // same on every reload, while the server saw the person online. Said
  // plainly instead, and nothing connects (test_browser/mapstart.mjs)
  try {
    map = makeMap(start);
  } catch (e) {
    map = null;
    showMapUnavailable();
    reportError(e, "map");
    return false;
  }
  map.touchZoomRotate.disableRotation();

  // map tiles come from the internet: one that can't load (no signal) stays
  // blank and is asked for again on the next move — nothing to report
  // (owner, 2026-11-01). Any other map error is. (With no listener here,
  // the map library prints every tile failure as an error.)
  map.on("error", (e) => {
    if (e.tile || e.sourceId) return;
    console.error("map:", e.error?.message || e.error);
    reportError(e.error || e, "map");
  });

  const el = document.createElement("div");
  el.className = "marker-me";
  // your blue dot appears only once a real reading says where you are —
  // never at the placeholder (it would claim you're in Manhattan)
  meMarker = new maplibregl.Marker({ element: el }).setLngLat([state.me.lng, state.me.lat]);
  if (DEMO) showMe();

  map.on("click", (e) => {
    // (picking: a tap moves the map there — the pin follows; Set sets)
    if (state.pickArmed) return void map.easeTo({ center: e.lngLat });
    if (state.pinArmed) placePin({ lat: e.lngLat.lat, lng: e.lngLat.lng });
  });
  // (the picker's pin stays over the map's centre as it moves or resizes)
  map.on("move", placePickCenter);
  map.on("resize", placePickCenter);

  map.on("moveend", () => {
    if (!DEMO) syncGeoSubscriptions();
    else planDemoView();
    rememberView();
  });

  // only gestures carry an originalEvent (a camera move of the app's doesn't)
  map.on("movestart", (e) => {
    if (e.originalEvent) movedByYou = true;
    // (you moved the map yourself with the side sheet open: closing it
    // holds what you now see still, not back by half the sheet —
    // updateSideSheet; sixth review, 2026-11-22)
    if (e.originalEvent) sideSheetRecentred = false;
    // (a ◎ tap still waiting for its reading: your own drag or pinch cancels
    // it — the app's own moves, a resize, don't)
    if (e.originalEvent && !DEMO) loc.cancelCentre();
    // any move but find-the-nearest's own ends it (and its "nobody nearby
    // yet": what's on screen no longer says who's near you) — and the side
    // sheet's padding, which leaves what's on screen where it is
    // (updateSideSheet)
    if (!e.nearSearch && !e.sideSheet) movedByHand();
  });
  // a Shift-drag box zoom (a computer) is yours too — the one gesture
  // MapLibre moves without its event (box_zoom: fitScreenCoordinates with
  // no originalEvent): read as the app's own move, closing the side sheet
  // after it went back by half the sheet; nor did it count as you moving
  // the map, or cancel a ◎ still waiting (seventh review, 2026-11-22).
  // Starting the box: you're handling the map — a ◎ or a first reading
  // mustn't move it under the box half-drawn. The view's change, for the
  // side sheet: only a zoom that happens (end) — one cancelled (Escape)
  // moved nothing, and closing still goes back (box zoom review)
  map.on("boxzoomstart", () => {
    movedByYou = true;
    if (!DEMO) loc.cancelCentre();
  });
  map.on("boxzoomend", () => {
    sideSheetRecentred = false;
  });
  // a finger put down on the bare map while the search is STEPPING ends it
  // at once — before any move: the press stops the step's move, and the
  // search, seeing a still map, took its next step straight away, its own
  // move then overriding the finger's drag before it began (owner,
  // 2026-11-10). (The canvas only: a tap on a car or ✋ — a marker — isn't
  // this; nor is a tap while it only watches someone found.)
  map.getCanvas().addEventListener("pointerdown", () => {
    if (nearLooking) movedByHand();
  });

  if (DEMO) {
    // the demo comes back as what you last picked too (offline, like the
    // real app) — under its own key, apart from any real account's
    const savedMode = HoodModeStore.read(storageOrNull(), "demo");
    if (savedMode) state.mode = savedMode;
    refreshControls();
    // never the browser's location (owner, 2026-11-02): no prompt in a
    // demo — its pretend world is built around a fixed spot (DEFAULT_POS)
    spawnWorld("demo");
  } else {
    // no location prompt on open (web.dev: ask on a user gesture): the map
    // works without it. A returning user who already allowed it is
    // centred quietly — no prompt can appear for an allowed permission.
    spawnWorld("start");
    loc.start();
  }
  setInterval(tick, 1500);
  refreshControls();
  return true;
}

function makeMap(start) {
  return new maplibregl.Map({
    container: "map",
    style: "https://tiles.openfreemap.org/styles/liberty",
    center: start.center,
    zoom: start.zoom,
    attributionControl: { compact: true },
    // the map library's own words (screen-reader names) in the reader's
    // language — the ones this map uses (languages journey, 2026-11-04)
    locale: {
      "Map.Title": t("Map"),
      "Marker.Title": t("Map marker"),
      "AttributionControl.ToggleAttribution": t("Show or hide the map's credits"),
      "AttributionControl.MapFeedback": t("Map feedback"),
    },
    // flat, north-up, always: no tilt, no rotation
    maxPitch: 0,
    pitchWithRotate: false,
    dragRotate: false,
  });
}

// this browser can't draw the map (initMap): said plainly, over everything
function showMapUnavailable() {
  if (document.getElementById("map-unavailable")) return;
  const el = document.createElement("div");
  el.id = "map-unavailable";
  el.style.cssText =
    "position:fixed;inset:0;z-index:9999;display:flex;flex-direction:column;" +
    "align-items:center;justify-content:center;gap:16px;padding:24px;text-align:center;" +
    "background:rgba(17,17,17,.94);color:#fff;font:16px system-ui,sans-serif";
  el.textContent = t("This browser can't show the map — turn on hardware acceleration in its settings, or try another browser");
  document.body.appendChild(el);
}

// ===== Location (the logic: locator.js; the rules: sendfilter.js) =====
// what the device says it can do, for HoodSendFilter.platformOf: an iPad
// saying it's a Mac, an Android tablet in desktop mode saying "Linux"
function deviceInfo() {
  return {
    maxTouchPoints: navigator.maxTouchPoints,
    coarse: typeof matchMedia === "function" && matchMedia("(pointer: coarse)").matches,
  };
}
// which browser, so a "blocked" message names ITS switch (navigator.brave:
// Brave's own check — its name can be missing from the user agent)
// (what the device can do too: an iPad saying it's a Mac, an Android
// tablet in desktop mode saying "Linux" — sendfilter.js platformOf)
const BROWSER = HoodSendFilter.browserOf(navigator.userAgent, !!navigator.brave, deviceInfo());
const PLATFORM = BROWSER.platform;

const LOC_NO = "hoodride_loc_no";
const loc = HoodLocator.create({
  geolocation: "geolocation" in navigator ? navigator.geolocation : null,
  queryPermission: async () =>
    navigator.permissions ? (await navigator.permissions.query({ name: "geolocation" })).state : "unknown",
  now: () => Date.now(),
  h3,
  rules: HoodSendFilter,
  platform: PLATFORM,
  // iPhone, or an iPad (it says it's a Mac: a Mac has no touchscreen —
  // device.js): Apple's remembered readings (locator.js onFix)
  appleLocation: PLATFORM === "ios" || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1),
  browser: BROWSER.app,
  // an installed app has no web address bar (the steps differ)
  standalone: window.matchMedia("(display-mode: standalone)").matches || navigator.standalone === true,
  // (this tab only: gone with it, never sent)
  saidNo: {
    get() {
      try {
        return tabStorage().getItem(LOC_NO) === "1";
      } catch (_) {
        return false;
      }
    },
    set(no) {
      try {
        if (no) tabStorage().setItem(LOC_NO, "1");
        else tabStorage().removeItem(LOC_NO);
      } catch (_) {}
    },
  },
  app: {
    state: () => state,
    onReading(pos, { first, centre }) {
      // (a reading answers a ◎ tap: nothing pending after it — round SI)
      locTapPendingAt = -Infinity;
      meMarker.setLngLat([pos.lng, pos.lat]);
      if (first) showMe();
      if (centre) centreOnYou(pos);
      // the first reading (allowed already at load, a resumed shift, a tap):
      // the map comes to you — unless you've moved it yourself (online or
      // ✋ up: the nearest found too)
      // (not while she's picking a place: the map is hers then — it slid
      // to her mid-pick, and Set took her own spot: round C2 review)
      if (first && !centre && !movedByYou && !state.pickArmed) {
        if (HoodNearby.lookingFor(state)) findNearest(pos);
        else {
          map.easeTo({ center: [pos.lng, pos.lat], zoom: usualZoom(pos) });
          // before the server has said what you're doing (the map is made
          // before the connection, 2026-11-14): a ✋ up or a shift online
          // isn't known yet — asked again once it is (hydrate)
          if (!hydrated) firstBeforeHydrate = pos;
        }
      }
    },
    onGood(pos) {
      state.me = pos;
      state.haveFix = true;
      goodSeen = true;
      // the form's "no location yet" message, now false — Send works with
      // "where you are": gone (its others stay: round AA2 review, 2026-12-06)
      clearLocationError();
      if (loc.liveFix()) reqFixCame();
      nearbyMoved(pos);
      pushDriverUpdate();
      pushRidePos();
    },
    onTrustLost: () => (state.haveFix = false),
    setOnline: (on) => setOnline(on),
    setHand: (up) => setHand(up),
    // after whatever is running now (e.g. a ride starting: it redraws the
    // banner right after the refresh that found location blocked) — so
    // nothing in the same step draws over it
    // (while her request waits, "blocked / off" is left unsaid unless it
    // answers her ◎ tap; location says it again itself when the ride
    // starts — onLocMessage)
    message: (text) => queueMicrotask(() => onLocMessage(text)),
    // (a ◎ tap over — answered at once, or its lookup ended: nothing
    // pending after it — round SJ review)
    tapAnswered: () => (locTapPendingAt = -Infinity),
    // every location reading redraws: another message on screen is left
    // alone (it wiped "Couldn't refresh…" at once; the A2 journey,
    // 2026-11-12) — the normal banner comes back when it ends
    // (transientBanner). Location's own message is replaced, as before. A ✋
    // / GO ONLINE tap ends any message first (locTap): the person acting
    redrawBanner: () => {
      if (bannerTimer && !bannerIsLoc) return;
      clearTimeout(bannerTimer);
      bannerTimer = null;
      setBannerPeer(null);
      bannerIsLoc = false;
      setBanner(contextBanner());
    },
    refresh: () => refreshControls(),
    showShare: (text) => showSharePrompt(text),
    hideShare: () => hideSharePrompt(),
    // back from Settings after "blocked": the open page keeps the browser's
    // "no" — a quiet reload (this tab's session kept, everything restored)
    reload: () => locationReload(),
    // (the car form open too: the reload wiped what was typed in it — U2's
    // second route, review 2026-11-11; test_browser/carformupdate.mjs)
    // (NOT the request form, open or picking a place: what she typed crosses
    // the reload (reloadKeepingTrip — owner "C", 2026-12-06), and its
    // "Current location" needs the live GPS this reload brings back — held,
    // she was stuck on "Set where to pick you up": round AS4, owner
    // 2026-12-07; requestformupdate.mjs)
    // (not text in the chat box: it crosses the reload with every unsent
    // chat's — reloadKeepingTrip; holding for it kept location blocked, the
    // box's text left from a chat closed unsent — round AM4, 2026-12-06)
    // (…and a saved place being typed or pinned: its words don't cross the
    // reload — round SC review)
    typing: () =>
      carSheetOpen() ||
      paySheetOpen() ||
      phoneSheetOpen() ||
      placeSheetOpen() ||
      state.pickArmed === "place" ||
      deleteInFlight ||
      deleteSignedOut,
  },
});

// the tap that starts location when the app needs it without a tap (a ride
// started by the server, a shift or ride resumed after a reload)
function showSharePrompt(text) {
  if (document.getElementById("share-location")) return;
  // (not over the request form: its Send asks for location itself — the
  // pill covered Send: round AR2, 2026-12-07)
  if (reqFormOpen()) return;
  const btn = document.createElement("button");
  btn.id = "share-location";
  btn.textContent = text;
  btn.style.cssText =
    // (centered in the map beside the chat when it's a side sheet:
    // --map-shift/--map-w, updateSideSheet — second review, 2026-11-22)
    "position:fixed;left:50%;transform:translateX(-50%);translate:var(--map-shift, 0px) 0;" +
    "bottom:calc(150px + env(safe-area-inset-bottom));z-index:9997;padding:12px 22px;border:0;" +
    "border-radius:999px;background:#1a73e8;color:#fff;font:700 15px system-ui,sans-serif;" +
    "box-shadow:0 4px 16px rgba(0,0,0,.4);cursor:pointer;max-width:calc(var(--map-w, 100%) - 32px)";
  btn.addEventListener("click", () => loc.shareTapped());
  document.body.appendChild(btn);
}
function hideSharePrompt() {
  const b = document.getElementById("share-location");
  if (b) b.remove();
}

function spawnWorld(reason) {
  if (state.worldSpawned) return;

  if (!DEMO) {
    // the real map works without location (it's asked for only on a tap)
    if (!state.worldSpawned) {
      state.worldSpawned = true;
      syncGeoSubscriptions();
    }
    return;
  }

  state.worldSpawned = true;
  DRIVER_SEEDS.forEach((seed, i) => {
    const angle = (i / DRIVER_SEEDS.length) * Math.PI * 2 + Math.random();
    const dist = 300 + Math.random() * 700;
    const pos = offsetPos(state.me, Math.cos(angle) * dist, Math.sin(angle) * dist);
    const driver = {
      ...seed,
      kind: "driver",
      pos,
      photo: HoodAvatar.url(seed.name),
      marker: null,
      visible: false,
    };
    driver.marker = makeBubbleMarker(CAR, () => openPeerCard(driver));
    drivers.push(driver);
  });
  refreshWorldMarkers();
}

function makeBubbleMarker(emoji, onClick, extraClass) {
  const el = document.createElement("div");
  el.className = "marker-bubble" + (extraClass ? " " + extraClass : "");
  const src = HoodIcons.ICONS[emoji.trim()];
  if (emoji === CAR) el.append(carIcon("marker-car"));
  else if (src) el.append(Object.assign(iconImg({ emoji: emoji.trim(), src }), { className: "marker-icon" }));
  else el.textContent = emoji;
  el.addEventListener("click", (e) => {
    e.stopPropagation();
    tappedOnMap();
    onClick();
  });
  return new maplibregl.Marker({ element: el });
}

// The demo, zooming out (owner, 2026-11-02): the real app's ladder decides
// — markers → counted hexagons → "Zoom in to see who's around" — by the
// same rule (HoodViewport.planWatch, as syncGeoSubscriptions), with the
// pretend people counted (HoodBrowse.demoCounts). null: the floor.
let demoPlan = { res: H3_RES, cells: new Set() };
let demoAggShown = false;

function planDemoView() {
  if (!DEMO || !map) return;
  const plan = HoodViewport.planWatch(h3, screenRect(), [H3_RES, ...AGG_RESES], MAX_WATCHED_CELLS);
  demoPlan = plan ? { res: plan.res, cells: new Set(plan.cells) } : null;
  if (plan) zoomedOutWarned = false;
  else if (!zoomedOutWarned) {
    zoomedOutWarned = true;
    transientBanner(t("Zoom in to see who's around"));
  }
  refreshWorldMarkers();
}

// the demo's hexagons: counted afresh on every redraw (the pretend cars
// move each tick); none mid-ride, at the markers' level or at the floor
function renderDemoAgg(inRide) {
  aggData.clear();
  if (!inRide && demoPlan && demoPlan.res !== H3_RES) {
    const people = drivers.filter((d) => !d.blocked).map((d) => ({ kind: "driver", pos: d.pos }));
    if (mockHand && !mockHand.blocked) people.push({ kind: "hand", pos: mockHand.pos });
    HoodBrowse.demoCounts(h3, people, demoPlan.res, demoPlan.cells).forEach((c) => aggData.set(c.cell, c));
  }
  if (aggData.size > 0 || demoAggShown) renderAggLayer();
  demoAggShown = aggData.size > 0;
}

function refreshWorldMarkers() {
  if (!DEMO) {
    renderRealMarkers();
    renderAggLayer(); // role/online changes re-filter the hex counts too
    return;
  }
  const inRide = state.ride && ["connected", "arrived"].includes(state.ride.status);
  // markers only at the markers' level (mid-ride: the partner, always)
  const markersLevel = inRide || (!!demoPlan && demoPlan.res === H3_RES);
  renderDemoAgg(inRide);
  drivers.forEach((d) => {
    const shouldShow =
      !d.blocked && state.mode === "rider" && (inRide ? state.ride.peer === d : markersLevel);
    if (shouldShow && !d.visible) {
      d.marker.setLngLat([d.pos.lng, d.pos.lat]).addTo(map);
      d.visible = true;
    } else if (!shouldShow && d.visible) {
      d.marker.remove();
      d.visible = false;
    } else if (d.visible) {
      d.marker.setLngLat([d.pos.lng, d.pos.lat]);
    }
  });
  // the ✋ you're now picking up is your ride partner, shown as 🙋 at their
  // exact spot (materializeRiderMarker): this browse rule must leave them
  // alone — it removed the 🙋 just placed (owner, 2026-11-02)
  if (mockHand && !(inRide && state.ride.peer === mockHand)) {
    // same rule as real hands: tunnel vision mid-ride
    const shouldShow = !mockHand.blocked && state.mode === "driver" && state.online && !inRide && markersLevel;
    if (shouldShow && !mockHand.visible) {
      mockHand.marker.setLngLat([mockHand.pos.lng, mockHand.pos.lat]).addTo(map);
      mockHand.visible = true;
    } else if (!shouldShow && mockHand.visible) {
      mockHand.marker.remove();
      mockHand.visible = false;
    }
  }
  nearbyArrived();
}

// ===== World tick =====
function tick() {
  if (!state.worldSpawned) return;

  if (!DEMO) {
    loc.tick();
    pushDriverUpdate(); // keep presence fresh
    pushRidePos();
    // a partner position going stale: keep "last seen N min" current
    if (state.ride && state.ride.status === "connected" && !bannerTimer && !HoodRidePos.fresh(partnerAgeMs()) && partnerAgeMs() !== null)
      setBanner(contextBanner());
    return;
  }

  const inRide = state.ride && ["connected", "arrived"].includes(state.ride.status);

  drivers.forEach((d) => {
    if (inRide && state.mode === "rider" && state.ride.peer === d) {
      if (state.ride.status === "connected") {
        const target = state.pinPos || state.me;
        d.pos = stepToward(d.pos, target, 45);
        if (metersBetween(d.pos, target) < 35) {
          markArrived();
          receiveMsg(d, t("here! {car}", { car: d.car }));
        } else if (!state.pinArmed) {
          // (placing the pin: its hint stays — contextBanner)
          // (the line itself carries the distance: onTheWayDistance)
          // (a message up stays its time, as the real app's tick: round Q4
          // review, 2026-12-05 — cut after 1.5 s)
          refreshSituation();
        }
      }
    } else if (!inRide) {
      d.pos = offsetPos(d.pos, (Math.random() - 0.5) * 40, (Math.random() - 0.5) * 40);
    }
  });

  refreshWorldMarkers();
}

// ===== How far away (HoodDistance; ARCHITECTURE.md "Distances") =====
// Someone not driving shares their ~170 m block with whoever they message or
// ask for a ride — this is ours, when we're riding (a good reading only:
// currentSpot); drivers are public as cars already, so they share nothing.
function sharedSpot() {
  return state.mode === "rider" ? currentSpot() : null;
}

// a block someone shared with us: its centre, and its age (the server's age
// when it arrived, counted on from there on the wall clock — it runs on
// while the phone sleeps)
function rememberShared(peer, { spot, age_ms }, place = false) {
  try {
    const [lat, lng] = h3.cellToLatLng(spot);
    // (the wall clock: it runs on while the phone sleeps; a place — their
    // request's picked pickup — never ages: HoodDistance.target)
    peer.shared = { lat, lng, ageAtRx: age_ms || 0, rxAt: Date.now(), place };
  } catch (_) {} // not a block: ignore it
}

// how old a remembered block is now (its age when it came + since)
function sharedAge(sh) {
  return (sh.ageAtRx || 0) + (Date.now() - sh.rxAt);
}

// where they are, from a message: while their request with a picked pickup
// waits, the distance stays to that place — only their own block (kept for
// after it) moves (round R4 review, 2026-12-05: a message switched it to
// where they were, a reload back to the place)
function rememberOwnSpot(peer, spot) {
  const placed = peer.shared && peer.shared.place && peer.pending ? peer.shared : null;
  rememberShared(peer, spot);
  // (not a block: nothing changed — never the place as its own "own")
  if (placed && peer.shared !== placed) {
    placed.own = peer.shared;
    peer.shared = placed;
  }
}

// a request's pickup, for the distance: while it waits, its pickup block
// is a place (no age) — picked or "where you are" alike: a pickup picked in
// her own block was taken as her spot, and her later message from
// elsewhere moved his number, a reload back (round AA4 review; owner,
// 2026-12-06). No details, their spot as before (review, 2026-12-04 — live
// and after a reload alike)
function rememberPickup(peer, details, spot) {
  const pickupSpot = details && details.pickup_spot;
  if (pickupSpot) {
    // (their own block kept beside it: once the request ends, the place is
    // no longer where to measure to — distanceTo; review, 2026-12-04). The
    // NEWER of the request's block and the one already held — a reload read
    // the request after her message's newer block and put back the older; a
    // request with no block of hers dropped the one held (round AB2 review,
    // 2026-12-06). A block that isn't one changes nothing
    const held = peer.shared ? (peer.shared.place ? peer.shared.own || null : peer.shared) : null;
    let own = held;
    if (spot) {
      const probe = {};
      rememberShared(probe, spot);
      if (probe.shared && (!held || sharedAge(probe.shared) <= sharedAge(held))) own = probe.shared;
    }
    rememberShared(peer, { spot: pickupSpot, age_ms: 0 }, true);
    if (peer.shared && peer.shared.place) peer.shared.own = own;
  } else if (spot) rememberShared(peer, spot);
}

// "0.6 mi away · 20 min ago", or "" — the ride partner's exact
// position, else the block they show on my map, else the one they shared
function distanceTo(peer) {
  const here = DEMO ? state.me : loc.best;
  const partner = state.ride && state.ride.peer === peer;
  // demo people aren't real map entries: their position IS what the demo
  // map shows (as the profile card uses it)
  const entry = realEntries.get(peer.id);
  // (a car in a cell the view left but the server still sends counts: its
  // block is live; once the cell goes, dropEntry keeps its latest block.
  // While you wait on a request the cars are hidden but still sent — the
  // driver you asked included: his live block, not the one from when you
  // asked, nor blank after a reload — review, 2026-11-24)
  const live = entry && entry.type !== "ridepeer" && (entry.type === "driver" ? carsKnown() : browseVisible(entry.type));
  const onMap = DEMO ? !partner && !!peer.pos : live && (!partner || state.ride.status === "requested");
  const target = HoodDistance.target({
    ridePos: partner && (DEMO || peer.posExact) ? peer.pos : null,
    mapPos: onMap ? peer.pos : null,
    // (a place they picked counts while their request is open; after it,
    // their own block — review, 2026-12-04)
    shared: peer.shared && peer.shared.place && !peer.pending ? peer.shared.own || null : peer.shared,
    lastSeen: peer.lastSeen,
    now: Date.now(),
  });
  return HoodDistance.label(here, target, metersBetween, UNIT);
}

// the open chat's header (also on a timer: the age moves on)
function refreshChatDistance() {
  if (state.chatView === "msgs" && state.chatPeer && !$("chat").classList.contains("hidden"))
    $("chat-dist").textContent = distanceTo(state.chatPeer);
}
setInterval(refreshChatDistance, 30_000);

// ===== Peer card =====
function openPeerCard(peer) {
  state.cardPeer = peer;
  $("peer-photo").dataset.name = peer.name || "";
  $("peer-photo").src = peer.photo || HoodAvatar.url(peer.name);
  $("peer-name").textContent = peer.name;
  // no chat with a name we don't have yet (see openMarkerCard)
  $("btn-msg").disabled = !DEMO && HoodBrowse.needsReveal(peer);
  // away() is coarse (one decimal, "nearby" under 0.1 mi) — right
  // for a browse position, which is a block centre
  const here = DEMO ? state.me : loc.best;
  const dist = peer.pos && here ? away(metersBetween(here, peer.pos)) : "";
  const partner = state.ride && state.ride.peer === peer;
  const seen = partner ? HoodRidePos.lastSeen(partnerAgeMs()) : null;
  // a ride partner is whatever YOU aren't: peer.kind comes from the browse
  // map, which a reloaded app never saw them on (the driver read "Your rider")
  const kind = partner ? (state.ride.role === "rider" ? "driver" : "rider") : peer.kind;
  // two short lines (one long "·" line wrapped unevenly on a phone): who
  // they are, then where — "White Nissan Altima" / "0.7 mi away"
  setIconText(
    $("peer-what"),
    kind === "driver"
      ? partner
        ? t("{car} · your driver", { car: peer.car || t("Driver") })
        : peer.car || t("Driver")
      : partner
        ? CAR + t("Your rider")
        : t("✋ needs a ride")
  );
  $("peer-where").textContent = [seen, dist].filter(Boolean).join(" · ");
  // a driver's payment methods: as typed (owner, 2026-12-02), Free and
  // Cash in the reader's language (2027-01-01)
  const pays = kind === "driver" && Array.isArray(peer.payments) ? payShown(peer.payments) : [];
  $("peer-pay").replaceChildren(
    ...pays.map((p) => {
      const b = document.createElement("span");
      b.className = "pay-tag";
      b.dir = "auto";
      b.textContent = p;
      return b;
    })
  );
  $("peer-pay").classList.toggle("hidden", pays.length === 0);
  // your ride with them: the trip, as the rider sent it (owner, 2026-12-04)
  renderTripBlock($("peer-trip"), partner ? state.ride.trip : null);
  // …and their number, to the ride partner only, during the ride (step 4)
  const actions = partner ? phoneActions(partnerPhone()) : null;
  $("peer-phone").replaceChildren(...(actions ? [actions] : []));
  $("peer-phone").classList.toggle("hidden", !actions);
  $("peer-card").classList.remove("hidden");
}

// a trip's places, note and amount — a typed address copies, a pin opens
// in your map app (the Navigate choice). In the ride's card (Trips next:
// step 4)
function renderTripBlock(box, trip) {
  box.replaceChildren();
  box.classList.toggle("hidden", !trip);
  if (!trip) return;
  const place = (label, text, pin) => {
    if (!text && !pin) return;
    const row = document.createElement("div");
    row.className = "trip-place";
    const name = document.createElement("span");
    name.className = "muted";
    name.textContent = label;
    row.append(name);
    if (text) row.append(...copyableAddress(text, text));
    if (pin) {
      const a = document.createElement("a");
      a.className = "trip-open";
      a.rel = "noopener";
      setIconText(a, t("🧭 Open in maps"));
      a.href = "#";
      // (a function: where it is at the tap — the meeting pin moves)
      a.addEventListener("click", (e) => {
        const at = typeof pin === "function" ? pin() : pin;
        if (!at) return e.preventDefault();
        openInMaps({ lat: at.lat, lng: at.lng }, e);
      });
      row.append(a);
    }
    box.append(row);
  };
  // (your own spot, not chosen: where you were — the ride's live position
  // is what counts; only a chosen pickup is a place to go to)
  // A chosen one became the ride's 📍 pin, which either of you may move or
  // clear: its link goes where the pin is now, as Navigate does (review,
  // 2026-12-04)
  const pinNow = () => (state.ride && state.ride.peer.pin) || null;
  place(t("Pickup"), trip.pickup_text, trip.pickup && trip.pickup.chosen && pinNow() ? pinNow : null);
  place(t("Destination"), trip.dest_text, trip.dest);
  const extra = [trip.note ? "📝 " + trip.note : null, amountText(trip.amount)].filter(Boolean);
  for (const line of extra) {
    const p = document.createElement("div");
    p.className = "trip-extra";
    p.dir = "auto";
    setIconText(p, line);
    box.append(p);
  }
}

// a text to the clipboard, said so (the chat's own copy, without its chip)
async function copyText(text, chip = null) {
  let ok = false;
  try {
    if (window.isSecureContext && navigator.clipboard) {
      await navigator.clipboard.writeText(text);
      ok = true;
    }
  } catch (_) {}
  if (!ok) {
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    try {
      ok = document.execCommand("copy");
    } catch (_) {}
    area.remove();
  }
  // (a "Copy" chip: it says so itself, as the chat's does — then "Copy"
  // again; else the toast)
  if (chip) {
    chip.textContent = ok ? t("Copied ✓") : t("Couldn't copy");
    clearTimeout(chip.__back);
    chip.__back = setTimeout(() => (chip.textContent = t("Copy")), 1200);
  } else showToast(ok ? t("Copied ✓") : t("Couldn't copy"));
  return ok;
}
// A typed address you can copy (owner, 2026-12-09 — the standard: a copy
// control in sight beside the text; the chat's "Copy" chip, always shown
// here — copying is what an address is for): the address (a tap copies, as
// before) and its chip. Parts to add to a row
function copyableAddress(shown, text) {
  const b = document.createElement("button");
  b.type = "button";
  b.className = "trip-copy";
  b.dir = "auto";
  setIconText(b, shown);
  b.title = t("Copy");
  const chip = document.createElement("button");
  chip.type = "button";
  chip.className = "copy-chip";
  chip.textContent = t("Copy");
  // (inside a chat bubble: its own tap offers to copy the whole line — not this)
  const copy = (e) => {
    e.stopPropagation();
    // (its tap stops here — the page's own "any tap closes an open Copy"
    // never ran: another message's Copy stayed up — round SU review)
    msgCopy.close();
    copyText(text, chip);
  };
  b.addEventListener("click", copy);
  chip.addEventListener("click", copy);
  return [b, chip];
}
// a short word over everything (a copy's) — 2 s
let toastTimer = null;
function showToast(text) {
  $("toast").textContent = text;
  $("toast").classList.remove("hidden");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => $("toast").classList.add("hidden"), 2000);
}

// a place in your map app — the Navigate choice, asked the first time
function openInMaps(target, e) {
  const app = HoodNavLink.chosen(storageOrNull(), PLATFORM);
  const url = app && HoodNavLink.href(target, app, navigator.userAgent);
  if (!url) {
    e.preventDefault();
    if (HoodNavLink.href(target)) openNavSheet(target);
    return;
  }
  e.currentTarget.href = url;
  e.currentTarget.target = HoodNavLink.target(PLATFORM);
}

function closePeerCard() {
  state.cardPeer = null;
  $("peer-card").classList.add("hidden");
}
// (each time the card shows: Block only for a real person)
new MutationObserver(() => {
  if ($("peer-card").classList.contains("hidden")) return;
  $("peer-block").classList.toggle("hidden", !canBlock(state.cardPeer));
  // (Report beside it: the same people — admin batch 2)
  $("peer-report").classList.toggle("hidden", !canBlock(state.cardPeer));
}).observe($("peer-card"), { attributes: true, attributeFilter: ["class"] });
$("peer-report").addEventListener("click", () => openReportSheet(state.cardPeer, $("peer-report")));
$("peer-block").addEventListener("click", () => openBlockSheet(state.cardPeer, "block", $("peer-block")));
$("peer-close").addEventListener("click", closePeerCard);
$("btn-msg").addEventListener("click", () => {
  $("peer-card").classList.add("hidden");
  // (an ended chat with them stays its own row: Message is a new chat —
  // owner, 2026-12-17)
  openChat(state.cardPeer);
});

// ===== Chat =====
function pruneEmptyChats() {
  dropExpiredEnded();
  chats.forEach((c, p) => {
    if (HoodBrowse.chatPrunable(c, !!state.ride && state.ride.peer === p)) {
      chats.delete(p);
      if (state.chatPeer === p) state.chatPeer = null;
    }
  });
}

function openChatList() {
  pruneEmptyChats();
  if (chats.size === 0) {
    closeChat();
    return;
  }
  if (chats.size === 1) {
    openChat([...chats.keys()][0]);
    return;
  }
  state.chatView = "list";
  renderChat();
  $("chat").classList.remove("hidden");
  // at the top, once it shows: while hidden it can't be scrolled, and it
  // came back where it was left (owner, 2026-11-07)
  chatScrollTo(0);
  refreshControls();
}

function closeChat() {
  endRequestForm();
  keepPlace();
  $("chat").classList.add("hidden");
  // an armed End chat goes with the panel: reopened, it asks again (review,
  // 2026-11-12: armed, closed, reopened in 3 s — one tap ended it)
  disarmEndChat();
  // the keyboard goes with it: its text box no longer focused (find the
  // nearest counts the keyboard's area only while you type — nearCovers)
  if (document.activeElement === $("chat-input")) $("chat-input").blur();
  pruneEmptyChats();
  refreshControls();
}
$("chat-close").addEventListener("click", closeChat);

// ===== End chat (owner, 2026-11-12) =====
// Either person ends a chat: gone for both, the other told "{name} ended
// the chat" (chat_closed's ended_by). Only a chat the server has (a message
// went or came, a reload's, a ride's) — and never your ride partner's while
// the ride lasts (it ends with the ride). Tap twice: the first tap turns it
// into "Tap again to end" for 3 s (no box to dismiss; owner's pick)
let endArmed = null;
// the driver who declined her request a moment ago ({id, at}): his End
// chat's close right after says nothing over it (request_declined)
let declinedJustNow = null;
let endTimer = null;
function canEndChat(peer) {
  const c = peer && chats.get(peer);
  if (!c) return false;
  // (ended, kept: Remove — this phone only)
  if (c.ended) return true;
  // (the demo: its pretend people, ended on this phone alone — as the real
  // one, only once a message has gone either way: an empty chat is just
  // closed, ✕ or ‹)
  if (DEMO) return c.msgs.length > 0 && !(state.ride && state.ride.peer === peer);
  const onServer = c.server || c.msgs.some((m) => m.id != null);
  const rideWithThem = !!state.ride && !!state.ride.peer && state.ride.peer.id === peer.id;
  return onServer && !rideWithThem;
}
function disarmEndChat() {
  clearTimeout(endTimer);
  endTimer = null;
  endArmed = null;
  const b = $("chat-end");
  b.textContent = endedOnScreen() ? t("Remove") : t("End chat");
  b.classList.remove("armed");
}
const endedOnScreen = () => !!state.chatPeer && state.chatView !== "list" && !!chats.get(state.chatPeer) && !!chats.get(state.chatPeer).ended;
function chatBoxEnded(ended) {
  $("chat-input").disabled = ended;
  $("chat-input").placeholder = ended ? t("Chat ended") : t("Message…");
  $("chat-form").querySelector('button[type="submit"]').disabled = ended;
  $("chat-form").classList.toggle("chat-form-ended", ended);
}
function showEndChat(peer) {
  if (endArmed && endArmed !== peer) disarmEndChat();
  $("chat-end").classList.toggle("hidden", !canEndChat(peer));
  if (!endArmed) $("chat-end").textContent = endedOnScreen() ? t("Remove") : t("End chat");
  const ended = peer && chats.get(peer) && chats.get(peer).ended;
  // (blocked by you already: no Block again)
  // (an ended row: the person's — HoodBrowse's ended rows have none of their own)
  const who = peer && liveOf(peer);
  $("chat-block").classList.toggle("hidden", !canBlock(who) || (!!ended && ended.why === "blocked"));
  $("chat-report").classList.toggle("hidden", !canBlock(who));
}
$("chat-block").addEventListener("click", () => openBlockSheet(liveOf(state.chatPeer), "block", $("chat-block")));
// (from an ended row: everything kept with them goes, as from their chat)
$("chat-report").addEventListener("click", () => openReportSheet(liveOf(state.chatPeer), $("chat-report")));
$("chat-end").addEventListener("click", () => {
  const peer = state.chatPeer;
  if (!canEndChat(peer)) return showEndChat(peer);
  const ended = !!chats.get(peer).ended;
  if (endArmed !== peer) {
    endArmed = peer;
    $("chat-end").textContent = ended ? t("Tap again to remove") : t("Tap again to end");
    $("chat-end").classList.add("armed");
    clearTimeout(endTimer);
    endTimer = setTimeout(disarmEndChat, 3000);
    return;
  }
  disarmEndChat();
  // (ended, kept: Remove — this phone only, that row, nothing to ask the server)
  if (ended) return removeEnded(peer);
  // the demo: gone here at once, as the real one for the person ending it
  if (DEMO) {
    // (a pretend request ends with its chat, as the server ends a real one
    // — Requests.end_with_chat: round DA review, 2026-12-08)
    if (peer.pending === true) {
      peer.pending = false;
      scheduleIncomingRequest();
    }
    return closeChatWith(peer, "me");
  }
  if (!liveNow()) return transientBanner(CANT_REACH());
  userChannel
    .push("end_chat", { peer: peer.id })
    // gone: here at once (the server tells both — ours says "me": no message)
    .receive("ok", () => closeChatWith(peer, "me"))
    .receive("error", (e) => {
      // already gone (the other ended it first, or the sweeper did)
      if (e && e.reason === "none") return closeChatWith(peer, "me");
      // (a ride with them starting — an Accept won the race: nothing to
      // try again, the ride arrives and its chat stays: round SO review)
      if (e && e.reason === "in_ride") return;
      transientBanner(t("Couldn't end the chat — try again"));
    })
    .receive("timeout", () => transientBanner(t("Couldn't end the chat — try again")));
});

// ‹: the list — always, even with one other chat left (it jumped straight
// into that one: owner, 2026-11-07). Nothing is dropped while the window is
// open: a chat you opened and haven't written in yet stays in the list, to
// go back to without finding them on the map again; ✕ drops it
function backToList() {
  keepPlace();
  state.chatView = "list";
  renderChat();
  refreshControls();
}
$("chat-back").addEventListener("click", backToList);

function renderChat() {
  const box = $("chat-messages");
  msgCopy.close(); // its bubble is about to go
  // the list, newest on top: opened at the top; redrawn while it's on
  // screen (news, a reload), where you were (owner, 2026-11-07 — with more
  // than a screen of chats it opened at the bottom: the oldest)
  const listShown = !!box.querySelector(".chat-item");
  const listTop = listShown ? box.scrollTop : 0;
  box.innerHTML = "";
  $("chat").classList.toggle("chat-list-view", state.chatView === "list");
  if (state.chatView === "list") {
    $("chat-name").textContent = t("Chats");
    $("chat-dist").textContent = "";
    $("chat-photo").classList.add("hidden"); // the list's rows have their own
    showEndChat(null);
    // (the "about a block" note is off — index.html #chat-note)
    // $("chat-note").classList.add("hidden");
    $("chat-form").classList.add("hidden");
    // newest last message first; unread bold; how long ago (HoodChatList)
    const rows = HoodChatList.newestFirst([...chats].map(([peer, c]) => ({ peer, c, lastAt: c.lastAt, lastId: c.lastId })));
    rows.forEach(({ peer, c }) => {
      const item = document.createElement("div");
      item.className = "chat-item" + (c.unread ? " unread" : "");
      const img = document.createElement("img");
      img.className = "avatar avatar-mini";
      img.dataset.name = peer.name || "";
      img.src = peer.photo || HoodAvatar.url(peer.name);
      const info = document.createElement("div");
      info.className = "chat-item-info";
      const strong = document.createElement("strong");
      strong.textContent = peer.name;
      const last = document.createElement("span");
      last.className = "muted";
      // each in its own direction (an Arabic name, a Hebrew message)
      strong.dir = "auto";
      last.dir = "auto";
      // typed, not sent: "Draft" and that text (HoodChatList.preview)
      const line = HoodChatList.preview(c);
      // (ended, kept: how — greyed)
      if (c.ended) {
        item.classList.add("chat-item-ended");
        // (the app's words: the page's direction — dir="auto" took it from
        // the name: round 11)
        last.removeAttribute("dir");
        last.replaceChildren(...endedLineNodes(c.ended.why, peer.name || ""));
      } else if (line.draft) {
        const label = document.createElement("span");
        label.className = "chat-draft";
        label.textContent = t("Draft");
        last.append(label, " ", line.text);
      } else {
        last.textContent = line.text;
      }
      info.append(strong, last);
      const when = document.createElement("span");
      when.className = "chat-time muted";
      when.dataset.at = String(c.lastAt);
      when.textContent = HoodChatList.ago(Date.now() - c.lastAt);
      const side = document.createElement("div");
      side.className = "chat-item-side";
      side.appendChild(when);
      item.append(img, info, side);
      if (c.unread) {
        const dot = document.createElement("span");
        dot.className = "unread-dot";
        dot.textContent = c.unread;
        side.appendChild(dot);
      }
      item.addEventListener("click", () => openChat(peer));
      box.appendChild(item);
    });
    // more chats than this page (owner, 2026-11-14): the next page comes when
    // this row scrolls into view; a failed one is tried again on a tap
    if (chatsMore) box.appendChild(olderChatsRow());
    chatScrollTo(listTop);
    hideChatJump();
    return;
  } else if (state.chatPeer) {
    $("chat-name").textContent = state.chatPeer.name;
    $("chat-dist").textContent = distanceTo(state.chatPeer);
    // who you're talking to: the same photo as the chat list (their initial
    // without one)
    $("chat-photo").dataset.name = state.chatPeer.name || "";
    $("chat-photo").src = state.chatPeer.photo || HoodAvatar.url(state.chatPeer.name);
    $("chat-photo").classList.remove("hidden");
    showEndChat(state.chatPeer);
    // a rider's messages share their rough area with the person they write
    // to — the note saying so is off (index.html #chat-note; the privacy
    // page still says it)
    // $("chat-note").classList.toggle("hidden", state.mode !== "rider");
    $("chat-form").classList.remove("hidden");
    // (ended, kept: the box greyed — "Chat ended", nothing can be sent)
    chatBoxEnded(!!chatFor(state.chatPeer).ended);
    // not loaded yet: the header and the box, and "Loading…" (or Try again)
    // where the messages go — what's arrived meanwhile isn't drawn until
    // they come (loadChat). The test is "failed", never "loading": a failure
    // is drawn while the load is still finishing up
    if (chatFor(state.chatPeer).loaded === false) {
      box.appendChild(chatLoadingNote(chatFor(state.chatPeer)));
      chatStick.stuck = true;
      hideChatJump();
      return;
    }
    // drawing: every bubble follows (none is "new below you")
    chatStick.stuck = true;
    chatFor(state.chatPeer).msgs.forEach((m) => {
      if (m === chatLineMsg) box.appendChild(newMessagesLine());
      bubbleOf.set(m, appendBubble(m.text, m.mine, m));
    });
    // (ended, kept: how, and until when it can be reported)
    const cc = chatFor(state.chatPeer);
    if (cc.ended) box.appendChild(endedNote(state.chatPeer, cc.ended.why, cc.msgs, !!cc.ended.gone));
  }
  // (re)drawn: the newest at the bottom, nothing waiting below
  chatScrollTo(box.scrollHeight);
  chatStick.stuck = true;
  hideChatJump();
}

// "stuck to the bottom", remembered (HoodChatScroll.createStick): your own
// scrolling sets it, the app's scrolls and resizes don't
const chatStick = HoodChatScroll.createStick();

// the "New messages" line: above the first message that was unread when
// this chat was opened, if they didn't fit on screen — it stays put while
// you read (as Slack and Discord), gone the next time the chat is opened
let chatLineMsg = null;

// where you're reading the open chat, for a reload (softReload) to put you
// back: by MESSAGE, not by pixels — a reload brings the server's last 20
// (this phone may have had more) and drops this app's own notes ("📩
// requested a ride"), so what's above you changes (owner, 2026-11-08). The
// first message the server knows (its id) from the top of the screen down
// (on screen, or just below it), and how far from the top; the newest id
// you had, so only what's newer counts on ↓
// the chat on screen drawn again where you were reading — its "New
// messages" line and place kept (renderChat alone goes to the newest)
function redrawKeepingPlace() {
  const c = chats.get(state.chatPeer);
  const reading = c && state.chatView !== "list" ? readingPlace() : null;
  if (reading && reading.lineId != null) chatLineMsg = c.msgs.find((m) => m.id === reading.lineId) || null;
  renderChat();
  if (reading && !reading.stuck) backToReadingPlace(reading, c.msgs);
}

function readingPlace() {
  const box = $("chat-messages");
  const boxTop = box.getBoundingClientRect().top;
  const msgs = chats.has(state.chatPeer) ? chats.get(state.chatPeer).msgs : [];
  let anchor = null;
  for (const m of msgs) {
    const el = bubbleOf.get(m);
    if (m.id == null || !el || !el.isConnected) continue;
    const r = el.getBoundingClientRect();
    if (r.bottom > boxTop) {
      anchor = { id: m.id, offset: r.top - boxTop };
      break;
    }
  }
  const lastId = msgs.reduce((top, m) => (m.id != null && m.id > top ? m.id : top), -Infinity);
  // ↓'s count, the server's messages only — this app's notes among them are
  // dropped by the reload (they're the newest: what came in below you)
  const below = msgs.slice(Math.max(0, msgs.length - chatBelow)).filter((m) => m.id != null).length;
  // the "New messages" line, above the first message from it on that the
  // server knows (a note there is dropped by the reload)
  const from = chatLineMsg ? msgs.indexOf(chatLineMsg) : -1;
  const lineMsg = from > -1 ? msgs.slice(from).find((m) => m.id != null) : null;
  return { stuck: chatStick.stuck, below, lineId: lineMsg ? lineMsg.id : null, anchor, lastId };
}

// …and back there, the chat drawn again: that message where it was. Gone
// (older than the server's last 20): the top — the oldest there is, the
// nearest to where you were (the old pixel position, in a shorter list,
// landed far newer — owner, 2026-11-08). ↓ counts their messages newer
// than any you had.
// Ending up at the newest (the notes below you gone): at the bottom, as if
// you'd scrolled there — no ↓, new ones follow
function backToReadingPlace(place, msgs) {
  const box = $("chat-messages");
  const m = place.anchor && msgs.find((x) => x.id === place.anchor.id);
  const el = m && bubbleOf.get(m);
  if (el) chatScrollTo(box.scrollTop + (el.getBoundingClientRect().top - box.getBoundingClientRect().top) - place.anchor.offset);
  else if (place.anchor) chatScrollTo(0);
  // (none at all: only this app's notes from the top of the screen down —
  // gone with the reload, so the newest, where renderChat left it)
  // (the scroll event after the redraw would say so too, a frame later —
  // ↓ flashed up for that frame)
  chatStick.stuck = HoodChatScroll.atEdge(box);
  chatBelow = chatStick.stuck
    ? 0
    : Math.min(place.below + msgs.filter((x) => !x.mine && x.id != null && x.id > place.lastId).length, CHAT_KEEP);
  updateChatJump();
}

function newMessagesLine() {
  const line = document.createElement("div");
  line.className = "chat-line";
  line.textContent = t("New messages");
  return line;
}

function removeNewMessagesLine() {
  chatLineMsg = null;
  const line = $("chat-messages").querySelector(".chat-line");
  if (!line) return;
  line.remove();
  // the list is a line shorter: the browser moves it up to fit, and that
  // move would read as YOU scrolling up (↓ at the bottom — the gate caught
  // it on a busy machine, owner 2026-11-05). At the bottom: put back there
  // by the app itself, so the move is the app's own
  if (chatStick.stuck) chatScrollTo($("chat-messages").scrollHeight);
}

// opened with unread messages: more than a screen of them → at the line,
// near the top, reading down from there; else (or none) at the newest,
// as renderChat left it (HoodChatScroll.openAt)
function openAtLine() {
  const box = $("chat-messages");
  const line = box.querySelector(".chat-line");
  const lineTop = line ? line.getBoundingClientRect().top - box.getBoundingClientRect().top + box.scrollTop : null;
  const at = HoodChatScroll.openAt({ lineTop, scrollHeight: box.scrollHeight, clientHeight: box.clientHeight });
  if (at === "bottom") {
    removeNewMessagesLine();
    return;
  }
  chatScrollTo(at);
  chatStick.stuck = false;
  updateChatJump();
}

// ↓: shown whenever you're scrolled up; its badge counts the messages that
// came in below you (HoodChatScroll.jump). A tap takes you to the newest;
// reaching the bottom yourself clears it
let chatBelow = 0;

function updateChatJump() {
  const j = HoodChatScroll.jump({ stuck: chatStick.stuck, below: chatBelow });
  // clear of the list's scrollbar: its width as measured — a computer's
  // takes ~15px, a phone's floats over the text and takes none (owner,
  // 2026-11-06: the badge sat on the scrollbar). Full width minus the
  // inside minus borders (MDN clientWidth)
  if (j.show) {
    const box = $("chat-messages");
    const cs = getComputedStyle(box);
    const bar = box.offsetWidth - box.clientWidth - parseFloat(cs.borderLeftWidth) - parseFloat(cs.borderRightWidth);
    $("chat").style.setProperty("--chat-scrollbar", `${Math.max(0, Math.round(bar))}px`);
  }
  $("chat-jump").classList.toggle("hidden", !j.show);
  $("chat-jump-count").textContent = j.badge || "";
  $("chat-jump-count").classList.toggle("hidden", !j.badge);
}

function hideChatJump() {
  chatBelow = 0;
  $("chat-jump").classList.add("hidden");
  $("chat-jump-count").classList.add("hidden");
}

$("chat-jump").addEventListener("click", () => {
  const box = $("chat-messages");
  chatScrollTo(box.scrollHeight);
  chatStick.stuck = true;
  hideChatJump();
});

// your own scrolling decides "stuck to the bottom" (HoodChatScroll)
$("chat-messages").addEventListener("scroll", () => {
  // the list: no "stuck to the bottom", no ↓ (its newest are on top)
  if (state.chatView === "list") return;
  chatStick.onScroll($("chat-messages"));
  if (chatStick.stuck) hideChatJump();
  else updateChatJump();
  readSeenSoon();
});

// the list or the visible area changed size (the keyboard opening or
// closing, a rotation): a reader at the bottom stays there. Both, because
// phones differ — iPhone and current Chrome/Firefox shrink only the visible
// area (visualViewport), some browsers shrink the page (ResizeObserver)
// The decision is made now and done a frame later — and only if the reader
// is STILL stuck then: a chat opened in between at its "New messages" line
// isn't (openAtLine), and was sent to the bottom past its unread messages
// (the gate caught it on a busy machine, owner 2026-11-07)
function onChatResize() {
  readSeenSoon();
  const keep = chatStick.resizeStarted();
  requestAnimationFrame(() => {
    // (never the list: its newest are on top — it stays where it is)
    if (keep && chatStick.stuck && state.chatView !== "list") chatScrollTo($("chat-messages").scrollHeight);
    setTimeout(() => {
      chatStick.resizeDone();
      // left AT the very bottom by the resize (the keyboard closing a few
      // px from the end): following again, no ↓ — it stayed showing at the
      // bottom (review, 2026-11-20)
      // (the panel open: closed, the box shrinks to nothing — "at its very
      // end", a reader who'd scrolled up taken for one at the bottom)
      if (!chatStick.stuck && state.chatView !== "list" && !$("chat").classList.contains("hidden") && HoodChatScroll.atEdge($("chat-messages"))) {
        chatStick.stuck = true;
        hideChatJump();
        readSeenSoon();
      }
    }, 1);
  });
}
if ("ResizeObserver" in window) new ResizeObserver(onChatResize).observe($("chat-messages"));
if (window.visualViewport) window.visualViewport.addEventListener("resize", onChatResize);

// ===== The chat over the keyboard (owner, 2026-11-17: on an iPhone the
// chat was squished; 2026-11-21: "I just want it to push up, the same size
// it had before") =====
// Typing, with the on-screen keyboard up: the chat keeps the height it had
// and sits right on top of the keyboard — shorter only when there isn't
// room above it. Measured as the guides do (visualViewport: the one keyboard
// measure Safari has — iOS never resizes the page for it, it shrinks what's
// visible and may scroll the page to the text box): the visible area's
// bottom, in the page (pageTop + height), is the keyboard's top. Followed on
// its resize AND scroll. The keyboard is told from the page's own height —
// its layout, never window.innerHeight alone: on some iPhones that shrinks
// with the keyboard too, and the first fix, comparing the two, saw no
// keyboard and never ran (owner's iPhone, 2026-11-21). A browser that
// shrinks the whole page instead: the height the chat had before you tapped
// is kept, not 48% of a smaller page. Not typing: back where it was — only
// while you type is the keyboard area trusted (iOS 26 can report a leftover
// one after it closes; Apple forums 800125, WebKit 297779).
const KB_GAP = 8; // px kept above the chat when it has to be shorter
const KB_MIN = 80; // px: less than this left out isn't a keyboard (a toolbar)
// the page's height and the chat's, as they were when you tapped the box
let kbBefore = null;
function chatTyping() {
  return document.activeElement === $("chat-input") && !$("chat").classList.contains("hidden");
}
function pageHeight() {
  return Math.max(document.documentElement.clientHeight, window.innerHeight);
}
function noteKbBefore() {
  const chat = $("chat");
  if (chat.classList.contains("hidden")) return;
  // (lifted already — the screen turned while typing: measured as it lies,
  // the lift taken off for that one reading)
  const lifted = chat.classList.contains("kb");
  if (lifted) {
    chat.classList.remove("kb");
    chat.style.top = chat.style.bottom = chat.style.height = "";
  }
  const prev = kbBefore;
  const width = window.innerWidth;
  const facing = screenFacing();
  let page = pageHeight();
  let height = chat.getBoundingClientRect().height;
  // turned while typing on a browser that shrinks the whole page for the
  // keyboard: what's measured now is ALREADY shrunk by it — the keyboard
  // lost, the chat 48% of the smaller page (review, 2026-11-21). The turned
  // page's height from the old one (its width and height swap places), and
  // the chat as the stylesheet sizes it there — only for a real turn
  if (prev && touchScreen() && prev.facing !== facing) {
    const turned = (prev.page * prev.width) / width;
    if (page < turned - KB_MIN) {
      page = turned;
      // (turned sideways: a side sheet then, under the top bar to the bottom)
      height = width >= 1.5 * turned && turned <= SIDE_MAX_H ? turned - topbarHeight() : Math.min(CHAT_SHARE * turned, CHAT_MAX);
    }
  }
  kbBefore = { page, chat: height, width, facing };
  if (lifted) chat.classList.add("kb");
}
// a phone's or a tablet's screen — the only ones with a keyboard ON it: a
// computer's window made shorter while typing was taken for one. By its
// main pointer being a finger: a touch laptop has touch points too, but a
// touchpad or a mouse first (reviews, 2026-11-21)
function touchScreen() {
  return !!window.matchMedia && window.matchMedia("(pointer: coarse)").matches;
}
// which way the screen faces — a real turn, not a narrower window (an
// iPad's Split View, a Fold folded: those were taken for a turn — review,
// 2026-11-21)
function screenFacing() {
  const o = screen.orientation;
  if (o && o.type) return o.type.startsWith("portrait") ? "portrait" : "landscape";
  return screen.width > screen.height ? "landscape" : "portrait";
}
// the chat's height as styles.css sets it (.chat: min(48dvh, 420px)) — for
// a page the keyboard is shrinking, where it can't be measured
const CHAT_SHARE = 0.48;
const CHAT_MAX = 420;
// an element's top in the page, from page places only (offsetTop up its
// offsetParents) — the same in every browser however the page or the
// visible area is scrolled (fitChatToKeyboard). Whole pixels, and a
// positioned parent's border or transform is left out — exact here: the
// chat's chain is body alone (#screen-map isn't positioned), at 0, no
// borders or transforms (styles.css resets them)
function pageTopOf(el) {
  let top = 0;
  for (let e = el; e; e = e.offsetParent) top += e.offsetTop;
  return top;
}
function fitChatToKeyboard() {
  const chat = $("chat");
  const vv = window.visualViewport;
  // (the screen turned while typing: its size afresh — tapped sideways and
  // turned upright, the chat kept the sideways height: review, 2026-11-21)
  if (chatTyping() && (!kbBefore || kbBefore.width !== window.innerWidth)) noteKbBefore();
  // (the page's height as it was when you tapped: only a phone's or a
  // tablet's whole page shrinks for a keyboard)
  const full = Math.max(pageHeight(), kbBefore && touchScreen() ? kbBefore.page : 0);
  const keyboard = !!vv && chatTyping() && !!kbBefore && full - vv.height > KB_MIN;
  if (!keyboard) {
    if (chat.classList.contains("kb")) {
      chat.classList.remove("kb");
      chat.style.top = chat.style.bottom = chat.style.height = "";
      chat.style.removeProperty("--kb-below");
    }
    if (!chatTyping()) kbBefore = null;
    return;
  }
  // (the host's place in the PAGE, from page places only — never an
  // on-screen place plus a scroll: Safari's window.scrollY is the visible
  // area's top, not the page's (WebKit 170981 — the chat sat that far above
  // the keyboard, the map between: second review, 2026-11-22), and where
  // Safari measures on-screen places from is reported both ways (WebKit
  // 257375 vs a real iPhone, shyden #934 — fifth review). Only the visible
  // area's own page numbers (pageTop, height) decide where the chat goes)
  const hostTop = pageTopOf(chat.offsetParent || document.body);
  // (never taller than what's visible: a 120 px minimum put the name and
  // close button above it, ~100 px left on a sideways phone — review,
  // 2026-11-21)
  const height = Math.min(Math.max(Math.min(kbBefore.chat, vv.height - KB_GAP), 120), vv.height);
  // (only when it isn't yet: adding it again still rewrites the attribute —
  // the side sheet's observer re-ran on every keyboard event: fifth review)
  if (!chat.classList.contains("kb")) chat.classList.add("kb");
  chat.style.top = `${vv.pageTop + vv.height - height - hostTop}px`;
  chat.style.bottom = "auto";
  chat.style.height = `${height}px`;
  // what the keyboard covers, from its top to the page's bottom: the chat's
  // own color is carried down over it (styles.css .chat.kb::after) — the
  // iOS 26 keyboard is see-through with rounded corners, and the light map
  // under it lit its corners white (owner's iPhone, 2026-11-22). In the
  // page's own numbers, to its bottom and never past it: nothing new to
  // scroll; scrolled all the way down to the text box there's nothing of the
  // page under the keyboard (0), nor in a browser that shrinks the whole
  // page. Never window.scrollY: Safari's is the visible area's top, not the
  // page's (WebKit 170981) — the color hung past the bottom and the page
  // grew with every drag (review, 2026-11-22)
  // (…to the map's bottom where that's lower: iOS 26 can make 100dvh a few
  // px more than the page's measured height — a strip of map was left;
  // whole pixels rounded DOWN: half a pixel past the bottom is a page to
  // scroll — third review, 2026-11-22)
  const map = $("screen-map");
  // (its exact height: offsetHeight is rounded, up as well — the color
  // could end a fraction of a pixel past the map, a page to scroll. A size
  // is the same however on-screen places are measured — sixth review)
  const mapBottom = pageTopOf(map) + map.getBoundingClientRect().height;
  const below = Math.max(document.documentElement.clientHeight, mapBottom) - (vv.pageTop + vv.height);
  chat.style.setProperty("--kb-below", `${Math.max(0, Math.floor(below))}px`);
}
// ===== Sideways: the chat a side sheet (owner's iPhone, 2026-11-22: "so
// squished, can't see text") — styles.css does the sheet (the same query);
// here what's BESIDE it: html.chat-side + --sheet-w move the banner and the
// bottom buttons into the map beside it, and the map is told the sheet
// covers that side — its padding (as map apps do: Google Maps SDK
// setPadding), so "center on me" and every move centers in what you see.
// The padding changed without the picture moving: the map's middle set to
// the place already shown at the new middle (a jump when it opens or closes
// is what padding alone does — DEFRA interactive-map #570). The hexes
// listened to don't change: the map's whole box is still in view, the cars
// under the sheet only hidden by it.
const SIDE_MAX_H = 480; // px: Material 3's "compact height" (< 480dp)
// (and truly wide — a turned phone is ~1.8–2.4 times as wide as tall: a
// page an upright phone's keyboard shrank can come out just wider than
// tall, "landscape" to the media query — MDN's orientation note; review,
// 2026-11-22)
const SIDE_SHEET = `(orientation: landscape) and (max-height: ${SIDE_MAX_H}px) and (min-aspect-ratio: 3/2)`;
const sideSheetQuery = window.matchMedia(SIDE_SHEET); // (one, kept: it's live)
// (a page place plus a size — never an on-screen place: with Safari's page
// scrolled for a keyboard the bar's on-screen bottom came out short,
// negative even, and the sheet started over it — second review, 2026-11-22)
function topbarHeight() {
  const tb = document.querySelector(".topbar");
  return Math.round(pageTopOf(tb) + tb.getBoundingClientRect().height);
}
function updateSideSheet() {
  const chat = $("chat");
  const html = document.documentElement;
  const on = !chat.classList.contains("hidden") && sideSheetQuery.matches;
  const rtl = html.dir === "rtl";
  const W = document.documentElement.clientWidth;
  // (page places, as fitChatToKeyboard: never an on-screen place)
  const w = on ? (rtl ? W - chat.offsetLeft : chat.offsetLeft + chat.offsetWidth) : 0;
  // the notch on the far side: the map beside the sheet ends there — its
  // middle, the banner's and the buttons' all between the two (third and
  // fourth reviews, 2026-11-22: counted for the banner only, "center on
  // me" ~23 px off it)
  const ins = on ? safeInsets() : null;
  const end = on ? Math.round(rtl ? ins.left : ins.right) : 0;
  const was = html.classList.contains("chat-side") ? html.style.getPropertyValue("--sheet-w") : "";
  html.classList.toggle("chat-side", on);
  if (on) {
    html.style.setProperty("--sheet-w", `${w}px`);
    // the map beside it: its middle and its width
    const mapW = W - w - end;
    const mid = rtl ? end + mapW / 2 : w + mapW / 2;
    // (how far that is from the screen's middle: what's centred there moves
    // by it — styles.css html.chat-side, `translate`)
    html.style.setProperty("--map-shift", `${mid - W / 2}px`);
    html.style.setProperty("--map-w", `${mapW}px`);
    html.style.setProperty("--map-end", `${end}px`);
  } else ["--sheet-w", "--map-shift", "--map-w", "--map-end"].forEach((v) => html.style.removeProperty(v));
  if ((on ? `${w}px` : "") !== was) refitBanner();
  if (!map) return;
  // (the map on its way somewhere — a glide, a search's step: padded when
  // it gets there, not cut short — second review, 2026-11-22)
  if (map.isMoving()) {
    if (!sideSheetWaiting) {
      sideSheetWaiting = true;
      map.once("moveend", () => {
        sideSheetWaiting = false;
        updateSideSheet();
      });
    }
    return;
  }
  const box = map.getContainer();
  const size = `${box.clientWidth}x${box.clientHeight}`;
  const turned = sideSheetBox !== null && sideSheetBox !== size;
  sideSheetBox = size;
  const pad = { top: 0, bottom: 0, left: rtl ? end : w, right: rtl ? w : end };
  const cur = map.getPadding();
  if (Math.round(cur.left) === pad.left && Math.round(cur.right) === pad.right) return;
  // (the map resizes itself only from its own observer, which runs AFTER
  // the window's resize and the media query's change — padded against its
  // old size mid-turn, the map jumped: what you looked at went off screen.
  // Sized first — review, 2026-11-22. Only before a padding change: on
  // every window resize it was ~60 resizes a second dragging a computer's
  // window edge, each a move — fourth review)
  const canvas = map.getCanvas();
  if (canvas.clientWidth !== box.clientWidth || canvas.clientHeight !== box.clientHeight) map.resize();
  // turned (the screen a new size): what you were looking at — the map's
  // middle — stays the middle of what you see, beside the sheet now. The
  // chat opened or closed (the same screen): the picture holds still, the
  // middle set to the place already shown at the new middle
  // (marked as the sheet's: what's shown doesn't move, so it isn't "you
  // moved the map" — find the nearest and its watch go on: second review)
  // Re-centred instead (the middle you looked at the middle of what you see)
  // when held still would be wrong (third review, 2026-11-22): a search
  // looking — its sums take where it looks from as drawn in the middle of
  // what's shown, ~200 px off held still; or the place in the middle
  // would end up under the sheet (with the notch on its side the sheet is
  // wider than half the screen — you, after "center on me", hidden)
  const shownMid = (cur.left + box.clientWidth - cur.right) / 2;
  const hidden = rtl ? shownMid > box.clientWidth - w - SIDE_CLEAR : shownMid < w + SIDE_CLEAR;
  // (…and closing what opening re-centred re-centres it back: a real iPhone
  // sideways reports its insets on BOTH sides, the sheet always wider than
  // half the screen — opening re-centred, closing held still, and each open
  // and close walked the view ~190 px. Both ways keep the map's middle:
  // back exactly where it was — fifth review, 2026-11-22)
  // (kept while it stays open — a new width, the notch moving — so the
  // close still goes back. A turn's re-centring isn't one to undo: the
  // picture after a turn is new, closing then holds it still)
  const back = !on && sideSheetRecentred;
  sideSheetRecentred = on && (sideSheetRecentred || (!turned && (nearLooking || hidden)));
  if (sideSheetRecentred || back || turned || nearLooking) return void map.jumpTo({ padding: pad }, { sideSheet: true });
  const middle = map.unproject([(pad.left + box.clientWidth - pad.right) / 2, box.clientHeight / 2]);
  map.jumpTo({ center: middle, padding: pad }, { sideSheet: true });
}
let sideSheetRecentred = false; // the sheet's last padding re-centred the map (closing: back the same way)
let sideSheetBox = null; // the map's box at the last look: a new size is a turn
const SIDE_CLEAR = 24; // px: the middle this close to the sheet counts as under it
let sideSheetWaiting = false; // padded once the map's move ends
// the top bar's height, for the sheet's top (styles.css --topbar-h): it
// grows with the notch's inset and a longer title. Its BORDER box — the
// inset is its padding (the content box stays the same: never fired)
new ResizeObserver(() => {
  document.documentElement.style.setProperty("--topbar-h", `${topbarHeight()}px`);
  updateSideSheet();
}).observe(document.querySelector(".topbar"), { box: "border-box" });
// opened, closed, lifted onto the keyboard (its class), turned or resized;
// or the sheet itself a new size with no resize at all — the notch moving
// sides (a phone turned the other way round): its inset is the sheet's
// (review, 2026-11-22). Its BORDER box: the inset is padding — its content
// box stays the same size, and a plain observer never fired
new MutationObserver(updateSideSheet).observe($("chat"), { attributes: true, attributeFilter: ["class"] });
new ResizeObserver(updateSideSheet).observe($("chat"), { box: "border-box" });
// (…and the notch on the FAR side: #safe-probe's own observer, initMap —
// third review, 2026-11-22)
sideSheetQuery.addEventListener("change", updateSideSheet);
window.addEventListener("resize", updateSideSheet);

if (window.visualViewport) {
  window.visualViewport.addEventListener("resize", fitChatToKeyboard);
  window.visualViewport.addEventListener("scroll", fitChatToKeyboard);
}
// (the chat's height noted at once, before the keyboard moves anything)
$("chat-input").addEventListener("focus", () => {
  noteKbBefore();
  requestAnimationFrame(fitChatToKeyboard);
});
// iOS 26: after the keyboard closes, the visible area can stay OFFSET
// (offsetTop left non-zero — Apple forums 800154) or SHORT with its offset
// back at 0 (forums 800125); WebKit 297779, 300523 — Apple's bug, fixed in
// 26.1 per the forums, back in reports since. What's reported to work on
// real iPhones: the page scrolled 1 px and back, so iOS measures again
// (Sedna.UI #172; glazelab #6). This page is exactly the screen's height —
// nothing to scroll: the nudge was clamped to nothing and never worked. It
// gets 1 px to scroll for that moment, and is put back at once (owner,
// 2026-11-21: "fix it according to what online says works"). Not while
// pinched in: the visible area is smaller on purpose then. Back a moment
// LATER: down and straight back in one go reach iOS as one "stay put"
// (WebKit merges pending scroll requests — review, 2026-11-21); the working
// fixes scroll back ~50 ms on, by a timer, not a frame (glazelab #6;
// Sedna.UI f5fa53c: "under load the pixel scrolled down could stay down")
const NUDGE_BACK_MS = 50;
let nudging = false;
function nudgeViewport() {
  if (nudging) return;
  nudging = true;
  const html = document.documentElement;
  const before = html.style.minHeight;
  html.style.minHeight = "calc(100% + 1px)";
  const y = window.scrollY;
  window.scrollTo(window.scrollX, y + 1);
  setTimeout(() => {
    window.scrollTo(window.scrollX, y);
    html.style.minHeight = before;
    nudging = false;
  }, NUDGE_BACK_MS);
}
$("chat-input").addEventListener("blur", () => {
  requestAnimationFrame(fitChatToKeyboard);
  setTimeout(() => {
    const vv = window.visualViewport;
    if (!vv || chatTyping() || Math.abs((vv.scale || 1) - 1) >= 0.01) return;
    const short = Math.max(document.documentElement.clientHeight, window.innerHeight) - vv.height - vv.offsetTop;
    if (vv.offsetTop < 1 && short <= 1) return;
    nudgeViewport();
  }, 350);
});

// the list's times age on screen ("now" → "1m" → …): redrawn every 30 s
// while it's open — the times only, the rows stay put
setInterval(() => {
  if (state.chatView !== "list" || $("chat").classList.contains("hidden")) return;
  for (const el of $("chat-messages").querySelectorAll(".chat-time"))
    el.textContent = HoodChatList.ago(Date.now() - Number(el.dataset.at));
}, 30_000);

// ===== Read up to (HoodReadStore) =====
// their messages from the server (not your own, not local notes like
// "📩 requested a ride"): what unread counts
function theirMsgs(peer) {
  const c = chatFor(peer);
  const here = c.msgs.filter((m) => !m.mine && m.id != null).map((m) => ({ ts: m.ts, id: m.id }));
  // not opened since a reload: the summary's (and what's come since)
  const s = (c.summary && c.summary.theirs) || [];
  if (!s.length) return here;
  const ids = new Set(s.map((m) => m.id));
  return [...s.map((m) => ({ ts: m.ts, id: m.id })), ...here.filter((m) => !ids.has(m.id))];
}

// after a rebuild (opening the app, a reconnect): unread = their messages
// after each chat's bookmark — what came while you were away
function applyReadState() {
  if (DEMO) return;
  const s = storageOrNull();
  const convs = [...chats].filter(([, c]) => c.server).map(([p]) => ({ peerId: p.id, theirs: theirMsgs(p) }));
  // (no bookmarks yet — a new phone, cleared storage: what's here is all
  // unread — it's only what waited on the server, never seen here)
  const note = HoodReadStore.read(s, state.realUser.id) || {};
  const r = HoodReadStore.reconcile(note, convs, null);
  chats.forEach((c, p) => {
    // (+ a chat not loaded yet: what the server counted before its new message)
    // (never past what a chat keeps: CHAT_KEEP — else the "New messages"
    // line had no message to go above, and the chat opened at the newest)
    // (not the chat being read: its count is what's on screen — readSeen —
    // with this phone's notes in it, which the marks can't count: a page of
    // older chats arriving made 2 unread 1, Fay's message taken as read
    // unseen; review, 2026-11-20)
    if (chatOnScreen(p) && c.loaded !== false) return;
    // (+ this phone's notes still unread — the marks can't count them: a
    // page of older chats arriving made a list chat's 2 unread 1; review,
    // 2026-11-20)
    if (c.server)
      c.unread = Math.min(
        (r.unread[p.id] || 0) + (c.loaded === false ? c.restUnread || 0 : 0) + unreadNotes(c, r.note[p.id]),
        c.loaded === false ? CHAT_KEEP : theirsKept(c)
      );
  });
  // (+ this phone's marks for chats on pages not loaded yet: kept until
  // their page comes — every page here, a chat not among them has ended)
  HoodReadStore.save(s, state.realUser.id, chatsMore ? HoodReadStore.keepUnloaded(r.note, note, convs, READ_KEEP_UNLOADED) : r.note);
}

// this chat was seen: its bookmark moves to its newest message
function markSeen(peer, upTo = null) {
  if (DEMO) return;
  const s = storageOrNull();
  // read up to `upTo` ([ts, id]: the last of theirs SEEN — owner,
  // 2026-11-20), else all of theirs
  const theirs = upTo ? theirMsgs(peer).filter((m) => !HoodReadStore.newer(m, upTo)) : theirMsgs(peer);
  HoodReadStore.save(s, state.realUser.id, HoodReadStore.seen(HoodReadStore.read(s, state.realUser.id) || {}, peer.id, theirs));
}

function openChat(peer) {
  if (reqForm && reqForm.peer !== peer) endRequestForm();
  if (state.chatPeer !== peer) keepPlace();
  const c = olderChat(peer, false);
  // the box holds THIS chat's draft (another's stays with them)
  $("chat-input").value = c.draft;
  // a place kept before a reload, its chat not on the first page then
  if (!isEndedRow(peer)) {
    if (!c.place && placesWaiting.has(peer.id)) c.place = placesWaiting.get(peer.id);
    placesWaiting.delete(peer.id);
  }
  updateChatCount();
  state.chatPeer = peer;
  state.chatView = "msgs";
  // not loaded since a reload: "Loading…" while its messages come
  // (loadChat) — nothing read, no line, until they're drawn
  if (c.loaded === false) {
    chatLineMsg = null;
    c.failed = false;
    $("chat").classList.remove("hidden");
    renderChat();
    refreshControls();
    if (!c.loading) loadChat(peer, c);
    return;
  }
  // the line goes above the first of what's unread now — read only as
  // they're SEEN (readSeen: owner, 2026-11-20 — opening read them all, most
  // below the screen)
  const first = HoodChatScroll.firstUnread(c.msgs, c.unread);
  chatLineMsg = first >= 0 ? c.msgs[first] : null;
  // the panel shown FIRST, then drawn: a hidden box can't scroll, so drawn
  // while hidden the chat appeared at its oldest message and jumped to the
  // newest a frame later (owner, 2026-11-05 — measured: the top painted)
  $("chat").classList.remove("hidden");
  renderChat();
  // scrolled up when you left it: back exactly there (owner, 2026-11-20);
  // else — first opened, or caught up at the bottom — at the line, or the
  // newest
  if (!backToPlace(c)) openAtLine();
  chatBelow = c.unread;
  updateChatJump();
  readSeenSoon();
  refreshControls();
}

// kept places whose chat a reload didn't bring (a later page of the list):
// by the person's id, until their chat is opened (softReload, openChat)
const placesWaiting = new Map();

// where you were in a chat when you left it (closed, ‹ to the list, another
// chat opened): scrolled up, the message at the top of the screen and how
// far down — and the first from there the server knows (its id: a reload,
// after a phone's lock, makes every chat afresh — review, 2026-11-20); at
// the bottom (caught up), nothing — it opens as a new one does
function keepPlace() {
  const peer = state.chatPeer;
  if (!peer || !chatOnScreen(peer) || !chats.has(peer)) return;
  const c = chats.get(peer);
  if (c.loaded === false) return;
  const box = $("chat-messages");
  c.place = null;
  if (chatStick.stuck) return;
  const boxTop = box.getBoundingClientRect().top;
  let place = null;
  for (const m of c.msgs) {
    const el = bubbleOf.get(m);
    if (!el || !el.isConnected) continue;
    const r = el.getBoundingClientRect();
    if (r.bottom <= boxTop) continue;
    if (!place) place = { msg: m, offset: r.top - boxTop, id: null, idOffset: 0 };
    if (m.id != null) {
      place.id = m.id;
      place.idOffset = r.top - boxTop;
      break;
    }
  }
  c.place = place;
}

// …and back there, the chat drawn: that message where it was (or, the chat
// made afresh by a reload, the one with its id) → true; gone (no longer
// kept), or none kept → false
function backToPlace(c) {
  const place = c.place;
  c.place = null;
  if (!place) return false;
  let el = place.msg && bubbleOf.get(place.msg);
  let offset = place.offset;
  if (!el || !el.isConnected) {
    const m = place.id != null && c.msgs.find((x) => x.id === place.id);
    el = m && bubbleOf.get(m);
    offset = place.idOffset;
  }
  if (!el || !el.isConnected) return false;
  const box = $("chat-messages");
  chatScrollTo(box.scrollTop + (el.getBoundingClientRect().top - box.getBoundingClientRect().top) - offset);
  // (at the bottom only AT it, as your own scroll: within 60 px it hid ↓
  // and read the one still below — review, 2026-11-20)
  chatStick.stuck = HoodChatScroll.atEdge(box);
  return true;
}

// The open chat's unread, read only as they're SEEN (owner, 2026-11-20 — as
// Telegram): a message once its end is on screen (HoodChatScroll.seenThrough)
// — the count goes down as you scroll, the server told "read up to here",
// never more. Never while the app is out of sight. Measured once a frame,
// after the browser's own layout (a scroll, a new message, opening, a
// resize, coming back to the app)
let readSeenPending = false;
function readSeenSoon() {
  if (readSeenPending) return;
  readSeenPending = true;
  requestAnimationFrame(() => {
    readSeenPending = false;
    readSeen();
  });
}
function readSeen() {
  const peer = state.chatPeer;
  if (!peer || document.hidden || chatCovered() || !chatOnScreen(peer) || !chats.has(peer)) return;
  const c = chats.get(peer);
  if (c.loaded === false) return;
  // nothing unread (read on another phone meanwhile, say): ↓ counts none
  // either — it kept its number (review, 2026-11-20)
  if (!(c.unread > 0)) {
    if (chatBelow !== c.unread) {
      chatBelow = c.unread;
      if (!chatStick.stuck) updateChatJump();
    }
    return;
  }
  const first = HoodChatScroll.firstUnread(c.msgs, c.unread);
  if (first < 0) return;
  // "at the newest" allows a few pixels short of the very bottom (a finger's
  // nudge isn't scrolling up — HoodChatScroll.SLACK_PX): the chat grown a
  // little under you, the newest message sat just below the edge, never
  // counted seen (2026-11-20, a rare miss caught by its log). At the newest
  // means at the very bottom
  const msgBox = $("chat-messages");
  if (chatStick.stuck && msgBox.scrollHeight - msgBox.scrollTop - msgBox.clientHeight > 1) chatScrollTo(msgBox.scrollHeight);
  const unread = c.msgs.slice(first).filter((m) => !m.mine);
  const items = [];
  for (const m of unread) {
    const el = bubbleOf.get(m);
    if (!el || !el.isConnected) break;
    const r = el.getBoundingClientRect();
    items.push({ top: r.top, bottom: r.bottom });
  }
  const box = $("chat-messages").getBoundingClientRect();
  const n = HoodChatScroll.seenThrough({ items, viewTop: box.top, viewBottom: box.bottom });
  if (!n) {
    // (the count lowered elsewhere — keepChat: ↓ follows it)
    if (chatBelow !== c.unread) {
      chatBelow = c.unread;
      if (!chatStick.stuck) updateChatJump();
    }
    return;
  }
  c.unread -= n;
  // (their request's note seen — itself, on screen: a reload doesn't count
  // it unread again; another message read above it isn't it — review)
  if (peer.pending === true && peer.pendingReq != null && unread.slice(0, n).some((m) => m.req === peer.pendingReq)) markReqSeen(peer.id, peer.pendingReq);
  // the mark: the last SEEN of theirs (an id)
  const known = unread.slice(0, n).filter((m) => m.id != null && m.ts != null);
  const last = known[known.length - 1];
  // (ended, kept: the server has no chat — read here, kept so; never this
  // phone's read mark: the live chat with them is another)
  if (c.ended) {
    if (!DEMO && isEndedRow(peer)) HoodChatStore.updateEnded(storageOrNull(), state.realUser.id, peer.id, peer.endedKey, { unread: c.unread });
  } else if (last) markSeen(peer, [last.ts, last.id]);
  chatBelow = c.unread;
  if (!chatStick.stuck) updateChatJump();
  refreshControls();
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden) return;
  backToUnread();
  readSeenSoon();
});

// At the bottom while what came was out of sight (the app in the background,
// or a reconnect after a phone's lock): the chat followed them down unseen —
// everything above the screen would count as scrolled past, read though
// never seen (review, 2026-11-20). Placed as opening does instead: at the
// "New messages" line above the first of them, if they don't fit
function backToUnread() {
  const peer = state.chatPeer;
  if (!peer || !chatOnScreen(peer) || !chats.has(peer) || !chatStick.stuck) return;
  const c = chats.get(peer);
  if (c.loaded === false || !(c.unread > 0)) return;
  const first = HoodChatScroll.firstUnread(c.msgs, c.unread);
  if (first < 0) return;
  chatLineMsg = c.msgs[first];
  renderChat();
  openAtLine();
  chatBelow = c.unread;
  updateChatJump();
}

// ===== Light reload: a chat's messages when it's opened (owner, 2026-11-08) =====
// A chat opened (or written to) before its page of the list came asks for
// its messages (GET /api/chat) — since store and forward (4b) a reload
// brings the rest with what waits in them, the history from this phone.
// What arrives meanwhile is held in it (receiveMsg) and put
// together with the answer (HoodChatMerge). The marks are on the chat
// object itself: a reload or a closed chat makes a new one, and an answer
// for the old one is dropped. Given up after CHAT_LOAD_MS — the reading of
// the answer included (a stalled download): "Couldn't load messages — try
// again".
const CHAT_LOAD_MS = 20000;
// its chat on screen (not the list)
const chatOnScreen = (peer) => !$("chat").classList.contains("hidden") && state.chatView === "msgs" && state.chatPeer === peer;
// …but COVERED: a place being picked (the chat hidden) or the request form
// over it. Drawn as ever, never read meanwhile — as the app in the
// background (document.hidden) — and its messages bannered; uncovered, it
// goes back to the first unread first, then reads what's seen
// (chatUncovered). Rounds J3/K3/L2/M2, 2026-12-05: "not on screen" while
// covered also stopped its drawing — left on "Loading…", messages undrawn
const chatCovered = () => !!state.pickArmed || reqFormOpen();
function chatUncovered() {
  requestAnimationFrame(() => {
    if (chatCovered() || document.hidden) return;
    backToUnread();
    readSeen();
  });
}
const chatListShown = () => !$("chat").classList.contains("hidden") && state.chatView === "list";

async function loadChat(peer, c) {
  c.loading = true;
  const stop = new AbortController();
  const timer = setTimeout(() => stop.abort(), CHAT_LOAD_MS);
  let outcome = "failed";
  let body = null;
  try {
    const res = await apiFetch(`/api/chat?peer=${encodeURIComponent(peer.id)}`, { signal: stop.signal });
    // signed out, or new Terms: the reload shows the sign-in or asks
    if (chats.get(peer) === c && refusedReload(await ownRefusal(res))) return;
    if (res.ok) {
      body = await res.json();
      outcome = "ok";
    } else if (res.status === 404) {
      // the chat's gone — only Hood Ride's own "none" says so (a 404 from
      // anything else, e.g. an older server, is a failure: try again)
      const b = await res.json().catch(() => null);
      if (b && b.error === "none") outcome = "none";
    }
  } catch (_) {
    // the network, or given up (CHAT_LOAD_MS): a failure
  } finally {
    clearTimeout(timer);
    c.loading = false;
  }
  // a reload or a closed chat since: this answer is for a chat that's gone
  if (chats.get(peer) !== c) return;
  // the server answered with it: it has it — kept in the list, empty too (a
  // ride's chat nobody wrote in)
  if (outcome === "ok") c.server = true;
  // opened before older chats were all here, and the server has none with
  // them: a NEW chat (empty, open) — not one that's gone (olderChat)
  // (nothing kept of an ended one with them is its: a new chat — since null)
  if (outcome === "none" && c.maybeNew) {
    outcome = "ok";
    body = { messages: [], since: null };
    HoodChatStore.forget(storageOrNull(), state.realUser.id, peer.id);
  } else if (outcome === "none") return closeChatWith(peer, "neutral");
  // (found gone: why, we can't know — the neutral line, not "away a while":
  // owner, 2026-11-15; review, 2026-11-20)
  // (cleared only by an answer: a failure tried again may still find none)
  if (outcome === "ok") c.maybeNew = false;
  if (outcome !== "ok" || !body || !Array.isArray(body.messages)) {
    c.failed = true;
    if (chatOnScreen(peer)) renderChat();
    return;
  }
  // (restored notes placed BEFORE trimming: one that's the oldest goes, not
  // a message — review, 2026-11-24)
  // what waited for me there and what this phone kept of it (store and
  // forward, 4b), then what came meanwhile — kept, then confirmed ("got"):
  // the waiting, and what came live while it loaded (held by receiveMsg)
  const waiting = body.messages.map(fromServer);
  const held = c.msgs.filter((m) => !m.mine && m.id != null);
  c.since = body.since === null ? null : Number.isFinite(body.since) ? body.since : 0;
  const reply = c.since === null ? waiting : withKept(peer, waiting, c.since);
  c.msgs = HoodChatMerge.keep(placeRestored(HoodChatMerge.merge(reply, c.msgs)), CHAT_KEEP);
  c.loaded = true;
  keepHistory(peer, c);
  confirmGot(peer.id, [...waiting, ...held]);
  // never more unread than of theirs now kept (as keepChat) — once LOADED:
  // before, theirsKept counts nothing yet (the count stayed over them, no
  // line, never read: review, 2026-11-20)
  c.unread = Math.min(c.unread, theirsKept(c));
  // …nor more than what's past this phone's read mark: the count, the line
  // and ↓ stayed over messages already read (review, 2026-11-20)
  const readTo = (HoodReadStore.read(storageOrNull(), state.realUser.id) || {})[peer.id] || null;
  if (readTo) {
    const past = c.msgs.filter((m) => !m.mine && m.id != null && m.ts != null && HoodReadStore.newer(m, readTo)).length;
    c.unread = Math.min(c.unread, past + unreadNotes(c, readTo));
  }
  c.summary = null;
  c.failed = false;
  // its last item's time and id (today's rule)
  settleLast(c);
  if (chatOnScreen(peer)) {
    // drawn as opening a chat does: the line above the first unread, read,
    // drawn, then placed at the line (openAtLine looks for it on screen)
    const first = HoodChatScroll.firstUnread(c.msgs, c.unread);
    chatLineMsg = first >= 0 ? c.msgs[first] : null;
    renderChat();
    // (left scrolled up before a reload: back there — keepPlace)
    if (!backToPlace(c)) openAtLine();
    chatBelow = c.unread;
    updateChatJump();
    readSeenSoon();
    refreshControls();
  } else if (chatListShown()) {
    renderChat();
  }
}

// a chat that's loading (or couldn't load): its header as always, and in
// place of the messages "Loading…" — or why not, with Try again (which
// opens it again: one load at a time)
function chatLoadingNote(c) {
  const note = document.createElement("div");
  note.className = "chat-loading muted";
  if (!c.failed) {
    note.textContent = t("Loading…");
    return note;
  }
  const why = document.createElement("div");
  why.textContent = t("Couldn't load messages — try again");
  const again = document.createElement("button");
  again.id = "chatRetry";
  again.type = "button";
  again.className = "btn btn-primary";
  again.textContent = t("Try again");
  again.addEventListener("click", () => state.chatPeer && openChat(state.chatPeer));
  note.append(why, again);
  return note;
}

// each message's bubble as drawn now (renderChat draws them all again): a
// refused message takes back the one on screen — the one drawn when it was
// sent was gone after leaving the chat and coming back, and the refused
// message stayed, looking sent (owner, 2026-11-08)
const bubbleOf = new WeakMap();

// a chat keeps its newest CHAT_KEEP — and an open chat's screen with it:
// the bubbles of the messages dropped go too (else a flood into an open
// chat still grew the page — growth review, 2026-11-19)
function keepChat(c) {
  const dropped = c.msgs.slice(0, Math.max(0, c.msgs.length - CHAT_KEEP));
  if (!dropped.length) return;
  HoodChatMerge.keep(c.msgs, CHAT_KEEP);
  // never more unread than of theirs still kept: your reply pushing out
  // their oldest left 20 unread with 19 of theirs — the first unread never
  // found, stuck for ever (review, 2026-11-20 — read as seen)
  c.unread = Math.min(c.unread, theirsKept(c));
  const box = $("chat-messages");
  // (both read BEFORE anything goes: removing shrinks the scroll range,
  // and the browser pulls scrollTop inside it the moment it's read)
  const before = box.scrollHeight;
  const top0 = box.scrollTop;
  let shown = false;
  dropped.forEach((m) => {
    const el = bubbleOf.get(m);
    if (!el) return;
    // (the copy chip goes only with its own bubble — never because another
    // chat dropped one)
    if (msgCopy.openOn(el)) msgCopy.close();
    if (box.contains(el)) shown = true;
    el.remove();
  });
  // scrolled up, reading: stay on what you're reading — the browser's own
  // scroll anchoring is off in the chat (styles.css), so the app keeps the
  // place, by as much as went from above (final review, 2026-11-19)
  if (shown && !chatStick.stuck) chatScrollTo(top0 - (before - box.scrollHeight));
  // the copy chip, if open on a message still here: redrawn by it (it's
  // placed by its message's position, which just moved up)
  if (shown) msgCopy.refresh();
  // the "New messages" line's message gone: the line goes above the first
  // of theirs left (all kept ones of theirs are newer than it was)
  if (chatLineMsg && dropped.includes(chatLineMsg)) {
    chatLineMsg = c.msgs.find((m) => !m.mine) || null;
    // …and on screen, above that message (not left above one of yours)
    const line = box.querySelector(".chat-line");
    const el = chatLineMsg && bubbleOf.get(chatLineMsg);
    if (line && el && box.contains(el)) box.insertBefore(line, el);
    else if (line && !chatLineMsg) line.remove();
  }
}

// a request line is THIS request's only when it's the chat's newest one —
// older ones were requests that ended (a live line is drawn before it's
// tagged with its request: review, 2026-12-04)
function newestRequestNote(peer, msg) {
  if (!msg) return true;
  const c = chats.get(peer);
  const notes = c ? c.msgs.filter((m) => !m.mine && m.id == null && m.text === msg.text) : [];
  return notes.length > 0 && notes[notes.length - 1] === msg;
}

function appendBubble(text, mine, msg = null) {
  // were you following the chat? REMEMBERED (chatStick), not measured now:
  // the keyboard opening moves the list without you scrolling
  const wasAtBottom = chatStick.stuck;
  const div = document.createElement("div");
  div.className = "msg " + (mine ? "me" : "them");
  // right-to-left languages read right; hidden direction characters stay
  // inside this bubble (dir isolates it)
  div.dir = "auto";
  div.textContent = text;
  // a waiting request's line: its details under it — what the driver needs
  // to decide (owner, 2026-12-04; areas only, before an Accept)
  const asking = state.chatPeer;
  if (!mine && asking && asking.pending && asking.reqDetails && text === t("📩 requested a ride") && newestRequestNote(asking, msg)) {
    const more = document.createElement("div");
    more.className = "req-details";
    renderRequestDetails(more, asking.reqDetails);
    div.append(more);
  }
  // tap (or Enter) → "Copy" under it (HoodMsgCopy)
  div.tabIndex = 0;
  div.addEventListener("click", () => msgCopy.tap(div, text));
  div.addEventListener("keydown", (e) => {
    // (a key on a button inside it — a request's address or its Copy — is
    // that button's: taken here, it opened this bubble's Copy and never
    // copied the address — round ST review)
    if (e.target !== div) return;
    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      msgCopy.tap(div, text);
    }
  });
  $("chat-messages").appendChild(div);
  // following (or your own): to the new bubble; scrolled up to reread:
  // stay put, the button says there's more below
  if (HoodChatScroll.onNew({ mine, wasAtBottom }) === "follow") {
    chatScrollTo($("chat-messages").scrollHeight);
    chatStick.stuck = true;
  } else {
    // (only theirs ever waits: yours always follows)
    chatBelow = Math.min(chatBelow + 1, CHAT_KEEP); // (never past what's kept)
    updateChatJump();
  }
  return div;
}

// where the APP last put the chat. The copy chip closes when the person
// scrolls — wheel, finger, scrollbar or keys alike — but the app scrolls
// too (a new message, opening the chat, bringing the chip into view): a
// scroll that lands where the app put it is the app's own. "Stuck to the
// bottom" is told too, so the app's scrolls never count as yours.
let appScrollTop = null;
function chatScrollTo(top) {
  const box = $("chat-messages");
  box.scrollTop = top;
  appScrollTop = box.scrollTop; // as the browser clamped it
  chatStick.ownScroll(appScrollTop);
}

// THE COPY CHIP: one reusable button, placed under the tapped bubble; it
// closes on a tap anywhere else and on the person's own scrolling.
const copyChip = document.createElement("button");
copyChip.type = "button";
copyChip.className = "msg-copy";
const COPY_LABELS = { copy: () => t("Copy"), copied: () => t("Copied ✓"), failed: () => t("Couldn't copy") };
const msgCopy = HoodMsgCopy.create({
  // the async clipboard needs a secure page (https, or localhost)
  clipboard: window.isSecureContext && navigator.clipboard ? navigator.clipboard : null,
  // the older copy (plain http, e.g. a phone on the PC's Wi-Fi address)
  legacyCopy: (text) => {
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    try {
      return document.execCommand("copy");
    } finally {
      area.remove();
    }
  },
  // the chip FLOATS over the chat (position: absolute in the scrolling
  // message area, so it moves with its message) — never in the flow, where
  // it pushed every later message down. HoodMsgCopy.place picks the spot.
  render: (open) => {
    if (!open) return copyChip.remove();
    const box = $("chat-messages");
    const bubble = open.key;
    copyChip.textContent = COPY_LABELS[open.label]();
    copyChip.setAttribute("aria-label", open.label === "copy" ? t("Copy message") : COPY_LABELS[open.label]());
    box.appendChild(copyChip);
    const spot = HoodMsgCopy.place(
      { left: bubble.offsetLeft, top: bubble.offsetTop, width: bubble.offsetWidth, height: bubble.offsetHeight },
      { width: copyChip.offsetWidth, height: copyChip.offsetHeight },
      box.clientWidth,
      bubble.classList.contains("me") ? "me" : "them"
    );
    copyChip.style.left = spot.left + "px";
    copyChip.style.top = spot.top + "px";
    copyChip.scrollIntoView({ block: "nearest" });
    appScrollTop = box.scrollTop;
    chatStick.ownScroll(appScrollTop);
  },
  hasSelection: () => {
    const s = window.getSelection();
    return !!s && !s.isCollapsed && String(s).length > 0;
  },
  setTimer: (f, ms) => setTimeout(f, ms),
  clearTimer: (timer) => clearTimeout(timer),
});
copyChip.addEventListener("click", (e) => {
  e.stopPropagation();
  msgCopy.copy();
});
document.addEventListener("click", (e) => {
  if (!e.target.closest(".msg, .msg-copy")) msgCopy.close();
});
// Escape closes it, and focus goes back to the message it was for
document.addEventListener("keydown", (e) => {
  if (e.key !== "Escape") return;
  const was = msgCopy.close();
  if (was) was.focus();
});
$("chat-messages").addEventListener(
  "scroll",
  () => {
    if ($("chat-messages").scrollTop !== appScrollTop) msgCopy.close();
  },
  { passive: true }
);

// meta: the server's {ts, id} for a real message (none for the demo's or a
// local note like "📩 requested a ride")
function receiveMsg(peer, text, meta) {
  // (the demo: a pretend person you blocked says nothing more)
  if (DEMO && peer.blocked) return;
  // a chat not loaded yet (older than the list's pages so far): not a new,
  // empty one — its earlier messages come when it loads (below), and its
  // unread counted apart moves to it (owner, 2026-11-14: it opened with
  // only the new message, and the badge kept its old unread after reading)
  // (sure the server has it only for a real message — one with an id: a
  // request's note is this phone's own, and the server may have no chat
  // with them at all — taken as its, opening said "Chat with … ended" and
  // lost the note; review, 2026-11-20)
  const id = meta ? meta.id : null;
  const c = olderChat(peer, id != null);
  // already here — a message a reload or a chat's opening brought, heard
  // live too: once (counted once, no banner). Local notes have no id: never
  if (id != null && (c.msgs.some((m) => m.id === id) || ((c.summary && c.summary.theirs) || []).some((m) => m.id === id))) return;
  const at = meta ? HoodChatList.localAt(meta.ts, chatSkew) : Date.now();
  c.lastAt = at;
  c.lastId = id;
  const msg = { text, mine: false, at, ts: meta ? meta.ts : null, id, tag: meta ? meta.tag : undefined };
  // not loaded yet: a note remembers what it came after, to go there when
  // the messages come (HoodChatMerge)
  if (c.loaded === false && id == null) msg.after = newestKnownId(c);
  c.msgs.push(msg);
  keepChat(c);
  // a real message: kept on this phone, then the server told it's here
  // (store and forward, 4b) — a chat not loaded here (past the pages
  // loaded) does both once its messages come: loaded now, off screen too
  // (left unloaded, nothing was confirmed — 20 later its sender was told
  // they hadn't arrived: review of 4b, 2026-11-30)
  if (id != null && c.loaded !== false) {
    keepHistory(peer, c);
    confirmGot(peer.id, [msg]);
  } else if (id != null && !c.loading) loadChat(peer, c);
  const chatOpen = !$("chat").classList.contains("hidden");
  const onScreen = chatOpen && state.chatView === "msgs" && state.chatPeer === peer;
  // (its chat covered — a place picked, the request form: drawn, not read,
  // bannered: chatCovered)
  const seen = onScreen && !chatCovered();
  // a chat still loading isn't drawn or read here: what came is drawn with
  // its messages (and no banner — it's the chat you're on)
  const viewingThis = onScreen && c.loaded !== false;
  if (viewingThis) {
    // unread until seen: at the bottom (and the app in sight) at once;
    // scrolled up, once you scroll to it — ↓ counts it meanwhile
    c.unread = Math.min(c.unread + 1, theirsKept(c));
    bubbleOf.set(msg, appendBubble(text, false, msg));
    readSeenSoon();
    if (!seen) transientBanner(["\u{1F4AC} ", { raw: `${peer.name}: ${text}` }], 3500, false, peer);
  } else {
    // (never more than a chat keeps — the server's own cap: 20 unread or
    // more are every message kept, the "New messages" line above them all)
    c.unread = Math.min(c.unread + 1, theirsKept(c));
    // mid-ride, only the ride partner may interrupt the ride banner —
    // everyone else ticks the unread badge quietly
    const inRide = state.ride && ["connected", "arrived"].includes(state.ride.status);
    if (!seen && (!inRide || state.ride.peer === peer)) {
      // (a request's own line: the request's banner instead — one, not two)
      if (text === t("📩 requested a ride") && peer.pending === true) transientBanner(requestBanner(peer), 6000, false, peer);
      else transientBanner(["\u{1F4AC} ", { raw: `${peer.name}: ${text}` }], 3500, false, peer);
    }
    if (chatOpen && state.chatView === "list") renderChat();
  }
  refreshControls();
}

// this phone's own notes (no server id: "📩 requested a ride") still unread:
// among the chat's unread now (the newest `unread` of theirs — a note SEEN
// is out of it, though no mark can say so) AND after the last of their
// messages read (`mark`, [ts, id]: a note above a message read on another
// phone was counted once, then dropped — review, 2026-11-20)
function unreadNotes(c, mark) {
  let seen = 0;
  let notes = 0;
  for (let i = c.msgs.length - 1; i >= 0 && seen < c.unread; i--) {
    const m = c.msgs[i];
    if (m.mine) continue;
    seen++;
    // (a note put back by a reload: unread by noteUnread's rule)
    if (m.id == null) {
      if (!m.restored || noteUnread(c, m, mark)) notes++;
    }
    else if (mark && m.ts != null && !HoodReadStore.newer(m, mark)) break;
  }
  return notes;
}

// their messages still kept: never more unread than these (keepChat; the
// count went one past them when their newest pushed out their oldest with
// one of yours among them — review, 2026-11-20)
function theirsKept(c) {
  // (not loaded yet — a reload's summary, an older page's chat: what it
  // holds is only what came live since; its unread is the server's count,
  // settled when its messages come — loadChat. Capped here, 3 unread and
  // one more came to 1: review, 2026-11-20)
  if (c.loaded === false) return CHAT_KEEP;
  return c.msgs.filter((m) => !m.mine).length;
}

// A waiting request's note, back after a reload (owner, 2026-11-22). The
// note "📩 requested a ride" is this phone's own — the server keeps no
// message for it — so a reload (resetMirror: the chats rebuilt from the
// server) lost it: a request with no message left NO chat at all, one with
// messages sank below newer chats. Now each request still open
// (/api/state's pending_requests, with its time) puts it back AT THAT TIME:
// among the messages by time (a chat not loaded yet — a summary: held, and
// put in its place once its messages come, placeRestored), and the chat's
// place in the list the later of its last message and the request. Quiet:
// no banner. Unread again — a request waiting for an answer — unless this
// phone saw it already (peer.seenReq: the peers outlive a soft reload) or
// a message of theirs came after it (unread is "their newest N").
function restoreRequestNote(peer, at, req, afterId, answered = false) {
  const fresh = !chats.has(peer);
  const c = olderChat(peer, false);
  // (a chat made just now for it — loaded or not: its time is the
  // request's, not now; review, 2026-11-24)
  if (fresh) c.lastAt = c.emptyAt = at;
  // req: which request — what "seen" is about (readSeen). afterId: the
  // newest message between them when it was made (the server's, exact —
  // undefined from an older server: placed by time)
  // (answered: the server says you've written to them since — from any
  // phone; a summary shows only the chat's last message)
  const msg = { text: t("📩 requested a ride"), mine: false, at, ts: null, id: null, restored: true, req, afterId, peerId: peer.id, answered };
  if (c.loaded === false) {
    msg.after = afterId !== undefined ? afterId : newestKnownId(c);
    // (a newer message in the summary: the list's preview and the chat's
    // place stay that one — HoodChatList.preview, settleLast — till opened)
    const s = c.summary && c.summary.last;
    if (s && isBehind(msg, s)) msg.behind = true;
    c.msgs.push(msg);
  } else c.msgs.splice(noteIndex(c.msgs, msg), 0, msg);
  // (the chat's time: the note's only if it IS the newest — placed by id
  // before a message whose time is earlier, the second's rounding, it
  // isn't: review, 2026-11-25)
  if (at > c.lastAt && !msg.behind && c.msgs[c.msgs.length - 1] === msg) {
    c.lastAt = at;
    c.lastId = null;
  }
  keepChat(c);
  // (counted once the chat's trimmed: a note the oldest of a full chat is
  // gone already — its +1 left the "New messages" line one too high)
  if (c.msgs.includes(msg) && noteUnread(c, msg, readMarkOf(peer, c))) c.unread = Math.min(c.unread + 1, theirsKept(c));
}

// A restored note is unread unless this phone saw it (seenReqOf: kept on
// the phone, a full reload too) or a message of theirs AFTER it is read —
// reading goes top down, so that one read means the note was passed
// (review, 2026-11-24: a fixed verdict went wrong once an older page came
// or the marks moved). Their messages after it: the chat's own, or — not
// loaded yet — the summary's (after the request's message id).
function noteUnread(c, n, mark) {
  if (n.req != null && seenReqOf(n.peerId) === n.req) return false;
  if (n.answered) return false;
  const i = c.msgs.indexOf(n);
  // (a reply of yours after it — sent from any phone of yours — passed it)
  if (c.msgs.slice(i + 1).some((m) => m.mine && m.id != null)) return false;
  const sl = c.loaded === false && c.summary && c.summary.last;
  if (sl && sl.mine && isBehind(n, sl)) return false;
  if (!mark) return true;
  const later = c.msgs.slice(i + 1).filter((m) => !m.mine && m.id != null && m.ts != null);
  if (c.loaded === false && c.summary)
    later.push(...(c.summary.theirs || []).filter((m) => (n.afterId !== undefined ? n.afterId == null || m.id > n.afterId : notBefore(HoodChatList.localAt(m.ts, chatSkew), n.at))));
  return !later.some((m) => !HoodReadStore.newer(m, mark));
}

// the "read up to" mark with them — this phone's (the server keeps none:
// store and forward, 4b)
function readMarkOf(peer, c) {
  return (HoodReadStore.read(storageOrNull(), state.realUser.id) || {})[peer.id] || null;
}

// a summary's last message newer than a restored note: by the request's
// message id when known, else by time
function isBehind(n, last) {
  if (n.afterId !== undefined) return n.afterId == null || last.id > n.afterId;
  return HoodChatList.localAt(last.ts, chatSkew) >= n.at;
}

// where a restored note goes among loaded messages: right after the
// request's message (afterId: null — before them all), else by time (an
// older server, or that message trimmed away)
function noteIndex(msgs, n) {
  if (n.afterId === null) return 0;
  if (n.afterId !== undefined) {
    const i = msgs.findIndex((m) => m.id === n.afterId);
    if (i >= 0) return i + 1;
    return beforeNewer(msgs, n.afterId);
  }
  return placeAt(msgs, n.at);
}

// its message gone (trimmed — the oldest go first): ids only grow, so it
// goes before the first message newer than that one — exact, where the
// request's whole-second time could be a message off (review, 2026-11-25)
function beforeNewer(msgs, afterId) {
  const i = msgs.findIndex((m) => m.id != null && m.id > afterId);
  return i >= 0 ? i : msgs.length;
}

// Requests this phone has SEEN (their note on screen), by rider — kept in
// storage, so a full reload (the peers made anew) doesn't count a seen
// request unread again (review, 2026-11-24). Pruned at each state load to
// the requests still open. No storage: this page's memory only.
let seenReqMem = {};
// (the last write to storage failed — full, or blocked: this tab's memory
// holds marks storage doesn't — review, 2026-11-25)
let seenReqWriteFailed = false;
const SEEN_REQ_PREFIX = "hoodride_seenreq_";
const seenReqKey = () => SEEN_REQ_PREFIX + state.realUser.id;
// who asked you for a ride, and when: gone with the sign-out, as the rest
// (privacy page: "Signing out removes them") — one account's (id), or every
// account's (no id: signed out elsewhere, the page doesn't know whose).
// Cross-feature review, 2026-11-25
function forgetSeenReqs(storage, id) {
  seenReqMem = {};
  if (!storage) return;
  try {
    const keys = [];
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (k && (id != null ? k === SEEN_REQ_PREFIX + id : k.startsWith(SEEN_REQ_PREFIX))) keys.push(k);
    }
    keys.forEach((k) => storage.removeItem(k));
  } catch (_) {}
}
// (storage is the truth when it can be read — shared by this account's
// tabs: another tab's newer mark wins over this one's memory, which only
// stands in when storage can't be used: review, 2026-11-25)
function seenReqAll() {
  try {
    const st = storageOrNull();
    if (st) {
      const v = JSON.parse(st.getItem(seenReqKey()) || "{}");
      const stored = v && typeof v === "object" ? v : {};
      return seenReqWriteFailed ? Object.assign({}, stored, seenReqMem) : stored;
    }
  } catch (_) {} // unreadable: memory only
  return Object.assign({}, seenReqMem);
}
function seenReqSave(all) {
  seenReqMem = all;
  try {
    const st = storageOrNull();
    // (nothing to keep: no key left behind)
    if (st) Object.keys(all).length ? st.setItem(seenReqKey(), JSON.stringify(all)) : st.removeItem(seenReqKey());
    seenReqWriteFailed = false;
  } catch (_) {
    seenReqWriteFailed = true; // full or blocked: memory too
  }
}
function seenReqOf(peerId) {
  return seenReqAll()[peerId] ?? null;
}
function markReqSeen(peerId, req) {
  const all = seenReqAll();
  all[peerId] = req;
  seenReqSave(all);
}
// (only the requests still open: what was seen of the rest no longer matters)
function pruneSeenReqs(open) {
  const all = seenReqAll();
  const kept = {};
  for (const r of open) if (all[r.id] === r.req) kept[r.id] = r.req;
  seenReqSave(kept);
}

// where a note of time `at` goes among messages by time. Request times
// are whole seconds, off by up to one (Requests.wall_ts: two clocks): a
// message in the same second goes AFTER the note — asked, then written,
// the usual order (review, 2026-11-24)
const notBefore = (mAt, at) => mAt >= at;
function placeAt(msgs, at) {
  let i = msgs.length;
  while (i > 0 && notBefore(msgs[i - 1].at, at)) i--;
  return i;
}

// restored notes (restoreRequestNote) in their place by time, once a
// chat's messages come — merged at the end (HoodChatMerge), a message sent
// after the request was above them, and the chat's time went back to the
// request's (review, 2026-11-24)
function placeRestored(msgs) {
  // (restored ones, and live ones that know their request's message)
  const move = (m) => m.restored || (m.id == null && m.afterId !== undefined);
  const was = new Map(msgs.map((m, i) => [m, i]));
  const notes = msgs.filter(move);
  const rest = msgs.filter((m) => !move(m));
  for (const n of notes) {
    let i;
    if (n.afterId !== undefined) {
      const at = n.afterId === null ? -1 : rest.findIndex((m) => m.id === n.afterId);
      i = n.afterId === null ? 0 : at >= 0 ? at + 1 : beforeNewer(rest, n.afterId);
      // (after the notes and lines already there that came BEFORE it — a
      // request, its "(request withdrawn)", the next request: in that
      // order, never the newest first: review, 2026-11-25)
      while (i < rest.length && rest[i].id == null && was.get(rest[i]) < was.get(n)) i++;
    } else i = placeAt(rest, n.at);
    rest.splice(i, 0, n);
    delete n.behind;
  }
  msgs.splice(0, msgs.length, ...rest);
  return msgs;
}

// the newest message id this chat knows: its last with one, else (not
// opened since a reload) the summary's last, else none
function newestKnownId(c) {
  for (let i = c.msgs.length - 1; i >= 0; i--) if (c.msgs[i].id != null) return c.msgs[i].id;
  return (c.summary && c.summary.last && c.summary.last.id) ?? null;
}

// the 160-character warning (HoodChatList.limit): from 128 what's left,
// over 160 how many too many, past 640 bytes "too long" — a warning, never
// a cut (the text is yours).
// Screen readers hear it politely once typing pauses; the region only goes
// live once typing starts (VoiceOver read it at page load — USWDS 3.14)
let chatCountTimer = null;
function updateChatCount() {
  const typed = $("chat-input").value;
  const s = HoodChatList.limit(HoodChatList.count(typed), HoodChatList.bytes(typed));
  const el = $("chat-count");
  el.textContent = s.text;
  el.classList.toggle("hidden", !s.show);
  el.classList.toggle("over", s.over);
  $("chat-count-alert").textContent = ""; // a refused Send's alert: you're editing now
  const sr = $("chat-count-sr");
  sr.setAttribute("aria-live", "polite");
  clearTimeout(chatCountTimer);
  chatCountTimer = setTimeout(() => (sr.textContent = s.show ? s.text : ""), 500);
}
$("chat-input").addEventListener("input", () => {
  // what's typed is the open chat's draft
  if (state.chatPeer && chats.has(state.chatPeer)) chats.get(state.chatPeer).draft = $("chat-input").value;
  updateChatCount();
});

$("chat-form").addEventListener("submit", (e) => {
  e.preventDefault();
  const input = $("chat-input");
  const text = input.value.trim();
  const peer = state.chatPeer;
  if (!text || !peer) return;
  // a chat still loading (or that couldn't load): Send does nothing yet and
  // the text stays — it looks as always (owner, 2026-11-08: no greyed Send)
  if (chats.get(peer)?.loaded === false) return;
  // (ended, kept: nothing can be sent — the box is greyed)
  if (chats.get(peer)?.ended) return;
  // over the limit: Send stays tappable (no greyed-out button), sends
  // nothing, keeps the text, and says why — announced at once
  // (160, counted as X counts — or past the server's 640 bytes: a message
  // stuffed with heavy emoji)
  const tooBig = HoodChatList.bytes(text) > HoodChatList.MAX_BYTES;
  if (tooBig || HoodChatList.count(text) > HoodChatList.MAX_CHARS) {
    // one message (not "{count} characters too many" + a tail): the
    // language decides how the two halves join
    const over = HoodChatList.count(text) - HoodChatList.MAX_CHARS;
    const why = tooBig
      ? t("Too long — shorten your message to send")
      : tn(
          "{count} too many — shorten your message to send",
          "{count} too many — shorten your message to send",
          over
        );
    $("chat-count").textContent = why;
    $("chat-count").classList.remove("hidden");
    $("chat-count").classList.add("over");
    $("chat-count-alert").textContent = why;
    return;
  }
  // never shown as sent unless it can go; the text stays in the box
  if (!DEMO && !liveNow()) return transientBanner(CANT_REACH());
  $("chat-count-alert").textContent = "";
  const sentMsg = { text, mine: true, at: Date.now() };
  chatFor(peer).msgs.push(sentMsg);
  keepChat(chatFor(peer));
  chatFor(peer).lastAt = sentMsg.at;
  // you replied: caught up — the "New messages" line goes (as Discord)
  removeNewMessagesLine();
  bubbleOf.set(sentMsg, appendBubble(text, true));
  input.value = "";
  chatFor(peer).draft = "";
  updateChatCount();

  if (!DEMO) {
    // optimistic echo rolled back: the server refused, or never answered —
    // un-say it, and the text goes back in the box (if nothing new is
    // typed there): nothing typed is lost
    const unsay = (why) => {
      bubbleOf.get(sentMsg)?.remove(); // the one on screen now (bubbleOf)
      let c = chats.get(peer);
      if (!c) {
        // the server closed it meanwhile (they left): nobody to keep it
        // for, as "not available" drops the text — it isn't brought back as
        // a draft (owner, 2026-11-07). (A chat you opened with them again
        // meanwhile is a new one: the text goes back there)
        if (peer.chatClosed) return transientBanner(why);
        // else only a reload rebuilt the chats (a first message still on
        // its way isn't one the server has yet): back, with your text as
        // its draft — nothing typed is lost (owner, 2026-11-08)
        // (as one not loaded yet when older chats aren't all here: olderChat)
        c = olderChat(peer, false);
      }
      const arr = c.msgs;
      const i = arr.indexOf(sentMsg);
      if (i > -1) arr.splice(i, 1);
      // back as their draft, if nothing new was typed for them meanwhile —
      // in the box too if their chat is the one open
      if (!c.draft && !c.ended) {
        c.draft = text;
        if (state.chatPeer === peer) {
          input.value = text;
          updateChatCount();
        }
      }
      // the chat's time and id are its last message's again — a refused
      // message put the chat on top of the list, "now" (owner, 2026-11-07);
      // an earlier one's "sent" may have come meanwhile, unrecorded (this
      // one was the last then) — or, with none left, when it was started
      // (two refused in a row left the first's). The list, if it's
      // showing: drawn again (its order, and the draft)
      settleLast(c);
      if (!$("chat").classList.contains("hidden") && state.chatView === "list") renderChat();
      transientBanner(why);
    };
    // its own id (cid): a reply lost (the connection dropped just after it
    // went) — the app sends it AGAIN with the same id, once: the server
    // recognizes it (Hoodride.Chat.sent_receipt), gives the same receipt and
    // never delivers it twice. Only if that fails too: "didn't send" (owner,
    // 2026-11-10: it said so when it HAD gone — sent again: a duplicate).
    // (Phoenix holds a push made while reconnecting and sends it on rejoin.)
    const payload = { to: peer.id, text, spot: sharedSpot(), cid: newMessageId() };
    const attempt = (last) =>
    userChannel
      .push("send_msg", payload)
      // sent: its time and id are the server's from now on, like everyone
      // else's (whole seconds, then the id) — this phone's exact time put it
      // ahead of a message that came in later the same second (owner,
      // 2026-11-07)
      .receive("ok", (r) => {
        if (!r || typeof r.ts !== "number") return;
        sentMsg.ts = r.ts;
        sentMsg.id = r.id;
        sentMsg.tag = r.tag;
        sentMsg.at = HoodChatList.localAt(r.ts, chatSkew);
        const c = chats.get(peer);
        // a reload rebuilt the chat before this answer (a reconnect): the
        // server keeps none of your own, and this phone kept it only now —
        // put back in its place, by id (review of 4b, 2026-11-30: delivered,
        // never shown again)
        if (c && !c.msgs.includes(sentMsg)) putBackSent(peer, c, sentMsg);
        // kept on this phone — the only copy of it (store and forward, 4b)
        if (c && c.msgs.includes(sentMsg)) keepHistory(peer, c);
        if (!c || c.msgs[c.msgs.length - 1] !== sentMsg) return; // something newer since
        c.lastAt = sentMsg.at;
        c.lastId = r.id;
        // delivered: the chat is on the server now — it can be ended
        if (state.chatPeer === peer) showEndChat(peer);
        // the list, if it's showing (‹ tapped before the answer): its order
        // may change — a message that came in the same second goes on top
        if (!$("chat").classList.contains("hidden") && state.chatView === "list") renderChat();
      })
      .receive("error", (e) => {
        const msgs = {
          too_long: t("Message too long — keep it under {max} characters", { max: HoodChatList.MAX_CHARS }),
          stacked_marks: t("Message has too many marks stacked on one letter"),
          unavailable: t("{name} isn't available right now", { name: peer.name }),
          out_of_view: t("{name} isn't in view — zoom in and find their car again", { name: peer.name }),
          rate_limited: t("⏳ You're sending too fast — slow down a sec"),
          too_many_new_chats: t("You've started a lot of new chats — try again later"),
          too_many_chats: t("You've started too many chats — end one of them first"),
          // (the server busy: your text stays — try again)
          busy: t("Message didn't send — try again"),
          // (the server couldn't check your sign-in just now: the same —
          // never the guess "connection?", round 3 2026-12-06)
          try_again: t("Message didn't send — try again"),
          // (what you sent them before hasn't reached their phone yet: 20
          // messages or 6 KB waiting — store and forward, 4b)
          full: t("{name} hasn't received your earlier messages yet — try again later", { name: peer.name }),
        };
        unsay(msgs[e.reason] || t("Message didn't send — connection?"));
        // can't message them now (a first message): nothing to keep their
        // chat open for — it closes (the list, if that's what shows, stays).
        // Not in view keeps your text (find the car, tap Message); not
        // available drops it
        if (e.reason === "out_of_view" || e.reason === "unavailable") {
          if (e.reason === "unavailable") {
            if (chats.has(peer)) chats.get(peer).draft = "";
            if (state.chatPeer === peer) {
              $("chat-input").value = "";
              updateChatCount();
            }
          }
          const listShowing = !$("chat").classList.contains("hidden") && state.chatView === "list";
          const theirsOnScreen = !$("chat").classList.contains("hidden") && !listShowing && state.chatPeer === peer;
          // their chat, if nothing's left in it (no message, no draft): removed
          // — even with the panel closed (a reload can bring it back empty:
          // unsay — owner, 2026-11-08). Only theirs: other people's chats you
          // opened and haven't written in yet stay in the list (backToList)
          const own = chats.get(peer);
          if (own && HoodBrowse.chatPrunable(own, !!state.ride && state.ride.peer === peer)) chats.delete(peer);
          // their chat on screen: closed. The list (‹ before the answer):
          // stays, drawn again — or closed with nothing left in it (owner,
          // 2026-11-07: the whole list closed)
          if (listShowing) {
            if (chats.size) renderChat();
            else closeChat();
          } else if (theirsOnScreen) closeChat();
          refreshControls(); // the 💬 button: one chat fewer
        }
      })
      .receive("timeout", () => (last ? unsay(t("Message didn't send — try again")) : attempt(true)));
    attempt(false);
    return;
  }

  // (the demo: no server to answer — your message is the chat's first: End
  // chat shows now, as the real one's does once it's delivered; it showed
  // only when the pretend person answered — owner, 2026-11-20)
  if (state.chatPeer === peer) showEndChat(peer);
  const c = chatFor(peer);
  const replies = peer.kind === "driver" ? DRIVER_REPLIES() : RIDER_REPLIES();
  const line = replies[Math.min(c.replyIdx++, replies.length - 1)];
  setTimeout(() => {
    // the chat ended meanwhile (End chat, Block): no answer — it brought
    // the chat back (and a pretend rider's request with it: review,
    // 2026-11-20)
    if (chats.get(peer) !== c) return;
    receiveMsg(peer, line);
    // a pretend rider asks for a ride only while you're online — the server
    // refuses requests to offline drivers (else: "Decline" with no Accept)
    // (as a request: its line with it — she was "waiting" with none, no
    // time, no banner: round W2 review, 2026-12-05)
    if (peer.kind === "rider" && !peer.pending && !state.ride && state.mode === "driver" && state.online) demoAsk(peer);
  }, 1100);
});

// ===== Ride flow =====
// A request or accept on its way (race audit, 2026-10-29): a quick second
// tap used to send a second push, whose answer showed a FALSE message ("You
// already have an open request" right after succeeding; "Too late — the
// request was withdrawn" while the ride was starting). Set synchronously on
// the tap; taps are ignored until the answer — any answer, or Phoenix's 10 s
// timeout. The button says what's happening and is aria-disabled (it keeps
// focus — not `disabled`; `aria-busy` is unreliable on buttons), and a
// polite status says it too (VoiceOver may not read a changed label). The
// server's own repeat handling stays the real safeguard.
function startRideAction(label, status, peer = null) {
  rideActionInFlight = label;
  rideActionPeer = peer;
  $("ride-action-status").textContent = status;
  refreshControls();
}
function endRideAction() {
  rideActionInFlight = null;
  rideActionPeer = null;
  $("ride-action-status").textContent = "";
  refreshControls();
}

$("btn-ride-action").addEventListener("click", () => {
  if (rideActionInFlight) return;
  const peer = state.chatPeer;
  if (!peer || state.ride || isEndedRow(peer)) return;
  // a rider's request: its details first (owner, 2026-12-04)
  if (state.mode === "rider") return openRequestForm(peer);
  rideAction();
});

// Request (with the form's details) or Accept — for the chat on screen
function rideAction(details = null, who = null) {
  if (rideActionInFlight) return;
  // (who: the Requests list's Accept — the same path as the chat's)
  const peer = who || state.chatPeer;
  if (!peer || state.ride || isEndedRow(peer)) return;
  // the connection down: said at once, as every button that needs the
  // server — not 10 s of "Accepting…" and silence (owner, 2026-12-04)
  if (!DEMO && !liveNow()) return transientBanner(CANT_REACH());

  if (!DEMO) {
    if (state.mode === "rider") {
      startRideAction(t("Requesting…"), t("Requesting your ride…"), peer);
      loc.requestCheck();
      // (a new request: no earlier cancel wish covers it — round 16)
      cancelIntent = null;
      userChannel
        .push("request_ride", details ? { to: peer.id, spot: sharedSpot(), details } : { to: peer.id, spot: sharedSpot() })
        .receive("ok", () => {
          if (askingPeer === peer) askingPeer = null;
          state.ride = { peer, status: "requested" };
          // (a "blocked / off" location message still up from before Send
          // gives way — the wait is said; location says it again at the
          // ride's start: owner (b), later list #13, 2026-12-08)
          clearBlockedLocMessage();
          // (the server's answer, a moment after her tap: a message up
          // meanwhile keeps its time — round T4 review, 2026-12-05)
          refreshSituation();
          endRideAction();
        })
        .receive("timeout", () => {
          // slow, not necessarily failed: the server may have it — ask it.
          // (its answer lost: the reload counts him as asked — only now, a
          // push still on its way isn't a request gone: a rejoin's reload
          // read before the server saved it wiped his last-known block —
          // cross-feature review, 2026-11-25, lastasking)
          askingPeer = peer;
          endRideAction();
          softReload();
        })
        .receive("error", (e) => {
          endRideAction();
          if (askingPeer === peer) askingPeer = null;
          // a repeat (e.g. after a timeout that DID go through): the server
          // knows best — re-sync rather than a puzzling message
          if (e.reason === "already_requested") return softReload();
          const msgs = {
            already_requested: t("You already have an open request"),
            in_ride: t("Finish your current ride first"),
            driver_busy: t("{name} is on a ride right now", { name: peer.name }),
            driver_offline: t("{name}'s gone offline — try another driver", { name: peer.name }),
            unavailable: t("{name} isn't available right now — try another driver", { name: peer.name }),
            out_of_view: t("{name} isn't in view — zoom in and find their car again", { name: peer.name }),
            request_cooldown: t("Give this driver a minute before asking again"),
            rate_limited: t("⏳ Slow down a sec"),
            too_many_new_chats: t("You've contacted a lot of new people — try again later"),
            busy: t("Couldn't reach the server — try again"),
          };
          transientBanner(msgs[e.reason] || t("Couldn't send the request"));
        });
    } else {
      startRideAction(t("Accepting…"), t("Accepting the ride…"), peer);
      // (which request this tap is about: its answer ends only that one)
      const askedReq = peer.pendingReq;
      userChannel
        // (the request it showed, by its stamp: a newer one from the same
        // rider, asked again meanwhile, is never taken by this tap — round
        // D2 review, 2026-12-05)
        .push("accept_request", typeof peer.pendingReq === "number" ? { rider_id: peer.id, req: peer.pendingReq } : { rider_id: peer.id })
        .receive("ok", () => endRideAction())
        // slow: if it went through, "ride_started" still arrives
        .receive("timeout", () => endRideAction())
        .receive("error", (e) => {
          endRideAction();
          // ended only when it IS: withdrawn, or you're busy. A start that
          // failed put the request back — it still waits, Accept again (it
          // vanished from your screen, the rider waiting for good: rounds
          // D1/D2, 2026-12-05)
          // (…and only if it's still that request: a newer one from them,
          // arrived meanwhile, stays — round E4 review, 2026-12-05)
          if ((e.reason === "gone" || e.reason === "busy") && peer.pendingReq === askedReq) peer.pending = false;
          const msgs = {
            // (neutral: withdrawn, its rider gone past the grace, or asking
            // another driver now — round M4 review, 2026-12-05)
            gone: t("Request ended"),
            busy: t("Finish your current ride first"),
          };
          transientBanner(msgs[e.reason] || t("Couldn't accept"));
          refreshControls();
        });
      // success arrives as "ride_started"
    }
    return;
  }

  if (state.mode === "rider") {
    // (the demo keeps its details as the server would give them: exact)
    state.ride = { peer, status: "requested", trip: details ? exactTrip(details) : null };
    // (THIS request's answer: cancelled and asked again at once, the first
    // one's took the new one early — review, 2026-11-21)
    const asked = state.ride;
    setBanner(contextBanner());
    setTimeout(() => {
      if (state.ride !== asked || state.ride.status !== "requested") return;
      state.ride.status = "connected";
      state.handRaised = false;
      // as in the real app (startRealRide): to the MAP — the chat one tap
      // away, the driver's message as a banner
      closeChat();
      placePickForRide();
      demoTripPin();
      reqDraft = null;
      noteDemoTrip(peer, "rider");
      // (the situation line first, the message's banner over it — the other
      // way round it was never seen: round Q4 review, 2026-12-05)
      setBanner(contextBanner());
      receiveMsg(peer, t("accepted! omw 🚗"));
      refreshControls();
      refreshWorldMarkers();
    }, 1800);
  } else {
    state.ride = { peer, status: "connected", trip: peer.demoTrip || null };
    peer.pending = false;
    // (a ride starts: her trip's form goes — as the real one, either role:
    // round U2 review, 2026-12-05)
    reqDraft = null;
    demoTripPin();
    closePeerCard();
    // unavailable now — everyone else waiting is declined, same as the server rule
    chats.forEach((_c, p) => {
      if (p !== peer && p.kind === "rider" && p.pending) p.pending = false;
    });
    // acceptance unlocks the exact position — the fuzz snaps to truth
    if (peer.exactPos) peer.pos = peer.exactPos;
    // known at once here (no GPS to wait for): Navigate may go there
    peer.posExact = true;
    materializeRiderMarker(peer);
    // as in the real app (startRealRide): to the MAP — the chat one tap
    // away, the rider's message as a banner
    closeChat();
    noteDemoTrip(peer, "driver");
    setBanner(contextBanner());
    receiveMsg(peer, t("sweet, see you soon!"));
  }
  refreshControls();
  refreshWorldMarkers();
}

function materializeRiderMarker(peer) {
  if (peer.marker) {
    peer.marker.remove();
    peer.visible = false;
  }
  // 🙋 for whoever you pick up, as the real app (ensureRidePeerEntry) —
  // not the pretend rider's own emoji (owner, 2026-11-02)
  peer.marker = makeBubbleMarker("🙋", () => openPeerCard(peer));
  peer.marker.setLngLat([peer.pos.lng, peer.pos.lat]).addTo(map);
  peer.visible = true;
}

// A Decline that never reached the server said "Request declined" — and,
// requests no longer running out, the rider waited on (round BF3/BF4
// review, 2026-12-07). Offline: refused, as Accept and Cancel are; said
// done only once the server says so; refused or unanswered: said, and the
// state asked again (the request back if it stands)
// One Decline for the chat and the Requests list (owner, 2026-12-07: the
// list's own, at a row's top right). `say`: where it's told — the banner,
// or the list's own line (the banner is behind the sheet). `declined`: the
// server said it WAS
function declineRequest(peer, { say = transientBanner, declined = () => {} } = {}) {
  // (an Accept on its way: not both — round BG review, 2026-12-07)
  if (!peer || rideActionInFlight || peer.pending !== true) return;
  if (!DEMO && !liveNow()) return say(CANT_REACH());
  peer.pending = false;
  if (DEMO) {
    say(t("Request declined"));
    declined();
    scheduleIncomingRequest();
  } else {
    // the request it saw (none known: whichever of theirs stands)
    const req = peer.pendingReq;
    // on its way: the Requests list shows it as it was, its buttons off —
    // never "Request ended" before the server says (a weak signal: up to
    // the push's timeout — round CA review, 2026-12-07)
    peer.declining = true;
    userChannel
      .push("decline_request", typeof req === "number" ? { rider_id: peer.id, req } : { rider_id: peer.id })
      // (said only when it WAS: gone already — her cancel, a ride started,
      // a newer request of hers — "done: false", nothing said: round BG)
      .receive("ok", (resp) => {
        peer.declining = false;
        if (resp && resp.done === false) return refreshControls();
        // (declined: this request no longer waits — a reconnect's state,
        // read before the server had the Decline, had put it back: Accept
        // stayed offered on it — round CB review, 2026-12-08)
        if (peer.pendingReq === req) peer.pending = false;
        say(t("Request declined"));
        declined();
        refreshControls();
      })
      .receive("error", (e) => {
        // (refused: her request still stands — back, as on a timeout)
        peer.declining = false;
        // (back only if she didn't withdraw it meanwhile — later list #1)
        if (peer.pendingReq === req && peer.withdrawnReq !== req) peer.pending = true;
        say(e && e.reason === "rate_limited" ? t("⏳ Slow down a sec") : CANT_REACH());
        refreshControls();
        softReload();
      })
      // (unanswered: the request back on his screen while the state is
      // asked again — it may well stand: round BG4 review)
      .receive("timeout", () => {
        peer.declining = false;
        // (back only if she didn't withdraw it meanwhile — later list #1)
        if (peer.pendingReq === req && peer.withdrawnReq !== req) peer.pending = true;
        // (said: it came back with nothing said — later list #5, 2026-12-08)
        say(CANT_REACH());
        refreshControls();
        softReload();
      });
  }
  refreshControls();
}
$("btn-decline").addEventListener("click", () => declineRequest(state.chatPeer));

$("btn-endride").addEventListener("click", endRide);
// (another driver's chat: "Cancel request to {name}" — shown only while
// that request is open: refreshControls. A tap already on its way as the
// ride starts never ends the ride: review, 2026-11-24)
$("chat-cancel-other").addEventListener("click", () => {
  if (state.ride && state.ride.status === "requested") endRide();
});

// a Cancel answered "accepted": how long the ride's news gets before the
// app asks the server (endRide)
const ACCEPTED_WAIT_MS = 5000;

function endRide() {
  if (!state.ride) return;
  if (!DEMO && !liveNow()) return transientBanner(CANT_REACH());

  if (!DEMO) {
    if (state.ride.status === "requested") {
      // cancelled once the server says so: a Cancel just after the driver's
      // Accept finds the ride already starting — "accepted": the ride comes
      // (ride_started), never a "Request cancelled" before it
      // (test_browser/cancelrace.mjs)
      const asked = state.ride;
      // (still that request: by the person — a reload in between makes the
      // ride anew, and the object compared left a cancelled request on
      // screen — round 13, cancelreload)
      const stillAsked = () => !!state.ride && state.ride.status === "requested" && state.ride.peer === asked.peer;
      // (one cancel wish — the tap, and a reload's resends of it: said once,
      // by whichever ok comes first — even after a reload already cleared
      // the request here: round 16)
      if (!cancelIntent || cancelIntent.peer !== asked.peer) cancelIntent = { peer: asked.peer, said: false };
      const intent = cancelIntent;
      userChannel
        .push("cancel_request", {})
        .receive("ok", (resp) => {
          if (stillAsked()) state.ride = null;
          // (the server's "nothing was there" — a decline, or the request
          // ended (no timer: its rider gone past the grace), took it first:
          // not "Request cancelled" over "Driver can't take this one" —
          // review round 20)
          if (!(resp && resp.done === false) && !intent.said) {
            intent.said = true;
            transientBanner(t("Request cancelled"));
          } else if (!state.ride) {
            // (nothing was there: no word to say — but the line goes back to
            // the situation: "⏳ Waiting for the driver…" stayed up for a
            // request already gone — round S2 review, 2026-12-05). In the
            // background: a decline's own words, there first, stay their
            // time (round T2 review)
            refreshSituation();
          }
          refreshControls();
        })
        .receive("error", (e) => {
          // the ride comes (ride_started). If it doesn't within a few
          // seconds — its start failed after all, or the news was lost —
          // the server says what's true (crash review 2026-11-14: the
          // Cancel otherwise did nothing; test_browser/cancelrace.mjs)
          // ("accepted": not done — not yet, maybe never: a ride may start.
          // Only the server's "cancel_done" says it was done after all, the
          // Accept having failed: round 18; the next Request tap ends the
          // wish)
          if (e && e.reason === "accepted") {
            // (±20%, as every timer that asks the server — 4c jitter
            // audit, 2026-11-30; test_js/timers.test.mjs)
            setTimeout(() => {
              if (stillAsked()) softReload();
            }, HoodSync.jittered(ACCEPTED_WAIT_MS, 0.2, Math.random));
            return;
          }
          if (e && e.reason === "rate_limited") return transientBanner(t("⏳ Slow down a sec"));
          // (anything else: the server knows best — as for a request)
          softReload();
        })
        // slow, not necessarily failed: the server may have it — ask it
        .receive("timeout", () => softReload());
    } else {
      // right after a reload the ride is known before its channel is set up
      // (that waits for the socket): join it now — the push waits for the
      // join. It was skipped there, silently: the tap did nothing and the
      // ride went on (a journey's flaky "Rob's ride ended", 2026-11-05)
      if (!rideChannel) joinRideChannel();
      if (!rideChannel) return transientBanner(CANT_REACH());
      transientBanner(t("Ride ended"));
      rideChannel.push("end_ride", {});
      // cleanup happens on the "ended" broadcast (both sides)
    }
    return;
  }

  const peer = state.ride.peer;
  const wasRequested = state.ride.status === "requested";
  state.ride = null;
  if (wasRequested) {
    transientBanner(t("Request cancelled"));
    refreshControls();
    return;
  }
  state.pinArmed = false;
  state.pinPos = null;
  if (pinMarker) {
    pinMarker.remove();
    pinMarker = null;
  }
  if (peer) {
    // (its pin gone with the ride — it stayed on that car for the next one)
    peer.pin = null;
    chats.delete(peer);
    if (peer.kind === "rider" && peer.marker) {
      peer.marker.remove();
      peer.visible = false;
    }
    if (mockHand === peer) mockHand = null;
  }
  state.chatPeer = null;
  closeChat();
  state.online = false; // same rule in demo mode: ride over → driver offline
  setBanner(contextBanner());
  refreshControls();
  refreshWorldMarkers();
}

// ===== Pin =====
// Meet here / Move pin: street level (owner, 2026-10-29) — side streets
// named, a fingertip about one corner (~80 m; at 14 it was ~300 m)
const PIN_ZOOM = 16;

$("btn-pin").addEventListener("click", () => {
  state.pinArmed = !state.pinArmed;
  refreshControls();
  if (state.pinArmed) {
    // on the pin to move it, else on you — and only ever zoomed IN
    const at = state.pinPos || state.me;
    map.easeTo({ center: [at.lng, at.lat], zoom: Math.max(map.getZoom(), PIN_ZOOM) });
  }
  // the hint while armed, the ride's line once not (contextBanner)
  setBanner(contextBanner());
});

function placePin(pos) {
  state.pinArmed = false;
  pos = { lat: pos.lat, lng: wrapLng(pos.lng) };

  if (!DEMO) {
    if (rideChannel) {
      rideChannel.push("set_pin", { lat: pos.lat, lng: pos.lng });
      // rendering happens on the "pin" broadcast (both sides, consistent)
      transientBanner(t("📍 Meetup spot set — your driver sees it"));
    }
    refreshControls();
    return;
  }

  state.pinPos = pos;
  // (the ride's pin, as the real one's broadcast: the card's Pickup link
  // follows it — round M4 review, 2026-12-05)
  if (state.ride) state.ride.peer.pin = pos;
  if (!pinMarker) {
    pinMarker = new maplibregl.Marker({ element: makePinEl(), anchor: "bottom" });
  }
  pinMarker.setLngLat([pos.lng, pos.lat]).addTo(map);
  refreshTripBlock();
  transientBanner(t("📍 Meetup spot set — your driver sees it"));
  if (state.ride) receiveMsg(state.ride.peer, t("got it, heading to your pin 📍"));
  refreshControls();
}

// ===== ✋ Need a ride =====
$("btn-hand").addEventListener("click", () => {
  // the tap is the intent: now with a good live reading, otherwise on the
  // first good one (a second tap cancels the wait; lowering never waits)
  if (DEMO) setHand(!state.handRaised);
  // up or down, refused at once while not live (no GPS wait for something
  // that can't go through); cancelling a GPS wait is this phone's own
  else if (!liveNow() && !loc.pending.hand) transientBanner(CANT_REACH());
  else locTap("hand");
});

// Go online and Need a ride: the camera centres on you at this zoom — the
// same for both (owner, 2026-10-29), about 3 km across on a phone, so
// drivers see the hands around them and riders the cars around them
const INTENT_ZOOM = 14;

// ===== Find the nearest (nearby.js; owner, 2026-11-07, step by step and the box rule 2026-11-09) =====
// Go online, ✋ up, or the locate button while either is on: centred on
// you at the usual view (INTENT_ZOOM — closer in on a screen so big it
// shows counts there: markerStartZoom; no search at all on one that shows
// counts at every zoom), then out half a level at a time — waiting at each
// step for the server's answer for that view, drawn, however long it takes
// (a reconnect too), and while a drawer or form hides the map — until
// anyone you're looking for is in sight: their whole marker on the screen,
// under nothing drawn over the map (the box rule, HoodNearby.inSight). No
// zooming back in, so the others around show too. Nobody even at the widest
// view that still shows people one by one: the banner adds "nobody nearby
// yet" until someone comes into sight. What it said stays true over time:
// someone it found gone a while (the back-off: 5, 10, 20… s, ±20%), or
// you moved 500 m — it looks again, outward from the zoom the map is at:
// the map never zooms in by itself, only your tap gives a fresh close-up
// (owner, 2026-11-10; coming back to the app searches nothing). Only what the map already shows is used (no "nearest"
// question to the server). Any other move of the map — yours, or the app's
// — ends it; so does a view the server refuses for good, or the screen
// changing size mid-search.
// What covers the map (owner, 2026-11-09: "if you can see it on the map, it
// counts" — the box rule, HoodNearby.inSight): everything that can sit over
// the map while you look — a code test checks this list against the page
// and against what the app adds itself. Only what's showing counts; each is
// its box, measured where it is now. Each entry is what you SEE: the bottom
// bar is a see-through row across the screen — its buttons are the covers,
// one by one, not the row. The map's own controls (its credits) cover too.
// Your own blue dot doesn't: it's drawn under everyone (showMe — an 18 px
// dot under a 44 px car: the car is in plain sight). A solid ring drawn
// round a cover (the raised ✋'s yellow ring, a focus outline) is part of
// it: its box grows by the ring (HoodNearby.ringReach).
const NEAR_COVERS = [
  "#btn-account",
  ".topbar-title",
  "#btn-mode",
  "#banner",
  "#update-available",
  "#btn-locate",
  "#bottom-controls > *",
  "#share-location",
  "#peer-card",
  "#pile-sheet",
  "#chat",
  ".maplibregl-ctrl",
];
// a single marker's half-size (a group's is measured: it's wider)
const NEAR_HALF = { x: 22, y: 22 };
// the phone's safe-area insets (px): the padding of #safe-probe, which is
// env(safe-area-inset-*) (styles.css) — made at start (initMap)
function safeInsets() {
  const el = document.getElementById("safe-probe");
  if (!el) return { top: 0, bottom: 0, left: 0, right: 0 };
  const cs = getComputedStyle(el);
  return { top: parseFloat(cs.paddingTop) || 0, bottom: parseFloat(cs.paddingBottom) || 0, left: parseFloat(cs.paddingLeft) || 0, right: parseFloat(cs.paddingRight) || 0 };
}
function nearCovers() {
  const m = $("map").getBoundingClientRect();
  const covers = [];
  for (const sel of NEAR_COVERS)
    for (const el of document.querySelectorAll(sel)) {
      if (el.closest(".hidden")) continue;
      // (made invisible — the chat while a place is picked: it keeps its
      // box, nothing over the map there: rounds J3/K3, 2026-12-05)
      if (getComputedStyle(el).visibility === "hidden") continue;
      const b = el.getBoundingClientRect();
      if (!b.width || !b.height) continue;
      const g = HoodNearby.ringReach(getComputedStyle(el));
      covers.push({ top: b.top - m.top - g, bottom: b.bottom - m.top + g, left: b.left - m.left - g, right: b.right - m.left + g });
    }
  // the phone's own edges the page is drawn under (viewport-fit=cover: the
  // notch, the status bar, the home bar — #safe-probe's padding is them)
  const inset = safeInsets();
  const W = window.innerWidth;
  const H = window.innerHeight;
  const strip = (top, bottom, left, right) => covers.push({ top: top - m.top, bottom: bottom - m.top, left: left - m.left, right: right - m.left });
  if (inset.top) strip(0, inset.top, 0, W);
  if (inset.bottom) strip(H - inset.bottom, H, 0, W);
  if (inset.left) strip(0, H, 0, inset.left);
  if (inset.right) strip(0, H, W - inset.right, W);
  // what the visible area leaves out (the on-screen keyboard over the
  // bottom, on a phone that doesn't shrink the page for it) — only while
  // you type (the keyboard is up only then: iOS 26 can report a leftover
  // keyboard area after it closes), or the page pinched in
  const vv = window.visualViewport;
  const field = document.activeElement;
  // (a text box in something closed doesn't count — a browser can leave
  // the focus there)
  const typing = !!field && !field.closest(".hidden") && field.matches("input, textarea, select, [contenteditable]:not([contenteditable='false'])");
  if (vv && (typing || vv.scale > 1.01)) {
    if (vv.offsetTop > 0.5) strip(0, vv.offsetTop, 0, W);
    if (vv.offsetTop + vv.height < H - 0.5) strip(vv.offsetTop + vv.height, H, 0, W);
    // (the page pinched sideways on a desktop trackpad: its sides too)
    if (vv.offsetLeft > 0.5) strip(0, H, 0, vv.offsetLeft);
    if (vv.offsetLeft + vv.width < W - 0.5) strip(0, H, vv.offsetLeft + vv.width, W);
  }
  return covers;
}
// the map out of sight: a drawer or a form over all of it, or the "Use
// here" cover — nobody can be seen on it then
function mapOutOfSight() {
  // (one that's gone from the page is simply not open — never an error)
  // (a sheet still fading out (.closing, 0.2 s) counts as gone: counted as
  // covering, a payment form's fade kept a first-time driver from ever
  // being asked for a number — round TF; find the nearest at most 0.2 s
  // early under a fading sheet, accepted)
  const shown = (id, open) => {
    const el = document.getElementById(id);
    return !!el && (open ? el.classList.contains("open") : !el.classList.contains("hidden"));
  };
  const onScreen = (id) => {
    const el = document.getElementById(id);
    if (!el || getComputedStyle(el).visibility === "hidden") return false;
    const b = el.getBoundingClientRect();
    return b.right > 0.5 && b.left < window.innerWidth - 0.5 && b.width > 0;
  };
  // Settings: open, or still sliding away over the map (0.2 s) — the map
  // isn't back until it's gone
  if (shown("settings-sheet", true) || onScreen("settings-sheet") || document.getElementById("session-moved")) return true;
  // (the block dialogs too — asked first, the list: owner, 2026-11-15)
  return ["car-sheet", "pay-sheet", "phone-sheet", "phoneask-sheet", "req-sheet", "requests-sheet", "trips-sheet", "places-sheet", "place-sheet", "nav-sheet", "lang-sheet", "block-sheet", "blocked-sheet", "drive-sheet", "report-sheet"].some((id) => shown(id, false));
}
const NEAR_STEP = 0.5; // each step: half a zoom level wider (twice the ground)
const NEAR_STEP_MS = 300; // each step's zoom: quick, the steps read as one move
// what the search said stays true over time (owner, 2026-11-09): about where
// you are now, not where it once looked —
// you've moved this far from where it looked ("nobody nearby yet", or it
// found someone): looked again from here
const NEAR_MOVED_M = 500;
// a search waiting behind a drawer or a form: how often it looks (ms)
const NEAR_HIDDEN_MS = 250;
// the widest step worked out for a screen this much bigger on each side
// (px): the map's real view may be a pixel wider than measured
const NEAR_EDGE_PX = 2;
// (everyone it found gone from sight a while, the map as it left it: looked
// again — 5 s the first time, longer each time it keeps happening, with
// jitter: HoodNearby.researchWait, stillSeen)
// …and someone found in sight this long without a break: the back-off
// starts over (owner, 2026-11-09)
const NEAR_SETTLED_MS = 60000;
// …"without a break": the watch looks once a second — longer than this
// between two looks (a phone locked: its timers frozen; a laptop asleep),
// nobody was watching: the minute starts over
const NEAR_LOOK_GAP_MS = 3000;
let nearSeq = 0; // the search under way; a newer number ends an older one
let nearLooking = false; // looking (stepping out, waiting for answers) — what the tests watch (test_browser/findnearest*.mjs)
let nearOutward = false; // …and the search under way only steps OUT from where the map was (a look-again)
let nobodyNear = false; // looked: nobody — the banner says so

// (cx/cy: where the map's middle is drawn — beside the chat's side sheet
// when the map is padded for it, updateSideSheet: the search's sums put
// you, and so everyone, ~200 px off — review, 2026-11-22)
function mapSize() {
  const c = map.getContainer();
  const w = c.clientWidth;
  const h = c.clientHeight;
  const p = map.getPadding();
  return { w, h, cx: p.left + (w - p.left - p.right) / 2, cy: p.top + (h - p.top - p.bottom) / 2 };
}

// the markers the map has DRAWN now, of the kind you're looking for (only
// what's drawn can be seen): where each is drawn, and how far it reaches
// each side — a group is wider, its "+N" badge pokes out of one corner
function peopleOnMap(type) {
  const drawn = (marker) => {
    const el = marker.getElement();
    if (!el.isConnected) return [];
    const at = marker.getLngLat();
    return [{ pos: { lat: at.lat, lng: at.lng }, half: lazyReach(el) }];
  };
  if (DEMO) {
    if (type === "driver") return drivers.filter((d) => d.visible).flatMap((d) => drawn(d.marker));
    return mockHand && mockHand.visible ? drawn(mockHand.marker) : [];
  }
  const out = [];
  pileMarkers.forEach((pm) => {
    if (pm.type === type) out.push(...drawn(pm.marker));
  });
  return out;
}
// its reach, measured only when asked for (once): the rule asks only for a
// marker whose middle is on the screen — a crowd far off costs nothing
function lazyReach(el) {
  let m = null;
  const get = (k, xy) => {
    m = m || markerReach(el);
    return m[k] ?? m[xy];
  };
  // (["t"]: written so, a plain t() reads as the translation helper)
  return {
    get l() { return get("l", "x"); },
    get r() { return get("r", "x"); },
    get ["t"]() { return get("t", "y"); },
    get b() { return get("b", "y"); },
  };
}
// a drawn marker's reach from its middle, each side, everything it draws
// included (HoodNearby.markerReach); not laid out: a single marker's
function markerReach(el) {
  const b = el.getBoundingClientRect();
  // (not laid out: nothing of it can be seen — never counts as in sight)
  if (!b.width || !b.height) return { x: NaN, y: NaN };
  return HoodNearby.markerReach(b, [...el.querySelectorAll("*")].map((k) => k.getBoundingClientRect()));
}

// while "nobody nearby yet" shows, looked at again once a second (nearbyArrived):
// a card or the chat closing, the banner shrinking, a drawer closing, can
// show someone who was there all along
let nobodyCheck = null;
let nearAt = null; // where the search looked from
let nobodyAt = null; // …when it said "nobody nearby yet"
// now, on both clocks: the steady one (stops while a phone sleeps) and the
// wall one (can be set back) — time passed is whichever says more
const clocks = () => ({ p: performance.now(), d: Date.now() });
let foundWatch = null; // { type, goneAt, seenAt, lookedAt, wait }: it found someone; watched while the map stays as it left it
let foundCheck = null;
let goodSeen = false; // a good reading came at least once (state.me is real)
let researches = 0; // looked again (everyone found gone) this many times running
// [0, 1): the jitter's random (a test can pin it)
let nearRand = () => Math.random();
// what "nobody nearby yet" is about: cars or ✋ (a reload can change what
// you look for without ending the search's line — then it clears)
let nobodyType = null;
function setNobodyNear(on) {
  if (nobodyNear === on) return;
  nobodyNear = on;
  nobodyType = on ? HoodNearby.lookingFor(state) : null;
  nobodyAt = on ? nearAt : null;
  clearInterval(nobodyCheck);
  nobodyCheck = on ? setInterval(nearbyArrived, 1000) : null;
  refreshSituation();
}

// over: a newer search, a move of the map's, ✋ down, offline
function stopFindNearest() {
  nearSeq++;
  nearLooking = false;
  foundWatch = null;
  clearInterval(foundCheck);
  foundCheck = null;
  setNobodyNear(false);
}

// where to look again from: where you are, if a good reading says so —
// else where the search last looked (never the placeholder the app starts
// with before any good reading: that's nowhere near you)
const nearFrom = () => (goodSeen ? state.me : nearAt);

// you've moved on (a driver driving) since the search answered — "nobody
// nearby yet", or it found someone — or while it's still looking (its
// first, rough reading far off a good one): looked again from where you
// are now (it was about the place it looked from). After an answer, from
// the zoom the map is at, outward — never zooming in by itself (owner,
// 2026-11-10: a driver's map doesn't jump in and out every 500 m); a new
// place: the back-off afresh. Still looking: it starts again as it was
// asked — a fresh search (your tap) from the start, a look-again outward.
function nearbyMoved(pos) {
  const from = nobodyNear ? nobodyAt : foundWatch || nearLooking ? nearAt : null;
  if (!from) return;
  if (HoodNearby.metersBetween(from, pos) <= NEAR_MOVED_M) return;
  if (nearLooking && !nearOutward) return findNearest(pos);
  researches = 0;
  findNearest(pos, { outFrom: map.getZoom() });
}

// a part of the map under a panel you opened (the chat, a card, a group's
// list): what's under it isn't "gone" — the watch's count starts over
function panelOpen() {
  return ["chat", "peer-card", "pile-sheet"].some((id) => { const el = document.getElementById(id); return !!el && !el.classList.contains("hidden"); });
}

// the search found someone: while the map stays as it left it, everyone it
// could find gone from sight a while (researchWait — they went offline, drove
// off) — it looks again. Any move of yours ends the watch (stopFindNearest).
// Someone found in sight a whole minute without a break: the back-off
// starts over (NEAR_SETTLED_MS).
function stillSeen() {
  if (!foundWatch || nearLooking) return;
  // the rule itself: HoodNearby.watchLook (pure; test_js/foundwatch). Here:
  // what the page says, each asked only when needed — in the background
  // nothing of the page is measured (battery)
  const role = foundWatch.type === "driver" ? "viewer" : "driver";
  const r = HoodNearby.watchLook(
    foundWatch,
    researches,
    clocks(),
    {
      gapMs: NEAR_LOOK_GAP_MS,
      settledMs: NEAR_SETTLED_MS,
      stop: () => HoodNearby.lookingFor(state) !== foundWatch.type,
      hidden: () => document.hidden,
      covered: () => mapOutOfSight() || panelOpen(),
      // a view the server refused for good: never answered — the watch ends
      refused: () => !DEMO && worldSync.refused(),
      // the server answered (its regular resync, a reconnect), as the role
      // you look as, and its answer drawn: else this look is skipped
      ready: () => DEMO || (worldSync.settled() && serverRole === role && !renderMarkersSoon.pending()),
      // a message up over the top of the map: what's under it isn't "gone"
      message: () => !!bannerTimer,
      inSight: () => {
        const size = mapSize();
        const covers = nearCovers();
        return peopleOnMap(foundWatch.type).some((p) => HoodNearby.inSight(map.project([p.pos.lng, p.pos.lat]), p.half || NEAR_HALF, size, covers));
      },
    },
    nearRand
  );
  foundWatch = r.w;
  if (r.act === "stop") return stopFindNearest();
  if (r.act === "relook") {
    // from the zoom the map is at, outward: never zooming back in
    findNearest(nearFrom(), { outFrom: map.getZoom() });
  }
  researches = r.researches;
}

// the page hidden (another app, the screen off): noted AT ONCE — the watch's
// timer may not run at all in the background, so it can't notice by itself;
// back, someone already gone has their wait start over (HoodNearby.watchLook)
document.addEventListener("visibilitychange", () => {
  if (document.hidden && foundWatch) foundWatch.away = true;
});

// watched from now: everyone of `type` gone from sight a while — looked again
function watchFound(type) {
  foundWatch = { type, goneAt: null, seenAt: null, lookedAt: null, wait: HoodNearby.researchWait(researches, nearRand()) };
  clearInterval(foundCheck);
  foundCheck = setInterval(watchLook, 1000);
}

// the watch's once-a-second look: anything thrown ends it cleanly (never
// the same failure once a second for ever)
function watchLook() {
  try {
    stillSeen();
  } catch (e) {
    stopFindNearest();
    console.error("find the nearest (watch):", e);
    reportError(e, "search");
  }
}

// any move of the map but the search's own (a drag, a pinch, a zoom of
// yours — or the app's own moves, a resize): the search and its watch end,
// and the next time starts afresh (no back-off carried over)
function movedByHand() {
  researches = 0;
  stopFindNearest();
}

// `outFrom`: looking again from the zoom the map is at — only its steps
// that wide or wider (a found watch's look again: never zooming back in);
// any other search starts the back-off afresh
function findNearest(at, { outFrom = null } = {}) {
  stopFindNearest();
  if (outFrom === null) researches = 0;
  nearOutward = outFrom !== null;
  const type = HoodNearby.lookingFor(state);
  if (!type || !map) return;
  const seq = nearSeq;
  nearAt = at;
  const size = mapSize();
  // (the zooms are worked out for a screen NEAR_EDGE_PX bigger each side:
  // the map's real view can be a pixel wider than the whole-pixel size —
  // at the first and the widest step it must still show people one by
  // one, never tip over into counts)
  const ladder = { viewport: HoodViewport, h3, center: at, size: { w: size.w + 2 * NEAR_EDGE_PX, h: size.h + 2 * NEAR_EDGE_PX, cx: size.cx + NEAR_EDGE_PX, cy: size.cy + NEAR_EDGE_PX }, rungs: [H3_RES, ...AGG_RESES], budget: MAX_WATCHED_CELLS };
  // the usual view — or, on a screen so big it shows counts there (a
  // 2560×1440 monitor), the first zoom closer in that shows people one by one
  const startZoom = HoodNearby.markerStartZoom({ ...ladder, maxZoom: INTENT_ZOOM });
  // a screen that can't show people one by one at any zoom (counts even
  // fully in — an 8K monitor at 100%): no search, nothing said — the map
  // still comes to you (as closer in as it goes)
  // (a look-again — not a tap — never closer in than the map is: owner,
  // 2026-11-10, only a tap gives a close-up)
  if (!HoodNearby.showsMarkers(HoodViewport, h3, HoodNearby.screenAt(at, startZoom, ladder.size), ladder.rungs, ladder.budget)) {
    map.easeTo({ center: [at.lng, at.lat], zoom: outFrom === null ? startZoom : Math.min(startZoom, map.getZoom()) });
    return;
  }
  const widestZoom = HoodNearby.widestMarkerZoom({ ...ladder, maxZoom: startZoom });
  const all = HoodNearby.zoomSteps(startZoom, widestZoom, NEAR_STEP);
  const steps = outFrom === null ? all : HoodNearby.stepsFrom(all, outFrom);
  // a look-again from wider than the widest step: nowhere further out to
  // go — it ends quietly where the map is (never zooming in to look)
  if (!steps.length) return;
  // the screen and what covers it, measured now (a banner may have grown,
  // the phone turned, the address bar slid)
  const anyone = (zoom) => HoodNearby.anyoneAt({ me: at, people: peopleOnMap(type), size: mapSize(), covers: nearCovers(), zoom, half: NEAR_HALF });
  // the camera's own moves carry the search's number (the movestart
  // listener: any other move ends the search)
  const camera = (zoom) => map.easeTo({ center: [at.lng, at.lat], zoom, duration: NEAR_STEP_MS }, { nearSearch: seq });
  // the server has answered for the view the map watches once it stopped
  // moving, as the role you're looking as (an online driver: ✋)
  const role = type === "driver" ? "viewer" : "driver";
  // — and its answer DRAWN (the markers are drawn on the next frame: only
  // what's drawn counts)
  const answered = () => DEMO || (worldSync.settled() && serverRole === role && !renderMarkersSoon.pending());
  let i = 0;
  nearLooking = true;
  // (its first move too: anything thrown — the search ends cleanly)
  try {
    camera(steps[0]);
  } catch (e) {
    stopFindNearest();
    console.error("find the nearest:", e);
    reportError(e, "search");
    return;
  }
  // anything thrown in a look (a marker gone mid-measure…): the search ends
  // cleanly — never left "looking" for ever
  const check = () => {
    try {
      look();
    } catch (e) {
      if (seq === nearSeq) stopFindNearest();
      console.error("find the nearest:", e);
      reportError(e, "search");
    }
  };
  const look = () => {
    if (seq !== nearSeq) return;
    // the screen changed size (turned, a window resized) mid-search: its
    // steps were worked out for the old size — it ends, as the map's own
    // resize ends it when the map is still (a "move" not its own)
    const now = mapSize();
    if (now.w !== size.w || now.h !== size.h) return stopFindNearest();
    // stopped looking meanwhile: ✋ down and going offline end the search
    // themselves (a newer nearSeq) — a ride starting or ending, a request,
    // switching between rider and driver don't: this does
    if (HoodNearby.lookingFor(state) !== type) return stopFindNearest();
    // a view the server refused for good is never answered
    if (!DEMO && worldSync.refused()) return stopFindNearest();
    // a drawer or a form over the whole map (Settings, the car form…): the
    // search waits, where it is, until the map is back in sight — nobody
    // behind it can be seen (owner, 2026-11-09)
    // (behind a drawer or a form: looked at 4 times a second, not 10 —
    // battery; it carries on within a quarter second of the map's return)
    if (mapOutOfSight()) return setTimeout(check, NEAR_HIDDEN_MS);
    if (map.isMoving() || !answered()) return setTimeout(check, 100);
    if (anyone(steps[i])) {
      nearLooking = false;
      return watchFound(type);
    }
    // the map showing counts here, not people one by one (it tipped over
    // anyway): nobody can be told from counts — it ends there, saying
    // nothing (never "nobody nearby yet" over counts that show people)
    if (!DEMO && worldSync.wantedAggSize() > 0 && worldSync.wantedGeoSize() === 0) {
      nearLooking = false;
      return;
    }
    if (i === steps.length - 1) {
      nearLooking = false;
      return setNobodyNear(true);
    }
    camera(steps[++i]);
    setTimeout(check, 100);
  };
  setTimeout(check, 100);
}

// "nobody nearby yet" holds until someone comes into sight (the map stays
// where it is) — then they're watched as a find is; coming back to the app
// after a while is no different (owner, 2026-11-10: the map never zooms in
// by itself — only your tap gives a fresh close-up). (It looks again by
// itself when you've moved 500 m — nearbyMoved.)
// It checks less than the watch does (no waiting for the server, the
// drawing, the background or a message): it only ever CLEARS the line, and
// only for someone drawn in sight — were that marker stale, the watch that
// starts then corrects it.
function nearbyArrived() {
  if (!nobodyNear) return;
  // (what you look for changed — a ride, offline, the other mode: the line
  // is over, cleared even in the background: nothing stale kept)
  const type = HoodNearby.lookingFor(state);
  if (!type || type !== nobodyType) return setNobodyNear(false);
  // (the app in the background: nobody's looking — battery; once shown,
  // looked at again within a second)
  if (document.hidden) return;
  // (the map out of sight — a drawer, a form: nobody's seen; once a second
  // it's looked at again)
  if (mapOutOfSight()) return;
  // in sight as the search itself counts (HoodNearby.inSight, the same
  // boxes): someone under the banner never cleared the line (owner,
  // 2026-11-08)
  const size = mapSize();
  const covers = nearCovers();
  const clear = (p) => HoodNearby.inSight(map.project([p.pos.lng, p.pos.lat]), p.half || NEAR_HALF, size, covers);
  if (!peopleOnMap(type).some(clear)) return;
  setNobodyNear(false);
  // someone came into sight: watched as a find is (gone again a while —
  // looked again)
  watchFound(type);
}

function setHand(up) {
  // not live: refused — the message after the step that called this (a GPS
  // reading completes a waiting tap, then redraws the banner: locator.js)
  if (up && !DEMO && !liveNow()) {
    refreshControls();
    queueMicrotask(() => transientBanner(CANT_REACH()));
    return;
  }
  state.handRaised = up;
  // (✋ down: she no longer needs a ride — her trip's form starts fresh;
  // owner, 2026-12-05)
  if (!up) reqDraft = null;

  if (!DEMO) pushHand(state.handRaised);

  if (state.handRaised) {
    // the hand goes up at YOUR location, wherever the map was panned — the
    // camera comes to you there and finds the nearest car (findNearest)
    findNearest(state.me);
    setBanner(contextBanner());
    if (DEMO) {
      handPingTimer = setTimeout(() => {
        if (!state.handRaised || state.ride) return;
        // (never a pretend driver you blocked; all blocked: nobody pings)
        let nearest = null;
        drivers.forEach((d) => {
          if (!d.blocked && (!nearest || metersBetween(state.me, d.pos) < metersBetween(state.me, nearest.pos))) nearest = d;
        });
        if (!nearest) return;
        // a message, like the real app: a banner and the unread count — no
        // card popping open (only a tap on a marker opens one)
        receiveMsg(nearest, t("yo, saw your hand ✋ need a pickup?"));
      }, 6000);
    }
  } else {
    clearTimeout(handPingTimer);
    stopFindNearest();
    if (DEMO && !state.ride) {
      // chats stay, as in the real app (lowering a hand deletes none) — this
      // once deleted the last chat opened, closed or not (2026-11-01)
      state.chatPeer = null;
      $("peer-card").classList.add("hidden");
      closeChat();
    }
    setBanner(contextBanner());
  }
  refreshControls();
}

// ===== Driver online/offline =====
$("btn-online").addEventListener("click", () => {
  // the tap is the intent: online now with a good live reading, otherwise
  // on the first good one — a car must be in its block (a second tap
  // cancels the wait; going off never waits)
  // (the demo: the real app's way — no car yet, asked for it, then how
  // riders can pay; it went online without — owner, 2026-12-08)
  if (DEMO) state.online ? setOnline(false) : goOnlineWithCar();
  else if (!liveNow() && !loc.pending.online) transientBanner(CANT_REACH());
  else if (state.online || loc.pending.online) locTap("online"); // off, or cancel the wait
  else goOnlineWithCar();
});

// going online needs a car riders can look for (ARCHITECTURE.md "Your
// car"). Usually already known (read when you became a driver), so the tap
// goes straight on; otherwise asked once.
async function goOnlineWithCar() {
  // (the demo's: on this page only — none yet until it's set)
  if (DEMO) {
    if (state.myCar === undefined) state.myCar = null;
    if (state.myPayments === undefined) state.myPayments = [];
  } else if ((state.myCar === undefined || state.myPayments === undefined) && !(await loadMyCar()))
    return transientBanner(t("Couldn't reach {brand} — try again"));
  if (!state.myCar) return openCarSheet({ goOnline: true });
  // …and how riders can pay (owner, 2026-12-02: as the car), after it
  if (!(state.myPayments && state.myPayments.length)) return openPaySheet({ goOnline: true });
  if (DEMO) setOnline(true);
  else locTap("online");
}

function setOnline(on) {
  // not live: refused — the message after the step that called this (a GPS
  // reading completes a waiting tap, then redraws the banner: locator.js)
  if (on && !DEMO && !liveNow()) {
    refreshControls();
    queueMicrotask(() => transientBanner(CANT_REACH()));
    return;
  }
  state.online = on;
  if (state.online) {
    setBanner(contextBanner());
    requestWakeLock();
    // the first time: asked for a number riders can call (once)
    maybeAskDriverPhone();
    // going on duty: centred on you, and the nearest ✋ found (findNearest
    // — the same as Need a ride's)
    findNearest(state.me);
    if (DEMO) {
      scheduleDemand();
      scheduleIncomingRequest();
    } else {
      lastGeoSent = null; // going online always announces immediately
      tapNews();
      pushDriverUpdate();
    }
  } else {
    stopFindNearest();
    setBanner(null);
    // (a question about going online, over an offline map: gone)
    dropPhoneAsk();
    // offline = unavailable: no dangling card to message/accept ghosts through
    closeMapOverlays();
    if (DEMO) {
      clearTimeout(demandTimer);
      clearTimeout(requestTimer);
      if (mockHand) {
        chats.delete(mockHand);
        mockHand.marker.remove();
        mockHand = null;
      }
      chats.forEach((_c, p) => {
        if (p.kind === "rider" && p.pending) chats.delete(p);
      });
      if (state.chatPeer && !chats.has(state.chatPeer)) {
        state.chatPeer = null;
        closeChat();
      }
    } else {
      pushDriverOffline();
    }
  }
  // an offline driver watches nothing; on duty, the area comes back
  syncGeoSubscriptions();
  refreshControls();
  refreshWorldMarkers();
}

// MOCK: a ✋ appears on the map near you
// The demo's ✋ when you go online (owner, 2026-11-02): at once, as the real
// app shows hands already waiting the moment you're online — and without
// the "Someone nearby needs a ride" banner, which the real app doesn't have.
// Kept as settings, to bring either back: 5000 was the old wait.
const DEMO_HAND_DELAY_MS = 0;
const DEMO_HAND_BANNER = false;

function scheduleDemand() {
  clearTimeout(demandTimer);
  demandTimer = setTimeout(() => {
    if (!state.online || state.mode !== "driver" || state.ride || mockHand) return;
    // blocked: never their ✋ again (as the pretend request: review,
    // 2026-11-21 — offline and online again, the same ✋ came back)
    if (demoBlocked.some((p) => p.name === HAND_RIDER.name)) return;
    const angle = Math.random() * Math.PI * 2;
    const dist = 400 + Math.random() * 600;
    const exactPos = offsetPos(state.me, Math.cos(angle) * dist, Math.sin(angle) * dist);
    // the REAL fuzzing pipeline, same as production: exact spot → display cell →
    // the hand is shown at the cell centroid; exact reveals only on accept
    const [cLat, cLng] = h3.cellToLatLng(
      h3.latLngToCell(exactPos.lat, exactPos.lng, H3_DISPLAY_RES)
    );
    mockHand = {
      ...HAND_RIDER,
      kind: "rider",
      pos: { lat: cLat, lng: cLng },
      exactPos,
      photo: HoodAvatar.url(HAND_RIDER.name),
      visible: false,
    };
    mockHand.marker = makeBubbleMarker("✋", () => openPeerCard(mockHand), "hand");
    refreshWorldMarkers();
    if (DEMO_HAND_BANNER) transientBanner(t("✋ Someone nearby needs a ride"));
  }, DEMO_HAND_DELAY_MS);
}

// MOCK: a rider messages you directly with a request
function scheduleIncomingRequest() {
  clearTimeout(requestTimer);
  requestTimer = setTimeout(() => {
    if (!state.online || state.mode !== "driver" || state.ride) return;
    if ([...chats.keys()].some((p) => p.kind === "rider" && p.pending)) return;
    if (demoBlocked.some((p) => p.name === REQUEST_RIDER.name)) return; // blocked
    const existing = [...chats.keys()].find(
      (p) => p.kind === "rider" && p.name === REQUEST_RIDER.name
    );
    if (existing) {
      // (her asking again is a request of its own: its line, details under
      // it, its banner — as the real app's every request: round V2 review)
      demoAsk(existing);
      demoSayLater(existing, t("you sure? still stuck out here 🙏"));
      return;
    }
    const angle = Math.random() * Math.PI * 2;
    const dist = 500 + Math.random() * 800;
    const pos = offsetPos(state.me, Math.cos(angle) * dist, Math.sin(angle) * dist);
    const rider = {
      ...REQUEST_RIDER,
      kind: "rider",
      // (a waiting request only with her request line — demoAsk)
      pending: false,
      pos,
      photo: HoodAvatar.url(REQUEST_RIDER.name),
      visible: false,
      // (her pickup picked on the map, with its words)
      ...demoRequest(pos, t("Laundromat on 3rd")),
    };
    demoAsk(rider);
    demoSayLater(rider, t("hey! I'm at the laundromat on 3rd, can you grab me? 🙏"));
  }, 14000);
}

// A pretend rider asks for a ride: the request ALL AT ONCE — waiting, its
// "📩 requested a ride" line (her details under it), its banner — as the
// real app's, which come together. Never "waiting" without its line (the
// Accept, the 📋 count, her trip in the list showed with none: rounds
// V4/W2 review, 2026-12-05 — the simple shape after the split one kept
// breaking)
// A pretend request's details, as a real one comes (owner, 2026-12-04: the
// typed addresses, areas and a length before you accept; the exact points
// with the ride) — every pretend rider's alike: the one who asks by herself
// and one you wrote to (theirs came with none — owner, 2026-12-08). Words
// for the pickup: picked on the map; none: "Current location", where she is
function demoRequest(pos, pickupText = null) {
  const dest = offsetPos(pos, 2400, -1800);
  const trip = {
    pickup: pickupText ? { lat: pos.lat, lng: pos.lng, chosen: true } : { lat: pos.lat, lng: pos.lng, chosen: false, live: true },
    dest: { lat: dest.lat, lng: dest.lng },
    pickup_text: pickupText,
    dest_text: t("Riverside Mall"),
    note: t("1 bag of laundry"),
    amount: 8,
  };
  return {
    demoTrip: trip,
    reqDetails: {
      pickup_spot: reqPlace(pos.lat, pos.lng).spot,
      dest_spot: reqPlace(dest.lat, dest.lng).spot,
      trip_m: Math.round(metersBetween(pos, dest) / 100) * 100,
      pickup_text: trip.pickup_text,
      dest_text: trip.dest_text,
      note: trip.note,
      amount: trip.amount,
    },
  };
}
function demoAsk(rider) {
  // (from where she really is — the ✋'s exactPos; her marker is her
  // block's middle: round CB review, 2026-12-08)
  if (!rider.reqDetails) Object.assign(rider, demoRequest(rider.exactPos || rider.pos || state.me));
  rider.pending = true;
  // (asked again: not the one declined before — round CA review)
  rider.declinedHere = null;
  rider.reqAt = Date.now();
  receiveMsg(rider, t("📩 requested a ride"));
  refreshControls();
}
// …and her chat message AFTER the request's banner has had its time (6 s):
// both seen, one after the other (round U4: one replaced the other at
// once). Only while her request still waits: not if her chat went
// meanwhile (offline, a block, End chat), nor once it was answered — an
// Accept inside the 6 s had "can you grab me?" come after the ride started
// (rounds X2/X4 review, 2026-12-06)
function demoSayLater(rider, text) {
  setTimeout(() => {
    if (chats.has(rider) && rider.pending && !(state.ride && state.ride.peer === rider)) receiveMsg(rider, text);
  }, 6200);
}

// the demo's Accept: a CHOSEN pickup becomes the ride's 📍 pin, as the
// server does (Rides: the request's pickup — review, 2026-12-04)
function demoTripPin() {
  const p = state.ride && state.ride.trip && state.ride.trip.pickup;
  if (p && p.chosen) applyRemotePin({ lat: p.lat, lng: p.lng });
}

// ===== "More below" (owner, 2026-12-07) =====
// A soft shadow along a scroll area's bottom edge while there's more to
// scroll to — phones hide their scrollbars, and iPhones won't show them
// (Chrome's scrollability hints: a shadow for forms, only while content
// lies beyond the edge; styles.css .more-below). Kept true as it scrolls,
// resizes (a sheet opened, a phone turned) and as its content changes. An
// open conversation has its ↓ instead (CSS); everything that fits: none
const MORE_BELOW_PX = 2;
function watchMoreBelow(el) {
  if (!el) return;
  const sync = () => el.classList.toggle("more-below", el.scrollHeight - el.scrollTop - el.clientHeight > MORE_BELOW_PX);
  el.addEventListener("scroll", sync, { passive: true });
  if (typeof ResizeObserver === "function") new ResizeObserver(sync).observe(el);
  // (…and a row shown or hidden by its class only: the box's size the same
  // — round CB review, 2026-12-08. The same class set again is no change:
  // its own toggle can't loop)
  new MutationObserver(sync).observe(el, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ["class"] });
  sync();
}
for (const id of [
  // (the whole form too: on a very short screen it scrolls as one — round
  // CD review, 2026-12-08)
  "req-sheet",
  "req-body",
  // (saved places: the list, and its form on a short screen — 2026-12-08)
  "places-list",
  "place-sheet",
  // (the list's sheet too, sideways — round SE review)
  "places-sheet",
  "requests-list",
  "trips-list",
  "blocked-list",
  "lang-list",
  "pile-list",
  "chat-messages",
  "settings-sheet",
  "car-sheet",
  "pay-sheet",
  "phone-sheet",
  "phoneask-sheet",
])
  watchMoreBelow($(id));
watchMoreBelow(document.querySelector("#peer-card .peer-info"));

// ===== Navigate (driver) =====
// a real link: this fills in where and how, then the browser follows it as
// the driver's own tap — on a phone the Google Maps app takes it, with no
// blank tab left behind (HoodNavLink)
$("btn-navigate").addEventListener("click", (e) => {
  const link = e.currentTarget;
  // the pin or the rider's EXACT position — never their block centre
  // (owner, 2026-11-02: it went there when tapped too early)
  // (after "I'm here": the destination — a pin, or a typed address the map
  // app searches)
  // (no pin, no live position yet — her phone locked: where she was at
  // Send, the "Current location" point given on Accept — sent only when
  // her pickup box was empty: words typed are the pickup — only her
  // block's middle comes (live: false, not used here), and her words are
  // searched (owner, 2026-12-08). Owner,
  // 2026-12-07, round AX4)
  const sent =
    state.ride && state.ride.status !== "arrived" && !HoodRidePos.navTarget(state.ride.peer)
      ? HoodRidePos.sentPoint(state.ride.trip)
      : null;
  const target =
    state.ride &&
    (state.ride.status === "arrived"
      ? destTarget(state.ride.trip)
      : // the pin, their exact position, where they were at Send — or,
        // none there, the pickup address they typed, as a search (owner,
        // 2026-12-04)
        HoodRidePos.navTarget(state.ride.peer) || sent || pickupSearch(state.ride.trip));
  if (!target) {
    e.preventDefault();
    if (state.ride)
      transientBanner(
        t("🧭 Waiting for {name}'s exact location — or ask them to set a 📍 meeting spot", { name: state.ride.peer.name })
      );
    return;
  }
  // a search for the pickup address they typed — not them: said (owner,
  // 2026-12-04), the map app's chooser or not
  const searching = !!target.query && state.ride.status !== "arrived";
  // (and where they were at Send — not where they are: said too)
  const sentSaid = target === sent ? t("🧭 Where {name} was when they sent the request", { name: state.ride.peer.name }) : null;
  // heading to a position the partner's phone stopped updating: say so —
  // only when it IS their position (not the pin, the destination or a typed
  // address: review, 2026-12-04) — the map-app box's first time too (round
  // AY2 review, 2026-12-07)
  const toThem = state.ride.status !== "arrived" && !state.ride.peer.pin && !!HoodRidePos.navTarget(state.ride.peer);
  const seen = toThem && HoodRidePos.lastSeenThere(partnerAgeMs(), state.ride.peer.name);
  const app = HoodNavLink.chosen(storageOrNull(), PLATFORM);
  // no map app chosen yet on this phone: ask (each choice is the link)
  if (!app) {
    e.preventDefault();
    if (HoodNavLink.href(target)) {
      if (searching) transientBanner(t("🧭 Searching the address {name} typed", { name: state.ride.peer.name }));
      if (sentSaid) transientBanner(sentSaid);
      if (seen) transientBanner(seen);
      openNavSheet(target);
    }
    return;
  }
  const url = HoodNavLink.href(target, app, navigator.userAgent);
  if (!url) return e.preventDefault();
  if (searching) transientBanner(t("🧭 Searching the address {name} typed", { name: state.ride.peer.name }));
  if (sentSaid) transientBanner(sentSaid);
  if (seen) transientBanner(seen);
  link.href = url;
  link.target = HoodNavLink.target(PLATFORM);
});

// ----- which map app (owner, 2026-11-02): asked at the first Navigate,
// changed from Settings. `target`: where Navigate goes — the choices are real
// links there (the phone's app takes the tap); none: just choosing -----
let navSheetOpener = null;
// From Settings it opens OVER the drawer, which stays (owner, 2026-11-13: as
// the language list does); from Navigate (a ride) Settings isn't open
function openNavSheet(target = null) {
  const offered = HoodNavLink.choices(PLATFORM);
  document.querySelectorAll(".nav-choice").forEach((a) => {
    const app = a.dataset.app;
    a.classList.toggle("hidden", !offered.includes(app));
    a.href = (target && HoodNavLink.href(target, app, navigator.userAgent)) || "#";
    a.target = target ? HoodNavLink.target(PLATFORM) : "_self";
  });
  $("nav-sheet").dataset.going = target ? "1" : "";
  navSheetOpener = target ? $("btn-navigate") : $("btn-navapp");
  $("nav-backdrop").classList.remove("hidden");
  $("nav-sheet").classList.remove("hidden");
  $("nav-title").focus();
}

function closeNavSheet(e) {
  hideSheet($("nav-sheet"), $("nav-backdrop"));
  returnFocus(navSheetOpener, e);
}

document.querySelectorAll(".nav-choice").forEach((a) =>
  a.addEventListener("click", (e) => {
    HoodNavLink.choose(storageOrNull(), a.dataset.app);
    // from Settings: only the choice; from Navigate: the link goes on
    if (!$("nav-sheet").dataset.going) e.preventDefault();
    closeNavSheet(e);
    renderNavAppNote();
  })
);
$("nav-cancel").addEventListener("click", closeNavSheet);
$("nav-backdrop").addEventListener("click", closeNavSheet);
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && !$("nav-sheet").classList.contains("hidden")) closeNavSheet(e);
});
$("btn-navapp").addEventListener("click", () => openNavSheet());

function renderNavAppNote() {
  const app = HoodNavLink.chosen(storageOrNull(), PLATFORM);
  $("navapp-note").textContent = app ? HoodNavLink.label(app) : t("Asked the first time you navigate");
}

// ===== The language (owner, 2026-11-05) =====
// the languages switched on, from the server's page (HoodrideWeb.Lang):
// one alone — no switch at all
const LANGS = (document.querySelector('meta[name="hoodride-languages"]')?.content || "en").split(",").filter(Boolean);
const LANG_NOW = HoodI18n.lang();
let langOpener = null;

function renderLangSwitch() {
  const many = LANGS.length > 1;
  const own = HoodLang.name(LANG_NOW);
  $("btn-lang-login").classList.toggle("hidden", !many);
  // (its room at the top of a narrow sign-in screen — styles.css: round 46)
  $("screen-login").classList.toggle("has-lang", many);
  $("btn-lang").classList.toggle("hidden", !many);
  $("btn-lang-login").querySelector(".lang-current").textContent = own;
  $("lang-note").textContent = own;
}

// the list for what's typed in the search (nothing: every language): the
// closest matches first — own, English, this page's and other names
function renderLangList() {
  const list = $("lang-list");
  const found = HoodLang.search(LANGS, $("lang-search").value, LANG_NOW);
  $("lang-none").classList.toggle("hidden", found.length > 0);
  $("lang-clear").classList.toggle("hidden", $("lang-search").value === "");
  list.classList.toggle("hidden", found.length === 0);
  list.scrollTop = 0;
  list.replaceChildren(
    ...found.map(({ tag, name }) => {
      const b = document.createElement("button");
      b.type = "button";
      // each name in its own language and direction (a screen reader says
      // it right; Arabic reads right to left in an English list) — on the
      // name, not the row: the rows line up with the page (on an Arabic
      // page, English on the right too, as Arabic phones list them)
      const n = document.createElement("span");
      n.textContent = name;
      n.lang = tag;
      n.dir = "auto";
      b.append(n);
      b.lang = tag;
      if (tag === LANG_NOW) b.setAttribute("aria-current", "true");
      b.addEventListener("click", () => pickLang(tag));
      return b;
    })
  );
}

function openLangSheet(from) {
  langOpener = from;
  $("lang-search").value = "";
  renderLangList();
  $("lang-backdrop").classList.remove("hidden");
  $("lang-sheet").classList.remove("hidden");
  // the title, not the search: a phone's keyboard stays down, the list in
  // full view (tap the search to type)
  $("lang-title").focus({ focusVisible: false });
  // the current language in view, in the middle, languages either side
  // (W3C: the selected option shown on opening; centred, as pickers do) —
  // the list alone scrolls (scrollIntoView would move the sheet too)
  const list = $("lang-list");
  const now = list.querySelector('[aria-current="true"]');
  if (now) list.scrollTop = now.offsetTop - list.offsetTop - (list.clientHeight - now.offsetHeight) / 2;
}

function closeLangSheet() {
  hideSheet($("lang-sheet"), $("lang-backdrop"));
  if (langOpener) langOpener.focus({ focusVisible: false });
  langOpener = null;
}

// kept (a cookie the server reads) only once someone picks; the page comes
// back in it — every word, the direction, the legal pages
function pickLang(tag) {
  if (tag === LANG_NOW) return closeLangSheet();
  document.cookie = HoodLang.cookie(tag, location.protocol === "https:");
  // each language has its own address (English /, Japanese /ja — the
  // server's PageController.address): go to it, the query kept (?demo=1);
  // the cookie makes / remember the choice
  location.assign(HoodLang.home(tag) + location.search);
}

$("btn-lang-login").addEventListener("click", () => openLangSheet($("btn-lang-login")));
$("btn-lang").addEventListener("click", () => openLangSheet($("btn-lang")));
$("lang-cancel").addEventListener("click", closeLangSheet);
$("lang-search").addEventListener("input", renderLangList);
// × : the field empty, every language back, the cursor still in the field
// (type again straight away — Equinor's search)
$("lang-clear").addEventListener("click", () => {
  $("lang-search").value = "";
  renderLangList();
  $("lang-search").focus();
});
// the keyboard's Search key: the keyboard goes down, the matches stay
$("lang-search").addEventListener("keydown", (e) => {
  if (e.key === "Enter") {
    e.preventDefault();
    e.target.blur();
  }
});
$("lang-backdrop").addEventListener("click", closeLangSheet);
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && !$("lang-sheet").classList.contains("hidden")) closeLangSheet();
});
renderLangSwitch();

// ===== I'm here (driver) =====
$("btn-arrived").addEventListener("click", declareArrived);

// ===== Locate =====
$("btn-locate").addEventListener("click", () => {
  if (DEMO) return centreOnYou(state.me);
  // (her own tap: its answer is said even while a request waits — only
  // what location says by itself is left unsaid then: onLocMessage)
  locTapPendingAt = Date.now();
  // centre on where you are now (with none yet, the reading centres the map
  // when it arrives). Looking for someone: from your last GOOD reading if
  // there was one — never a rough one after it (indoors: the search would
  // look from kilometres off). Looking for nobody: where your blue dot is
  // (the latest reading) — the map always shows the dot
  if (loc.tapLocate()) centreOnYou(HoodNearby.lookingFor(state) && goodSeen ? state.me : loc.best);
});

// online or ✋ up: the nearest found too (findNearest); else up close
function centreOnYou(at) {
  if (HoodNearby.lookingFor(state)) findNearest(at);
  else map.easeTo({ center: [at.lng, at.lat], zoom: Math.max(map.getZoom(), 15, usualZoom(at)) });
}

// the usual view here (INTENT_ZOOM) — closer in on a screen so big it shows
// counts there (a 2560×1440 monitor): the first zoom that shows people one
// by one (owner, 2026-11-09)
function usualZoom(at) {
  return HoodNearby.markerStartZoom({ viewport: HoodViewport, h3, center: at, size: mapSize(), rungs: [H3_RES, ...AGG_RESES], budget: MAX_WATCHED_CELLS, maxZoom: INTENT_ZOOM });
}

// ===== Chat button =====
$("btn-chat").addEventListener("click", () => {
  // in a ride, your partner IS the chat — the list stays one ← behind
  if (state.ride) openChat(state.ride.peer);
  else if (chats.size > 1) openChatList();
  else if (chats.size === 1) openChat([...chats.keys()][0]);
});

// ===== Mode toggle =====
$("btn-mode").addEventListener("click", () => {
  if (state.ride || state.pickArmed) return;
  // approvals "Drivers only": not approved — why, and Apply (no switch).
  // Waiting: asked again first (approved meanwhile: the switch goes on —
  // asking again changes nothing, it's already applied)
  // (turned down: asked again too — an admin may have approved since, or
  // turned approvals off: review round 1)
  // (one ask at a time — a double tap asked twice, the second answer
  // switching her back: round 2; the reason kept with the answer)
  if (!DEMO && state.mode === "rider" && !driveApproved()) {
    // not asked yet: where it stands now, as the server says (approved from
    // People meanwhile, or approvals off: the sheet said "needs approval" —
    // round 4). Asking is Apply's own tap
    if (state.drive.status === "none") {
      if (driveAsking) return;
      driveAsking = true;
      return void gateState().then((b) => {
        driveAsking = false;
        // (reloading — signed out: no sheet over it, round 8)
        if (gateReloading) return;
        // (waiting for approval, or banned, meanwhile: that screen — never
        // read as "approvals off": round 5)
        // (signed out elsewhere: {user: null} — the sign-in screen; round 6)
        if (b && (b.approval || b.banned || !b.user)) return answerReload();
        if (b && !b.drive) state.drive = null;
        else if (b && b.drive.status) state.drive = { status: b.drive.status, reason: b.drive.reason || null };
        if (!driveApproved()) openDriveSheet();
        else if (state.mode === "rider") $("btn-mode").click();
      });
    }
    if (driveAsking) return;
    driveAsking = true;
    return void apiFetch("/api/apply", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" })
      // (signed out meanwhile: the sign-in screen — round 3)
      .then(async (r) => {
        if (r.status === 401) return answerReload(), null;
        // (the app's own refusal — banned, waiting for approval now: the
        // page again, no sheet over it — round 19)
        if (refusedReload(await ownRefusal(r))) return (gateReloading = true), null;
        return r.ok ? r.json() : null;
      })
      .catch(() => null)
      .then((b) => {
        driveAsking = false;
        // (reloading — signed out: no sheet over it, round 9)
        if (gateReloading) return;
        if (b && b.status) state.drive = { status: b.status, reason: b.reason || null };
        if (!driveApproved()) openDriveSheet();
        else if (state.mode === "rider") $("btn-mode").click();
      });
  }
  // ✋ up or online: switching takes you off the map, which needs the server
  if (!DEMO && (state.handRaised || state.online) && !liveNow()) return transientBanner(CANT_REACH());
  endRequestForm();
  // (a saved place's pin or editor: riders only — ended, the switch is hers:
  // round SC review)
  endPlacesForDriver();
  // (the switch always clears her trip's form — ✋ up or not: a rider again
  // starts fresh. Round U2 review 2026-12-05; owner "option 2", 2026-12-06)
  reqDraft = null;
  state.mode = state.mode === "rider" ? "driver" : "rider";
  HoodModeStore.save(storageOrNull(), DEMO ? "demo" : state.realUser.id, state.mode);
  // a driver now: know the car before Go online is tapped
  if (!DEMO && state.mode === "driver" && state.myCar === undefined) loadMyCar();
  state.handRaised = false;
  loc.cancelPending(); // a waiting tap belonged to the old mode
  clearTimeout(handPingTimer);
  if (!DEMO) {
    pushHand(false);
    if (state.online) pushDriverOffline();
    state.online = false;
    // conversations persist across mode flips in real mode — they're real people
  } else {
    state.online = false;
    clearTimeout(demandTimer);
    clearTimeout(requestTimer);
    if (mockHand) {
      mockHand.marker.remove();
      mockHand = null;
    }
    chats.clear();
    chatsMore = null;
    setUnreadRest(null);
    state.chatPeer = null;
    closeChat();
  }
  closeMapOverlays();
  setBanner(null);
  // a fresh rider watches cars; a fresh (offline) driver watches nothing
  syncGeoSubscriptions();
  refreshControls();
  refreshWorldMarkers();
  // (new Terms held for a saved place: now — the switch done and saved first,
  // so after the Terms she's where she chose: rounds SD/SE review)
  if (reloadAfterCarForm && !termsReloadHeld()) reloadKeepingTrip();
});

// ===== Control visibility =====
function refreshControls() {
  // (back online: the Requests list's "Can't reach" goes — it stayed until
  // the list was opened again: round S4 review, 2026-12-05)
  // (only one put up while offline: a refusal while online stays till the
  // next tap — the next location reading hid it within a second: rounds
  // CA/CE review, 2026-12-07/08)
  if (liveNow() && $("requests-error").dataset.offline === "1") $("requests-error").classList.add("hidden");
  // a request's start or end changes what the chat measures to — her pickup
  // while it waits, her own block after: redrawn with the controls, not at
  // the next 30 s tick (round AA2 review, 2026-12-06)
  refreshChatDistance();
  // GPS runs exactly while something needs it (HoodSendFilter.gpsNeeded)
  if (!DEMO) loc.reconcile();
  reqWaitBlocked();
  // what the map shows follows the ride and mode (browseVisible): a request
  // hides the cars — redrawn now, not at the next map message (minutes in a
  // quiet area: the requested driver's distance blank meanwhile — review,
  // 2026-11-24). Only when what it reads changed: this runs at every GPS
  // reading, and a redraw rebuilds an open pile list — a tap on a row lost
  // as it's rebuilt under the finger (review, 2026-11-24)
  const seenKey = `${state.mode}|${!!state.ride}|${state.online}`;
  if (!DEMO && seenKey !== lastSeenKey) {
    lastSeenKey = seenKey;
    renderMarkersSoon();
  }
  // an open Settings sheet follows the ride (its sign-out row blocks in one)
  if (settingsOpen()) renderSettings();
  // End chat follows too: a message delivered (the chat now on the server),
  // a ride starting or ending with them
  if (!$("chat").classList.contains("hidden")) showEndChat(state.chatView === "list" ? null : state.chatPeer);
  // a ride or shift just finished: the next safe moment for a refresh
  tryGoogleRefresh();
  const rider = state.mode === "rider";
  const inRide = state.ride && ["connected", "arrived"].includes(state.ride.status);
  const requested = state.ride && state.ride.status === "requested";
  const chatOpen = !$("chat").classList.contains("hidden");

  // (✋ — riding, as her "✋ Need a ride": the app's own picture, not a 🚶
  // each phone draws its own way — owner, 2026-12-08)
  setIconText($("btn-mode"), rider ? CAR + t("Drive") : t("✋ Ride"));
  $("btn-mode").disabled = !!state.ride || !!state.pickArmed;
  // (…and the account picture, here too: Firefox brings a button's disabled
  // back after a reload — reloaded mid-pin, Settings stayed out of reach:
  // round SF review, Mozilla bug 654072)
  $("btn-account").disabled = !!state.pickArmed;

  toggle("btn-hand", rider && !inRide && !requested);
  $("btn-hand").classList.toggle("on", state.handRaised);
  // finding your location: the 📍 pulses (styles.css .searching)
  $("btn-hand").classList.toggle("searching", !!loc.pending.hand);
  setIconText($("btn-hand"), loc.pending.hand
    ? t("📍 Finding your location…") + "  ✕"
    : state.handRaised
      ? t("✋ Looking for a ride…") + "  ✕"
      : t("✋ Need a ride"));
  toggle("btn-pin", rider && inRide);
  $("btn-pin").classList.toggle("on", state.pinArmed);
  setIconText($("btn-pin"), state.pinPos ? t("📍 Move pin") : t("📍 Meet here"));

  toggle("btn-online", !rider && !inRide);
  setIconText($("btn-online"), loc.pending.online
    ? t("📍 Finding your location…") + "  ✕"
    : state.online
      ? t("GO OFFLINE")
      : t("GO ONLINE"));
  $("btn-online").classList.toggle("on", state.online);
  $("btn-online").classList.toggle("searching", !!loc.pending.online);
  // to the rider (or the pin) — gone once arrived: after "I'm here" it read
  // as "to the destination", which Hood Ride doesn't know
  // …and after it, to the destination when the request gave one (owner,
  // 2026-12-04): one button, two places, switching at "I'm here"
  const toDest = inRide && state.ride.status === "arrived" && !!destTarget(state.ride.trip);
  toggle("btn-navigate", !rider && inRide && (state.ride.status === "connected" || toDest));
  if ($("btn-navigate").dataset.to !== (toDest ? "dest" : "pickup")) {
    $("btn-navigate").dataset.to = toDest ? "dest" : "pickup";
    // (each leg said — one button, two places: owner, 2026-12-10)
    setIconText($("btn-navigate"), toDest ? t("🧭 Navigate to destination") : t("🧭 Navigate to pickup"));
  }
  toggle("btn-arrived", !rider && inRide && state.ride.status === "connected");

  // (+ the chats not loaded yet: counted on the server — owner, 2026-11-14)
  const unread = [...chats.values()].reduce((s, c) => s + c.unread, 0) + unreadMore;
  toggle("btn-chat", chats.size > 0 && !chatOpen);
  // a driver's waiting requests (owner, 2026-12-04): none in a ride — the
  // server ends the others when one starts
  const waiting = !rider && !state.ride ? waitingRequests().length : 0;
  toggle("btn-requests", waiting > 0 && !chatOpen);
  if (waiting) setIconText($("btn-requests"), t("📋 Requests ({count})", { count: waiting }));
  if (requestsSheetOpen()) {
    if (rider || state.ride) closeRequestsSheet();
    else renderRequests();
  }
  setIconText($("btn-chat"), unread ? t("💬 Chat ({count})", { count: unread }) : t("💬 Chat"));
  toggle("btn-endride", !!inRide || !!requested);
  $("btn-endride").textContent = requested ? t("Cancel request") : t("End ride");

  const msgView = chatOpen && state.chatView === "msgs" && state.chatPeer;
  toggle("chat-back", !!msgView && chats.size > 1);
  // in one chat: the unread messages in the OTHERS beside ‹ (owner,
  // 2026-11-05: iPhone Messages, Telegram) — mid-ride too, where others'
  // messages pop no banner; messages, like "💬 Chat (n)"; 99+ past 99
  const others = msgView
    ? [...chats.entries()].reduce((s, [p, c]) => (p === state.chatPeer ? s : s + c.unread), 0) + unreadMore
    : 0;
  $("chat-back-count").textContent = HoodChatList.unreadLabel(others);
  toggle("chat-back-count", others > 0);
  // (an ended chat's row: read-only — no ride from it, nor its "already
  // requested" line; the person's card has Request: owner, 2026-12-17)
  const rowView = !!msgView && isEndedRow(state.chatPeer);
  toggle("btn-decline", !!msgView && !rowView && !rider && state.chatPeer.pending === true && !state.ride && !rideActionInFlight);
  const action = $("btn-ride-action");
  if (!msgView || rowView || inRide || (state.ride && !requested)) {
    action.classList.add("hidden");
  } else if (requested && state.ride.peer === state.chatPeer) {
    action.classList.remove("hidden");
    action.textContent = t("Requested…");
    action.disabled = true;
  } else if (requested) {
    // a request open to someone else — one at a time (the server's
    // already_requested): say why, greyed, instead of no button at all
    // (owner, 2026-11-22: a rider in another driver's chat saw nothing)
    action.classList.remove("hidden");
    action.textContent = t("You already requested a ride from {name}", { name: state.ride.peer.name });
    action.disabled = true;
  } else if (!state.ride && (rider || (state.chatPeer.pending && state.online))) {
    action.classList.remove("hidden");
    action.textContent = rider ? t("Request ride") : t("Accept ride");
    action.disabled = false;
  } else {
    action.classList.add("hidden");
  }
  const why = !!requested && !rowView && state.ride.peer !== state.chatPeer;
  action.classList.toggle("btn-why", why);
  // (the row wraps for the link under it: a class, not :has() — older
  // browsers without it squeezed the sentence to a column: review)
  action.parentElement.classList.toggle("why", why);
  // …and under it, that request cancelled from here (endRide's own Cancel)
  toggle("chat-cancel-other", why && !!msgView);
  if (why) $("chat-cancel-other").textContent = t("Cancel request to {name}", { name: state.ride.peer.name });
  // a request/accept on its way: say so, unavailable but still focusable
  if (rideActionInFlight) {
    if (!rideActionPeer || rideActionPeer === state.chatPeer) action.textContent = rideActionInFlight;
    // (someone else's on its way: this one greyed — it looked ready and
    // ignored the tap: round G3 review, 2026-12-05)
    else action.disabled = true;
    action.setAttribute("aria-disabled", "true");
  } else {
    action.removeAttribute("aria-disabled");
  }
}

function toggle(id, on) {
  $(id).classList.toggle("hidden", !on);
}

// ===== Wake lock =====
let wakeLock = null; // the lock held now, or null
let wakeLockAsking = false;
async function requestWakeLock() {
  // one at a time: it was asked for again at every reconnect and return to
  // the app, each kept (growth review, 2026-11-19). The phone releases it
  // when the app is hidden — its "release" event clears it, and it's asked
  // for again (the event, not `released`: that came later, Chrome 87).
  // (Two asks at once — start-up and a reload's hydrate — one request.)
  if (wakeLockAsking || wakeLock) return;
  wakeLockAsking = true;
  try {
    if ("wakeLock" in navigator) {
      const lock = await navigator.wakeLock.request("screen");
      wakeLock = lock;
      lock.addEventListener("release", () => {
        if (wakeLock === lock) wakeLock = null;
      });
    }
  } catch (_) {
  } finally {
    wakeLockAsking = false;
  }
}
document.addEventListener("visibilitychange", async () => {
  checkForUpdate(); // hidden now: maybe a silent reload; shown: maybe the offer
  if (document.visibilityState === "visible" && $("screen-map").classList.contains("active"))
    requestWakeLock();
  if (DEMO) return;
  if (document.visibilityState !== "visible") return loc.onHidden();
  await loc.onVisible(); // the reconcile then restarts what's needed
});

// back from the back/forward cache: the page didn't reload, so it may be old
window.addEventListener("pageshow", (e) => {
  if (e.persisted) checkForUpdate();
});

// ===== Boot =====
// Only a real "signed out" answer shows the sign-in buttons; a server that
// can't be reached (a deploy, a database hiccup, the rate limit, no signal)
// gets "retrying…" and the app's reconnect backoff (HoodBoot).
const booting = HoodBoot.create({
  fetchState: async () => {
    // (the chat open before the app's own reload: asked for in full, as a
    // reconnect asks for the chat on screen — one past the first page is
    // here then, with its person; one that ended isn't: reopenChatAcross)
    const open = Number.isSafeInteger(openChatAcross.open) ? openChatAcross.open : null;
    const res = await apiFetch("/api/state?chats=list" + (open ? `&open_peer=${encodeURIComponent(open)}` : ""));
    let body = null;
    try {
      body = await res.json();
    } catch (_) {}
    return { status: res.status, body, retryAfter: res.headers.get("Retry-After") };
  },
  onSignedIn: async (data) => {
    if ((await startSignedIn(data)) === "banned") {
      // (back from a refresh onto the banned or waiting screen: its answer
      // taken out of the address all the same — round 24)
      if (HoodGoogleRefresh.outcome(location.search))
        history.replaceState(null, "", location.pathname + HoodGoogleRefresh.withoutOutcome(location.search));
      return;
    }
    // a page load mid-shift or mid-ride: GPS starts at once (locator.js)
    if (!DEMO) loc.resumeAtLoad();
    // back from a refresh the server couldn't do (or refused): say so once
    // (the button is in the Change box), and take the answer out of the address
    const refreshNote = HoodGoogleRefresh.outcome(location.search);
    if (refreshNote) {
      transientBanner(refreshNote, 6000);
      history.replaceState(null, "", location.pathname + HoodGoogleRefresh.withoutOutcome(location.search));
    }
    // opening the app counts as being back (an iPhone home-screen app may
    // never report the return from Google's page)
    awayFromApp = true;
    tryGoogleRefresh();
  },
  onSignedOut: async () => {
    // signed out (here or from another device): no remembered map area left
    HoodViewStore.forgetAll(storageOrNull());
    HoodReadStore.forgetAll(storageOrNull());
    HoodChatStore.forgetAll(storageOrNull());
    HoodTripStore.forgetAll(storageOrNull());
    forgetSeenReqs(storageOrNull());
    // …and the rest the Sign out button clears: the block, a refresh due
    forgetAllSpots(storageOrNull());
    HoodGoogleRefresh.forget(storageOrNull());
    // the sign-in really over (expired, signed out elsewhere): the page
    // started neutral for a signed-in visitor — now the sign-in screen, whole
    document.documentElement.classList.remove("resuming");
    $("boot-status").classList.add("hidden");
    $("auth-buttons").classList.remove("hidden");
    // Cloudflare's check, run now — ready by the tap (HoodTurnstile.warm:
    // Cloudflare's default and recommendation; owner, 2026-12-11)
    const tsMeta = document.querySelector('meta[name="hoodride-turnstile"]');
    if (tsMeta) HoodTurnstile.warm(document, window, { siteKey: tsMeta.content, container: $("turnstile-box"), lang: HoodI18n.lang() });
    auth.signOut(); // signed out: clear any leftover of the old fake sign-in
    // (?demo=1 never gets here: it starts the pretend world without asking
    // the server — see the end of this file)
  },
  onWaiting: () => ($("boot-status").textContent = t("Can't reach {brand} — retrying…")),
  backoff: (attempt) => HoodSync.reconnectBackoff(attempt),
  setTimer: (f, ms) => setTimeout(f, ms),
  clearTimer: (timer) => clearTimeout(timer),
  onError: (e) => {
    console.error("couldn't open the app", e);
    reportError(e, "start");
  },
});
// ?demo=1: the pretend world, whoever opens it — never the account, never
// the server (owner, 2026-11-07: signed in, the demo ALSO connected as you,
// and the server's first answer closed a card tapped right after load).
// "Leave demo" goes to the normal page, signed in as before.
// ===== Blocks (owner, 2026-11-15 — the server: Hoodride.Blocks) =====
// Block someone from their card or their chat; asked first. Either way you
// don't see each other on the map and can't reach each other; your chat
// and any ride or request between you end — the server does all of it
// (their marker, the chat, the ride come off by its own messages). The
// people you blocked: "Blocked people" at the bottom of the profile drawer,
// always there (owner, 2026-11-18: as the big apps; a count that failed to
// load can't hide it, and opening the drawer asks the server nothing), the
// list loaded only when tapped, in pages as the chat list — "You haven't
// blocked anyone" when empty, "Couldn't load — tap to try again" on failure.

// a real person (never yourself). The demo (owner, 2026-11-17: "i wanna
// see it"): its pretend people, played out on this phone alone — gone from
// the map, their chat closed, quiet, in Blocked people until unblocked.
// Not your demo ride partner (the pretend ride has no "ended by a block")
const demoBlocked = []; // the demo's blocked pretend people, oldest first
function canBlock(peer) {
  // (the demo: your ride partner too, as the real app — blocking ends the
  // ride; it hid Block mid-ride, and the chat's header shifted up when you
  // asked for a ride: owner, 2026-11-21)
  if (DEMO) return !!peer && (drivers.includes(peer) || peer.kind === "rider");
  return !!peer && Number.isInteger(peer.id) && realPeersById.get(peer.id) === peer && !!state.realUser && peer.id !== state.realUser.id;
}

let blockAsk = null; // { peer, mode: "block" | "unblock", opener, row }

// ===== People this page no longer needs (owner, 2026-11-19) =====
// realPeersById keeps one record per person met — id, name, photo, car,
// the block they were shown in — so the map, a chat and a card agree. It
// kept them all until a reload: someone who left the map, their chat gone,
// stayed in memory (their last block too). Now a record nothing points at
// — not on the map, no chat, not the open chat or card, not a ride or a
// request either way, not the banner's or the block sheet's — goes once
// it's stayed so a full PEER_QUIET_MS: a reply on its way (a request's
// answer, a late message) still finds the same record, never a second one.
const PEER_QUIET_MS = 60_000;
function peerInUse(p) {
  return (
    realEntries.has(p.id) ||
    chats.has(p) ||
    state.chatPeer === p ||
    state.cardPeer === p ||
    (!!state.ride && state.ride.peer === p) ||
    bannerPeer === p ||
    (!!blockAsk && blockAsk.peer === p) ||
    (!!reportAsk && reportAsk.peer === p) ||
    // (a report still being sent: its "Also block" needs them — round 17)
    reportSending.has(p) ||
    endArmed === p ||
    askingPeer === p ||
    (!!cancelIntent && cancelIntent.peer === p) ||
    (!!reqForm && reqForm.peer === p) ||
    p === rideActionPeer ||
    // a row on the open Requests list (greyed too): its Chat opens THEM —
    // forgotten, a chat for a copy no reply ever reached (round F3 review)
    (requestsSheetOpen() && [...$("requests-list").querySelectorAll(".req-row")].some((r) => r.peer === p)) ||
    !!p.pending ||
    !!p.blocking
  );
}
function forgetUnusedPeers(now = performance.now()) {
  realPeersById.forEach((p, id) => {
    if (peerInUse(p)) p.unusedSince = null;
    else if (p.unusedSince == null) p.unusedSince = now;
    else if (now - p.unusedSince >= PEER_QUIET_MS) realPeersById.delete(id);
  });
}
setInterval(() => forgetUnusedPeers(), PEER_QUIET_MS / 2);
// ===== Report (admin batch 2 — Hoodride.Reports) =====
// To the admins: a reason, details optional, "Also block them" ticked. The
// report goes first ("report" on your channel); then, if ticked, Block
// itself (sendBlockAction — its own answers and safety nets). Refusals said
// by name. (LimitsTest keeps REPORT_DETAILS_MAX the server's.)
const REPORT_DETAILS_MAX = 500;
let reportAsk = null;
// the reports being sent, by person → { block } (one at a time each)
const reportSending = new Map();
// the chat with them this phone has, for a report: the newest CHAT_KEEP
// messages with the server's mark — the admins read them (Hoodride.Reports
// keeps only the ones whose mark is the server's; owner, 2026-12-16).
// Messages from before the marks have none: left out. At most
// REPORT_CHAT_BYTES as sent — the oldest left out past it, so the report
// always fits one message on the connection (a text of control characters
// is six times its size in JSON: twenty of them didn't; LimitsTest keeps
// it the server's Limits.report_chat_bytes)
const REPORT_CHAT_BYTES = 48000;
// …and at most this many messages: the current chat's last CHAT_KEEP and
// every ended chat's this phone keeps with them (owner, 2026-12-17/18 —
// the server's Limits.report_chat_messages)
const REPORT_CHAT_MESSAGES = 80;
// everything this phone keeps with them goes (owner, 2026-12-18: a report
// from the live chat sent only their newest ended chat — a few cheap
// "hi"-and-end ones hid the rude one): every ended row, oldest first, each
// numbered — the admin sees where each next chat began; the server adds
// what still waits for her of a chat with them now (round 14)
function reportChat(peer) {
  if (DEMO || !state.realUser) return [];
  const kept = HoodChatStore.read(storageOrNull(), state.realUser.id, peer.id).msgs;
  const c = chats.get(peer);
  const ended = endedRowsOf(peer.id)
    .reverse()
    .map((row) => chats.get(row).msgs);
  return HoodChatStore.forReport([c ? c.msgs : [], kept], CHAT_KEEP, REPORT_CHAT_BYTES, ended);
}
// (the demo: whom it reported — one open report per person, as the server)
const demoReported = new Set();
function openReportSheet(peer, opener) {
  if (!canBlock(peer)) return;
  // (an admin turned her reporting off — the server's word, from the last
  // state: said on tap, not after the form; Block stays on the card for
  // her own safety. A temporary limit explained where it's tried — UX
  // guidance, Smashing/Nielsen; owner, 2026-12-12)
  if (state.reportsOff) return showToast(t("Reporting is turned off for your account"));
  // (the chat it sends: what the sheet saw as it opened — the note says so
  // only then; a first message arriving meanwhile went with it unsaid —
  // round 10)
  reportAsk = { peer, opener, chat: reportChat(peer) };
  const name = peer.name || "";
  $("report-title").textContent = t("Report {name}", { name });
  // (their avatar beside it, as in the chat's header: owner, 2026-12-18)
  sheetPhoto($("report-photo"), peer);
  $("report-block-label").textContent = t("Also block {name}", { name });
  document.querySelectorAll('input[name="report-reason"]').forEach((r) => (r.checked = false));
  $("report-details").value = "";
  $("report-details").maxLength = REPORT_DETAILS_MAX;
  // (your ride partner: not ticked — blocking ends the ride, and this sheet
  // doesn't say so; Block's own sheet does — round 4)
  $("report-also-block").checked = !(state.ride && state.ride.peer === peer);
  // (a chat to send with it: said — the privacy page too. The app's words,
  // in the page's direction; the name isolated — dir="auto" took it from
  // the name when a language puts {name} first: round 10)
  $("report-chat-note").textContent = t("Your recent messages with {name} go with the report, so the admins can read them.", { name: "\u2068" + name + "\u2069" });
  // (…or a chat with them this phone hasn't loaded yet: what they sent
  // that waits for her goes with it from the server — round 10)
  // (never for an ended chat with none to send — nothing waits for it on
  // the server: round 11)
  const rc = chats.get(peer);
  $("report-chat-note").classList.toggle("hidden", reportAsk.chat.length === 0 && !(rc && !rc.ended && rc.loaded === false));
  $("report-error").classList.add("hidden");
  $("report-send").disabled = false;
  $("report-backdrop").classList.remove("hidden");
  $("report-sheet").classList.remove("hidden");
  $("report-title").focus();
}
function closeReportSheet(e) {
  const opener = reportAsk && reportAsk.opener;
  reportAsk = null;
  hideSheet($("report-sheet"), $("report-backdrop"));
  returnFocus(opener, e);
}
function reportSheetError(text) {
  $("report-error").textContent = text;
  $("report-error").classList.remove("hidden");
  $("report-send").disabled = false;
}
$("report-cancel").addEventListener("click", closeReportSheet);
$("report-backdrop").addEventListener("click", closeReportSheet);
$("report-send").addEventListener("click", () => {
  const ask = reportAsk;
  if (!ask) return;
  const picked = document.querySelector('input[name="report-reason"]:checked');
  if (!picked) return reportSheetError(t("Pick a reason"));
  // (the demo: "Also block" too, as the real app — review round 1)
  if (DEMO) {
    const block = $("report-also-block").checked;
    // (one open report per person, as the real app — round 2)
    if (demoReported.has(ask.peer)) {
      const already = t("You've already reported {name} — an admin will look at it.", { name: ask.peer.name || "" });
      // (and "Also block" ticked: done, as the real app — round 3)
      if (!block || !canBlock(ask.peer)) return reportSheetError(already);
      closeReportSheet();
      showToast(already);
      return demoBlockAnswer({ peer: ask.peer, mode: "block", row: null });
    }
    demoReported.add(ask.peer);
    closeReportSheet();
    showToast(HoodI18n.short(t("Report sent.")));
    if (block && canBlock(ask.peer)) demoBlockAnswer({ peer: ask.peer, mode: "block", row: null });
    return;
  }
  if (!liveNow() || !userChannel) return reportSheetError(CANT_REACH());
  $("report-send").disabled = true;
  // (a new try: the last one's message gone while it runs — round 36)
  $("report-error").classList.add("hidden");
  const block = $("report-also-block").checked;
  // (one report to this person still being sent — a sheet closed and
  // opened again meanwhile: this Send joins it, its "Also block" too;
  // never a second one, answered twice — round 17)
  const running = reportSending.get(ask.peer);
  if (running) {
    running.block = running.block || block;
    $("report-error").textContent = t("Checking…");
    $("report-error").classList.remove("hidden");
    return;
  }
  reportSending.set(ask.peer, { block });
  sendReport(ask.peer, { peer: ask.peer.id, reason: picked.value, details: $("report-details").value, block: false, chat: ask.chat }, 0);
});

// a report sent; its answer lost (a timeout): "Checking…" and the SAME
// report sent once more — the server keeps one open report per person (a
// second is "already reported", never counted again), so what it answers
// is true either way; "Couldn't send" only when that's lost too (owner OK
// 2026-12-11: it said so for reports that had gone through). A resend
// refused for now (the minute's budget, the sign-in check busy: the first
// may have gone through) or lost: again after 5 s, then 20 s — then said
// (round 16)
const REPORT_AGAIN_AT = [5_000, 20_000];
function sendReport(peer, payload, tries) {
  const name = peer.name || "";
  // (its answer to the sheet open for this person now — this one, or one
  // opened again since: round 17)
  const sheetHere = () => !!reportAsk && reportAsk.peer === peer;
  const say = (text) => (sheetHere() ? reportSheetError(text) : transientBanner(text));
  // (done: the "Also block" asked for, read at the end — a Send joined it)
  const finish = () => {
    const entry = reportSending.get(peer);
    reportSending.delete(peer);
    return !!entry && entry.block && canBlock(peer);
  };
  const checking = () => {
    if (!sheetHere()) return;
    $("report-error").textContent = t("Checking…");
    $("report-error").classList.remove("hidden");
  };
  // (a resend's next try: false when none is left)
  const again = () => {
    if (tries >= 1 + REPORT_AGAIN_AT.length) return false;
    checking();
    // (each wait ±20%, as every timer that asks the server — test_js/timers.test.mjs)
    setTimeout(() => sendReport(peer, payload, tries + 1), tries === 0 ? 0 : HoodSync.jittered(REPORT_AGAIN_AT[tries - 1], 0.2, Math.random));
    return true;
  };
  if (!userChannel) {
    finish();
    return say(CANT_REACH());
  }
  userChannel
    .push("report", payload)
    .receive("ok", () => {
      // (sent — even with the sheet closed meanwhile: said, and the block
      // she asked for done all the same — review round 1)
      const block = finish();
      if (sheetHere()) closeReportSheet();
      // (the toast: the block, if asked, says its own in the banner — the
      // banner alone lost "Report sent." to it: journey adminreport)
      showToast(HoodI18n.short(t("Report sent.")));
      if (block) sendBlockAction({ peer, mode: "block", opener: null, row: null });
    })
    .receive("error", (e) => {
      const why = e && e.reason;
      // (…or "busy" — the database refusing for now: the first may have
      // been kept all the same — round 28)
      if (tries > 0 && (why === "rate_limited" || why === "try_again" || why === "busy") && again()) return;
      const block = finish();
      const already = t("You've already reported {name} — an admin will look at it.", { name });
      // reported already (an earlier Send whose answer was lost, say) and
      // "Also block" ticked: the report stands — the block she asked for
      // done (review round 2: never sent)
      // (the day's limit reached: the report isn't kept — said; the block,
      // which she asked for either way, done all the same — round 18)
      const limit = t("You've sent too many reports today — try again tomorrow");
      // (an admin turned her reporting off — the server's word, said as it
      // is; Also block done all the same: a block is her own safety, never
      // taken away — owner, 2026-12-12)
      const off = t("Reporting is turned off for your account");
      // (learned on Send: said on tap from now on, until a state says otherwise)
      if (why === "reports_off") state.reportsOff = true;
      const said = why === "exists" ? already : why === "reports_today" ? limit : off;
      if ((why === "exists" || why === "reports_today" || why === "reports_off") && block) {
        if (sheetHere()) closeReportSheet();
        showToast(said);
        return sendBlockAction({ peer, mode: "block", opener: null, row: null });
      }
      // (the day's limit by its own word — "rate_limited" is the channel's
      // per-minute one: "today" was untrue for it; round 7)
      // (their account gone: said as that — "try again" can't work: round 20)
      const gone = t("{name} isn't available right now", { name });
      // (reporting off: as on tap — the form closed, said; Send again could
      // only be refused: round 63)
      if (why === "reports_off") {
        if (sheetHere()) closeReportSheet();
        return showToast(off);
      }
      // (their account gone: an ended chat kept to report can't be any more —
      // its "until" line goes: round 12 — each of theirs)
      if (why === "none") {
        endedRowsOf(peer.id).forEach((row) => (chats.get(row).ended.gone = true));
        if (isEndedRow(state.chatPeer) && state.chatPeer.id === peer.id && chatOnScreen(state.chatPeer)) renderChat();
      }
      say(why === "exists" ? already : why === "reports_today" ? limit : why === "none" ? gone : t("Couldn't send — try again"));
    })
    .receive("timeout", () => {
      if (again()) return;
      finish();
      say(t("Couldn't send — try again"));
    });
}

// a sheet's avatar of the person it's about: their photo, or their initial
// (the chat header's — HoodAvatar)
function sheetPhoto(img, peer) {
  img.dataset.name = peer.name || "";
  img.src = peer.photo || HoodAvatar.url(peer.name);
}

function openBlockSheet(peer, mode, opener, row = null) {
  if (mode === "block" && !canBlock(peer)) return;
  blockAsk = { peer, mode, opener, row };
  const name = peer.name || "";
  $("block-title").textContent = mode === "block" ? t("Block {name}?", { name }) : t("Unblock {name}?", { name });
  sheetPhoto($("block-photo"), peer);
  $("block-desc").textContent =
    mode === "block"
      ? t("You won't see each other, and your chat and any ride will end.")
      : t("You'll be able to see and message each other again.");
  $("block-yes").textContent = mode === "block" ? t("Block") : t("Unblock");
  $("block-yes").className = mode === "block" ? "btn btn-danger" : "btn btn-primary";
  $("block-yes").disabled = false;
  $("block-error").classList.add("hidden");
  $("block-list-open").classList.add("hidden");
  $("block-backdrop").classList.remove("hidden");
  $("block-sheet").classList.remove("hidden");
  $("block-title").focus();
}

function closeBlockSheet(e) {
  const opener = blockAsk && blockAsk.opener;
  blockAsk = null;
  hideSheet($("block-sheet"), $("block-backdrop"));
  returnFocus(opener, e);
}

function blockError(text, withList = false) {
  $("block-error").textContent = text;
  $("block-error").classList.remove("hidden");
  $("block-list-open").classList.toggle("hidden", !withList);
  $("block-yes").disabled = false;
}

// a refusal's words: the server's reason when it gave one (a banner too —
// "Also block" from a report has no Block sheet: round 13)
function blockRefusalText(reason, mode) {
  if (reason === "full") return t("You've blocked the most people you can — unblock someone first");
  if (reason === "rate_limited") return t("You've blocked or unblocked too many people today — try again tomorrow");
  return mode === "block" ? t("Couldn't block — try again") : t("Couldn't unblock — try again");
}

function blockRefusal(reason, mode) {
  blockError(blockRefusalText(reason, mode), reason === "full");
}

$("block-yes").addEventListener("click", () => {
  const ask = blockAsk;
  if (!ask) return;
  if (DEMO) return demoBlockAnswer(ask);
  if (!liveNow()) return blockError(CANT_REACH());
  $("block-yes").disabled = true;
  sendBlockAction(ask);
});
// a Block / Unblock. Its answer lost (a timeout): "Checking…", and the
// server is ASKED over the web — not the line that lost the answer — now,
// 5 s and 20 s later (a slow save may still land): what it says is what's
// shown. It said "Couldn't block — try again" for a block that went through
// (owner, 2026-11-25). Simpler than resending it (owner, 2026-11-26: the
// resend's states kept breaking — reviews, rounds 5–12)
function sendBlockAction(ask) {
  const { peer, mode } = ask;
  // the newest wish wins: an older action's answer, checked late, decides
  // nothing once a newer one for this person has gone (round 6)
  const seq = ++blockSeq;
  blockLatest.set(peer.id, seq);
  const superseded = () => blockLatest.get(peer.id) !== seq;
  // (an Unblock: they're not being blocked now — the list's row is its own
  // object: the person's record by id — nor is a lost block's mark theirs,
  // or a later real loss with them is muted: round 11)
  if (mode === "unblock") {
    const rp = realPeersById.get(peer.id);
    if (rp) rp.blocking = false;
  }
  // (the server closes your chat before it answers: that close is yours)
  if (mode === "block") peer.blocking = true;
  // the sheet open for this same action — this one, or one reopened since
  // (its answer closes that too — round 5)
  const sheetFor = () => !!blockAsk && blockAsk.peer.id === peer.id && blockAsk.mode === mode;
  // not done: nothing left "being blocked" (a later chat ending with them
  // said, a later loss not muted — rounds 11–12)
  const unmark = () => {
    peer.blocking = false;
  };
  // (the sheet closed meanwhile: a failure said as a banner instead)
  const refused = (reason) => {
    unmark();
    if (sheetFor()) blockRefusal(reason, mode);
    else transientBanner(blockRefusalText(reason, mode));
  };
  // (a block of an account that's gone and not back — Block on its ended
  // chat, or "Also block" with a report: nothing to block, said as the fact
  // it is — owner, 2026-12-18; "Couldn't block — try again" could never work)
  const gone = () => {
    unmark();
    if (sheetFor()) closeBlockSheet();
    transientBanner(t("That account was deleted"));
  };
  // (`was`: an unblocked person's accounts from before — deleted, made again
  // with the same sign-in: their old ended rows say "You blocked" no more —
  // round 17)
  // (`now`: the account blocked — another than `peer`'s when they deleted
  // theirs and made it again: that one's chat, card and rows too — round 17)
  // (`kept`: gone and not back — the block kept by their sign-in code, for
  // when they come back; not in Blocked people meanwhile: "Blocked." alone
  // — owner, 2026-12-19)
  const done = (was = [], now = null, kept = false) => {
    if (mode === "block") {
      afterBlocked(peer);
      if (Number.isSafeInteger(now) && now !== peer.id) {
        blockedVia.set(peer.id, now);
        const np = realPeersById.get(now);
        if (np) afterBlocked(np);
        else endedWhyNow(now, "blocked");
      }
      if (sheetFor()) closeBlockSheet();
      transientBanner(kept === true ? HoodI18n.short(t("Blocked.")) : t("Blocked. To undo it, tap your profile picture at the top left, then Blocked people at the bottom."));
    } else {
      // (chats kept as "You blocked …": not so now — the neutral line,
      // Block offered again: round 11 — each of theirs)
      const listed = ask.row && Array.isArray(ask.row.was) ? ask.row.was : [];
      // (`now`: the account unblocked — another than the list row's when they
      // deleted theirs and made it again since it was drawn: round 19)
      const via = blockedVia.get(peer.id);
      blockedVia.delete(peer.id);
      const ids = [peer.id, ...(Number.isSafeInteger(now) ? [now] : []), ...(Number.isSafeInteger(via) ? [via] : []), ...(Array.isArray(was) ? was.filter(Number.isSafeInteger) : []), ...listed];
      ids.forEach((id) => endedWhyNow(id, "neutral", "blocked"));
      if (isEndedRow(state.chatPeer) && ids.includes(state.chatPeer.id) && chatOnScreen(state.chatPeer)) redrawKeepingPlace();
      else if (chatListShown()) renderChat();
      if (ask.row) ask.row.remove();
      // (…and the row a reopened sheet came from: the list may be drawn anew)
      if (sheetFor() && blockAsk.row) blockAsk.row.remove();
      if (sheetFor()) closeBlockSheet();
      if (!$("blocked-list").querySelector(".blocked-row") && !blockedMore) showBlockedEmpty();
    }
  };
  // (a slow save — a database stuck on a lock — lands within a minute or so)
  const SETTLE_AT = [0, 5_000, 20_000, 60_000];
  const settle = async (i) => {
    if (superseded()) return;
    let blocking = null;
    let answer = {};
    try {
      const res = await apiFetch(`/api/blocks?peer=${encodeURIComponent(peer.id)}`);
      if (res.ok) {
        answer = (await res.json()) || {};
        blocking = answer.blocking;
      }
    } catch (_) {} // unreachable: asked again
    if (superseded()) return;
    // (the account gone, not made again: nothing to block — round 17)
    // (round 20: gone, a block still keepable — a slow save may land yet:
    // asked on, as "not yet"; "deleted" said only when nothing can be kept)
    if (mode === "block" && answer.gone === true && answer.keepable !== true) return gone();
    if (blocking === (mode === "block")) return done(answer.was, answer.peer, answer.kept);
    // (each wait ±20%, as every timer that asks the server — 4c jitter
    // audit, 2026-11-30; test_js/timers.test.mjs)
    if (i + 1 < SETTLE_AT.length) return void setTimeout(() => settle(i + 1), HoodSync.jittered(SETTLE_AT[i + 1] - SETTLE_AT[i], 0.2, Math.random));
    if (blocking != null) return refused(null);
    // (never an answer: not known — said so, the list a tap away; not
    // "being blocked" now)
    peer.blocking = false;
    const text = t("Couldn't confirm — check Blocked people");
    if (sheetFor()) return blockError(text, true);
    transientBanner(text);
  };
  userChannel
    .push(mode, { peer: peer.id })
    .receive("ok", (r) => !superseded() && done(r && r.was, r && r.peer, r && r.kept))
    .receive("error", (e) => {
      if (superseded()) return;
      const reason = e && e.reason;
      // ("none": not blocked — an earlier unblock went through: done)
      if (mode === "unblock" && reason === "none") return done();
      if (mode === "block" && reason === "none") return gone();
      refused(reason);
    })
    .receive("timeout", () => {
      if (superseded()) return;
      // slow, not necessarily failed: the server may have done it — a
      // request it withdrew stayed here ("Waiting for the driver…", every
      // other chat greyed) until a reload; ask it (review, 2026-11-24)
      softReload();
      if (sheetFor()) {
        $("block-error").textContent = t("Checking…");
        $("block-error").classList.remove("hidden");
        $("block-list-open").classList.add("hidden");
      }
      settle(0);
    });
}
// each person's newest Block/Unblock (its number: sendBlockAction)
const blockLatest = new Map();
let blockSeq = 0;
// the account a block from someone's old row reached (they deleted theirs
// and made it again): an unblock of that old id whose answer is lost clears
// that one's rows too — the settle's answer names no account (round 20)
const blockedVia = new Map();
$("block-cancel").addEventListener("click", closeBlockSheet);
$("block-backdrop").addEventListener("click", closeBlockSheet);
$("block-list-open").addEventListener("click", () => {
  closeBlockSheet();
  openBlockedSheet();
});

// the demo's Block / Unblock: the same sheet, list and words, no server
function demoBlockAnswer({ peer, mode, row }) {
  if (mode === "block") {
    // your ride partner: the ride ends first, as the server ends it in the
    // real app (HoodrideWeb.BlockEffects)
    if (state.ride && state.ride.peer === peer) endRide();
    peer.blocked = true;
    demoBlocked.push(peer);
    afterBlocked(peer);
    refreshWorldMarkers();
    // (no sheet: "Also block" from a report)
    if (blockAsk) closeBlockSheet();
    transientBanner(t("Blocked. To undo it, tap your profile picture at the top left, then Blocked people at the bottom."));
  } else {
    peer.blocked = false;
    demoBlocked.splice(demoBlocked.indexOf(peer), 1);
    // the pretend ✋ unblocked while you drive: back at once, as the real
    // app shows an unblocked ✋ (it came back only the next time online —
    // owner, 2026-11-21). (scheduleDemand: online, driving, no ride or ✋)
    if (peer.name === HAND_RIDER.name) scheduleDemand();
    refreshWorldMarkers();
    if (row) row.remove();
    closeBlockSheet();
    if (!$("blocked-list").querySelector(".blocked-row")) showBlockedEmpty();
  }
}

// blocked: anything of theirs on this screen goes now (the server sends the
// rest — their marker, the chat, the ride)
function afterBlocked(peer) {
  if (state.cardPeer === peer) closePeerCard();
  // (with messages: kept, "You blocked …" — owner, 2026-12-16; their ended
  // rows say so too, a chat with them now or not)
  if (chats.has(peer)) closeChatWith(peer, "blocked");
  else if (endedRowsOf(peer.id).length) {
    endedWhyNow(peer.id, "blocked");
    if (isEndedRow(state.chatPeer) && state.chatPeer.id === peer.id && chatOnScreen(state.chatPeer)) redrawKeepingPlace();
    else if (chatListShown()) renderChat();
  }
  // your request to them: withdrawn by the server (BlockEffects), which
  // tells only the driver — it stayed here: "Waiting for the driver…", and
  // another driver's chat said "You already requested a ride from" the
  // one you'd just blocked (review, 2026-11-24)
  if (state.ride && state.ride.status === "requested" && state.ride.peer === peer) {
    state.ride = null;
    setBanner(contextBanner());
  }
  // (a driver blocking a rider who'd asked: the server declined it and
  // told only the rider — a pending mark left would keep them in memory)
  // (…and that request, announced late — its announce raced the block —
  // makes no new chat with them: round 4)
  if (peer.pending && peer.pendingReq != null) peer.withdrawnReq = peer.pendingReq;
  peer.pending = false;
  peer.blocking = false;
  refreshControls();
}

// ----- the list, in pages (GET /api/blocks) -----
let blockedMore = null;
let blockedLoading = false;
let blockedSeen = null;
function openBlockedSheet() {
  $("blocked-list").replaceChildren();
  blockedMore = null;
  $("blocked-backdrop").classList.remove("hidden");
  $("blocked-sheet").classList.remove("hidden");
  $("blocked-title").focus();
  if (DEMO) {
    // newest first, as the real list
    const rows = demoBlocked.slice().reverse().map((p) => blockedRow({ name: p.name, photo: p.photo, peer: p }));
    if (rows.length) $("blocked-list").append(...rows);
    else showBlockedEmpty();
    return;
  }
  loadBlocked(null);
}
function closeBlockedSheet(e) {
  if (blockedSeen) blockedSeen.disconnect();
  hideSheet($("blocked-sheet"), $("blocked-backdrop"));
  returnFocus($("btn-blocked"), e);
}
function showBlockedEmpty() {
  const p = document.createElement("p");
  p.className = "blocked-empty muted";
  p.textContent = t("You haven't blocked anyone");
  $("blocked-list").replaceChildren(p);
}
async function loadBlocked(cursor) {
  if (blockedLoading) return;
  blockedLoading = true;
  const list = $("blocked-list");
  const tail = list.querySelector(".blocked-more");
  if (tail) tail.remove();
  let body = null;
  try {
    const res = await apiFetch("/api/blocks" + (cursor ? "?before=" + encodeURIComponent(cursor) : ""));
    if (res.ok) body = await res.json();
  } catch (_) {}
  blockedLoading = false;
  if ($("blocked-sheet").classList.contains("hidden")) return;
  if (!body) return list.appendChild(blockedTail(cursor, true));
  (body.blocked || []).forEach((p) => list.appendChild(blockedRow(p)));
  blockedMore = typeof body.more === "string" ? body.more : null;
  if (blockedMore) list.appendChild(blockedTail(blockedMore, false));
  else if (!list.querySelector(".blocked-row")) showBlockedEmpty();
}
// the last row: "Loading…" (fetched in view), or after a failure "tap to try again"
function blockedTail(cursor, failed) {
  const row = document.createElement("div");
  row.className = "blocked-more muted";
  row.textContent = failed ? t("Couldn't load — tap to try again") : t("Loading…");
  row.addEventListener("click", () => loadBlocked(cursor));
  if (blockedSeen) blockedSeen.disconnect();
  if (!failed && "IntersectionObserver" in window) {
    blockedSeen = new IntersectionObserver((seen) => seen.some((e) => e.isIntersecting) && loadBlocked(cursor), {
      root: $("blocked-list"),
      rootMargin: "120px",
    });
    blockedSeen.observe(row);
  }
  return row;
}
function blockedRow({ name: given, ...rest }) {
  const p = { ...rest, name: nameOf(given) };
  const row = document.createElement("div");
  row.className = "blocked-row";
  const img = document.createElement("img");
  img.className = "avatar avatar-mini";
  img.loading = "lazy";
  img.alt = "";
  img.dataset.name = p.name || "";
  img.src = p.photo || HoodAvatar.url(p.name);
  const name = document.createElement("strong");
  name.dir = "auto";
  name.textContent = p.name || "";
  const un = document.createElement("button");
  un.type = "button";
  un.className = "btn btn-small";
  un.textContent = t("Unblock");
  un.addEventListener("click", () => openBlockSheet(p.peer || { id: p.id, name: p.name, photo: p.photo }, "unblock", un, row));
  row.append(img, name, un);
  // (their accounts from before — you block them, so the server said:
  // an Unblock clears "You blocked" on their old rows too, its answer lost
  // or not — round 18)
  row.was = Array.isArray(p.was) ? p.was.filter(Number.isSafeInteger) : [];
  return row;
}
$("btn-blocked").addEventListener("click", openBlockedSheet);
$("blocked-close").addEventListener("click", closeBlockedSheet);
$("blocked-backdrop").addEventListener("click", closeBlockedSheet);
document.addEventListener("keydown", (e) => {
  if (e.key !== "Escape") return;
  if (!$("block-sheet").classList.contains("hidden")) closeBlockSheet(e);
  else if (!$("blocked-sheet").classList.contains("hidden")) closeBlockedSheet(e);
});

// Phones and tablets only (owner, 2026-11-14 — HoodDevice): a desktop
// gets "Hood Ride works on your phone" and the QR code; nothing else
// starts — no map, no /api/state, no connection. The demo (?demo) opens
// anywhere: the pretend world, never the server (owner, 2026-11-15)
if (!DEMO && !HoodDevice.here(window)) {
  document.documentElement.classList.remove("resuming");
  document.documentElement.classList.add("desktop");
  $("desktop-box").classList.remove("hidden");
} else if (DEMO) {
  enterApp();
} else {
  booting.start();
  // back online, or the app shown again: try at once instead of waiting
  window.addEventListener("online", () => booting.poke());
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") booting.poke();
  });
}

// (a failed install — a flaky first visit, a private window — is let go:
// nothing to do, and no "unhandled" error report: crash review 2026-11-14.
// And in a try: Firefox with cookies blocked THROWS on reading
// navigator.serviceWorker — past this, the last line below never ran:
// "check your connection" over a working page; eighteenth review)
try {
  if ("serviceWorker" in navigator) navigator.serviceWorker.register("sw.js").catch(() => {});
} catch (_) {
  // no offline copy here: the app runs all the same
}

// LAST: this file ran to its end (HoodLoadCheck). It isn't one wrapped
// function like the others: cut between two statements, what arrived still
// reads, its functions there — and it never started (seventeenth review,
// 2026-11-19). Nothing may come after this line
self.HoodAppRan = true;
