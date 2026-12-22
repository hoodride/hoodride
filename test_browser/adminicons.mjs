// The admin's own car and raised hand (next batch, owner OK 2026-12-20 —
// Hoodride.BrandFiles.app_icon): a picture each, picked from the admin's
// computer, drawn here with its shape kept (the longest side 192 px, the
// other at least half), sent, kept; the Look card shows it as the app
// does — on a button and in a map marker. Then the app shows it wherever
// it showed its own car or ✋ — never as the logo. Back to the app's own.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

async function submitAndWait(p, js, what) {
  const before = await p.eval(LANDED);
  await p.eval(`(${js}, true)`);
  await p.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, what, 15000);
}

// a picture of w × h from "her computer": a colored block in the middle,
// see-through around it, picked in the kind's picker
const pick = (kind, w, h) => `(async () => {
  const c = document.createElement("canvas"); c.width = ${w}; c.height = ${h};
  const x = c.getContext("2d"); x.fillStyle = "#e53935"; x.fillRect(${w} / 4, ${h} / 4, ${w} / 2, ${h} / 2);
  const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
  const dt = new DataTransfer(); dt.items.add(new File([b], "mine.png", { type: "image/png" }));
  const input = document.getElementById("${kind}-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
  return true;
})()`;

// the picture an address serves: its size, and whether its corner is see-through
const served = (p, src) =>
  p.eval(`(async () => {
    const r = await fetch(${JSON.stringify(src)});
    const bmp = await createImageBitmap(await r.blob());
    const c = document.createElement("canvas"); c.width = bmp.width; c.height = bmp.height;
    const x = c.getContext("2d"); x.drawImage(bmp, 0, 0);
    return { type: r.headers.get("content-type"), w: bmp.width, h: bmp.height, corner: x.getImageData(0, 0, 1, 1).data[3], middle: x.getImageData(bmp.width / 2, bmp.height / 2, 1, 1).data[3] };
  })()`);

const sample = (p, kind) =>
  p.eval(`[...document.querySelectorAll("#${kind}-box .admin-icon-sample img")].map((i) => i.getAttribute("src"))`);

await journey("adminicons: the admin's own car and raised hand — drawn here, kept, shown wherever the app shows them", async (browser) => {
  await server("admin_reset");
  const ann = await browser.person("BT-IcoAnn");
  await becomeAdmin(ann, "BT-IcoAnn");

  step("the Look card: the app's own car and hand, on a button and in a marker");
  await ann.goto(`${BASE}/admin`);
  const own = await sample(ann, "car");
  check(own.length === 2 && own.every((s) => s.startsWith("/car.png")), "the app's own car, twice", own);
  check((await sample(ann, "hand")).every((s) => s.startsWith("/hand.svg")), "the app's own hand", await sample(ann, "hand"));

  step("a refused picture (422): said — try another; the pickers on again");
  await ann.eval(`(window.__f = fetch, fetch = async () => new Response('{"error":"icon"}', { status: 422 }), true)`);
  await ann.eval(pick("car", 400, 200));
  await ann.waitFor(`!document.getElementById("car-error").hidden && !document.getElementById("car-file").disabled`, "refused, said");
  check((await ann.eval(`document.getElementById("car-error").textContent`)) === "Couldn't use that picture — try another.", "try another");
  await ann.eval(`(fetch = window.__f, document.getElementById("car-error").hidden = true, true)`);

  step("a wide car (4:1, see-through around it): drawn 192 × 96 here, sent, kept — the card shows it");
  await submitAndWait(ann, pick("car", 800, 200), "the car saved");
  check((await ann.eval(`document.body.innerText`)).includes("Saved."), "saved");
  const car = await sample(ann, "car");
  check(car.length === 2 && car.every((s) => s.startsWith("/brand/car.png?v=")), "the card: her car, on the button and in the marker", car);
  const carFile = await served(ann, car[0]);
  check(carFile.type === "image/png" && carFile.w === 192 && carFile.h === 96, "192 × 96 — its shape kept as far as 2:1", carFile);
  check(carFile.corner === 0 && carFile.middle === 255, "see-through around it, the picture whole", carFile);
  // (the marker: inside the round, never past it)
  // (loaded first — a picture not there measures 0 × 0 and proves nothing:
  // review round N1)
  const mk = await ann.eval(`(async () => { const img = document.querySelector("#car-box .admin-icon-marker img"); await img.decode(); const i = img.getBoundingClientRect(); const m = document.querySelector("#car-box .admin-icon-marker").getBoundingClientRect(); return { iw: i.width, ih: i.height, mw: m.width }; })()`);
  check(mk.iw > 0 && mk.ih > 0 && mk.iw <= 30 && mk.ih <= 30 && mk.mw === 44, "the card's marker: the car inside the round", mk);

  step("a tall hand (1:3): drawn 96 × 192 here, sent, kept");
  await submitAndWait(ann, pick("hand", 100, 300), "the hand saved");
  const hand = await sample(ann, "hand");
  // (review round N5) the card's button: the app's own box for a ✋ —
  // square, her hand whole inside it — as the app shows it
  const hs = await ann.eval(`(async () => { const i = document.querySelector("#hand-box .admin-icon-button img"); await i.decode(); const r = i.getBoundingClientRect(); return { w: Math.round(r.width), h: Math.round(r.height), fit: getComputedStyle(i).objectFit }; })()`);
  check(Math.abs(hs.w - hs.h) <= 1 && hs.fit === "contain", "the card's hand sample: square, as the app's", hs);
  const hm = await ann.eval(`(() => { const r = document.querySelector("#hand-box .admin-icon-marker img").getBoundingClientRect(); return Math.round(r.width); })()`);
  check(hm === 26, "the card's hand marker: 26 px, as the map's", hm);
  check(hand.every((s) => s.startsWith("/brand/hand.png?v=")), "the card: her hand", hand);
  const handFile = await served(ann, hand[0]);
  check(handFile.w === 96 && handFile.h === 192, "96 × 192", handFile);

  step("the app: her car and hand on its buttons, in its text and on the map — the logo still the app's car");
  const bo = await browser.person("BT-IcoBo");
  await bo.goto(`${BASE}/`);
  await bo.waitFor(`!!state.realUser`, "Bo's app");
  // (cleanup batch — web.dev: an image's own width and height on its tag,
  // its box kept before it loads) her wide car: 192 × 96 on the page's tags
  // and on a car the app draws, its box twice as wide as tall — never 0
  // wide until it arrives
  const sized = await bo.eval(`(() => {
    const tag = document.querySelector("#btn-mode img.car-icon");
    const drawn = carIcon();
    const off = Object.assign(document.createElement("span"), { style: "font-size:20px" });
    const blank = Object.assign(document.createElement("img"), { className: "car-icon" });
    blank.setAttribute("width", drawn.getAttribute("width"));
    blank.setAttribute("height", drawn.getAttribute("height"));
    off.append(blank);
    document.body.append(off);
    const b = blank.getBoundingClientRect();
    off.remove();
    return { tag: [tag.getAttribute("width"), tag.getAttribute("height")], drawn: [drawn.getAttribute("width"), drawn.getAttribute("height")], blankRatio: Math.round((b.width / b.height) * 10) / 10 };
  })()`);
  check(JSON.stringify(sized.tag) === '["192","96"]' && JSON.stringify(sized.drawn) === '["192","96"]' && sized.blankRatio === 2, "her car's own size on its tags: its box kept before it loads", sized);
  const app = await bo.eval(`(async () => {
    const src = (q) => (document.querySelector(q) || {}).getAttribute?.("src") || null;
    const bubble = makeBubbleMarker(CAR, () => {}).getElement();
    const hb = makeBubbleMarker("✋ ", () => {}).getElement();
    document.body.append(bubble, hb);
    // (measured once the pictures are in: before, a height of 0)
    await Promise.all([bubble, hb, document.getElementById("btn-hand")].map((e) => e.querySelector("img").decode()));
    const r = (el) => { const b = el.querySelector("img").getBoundingClientRect(); return { w: Math.round(b.width), h: Math.round(b.height), src: el.querySelector("img").getAttribute("src") }; };
    const btn = document.getElementById("btn-hand"); const was = btn.classList.contains("hidden"); btn.classList.remove("hidden");
    const hi = btn.querySelector("img").getBoundingClientRect();
    if (was) btn.classList.add("hidden");
    const out = { drive: src("#btn-mode img"), here: src("#btn-arrived img"), yourCar: src(".settings-label img.car-icon"), handBtn: src("#btn-hand img"), handBtnShape: hi.width / hi.height, handFit: getComputedStyle(btn.querySelector("img")).objectFit, handNatural: btn.querySelector("img").naturalWidth / btn.querySelector("img").naturalHeight, logo: src(".topbar-title img"), carMarker: r(bubble), handMarker: r(hb), text: iconImg({ emoji: "✋", src: "hand.svg" }).getAttribute("src"), carText: carIcon().getAttribute("src") };
    bubble.remove(); hb.remove();
    return out;
  })()`);
  const carSrc = car[0];
  const handSrc = hand[0];
  check(app.drive === carSrc && app.here === carSrc && app.yourCar === carSrc && app.carText === carSrc, "her car: Drive, I'm here, Your car, in the text", app);
  check(app.handBtn === handSrc && app.text === handSrc, "her hand: Need a ride, in the text", app);
  check(app.logo.startsWith("car.png?vsn="), "the logo: still the app's own car", app.logo);
  check(app.carMarker.src === carSrc && app.carMarker.w > 0 && app.carMarker.h > 0 && app.carMarker.w <= 30 && app.carMarker.h <= 30, "the map's car marker: hers, inside the round", app.carMarker);
  check(app.handMarker.src === handSrc && app.handMarker.h <= 30 && app.handMarker.w < app.handMarker.h, "the map's hand marker: hers, tall as drawn, inside the round", app.handMarker);
  // (review round N4 — web.dev's CLS: the space kept before the picture
  // loads) a square box, as the app's own hand's — the picture inside it
  // whole, its shape kept (contain), never squashed
  check(Math.abs(app.handBtnShape - 1) < 0.05 && app.handFit === "contain" && Math.abs(app.handNatural - 0.5) < 0.05, "Need a ride: the hand's box square (nothing moves as it loads), her tall hand whole inside it", app);
  // (where a photo would be — the list of who's in one spot: in the round, whole)
  const av = await bo.eval(`(() => { const i = document.createElement("img"); i.className = "avatar avatar-mini avatar-icon"; document.body.append(i); const s = getComputedStyle(i); const o = { fit: s.objectFit, pad: s.paddingTop }; i.remove(); return o; })()`);
  check(av.fit === "contain" && av.pad === "6px", "no photo: her picture whole in the round", av);

  // (review round N1 — the standard fallback: an image that fails to load
  // shows the app's own — its handler cleared first, never a loop) her
  // picture unreachable (offline, the phone's copy gone): never a blank
  step("her picture fails to load: the app's own car and hand instead — drawn by the app, built into the page, where a photo would be");
  // (the page's OWN fallback — its backup for a page the offline worker
  // doesn't control yet, a first visit: the worker passed by, her missing
  // pictures failing as on the network — round N6, Workbox's pattern)
  const miss = await bo.failRequests("*/brand/*-missing*");
  // (review round N2 — one capture-phase listener for the whole page, as
  // the avatars': image errors don't bubble. A missing /brand/ address
  // stands in for her picture gone from the phone's cache)
  const fb = await bo.eval(`(async () => {
    const car = carIcon(), hand = iconImg({ emoji: "✋", src: "hand.svg" });
    // (as the pile list draws one without a photo: its own fallback on it)
    const av = watchOwnPicture(Object.assign(document.createElement("img"), { className: "avatar avatar-mini avatar-icon" }));
    av.dataset.name = "Zed";
    document.body.append(car, hand, av);
    const here = document.querySelector("#btn-arrived img"), yours = document.querySelector(".settings-label img.car-icon");
    car.src = "/brand/car-missing.png"; hand.src = "/brand/hand-missing.png"; av.src = "/brand/car-missing.png";
    here.src = "/brand/car-missing.png"; yours.src = "/brand/car-missing.png";
    const settled = (i, want) => new Promise((ok) => { const t = setInterval(() => { if (i.getAttribute("src") === want) { clearInterval(t); ok(want); } }, 50); setTimeout(() => { clearInterval(t); ok(i.getAttribute("src")); }, 5000); });
    const out = { car: await settled(car, "car.png"), hand: await settled(hand, "hand.svg"), here: await settled(here, "car.png"), yours: await settled(yours, "car.png"), avatar: await settled(av, "car-avatar.png"), avatarRound: !av.classList.contains("avatar-icon") };
    // (round D2 — web.dev: its own width and height: the app's car's, never
    // hers left on it — its box right before it loads)
    out.sizes = [car, here, yours].map((i) => i.getAttribute("width") + "x" + i.getAttribute("height"));
    car.remove(); hand.remove(); av.remove();
    return out;
  })()`);
  check(fb.car === "car.png" && fb.hand === "hand.svg", "drawn by the app: the app's own", fb);
  check(fb.here === "car.png" && fb.yours === "car.png", "built into the page (I'm here, Your car): the app's own", fb);
  check(fb.sizes.every((x) => x === "384x213"), "the app's car with its own size, never hers", fb.sizes);
  check(fb.avatar === "car-avatar.png" && fb.avatarRound, "where a photo would be: the app's own round car", fb);

  // (review round N4 — the DOM standard: a copy never carries listeners)
  // the banner's held copy (shown while the new text fits): its car failing
  // there too falls back
  step("the banner's held copy: her car failing there, the app's own");
  const held = await bo.eval(`(async () => {
    // (a fresh failure: the last step's, remembered a while, forgotten)
    delete ownSince.car; delete ownSince.hand;
    const was = document.getElementById("banner-was");
    was.classList.add("hidden"); was.replaceChildren();
    const b = document.createElement("div");
    const car = carIcon(); car.src = "/brand/car-missing-held.png";
    b.append(car, "Driving");
    holdBanner(b);
    const copy = was.querySelector("img");
    for (let i = 0; i < 100 && copy && copy.getAttribute("src") !== "car.png"; i++) await new Promise((ok) => setTimeout(ok, 50));
    const out = copy && copy.getAttribute("src");
    was.classList.add("hidden"); was.replaceChildren();
    return out;
  })()`);
  check(held === "car.png", "the held copy: the app's own car", held);

  // (review round N3 — the HTML spec: an image's error is a task, fired at
  // the image and its ancestors only) a marker drawn before it's on the
  // map (a ride partner's car, before their first position): its picture
  // failing there still falls back
  step("a car drawn off the page, its picture failing: the app's own when it's shown");
  const off = await bo.eval(`(async () => {
    delete ownSince.car; delete ownSince.hand;
    const m = carIcon("marker-car");
    m.src = "/brand/car-missing.png";
    for (let i = 0; i < 100 && m.getAttribute("src") !== "car.png"; i++) await new Promise((ok) => setTimeout(ok, 50));
    return m.getAttribute("src");
  })()`);
  check(off === "car.png", "off the page: the app's own car", off);
  // (review round N5 — negative caching: a failure remembered a while) the
  // next car drawn: the app's own at once — never asked for again, blank
  // till it fails too
  const next = await bo.eval(`carIcon().getAttribute("src")`);
  check(next === "car.png", "the next car drawn: the app's own at once", next);
  // (…for a while only — forgotten after OWN_PICTURE_FOR_MS: her picture
  // again, never the app's own for the rest of the visit)
  const later = await bo.eval(`(ownSince.car = performance.now() - OWN_PICTURE_FOR_MS - 1, carIcon().getAttribute("src"))`);
  check(later.startsWith("/brand/car.png"), "a while later: her car again", later);

  // …and the page's own pictures, failing before the app's script has run
  // (offline, the phone's copy gone): put right when it starts
  await miss.stop();

  step("her car unreachable as the page opens: the page's own buttons show the app's car");
  // (the phone's own copy gone — the case: its download cache emptied)
  await bo.clearHttpCache();
  // (when her picture failed, against when app.js arrived: the sweep's own
  // case only if before — round N4)
  // (the exact question: had app.js run yet? — its functions exist the
  // moment it starts: round N5)
  await bo.onEveryPage(`document.addEventListener("error", (e) => { const t = e.target; if (t && t.tagName === "IMG" && /\\/brand\\/(car|hand)/.test(t.getAttribute("src") || "") && window.__brandBeforeApp === undefined) window.__brandBeforeApp = typeof brandKind === "undefined"; }, true);`);
  const blocked = await bo.failRequests("*/brand/*");
  await bo.goto(`${BASE}/`);
  await bo.waitFor(`!!state.realUser`, "Bo's app again");
  const early = await bo.eval(`(async () => {
    const here = document.querySelector("#btn-arrived img"), yours = document.querySelector(".settings-label img.car-icon"), ask = document.querySelector("#btn-hand img");
    for (let i = 0; i < 60 && !(here.getAttribute("src") === "car.png" && yours.getAttribute("src") === "car.png" && ask.getAttribute("src") === "hand.svg"); i++) await new Promise((ok) => setTimeout(ok, 50));
    return { here: here.getAttribute("src"), yours: yours.getAttribute("src"), ask: ask.getAttribute("src"), beforeApp: window.__brandBeforeApp };
  })()`);
  check(blocked.count() > 0, "her car's address did fail (else this proves nothing)", blocked.count());
  await blocked.stop();
  check(early.beforeApp === true, "her picture failed before app.js ran (else this proves nothing)", early);
  check(early.here === "car.png" && early.yours === "car.png" && early.ask === "hand.svg", "I'm here, Your car, Need a ride: the app's own", early);

  // (review round N5) offline for real: the app opened from its offline
  // copy, her pictures gone with the browser's own cache — the app's own,
  // LOADED (its saved copy, under its versioned address — the Cache API's
  // ignoreSearch), never a picture that's only named
  step("offline, her pictures gone: the app's own car and hand — loaded from the offline copy");
  const zoe = await browser.person("BT-IcoZoe");
  await zoe.goto(`${BASE}/`);
  // (polled, never one wait that can't end: a worker that never registers
  // fails here at its limit — round N6)
  await zoe.waitFor(`Promise.race([navigator.serviceWorker.ready.then(() => true), new Promise((r) => setTimeout(() => r(false), 500))])`, "the offline copy installed", 20000);
  await zoe.goto(`${BASE}/`);
  await zoe.waitFor(`!!navigator.serviceWorker.controller`, "the worker in charge", 20000);
  // (the stand-ins saved only under their versioned addresses — so the
  // name alone is found only by ignoreSearch: else this proves nothing)
  check(await zoe.eval(`caches.match("/car.png").then((r) => !r)`), "no unversioned car saved (else this proves nothing)");
  // (round C1: the pin likewise — the app drew it online, so the worker
  // kept it under its plain name too; a deploy's new cache holds only the
  // list's versioned copies: that copy dropped, as after a deploy — then
  // found offline only by ignoreSearch)
  await zoe.eval(`caches.keys().then((ks) => Promise.all(ks.map((k) => caches.open(k).then((c) => c.delete("/pin.svg")))))`);
  check(await zoe.eval(`caches.match("/pin.svg").then((r) => !r)`), "no unversioned pin saved (else this proves nothing)");
  check(await zoe.eval(`caches.match("/pin.svg", { ignoreSearch: true }).then((r) => !!r)`), "its versioned copy saved");
  await zoe.clearHttpCache();
  await zoe.offline(true);
  try {
    await zoe.goto(`${BASE}/`);
    await zoe.waitFor(`document.readyState === "complete"`, "the page, offline");
    // (round C2: still no plain copy now it's offline — else the pin below
    // proves nothing)
    check(await zoe.eval(`caches.match("/pin.svg").then((r) => !r)`), "no unversioned pin saved, offline (else this proves nothing)");
    const offl = await zoe.eval(`(async () => {
      // (and the round ones, where a photo would be)
      const round = ["car-avatar.png", "hand-avatar.svg"].map((s) => Object.assign(document.createElement("img"), { src: s }));
      // (cleanup batch) an icon the app draws by its plain name — the pin
      const pin = Object.assign(document.createElement("img"), { src: "pin.svg" });
      document.body.append(pin);
      round.forEach((i) => document.body.append(i));
      const imgs = [document.querySelector("#btn-arrived img"), document.querySelector(".settings-label img.car-icon"), document.querySelector("#btn-hand img"), ...round];
      const ok = () => imgs.every((i) => i.complete && i.naturalWidth > 0);
      for (let k = 0; k < 100 && !ok(); k++) await new Promise((r) => setTimeout(r, 50));
      for (let k = 0; k < 60 && !(pin.complete && pin.naturalWidth > 0); k++) await new Promise((r) => setTimeout(r, 50));
      return [...imgs.map((i) => ({ src: i.getAttribute("src"), w: i.naturalWidth })), { src: "pin.svg", w: pin.naturalWidth }];
    })()`);
    // (the offline worker answers her picture's address with the app's own
    // — or the page's fallback names it: either way the app's own, LOADED:
    // its car 384 wide, its ✋ 32 — round N6)
    check(offl.every((i) => i.w > 0) && offl[0].w === 384 && offl[1].w === 384 && offl[2].w === 32, "I'm here, Your car, Need a ride, the round ones: the app's own pictures, loaded", offl);
    check(offl.at(-1).w > 0, "an icon the app draws by name (the pin): loaded offline", offl.at(-1));
    // (the offline worker's own answer, under her picture's address — no
    // error ever reached the page's fallback: round N7)
    check(offl[0].src.startsWith("/brand/car.png") && offl[2].src.startsWith("/brand/hand.png"), "answered by the offline worker", offl);
  } finally {
    try {
      await zoe.offline(false);
    } finally {
      await zoe.close();
    }
  }

  step("back to the app's own: car and hand");
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, `document.querySelector('#car-box + form[action="/admin/look/reset"] button').click()`, "car reset");
  await submitAndWait(ann, `document.querySelector('#hand-box + form[action="/admin/look/reset"] button').click()`, "hand reset");
  check((await sample(ann, "car")).every((s) => s.startsWith("/car.png")), "the card: the app's own car", await sample(ann, "car"));
  const carta = await browser.visitor("BT-IcoVis");
  await carta.goto(`${BASE}/`);
  await carta.waitFor(`document.readyState === "complete"`, "a visitor's page");
  check((await carta.eval(`document.querySelector("#btn-mode img").getAttribute("src")`)).startsWith("car.png?vsn="), "a visitor: the app's own car");
  check((await carta.eval(`!document.querySelector('meta[name^="hoodride-icon-"]')`)) === true, "no picture of hers named");
});
