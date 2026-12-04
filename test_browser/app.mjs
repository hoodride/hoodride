// Hood Ride steps for the browser journeys: what a person does, done the way
// the app does it (a marker tap = openMarkerCard, then the real buttons).
import { check, serverAsk } from "./cdp.mjs";

const q = JSON.stringify;

// a button's look. GO ONLINE: yellow before the tap, dark once you're
// live. Need a ride: dark both times (the ✋ is yellow — on yellow it
// vanished; owner, 2026-11-01), and once raised a yellow ring and yellow
// words say you're waiting
export const YELLOW = "rgb(255, 193, 7)";
export const DARK = "rgb(29, 29, 31)";
export const WHITE = "rgb(245, 245, 245)";
export const ink = (p, id) => p.eval(`getComputedStyle(document.getElementById(${q(id)})).color`);
export const ring = (p, id) => p.eval(`getComputedStyle(document.getElementById(${q(id)})).boxShadow.startsWith("rgb(255, 193, 7) 0px 0px 0px 3px")`);
// the 📍 on a button while it finds your location (owner, 2026-11-01): it
// pulses only after 1 s. "no pin", "still" (no pulse), "waiting" (its 1 s
// not up yet) or "pulsing"
export const pinPulse = (p, id) =>
  p.eval(`(() => {
    const i = document.querySelector(${q(`#${id} img[data-emoji="\u{1F4CD}"]`)});
    if (!i) return "no pin";
    const a = i.getAnimations().filter((x) => x.animationName === "seeking");
    if (!a.length) return "still";
    return a[0].effect.getComputedTiming().progress === null ? "waiting" : "pulsing";
  })()`);
// nothing on the button pulses (any picture on it)
export const noPulse = (p, id) =>
  p.eval(`document.getElementById(${q(id)}).getAnimations({ subtree: true }).every((x) => x.animationName !== "seeking")`);
export const fill = (p, id) => p.eval(`getComputedStyle(document.getElementById(${q(id)})).backgroundColor`);

// "online" on the screen is instant; the server puts the car on the map a
// moment later, with the phone's first position. A reload before that finds
// no car on the server and resumes no shift (permhang failed so in a busy
// precommit, 2026-11-24; tapreload knew it): wait until the server has it
export async function onMapOnServer(p) {
  for (let i = 0; i < 50; i++) {
    if (await p.eval(`window.fetch("/api/state").then((r) => r.json()).then((s) => !!s.on_map)`)) return;
    await new Promise((r) => setTimeout(r, 100));
  }
  check(false, `${p.name}'s car on the map (server)`);
}

// a driver with a car, online (the browser's location is the home block)
// How riders can pay, saved straight to the server (POST /api/payments):
// going online needs them as it needs the car (owner, 2026-12-02)
export async function savePayments(p, payments = ["Cash"]) {
  const paid = await p.eval(
    `fetch("/api/payments", {method: "POST", headers: {"content-type": "application/json"}, body: ${JSON.stringify(JSON.stringify({ payments }))}}).then(r => r.ok)`
  );
  check(paid, `${p.name}: payment methods saved`);
}

export async function goOnline(p, car = { color: "Blue", make: "Toyota", model: "Prius" }) {
  const saved = await p.eval(
    `fetch("/api/car", {method: "POST", headers: {"content-type": "application/json"}, body: ${q(JSON.stringify(car))}}).then(r => r.ok)`
  );
  check(saved, `${p.name}: car saved`);
  // …and how riders can pay: going online needs both (owner, 2026-12-02)
  await savePayments(p);
  // a fresh page reads the car again (state.myCar)
  await p.open();
  if ((await p.eval("state.mode")) !== "driver") await p.click("btn-mode");
  await p.waitFor(`state.mode === "driver" && state.myCar !== undefined`, `${p.name}: driver mode, car known`);
  check((await fill(p, "btn-online")) === YELLOW, `${p.name}: GO ONLINE is yellow`, await fill(p, "btn-online"));
  await p.click("btn-online");
  await p.waitFor("state.online", `${p.name}: online`);
  check((await fill(p, "btn-online")) === DARK, `${p.name}: GO OFFLINE is dark`, await fill(p, "btn-online"));
}

// someone's marker is DRAWN on this person's map (the server sent it, and
// it's in a pile on screen). Not just known: the app keeps people's data
// for cells it no longer draws (2026-11-10) — "has their data" ≠ "sees".
export const DRAWN = (id) => `[...pileMarkers.values()].some((pm) => pm.ids.includes(${id}))`;
// (a rare miss, four times — BT-Dora/Ray's ✋ in a precommit, BT-SeenRosa/Dirk's
// car in a batch, 2026-11-25; BT-AskRosa/Dirk, BT-LostLia/Dov the same day,
// single runs, their "had:" lines not kept — 6 reruns clean. FOUND
// 2026-11-26 (a precommit's lastseen: server cell "none"): the driver's
// first update after going online refused "busy" (the car check's
// database read), the answer ignored, the next one at the heartbeat
// (16–24 s) — retried now (journey onlinebusy). If it fails, it says what
// the app had — known? which cell, wanted? visible to this role? drawn? —
// to root-cause it then)
export async function sees(p, id, what = "on the map") {
  try {
    await p.waitFor(`realPeersById.has(${id}) && realEntries.has(${id}) && ${DRAWN(id)}`, `${p.name} sees #${id} ${what}`, 15000);
  } catch (e) {
    const had = await p
      .eval(`(() => {
        const e = realEntries.get(${id});
        return {
          known: realPeersById.has(${id}), entry: e ? { type: e.type, cell: e.cell, spot: e.spot } : null,
          wanted: e ? worldSync.wantedGeoHas(e.cell) : null, visible: e ? browseVisible(e.type) : null,
          mode: state.mode, ride: !!state.ride, piles: pileMarkers.size, entries: realEntries.size,
          renderPending: renderMarkersSoon.pending(), settled: worldSync.settled(), hidden: document.hidden,
        };
      })()`)
      .catch((x) => "the page couldn't be read: " + x.message);
    // (the server's side: where it has them — a car never filed, or filed
    // in a cell this map doesn't watch? 2026-11-26)
    const cell = await serverAsk(`driver_cell ${id}`).catch((x) => "couldn't ask: " + x.message);
    const watched = await p.eval(`worldSync.wantedGeoHas(${JSON.stringify(String(cell))})`).catch(() => null);
    throw new Error(`${e.message} — had: ${JSON.stringify(had)} — server: ${JSON.stringify({ cell, watched })} — page errors: ${JSON.stringify(p.errors.slice(0, 3))}`);
  }
}
// the app has their data (drawn or not): for checks that need only that
export async function knows(p, id, what = "known") {
  await p.waitFor(`realPeersById.has(${id}) && realEntries.has(${id})`, `${p.name} knows #${id} ${what}`, 15000);
}

// tap their marker, then Message: the chat with them is open
// (if the name never comes, the failure says why: the banners shown since
// the tap — a failed reveal closes the card with a short-lived reason —
// and what the card and the person look like now)
export async function openChatWith(p, id, type = "driver") {
  await p.eval(`(() => {
    window.__cardBanners = [];
    const b = document.getElementById("banner");
    new MutationObserver(() => b.textContent && window.__cardBanners.push(b.textContent)).observe(b, { childList: true, characterData: true, subtree: true });
    openMarkerCard(realPeersById.get(${id}), ${q(type)});
    return true;
  })()`);
  try {
    await p.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, `${p.name}: the card, named`);
  } catch (e) {
    const why = await p
      .eval(`(() => { const peer = realPeersById.get(${id}); return { banners: window.__cardBanners, cardOpen: !document.getElementById("peer-card").classList.contains("hidden"), name: peer && peer.name, live: liveNow(), worldJoined: !!worldChannel && worldChannel.state }; })()`)
      .catch(() => "the page couldn't be read");
    throw new Error(`${e.message.split(" — last:")[0]} — ${q(why)}`);
  }
  await p.click("btn-msg");
  await p.waitFor(`!document.getElementById("chat").classList.contains("hidden") && state.chatPeer && state.chatPeer.id === ${id}`, `${p.name}: chat with #${id} open`);
  // its messages loaded and drawn (light reload: a chat a reload brought as
  // a summary loads when it's opened — read, and Send ready, only then)
  await p.waitFor(`chats.get(state.chatPeer).loaded !== false`, `${p.name}: chat with #${id} loaded`, 15000);
}

export const typeText = (p, text) =>
  p.eval(`(() => { const i = document.getElementById("chat-input"); i.value = ${q(text)}; i.dispatchEvent(new Event("input")); return true; })()`);

export const box = (p) => p.eval(`document.getElementById("chat-input").value`);

export const send = (p) => p.eval(`document.getElementById("chat-form").requestSubmit(), true`);

export const chatOpenWith = (p) =>
  p.eval(`document.getElementById("chat").classList.contains("hidden") ? null : state.chatPeer && state.chatPeer.id`);

export const closeChatPanel = (p) => p.eval(`closeChat(), true`);

// their messages in this person's copy of the chat with #id. A chat a
// reload brought as a summary has none until it's opened (light reload):
// then it's opened (which reads it) and its messages waited for — a chat
// already loaded is read as it is, never opened
export async function textsFrom(p, id) {
  if (await p.eval(`chats.has(realPeersById.get(${id})) && chatFor(realPeersById.get(${id})).loaded === false`)) {
    await p.eval(`openChat(realPeersById.get(${id})), true`);
    await p.waitFor(`chatFor(realPeersById.get(${id})).loaded !== false`, `${p.name}: chat with #${id} loaded`, 15000);
  }
  return p.eval(`chats.has(realPeersById.get(${id})) ? chatFor(realPeersById.get(${id})).msgs.map(m => m.text) : []`);
}

export const unreadFrom = (p, id) => p.eval(`chats.has(realPeersById.get(${id})) ? chatFor(realPeersById.get(${id})).unread : null`);

// what an element shows, read as text: an icon picture reads as its emoji
// (data-emoji — icons.js), so "✋ Need a ride" is the hand picture and
// the words. (The car picture reads as nothing, as it always has.)
export const SHOWN = `((e) => [...e.childNodes].map((n) => n.nodeType === 3 ? n.textContent : n.dataset && n.dataset.emoji ? n.dataset.emoji + " " : "").join(""))`;
export const shown = (p, selector) => p.eval(`(() => { const e = document.querySelector(${q(selector)}); return e ? ${SHOWN}(e) : null; })()`);

// an icon where the app shows one is the picture (an <img> of src), and
// the emoji itself appears nowhere in the element's text
export const showsIcon = (p, selector, src) =>
  p.eval(`(() => { const e = document.querySelector(${q(selector)}); if (!e) return false; const i = e.querySelector('img[src^="${src}"]'); return !!i && !!i.dataset.emoji && !e.textContent.includes(i.dataset.emoji); })()`);

export async function bannerIs(p, text, what) {
  try {
    await p.waitFor(`(() => { const b = document.getElementById("banner"); return !b.classList.contains("hidden") && ${SHOWN}(b) === ${q(text)}; })()`, `${p.name}: banner ${q(text)}${what ? ` (${what})` : ""}`);
  } catch (e) {
    throw new Error(`${e.message.split(" — last:")[0]} — on screen: ${q(await p.banner())}`);
  }
}

// Sign out (the drawer's button): the sign-in screen. If it doesn't come,
// the failure says why — the server's answer to the sign-out, the banners
// shown since the tap, whether the app still has you signed in
export async function signOut(p) {
  await p.eval(`(() => {
    const f = window.fetch;
    window.fetch = (u, o) => {
      const r = f(u, o);
      if (String(u).startsWith("/api/logout")) r.then((x) => (window.__logout = x.status), () => (window.__logout = "unreachable"));
      return r;
    };
    // every banner from the tap on (a short message may be gone by the end)
    window.__banners = [];
    const b = document.getElementById("banner");
    new MutationObserver(() => b.textContent && window.__banners.push(b.textContent)).observe(b, { childList: true, characterData: true, subtree: true });
    return true;
  })()`);
  // (owner, 2026-12-03) Sign out asks first: the confirm step, then Sign out
  await p.click("btn-logout");
  await p.waitFor(`document.getElementById("settings-sheet").dataset.confirm === "signout" && document.getElementById("settings-sheet").classList.contains("confirming")`, `${p.name}: asked first`);
  await p.click("signout-yes");
  try {
    await p.waitFor(
      `typeof state !== "undefined" && !state.realUser && !document.getElementById("auth-buttons").classList.contains("hidden")`,
      `${p.name} signed out`,
      15000
    );
  } catch (e) {
    const why = await p
      .eval(`({ server: window.__logout === undefined ? "no answer yet" : window.__logout, banners: window.__banners, signedIn: typeof state !== "undefined" && !!state.realUser, buttonDisabled: document.getElementById("signout-yes").disabled, said: document.getElementById("signout-error").textContent })`)
      .catch(() => "the page couldn't be read");
    throw new Error(`${e.message.split(" — last:")[0]} — ${q(why)}`);
  }
}

// the car in the banner is the owner's picture (car.png), not the emoji
export async function bannerHasCar(p) {
  await p.waitFor(`!!document.querySelector('#banner > img.car-icon[src^="car.png"]')`, `${p.name}: the car picture in the banner`);
}

// the picture shown where a car is (an <img> of car.png), not the emoji
export const showsCar = (p, selector) =>
  p.eval(`(() => { const e = document.querySelector(${JSON.stringify(selector)}); return !!e && !!e.querySelector('img[src^="car.png"]') && !e.textContent.includes("\u{1F697}"); })()`);

// nothing from `from` still waits for `to` on the server: every message
// `to`'s phone got, confirmed ("got" — sent ~250 ms after one comes). Before
// a journey drops `to`'s connection and sends more: one not confirmed yet
// stays waiting (resent on reconnect — as designed) and takes room in the
// box of 20 (2026-12-01: chatread's 20 more refused at the 19th — w19 and w20
// still unconfirmed at the drop; proven by a 3 s confirm delay)
export async function allConfirmed(to, from, ms = 10000) {
  const until = Date.now() + ms;
  let left;
  while ((left = await serverAsk(`waiting ${to} ${from}`)) !== "0" && Date.now() < until) await new Promise((r) => setTimeout(r, 100));
  check(left === "0", `everything from ${from} confirmed by ${to}'s phone`, left);
}

export async function dropAndWait(p) {
  await p.drop();
  await bannerIs(p, "Reconnecting to Hood Ride…", "the connection dropped").catch(async (e) => {
    // in a ride the ride's own line comes first: "… · Reconnecting…"
    const b = await p.banner();
    if (!b.endsWith(" · Reconnecting…")) throw e;
  });
}

export async function restoreAndWait(p) {
  await p.restore();
  await p.waitFor(`liveNow() && !connWatch.lost()`, `${p.name}: connected again`, 15000);
  // the rebuild after the reconnect has run (/api/state)
  await p.waitFor(`!reloading`, `${p.name}: rebuilt`);
}

// the banner starts with `start` (and ends with `end`, if given) — for lines
// with a live part in the middle, like the distance in a ride
export async function bannerLike(p, start, end = "", what) {
  try {
    await p.waitFor(
      `(() => { const b = document.getElementById("banner"); const t = ${SHOWN}(b); return !b.classList.contains("hidden") && t.startsWith(${q(start)}) && t.endsWith(${q(end)}); })()`,
      `${p.name}: banner ${q(start)} … ${q(end)}${what ? ` (${what})` : ""}`
    );
  } catch (e) {
    throw new Error(`${e.message.split(" — last:")[0]} — on screen: ${q(await p.banner())}`);
  }
}

// the map's questions held back — sent only when the test lets them go (no
// clock: however slow the steps in between)
export const holdAnswers = (p) =>
  p.eval(`(() => {
    window.__push = window.__push || worldChannel.push.bind(worldChannel);
    window.__heldAsks = [];
    worldChannel.push = (event, ...rest) => {
      if (event !== "sync") return window.__push(event, ...rest);
      const cbs = [];
      const later = { receive(status, cb) { cbs.push([status, cb]); return later; } };
      window.__heldAsks.push(() => cbs.reduce((q, [status, cb]) => q.receive(status, cb), window.__push(event, ...rest)));
      return later;
    };
    return true;
  })()`);
export const letAnswersGo = (p) => p.eval(`(window.__push && (worldChannel.push = window.__push), (window.__heldAsks || []).splice(0).forEach((f) => f()), true)`);
