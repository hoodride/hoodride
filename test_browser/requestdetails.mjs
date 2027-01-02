// A ride request's details (owner, 2026-12-04 — Hoodride.RequestDetails):
// Request ride opens a form — pickup (optional: where you are), where to
// (required: an address — its pin optional, it adds the length), a note,
// an amount (empty: a free ride). The driver sees the typed addresses, the
// rough areas, a rough length, the note and the amount before accepting —
// never an exact point; after accepting, everything, a typed address
// copies and a pin opens in the map app; after "I'm here", Navigate goes
// to the destination.
import { journey, step, check, server, HOME, BASE } from "./cdp.mjs";
import { goOnline, sees, openChatWith, dropAndWait, restoreAndWait, bannerIs } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;
const text = (p, id) => p.eval(`document.getElementById(${JSON.stringify(id)}).textContent`);

await journey("requestdetails: the request's form, what the driver sees before and after Accept, Navigate to the destination", async (browser) => {
  step("Ria opens Request ride: a form, not a request — Send needs a destination");
  // (owner, 2026-12-04: the pickup box is for an address — details go in the note)
  const ria = await browser.person("BT-Ria");
  const dan = await browser.person("BT-Dan", AWAY);
  ria.formByHand = true;
  await goOnline(dan);
  const [riaId, danId] = [await ria.id(), await dan.id()];
  await sees(ria, danId);
  await openChatWith(ria, danId);
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  // (round TB) just come up, a quick real tap in it is taken — the form's
  // old "just shown" guard ate any for 0.6 s: the time measured in the
  // page, when the click was handled (as the old guard did — not the tap's
  // given time)
  // (2026-12-31) a tap as quick as that needs a quick PC: in two full runs
  // it landed 0.7 and 1.4 s after, taken both times. The page now says it's
  // up and where to tap in one answer, and a late tap is tried again, the
  // form opened afresh. One not taken fails at once, however late
  await ria.eval(`(() => { window.__amountTaps = 0; document.getElementById("req-amount").addEventListener("click", (e) => { if (e.isTrusted) { window.__amountTaps++; window.__amountAt = performance.now(); } }); return true; })()`);
  const quickTaps = [];
  for (let tries = 1; tries <= 3 && !quickTaps.some((t) => t.ms < 600); tries++) {
    if (tries > 1) {
      await ria.click("req-cancel");
      await ria.waitFor(`document.getElementById("req-sheet").classList.contains("hidden")`, "the form closed again");
    }
    const amountAt = await ria.eval(`new Promise((ok, no) => {
      window.__amountTaps = 0;
      const f = document.getElementById("req-sheet");
      const w = setTimeout(() => no(new Error("the form never came up")), 10000);
      new MutationObserver((_, o) => {
        if (f.classList.contains("hidden")) return;
        window.__shownAt = performance.now();
        o.disconnect();
        clearTimeout(w);
        const r = document.getElementById("req-amount").getBoundingClientRect();
        ok([r.left + r.width / 2, r.top + r.height / 2]);
      }).observe(f, { attributes: true });
      document.getElementById("btn-ride-action").click();
    })`);
    await ria.fingerTap(amountAt[0], amountAt[1], 60);
    const quickTap = await ria.eval(`({ taps: window.__amountTaps, ms: Math.round(window.__amountAt - window.__shownAt) })`);
    quickTaps.push(quickTap);
    check(quickTap.taps === 1, "just come up, a tap in it is taken (the amount)", quickTaps);
  }
  check(quickTaps.some((t) => t.ms < 600), "…a quick one among them", quickTaps);
  await ria.eval(`(document.activeElement && document.activeElement.blur(), true)`);
  check((await ria.eval(`document.getElementById("req-pickup-text").placeholder`)) === "Address (optional)", "the pickup box: an address");
  check((await text(ria, "req-title")) === "Ask BT-Dan for a ride", "titled", await text(ria, "req-title"));
  check(!(await ria.eval(`!!state.ride`)), "nothing sent yet");
  // (owner, 2026-12-07 — the money-field standard: the currency symbol
  // beside the box, never in it; a grey 0 — empty IS a free ride; the
  // amount's hint like the addresses' and the note's)
  const money = await ria.eval(`(() => {
    const box = document.getElementById("req-amount"), pre = document.getElementById("req-cur-pre"), post = document.getElementById("req-cur-post");
    const pr = pre && pre.getBoundingClientRect(), br = box.getBoundingClientRect();
    return { pre: pre && pre.textContent, post: post && post.textContent, preLeft: !!pr && pr.right <= br.left + 1 && pr.width > 0, placeholder: box.placeholder, hint: document.getElementById("req-amount-hint") && document.getElementById("req-amount-hint").textContent };
  })()`);
  check(money.pre === "$" && money.post === "" && money.preLeft, "the $ beside the box, before it (USD)", money);
  // (2026-12-08, owner's next batch) right to left: the $ where every
  // amount shows it — at the box's LEFT ("$8.00" in Persian and Urdu; "8.00 $"
  // read right to left in Hebrew and Arabic) — Hebrew and Arabic had it right — Persian and Urdu now too
  const rtlSides = await ria.eval(`(() => {
    const realLang = HoodI18n.lang, out = {};
    document.documentElement.dir = "rtl";
    for (const lang of ["fa", "ur", "he", "ar"]) {
      HoodI18n.lang = () => lang;
      moneyBox();
      const cur = document.getElementById(document.getElementById("req-cur-pre").textContent ? "req-cur-pre" : "req-cur-post").getBoundingClientRect();
      out[lang] = cur.right <= document.getElementById("req-amount").getBoundingClientRect().left + 1;
    }
    HoodI18n.lang = realLang;
    document.documentElement.dir = "ltr";
    moneyBox();
    return out;
  })()`);
  check(Object.values(rtlSides).every(Boolean), "right to left: the $ at the box's left, as amounts show it", rtlSides);
  // (2026-12-08) the pickup pin's ✕ removes the pin — "Use current location"
  // wasn't so with an address typed (then the address is the pickup)
  check((await ria.eval(`document.getElementById("req-pickup-clear").title`)) === "Remove the pin", "the pickup's ✕: 'Remove the pin'", await ria.eval(`document.getElementById("req-pickup-clear").title`));
  // (owner, 2026-12-08) a pickup ADDRESS typed, no pin: the words are the
  // pickup — her exact point isn't sent (Trips' "Open in maps" went to
  // where her phone was, not the address); only her block, as before
  // Accept. A pin still wins; the box empty: "Current location", her point
  const pickups = await ria.eval(`(() => {
    const pt = document.getElementById("req-pickup-text"), dt = document.getElementById("req-dest-text");
    const was = [pt.value, dt.value, reqForm.pickup];
    reqForm.pickup = null;
    dt.value = "Riverside Mall";
    pt.value = "88 Oak Ave";
    const typed = readRequestForm().details.pickup;
    pt.value = "";
    const empty = readRequestForm().details.pickup;
    pt.value = "88 Oak Ave";
    reqForm.pickup = reqPlace(state.me.lat + 0.01, state.me.lng);
    const pinned = readRequestForm().details.pickup;
    [pt.value, dt.value, reqForm.pickup] = was;
    return { typed, empty, pinned, me: [state.me.lat, state.me.lng] };
  })()`);
  const at = (p, ll) => p && p.lat === ll[0] && p.lng === ll[1];
  check(pickups.typed.live === false && !pickups.typed.chosen && !at(pickups.typed, pickups.me) && pickups.typed.lat === pickups.typed.area.lat, "an address typed: her block only — not her exact point", pickups);
  check(pickups.empty.live === true && at(pickups.empty, pickups.me), "the box empty: 'Current location' — her point", pickups);
  check(pickups.pinned.chosen === true && !pickups.pinned.live, "a pin: the pin, words or not", pickups);
  // (round CB review, 2026-12-08) …and the pickup button says so: typed
  // words with no pin aren't "Current location" (her point isn't sent) —
  // it offers the pin; the box emptied: "Current location" again
  const label = () => ria.eval(`document.getElementById("req-pickup-pin").textContent.trim()`);
  const wasText = await ria.eval(`document.getElementById("req-pickup-text").value`);
  await ria.eval(`(() => { const b = document.getElementById("req-pickup-text"); b.value = "88 Oak Ave"; b.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  const typedLabel = await label();
  await ria.eval(`(() => { const b = document.getElementById("req-pickup-text"); b.value = ""; b.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  const emptyLabel = await label();
  await ria.eval(`(() => { const b = document.getElementById("req-pickup-text"); b.value = ${JSON.stringify(wasText)}; b.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  check(typedLabel === "Pin it on the map" && emptyLabel === "Current location — change", "the pickup button: an address typed — 'Pin it on the map'; emptied — 'Current location' again", [typedLabel, emptyLabel]);
  check(money.placeholder === "0", "a grey 0", money);
  check(money.hint === "The driver sees the amount before accepting. Leave empty to ask for a free ride.", "the amount's hint", money);
  await ria.click("req-send");
  await ria.waitFor(shown("req-error"), "refused");
  check((await text(ria, "req-error")) === "Type where you're going", "a destination is needed");

  step("an amount that isn't one: said so");
  await ria.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-amount").value = "ten", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Amount: a number, like 10 or 7.50", "said so");
  // (round L4 review, 2026-12-05) a number, too big: said as that
  await ria.eval(`(document.getElementById("req-amount").value = "10000000", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")).startsWith("Amount: at most "), "too big: said so", await text(ria, "req-error"));
  check(!(await ria.eval(`!!state.ride`)), "nothing sent");

  // (owner, 2026-12-04: the destination's address is required — a pin alone isn't enough)
  // (review round 3, 2026-12-04) small by the count, too heavy for the
  // server: 18 emoji families count 36 but weigh 450 bytes — said here,
  // not a refusal with no reason
  step("an address the server would refuse as too heavy: 'Too long' here");
  await ria.eval(`(document.getElementById("req-dest-text").value = "\\u{1F468}\\u200D\\u{1F469}\\u200D\\u{1F467}\\u200D\\u{1F466}".repeat(18), document.getElementById("req-amount").value = "", document.getElementById("req-error").textContent = "", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Destination: too long — at most 100", "too long — the box named", await text(ria, "req-error"));

  // (round D4 review, 2026-12-05) chat's limit for text piling up over the
  // screen: said here, not a refusal with no reason
  step("an address with marks stacked on one letter: said so");
  await ria.eval(`(document.getElementById("req-dest-text").value = "a" + "́".repeat(31), document.getElementById("req-amount").value = "", document.getElementById("req-error").textContent = "", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Too many marks stacked on one letter", "said so", await text(ria, "req-error"));

  // (round G2 review, 2026-12-05) a hidden word joiner between two runs of
  // marks: the server drops it (its tidy), leaving one letter with 60 marks
  // — judged here on the same text: said, not a refusal with no reason
  await ria.eval(`(document.getElementById("req-dest-text").value = "a" + "́".repeat(30) + "⁠" + "́".repeat(30), document.getElementById("req-amount").value = "", document.getElementById("req-error").textContent = "", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Too many marks stacked on one letter", "a hidden joiner: said so", await text(ria, "req-error"));

  // (round F3 review, 2026-12-05) a few composed letters grow when made
  // standard (NFC: "क़" U+0958 → 6 bytes): the app weighs them 2 or more,
  // so it says "Too long" before the server's byte cap is ever reached —
  // checked for every such letter we found; kept as a guard
  step("an address that grows when made standard: 'Too long' here");
  await ria.eval(`(document.getElementById("req-dest-text").value = "क़".repeat(70), document.getElementById("req-amount").value = "", document.getElementById("req-error").textContent = "", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Destination: too long — at most 100", "too long — the box named", await text(ria, "req-error"));

  // (2026-12-08, owner) which box: "Too long" named none of the three
  step("a note too long: the note named");
  await ria.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-note").value = "x".repeat(101), document.getElementById("req-amount").value = "", document.getElementById("req-error").textContent = "", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Note: too long — at most 100", "the note named", await text(ria, "req-error"));
  await ria.eval(`(document.getElementById("req-note").value = "", true)`);

  step("a destination pin with no address: still refused");
  await ria.eval(`(document.getElementById("req-dest-text").value = "", document.getElementById("req-amount").value = "", state.pickArmed = "dest", placeReqPick(${HOME.latitude + 0.03}, ${HOME.longitude + 0.02}), true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Type where you're going", "the address is needed", await text(ria, "req-error"));
  await ria.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-amount").value = "ten", true)`);

  step("an address typed for the pickup, its spot still 'where you are': the hint to pick it on the map — gone once picked");
  await ria.eval(`(document.getElementById("req-pickup-text").value = "corner store", document.getElementById("req-pickup-text").dispatchEvent(new Event("input")), true)`);
  check(await ria.eval(shown("req-pickup-hint")), "the hint shown");
  await ria.eval(`(state.pickArmed = "pickup", placeReqPick(${HOME.latitude + 0.001}, ${HOME.longitude + 0.001}), true)`);
  check(!(await ria.eval(shown("req-pickup-hint"))), "picked: no hint");
  await ria.eval(`(reqForm.pickup = null, document.getElementById("req-pickup-text").value = "", renderRequestForm(), true)`);

  // (owner, 2026-12-05: the standard picker — a pin fixed in the middle,
  // the map moved under it, "Set … here"; cars and hands hidden meanwhile,
  // back the moment picking ends — every way it ends)
  const markersHidden = `[...document.querySelectorAll(".marker-bubble")].every((m) => getComputedStyle(m).display === "none")`;
  // (back: none hidden — whichever are drawn where the map now is)
  const markersShown = `!document.body.classList.contains("picking") && [...document.querySelectorAll(".marker-bubble")].every((m) => getComputedStyle(m).display !== "none")`;
  check(await ria.eval(`[...document.querySelectorAll(".marker-bubble")].length > 0 && ${markersShown}`), "(cars on the map before picking)");
  const PIN_ZOOM_JS = await ria.eval(`PIN_ZOOM`);
  step("the destination picked: the form steps aside, a pin in the middle, cars and hands hidden; the map moved under it, Set — the form comes back, the cars too");
  await ria.eval(`(window.__beforePick = map.getCenter(), true)`);
  // (owner, 2026-12-07) the picker opens AT street level — at once, no
  // zoom animation each time (it jumps back out the same way). Zoomed out
  // first, so a jump is needed; the tap and the look in one go
  // (the view before put back after: Back/Set return to it, and a far-out
  // map loses the cars the rest of the journey needs)
  const destOpen = await ria.eval(`(() => { const before = { center: map.getCenter(), zoom: map.getZoom() }; map.jumpTo({ zoom: 12 }); document.getElementById("req-dest-pin").click(); const r = { moving: map.isMoving(), zoom: map.getZoom() }; pickView = before; return r; })()`);
  check(!destOpen.moving && destOpen.zoom >= PIN_ZOOM_JS, "destination: at street level at once — no zoom animation", destOpen);
  await ria.waitFor(`document.getElementById("req-sheet").classList.contains("hidden")`, "the form aside");
  check(await ria.eval(`state.pickArmed === "dest"`), "picking the destination");
  check((await ria.banner()) === "🏁 Move the map to put the pin where you're going", "the hint", await ria.banner());
  check(await ria.eval(`${shown("pick-center")} && ${shown("pick-bar")} && ${shown("req-pick-back")}`), "the pin, Set and Back shown");
  check((await text(ria, "pick-set")) === "Set destination here", "Set destination here", await text(ria, "pick-set"));
  check(await ria.eval(markersHidden), "cars and hands hidden");
  // (owner, 2026-12-05: the picker is the whole map — the chat hidden too)
  check(await ria.eval(`getComputedStyle(document.getElementById("chat")).visibility === "hidden"`), "the chat hidden while picking");
  // (round C2 review, 2026-12-05) …and the counts drawn on the map when
  // zoomed out — tapping one dived in
  const aggHidden = `["agg-fill", "agg-line", "agg-label"].every((id) => !!map.getLayer(id) && map.getLayoutProperty(id, "visibility") === "none")`;
  // (the layers are made the first time counts are drawn — made WHILE she
  // picks, e.g. zooming out to find a far destination, they must start
  // hidden too: found as this check flickered, 2026-12-05)
  await ria.eval(`(() => {
    for (const id of ["agg-label", "agg-line", "agg-fill"]) if (map.getLayer(id)) map.removeLayer(id);
    for (const src of ["agg-src", "agg-label-src"]) if (map.getSource(src)) map.removeSource(src);
    renderAggLayer();
    return true;
  })()`);
  // (made once the map is idle — every tile from the outside tile server
  // in: a slow server timed this out once, 2026-12-05; what the map was
  // waiting on prints if it does again)
  try {
    await ria.waitFor(`!!map.getLayer("agg-fill")`, "the count layers made, mid-pick", 30000);
  } catch (e) {
    console.log("map then:", await ria.eval(`JSON.stringify({ style: map.isStyleLoaded(), tiles: map.areTilesLoaded(), moving: map.isMoving(), source: !!map.getSource("agg-src") })`));
    throw e;
  }
  check(await ria.eval(aggHidden), "the counts hidden too — made mid-pick", await ria.eval(`JSON.stringify(["agg-fill", "agg-line", "agg-label"].map((id) => [id, !!map.getLayer(id), map.getLayer(id) && map.getLayoutProperty(id, "visibility")]).concat([state.pickArmed]))`));
  // a tap on the map: the map moves there — nothing set yet
  const destBefore = await ria.eval(`JSON.stringify(reqForm.dest)`);
  await ria.eval(`(map.fire("click", { lngLat: new maplibregl.LngLat(${HOME.longitude + 0.01}, ${HOME.latitude + 0.01}), point: map.project([${HOME.longitude + 0.01}, ${HOME.latitude + 0.01}]), originalEvent: new MouseEvent("click") }), true)`);
  check(await ria.eval(`state.pickArmed === "dest"`) && (await ria.eval(`JSON.stringify(reqForm.dest)`)) === destBefore, "a tap sets nothing — still picking");
  await ria.eval(`(map.jumpTo({ center: [${HOME.longitude + 0.02}, ${HOME.latitude + 0.03}] }), true)`);
  await ria.click("pick-set");
  await ria.waitFor(`${shown("req-sheet")} && !state.pickArmed`, "the form back");
  // a tap on Send sends (refused here: the amount)
  await ria.eval(`(window.__submits = 0, document.getElementById("req-sheet").addEventListener("submit", () => window.__submits++, { capture: true }), true)`);
  const sendAt = await ria.eval(`(() => { const r = document.getElementById("req-send").getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()`);
  await ria.eval(`(document.getElementById("req-amount").value = "x", true)`);
  await ria.fingerTap(sendAt[0], sendAt[1], 80);
  check((await ria.eval(`window.__submits`)) === 1, "a tap on Send sends (refused here: the amount)", await ria.eval(`window.__submits`));
  await ria.eval(`(document.getElementById("req-amount").value = "", true)`);
  await ria.waitFor(shown("req-sheet"), "the form back");
  const set = await ria.eval(`reqForm.dest && [reqForm.dest.lat, reqForm.dest.lng]`);
  check(set && Math.abs(set[0] - (HOME.latitude + 0.03)) < 1e-6 && Math.abs(set[1] - (HOME.longitude + 0.02)) < 1e-6, "the pin's spot set", set);
  check((await ria.eval(`document.getElementById("req-dest-pin").textContent`)).includes("Picked on the map"), "the pin shown as picked");
  check(await ria.eval(`!${shown("pick-center")} && !${shown("pick-bar")} && !${shown("req-pick-back")}`), "the pin and its buttons gone");
  check(await ria.eval(markersShown), "after Set: the cars back");
  check(await ria.eval(`getComputedStyle(document.getElementById("chat")).visibility !== "hidden"`), "after Set: the chat back");
  check(await ria.eval(`["agg-fill", "agg-line", "agg-label"].every((id) => !!map.getLayer(id) && map.getLayoutProperty(id, "visibility") !== "none")`), "after Set: the counts back");
  // (the map back where it was before picking — the driver in view again)
  check(await ria.eval(`Math.abs(map.getCenter().lat - window.__beforePick.lat) < 1e-6 && Math.abs(map.getCenter().lng - window.__beforePick.lng) < 1e-6`), "the map back where it was", await ria.eval(`JSON.stringify([map.getCenter(), window.__beforePick])`));

  step("picking again, then Back to the request: nothing set, the cars back");
  const pickupOpen = await ria.eval(`(() => { const before = { center: map.getCenter(), zoom: map.getZoom() }; map.jumpTo({ zoom: 12 }); document.getElementById("req-pickup-pin").click(); const r = { moving: map.isMoving(), zoom: map.getZoom() }; pickView = before; return r; })()`);
  check(!pickupOpen.moving && pickupOpen.zoom >= PIN_ZOOM_JS, "pickup: at street level at once — no zoom animation", pickupOpen);
  await ria.waitFor(`state.pickArmed === "pickup"`, "picking the pickup");
  check((await text(ria, "pick-set")) === "Set pickup here", "Set pickup here", await text(ria, "pick-set"));
  check(await ria.eval(markersHidden), "cars hidden");
  // (round BF2 review, 2026-12-07) Settings opened while picking: the bar
  // and the pin stayed ON TOP of the drawer, over its Sign out row
  const onTop = `(() => { const b = document.getElementById("pick-set").getBoundingClientRect(); const el = document.elementFromPoint(b.left + b.width / 2, b.top + b.height / 2); return !!el && !!el.closest("#pick-bar"); })()`;
  check(await ria.eval(onTop), "picking: the bar on top");
  await ria.eval(`(openSettings(), true)`);
  await ria.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, "Settings open");
  check(!(await ria.eval(onTop)), "Settings over the picker: the bar under it");
  await ria.eval(`(closeSettings(), true)`);
  await ria.waitFor(`!document.getElementById("settings-sheet").classList.contains("open")`, "Settings closed");
  // (its slide-out and fade take a moment)
  await ria.waitFor(onTop, "Settings closed: the bar back on top", 3000);
  await ria.click("req-pick-back");
  await ria.waitFor(shown("req-sheet"), "the form back");
  check(await ria.eval(`!reqForm.pickup && state.pickArmed === null`), "nothing set");
  check(await ria.eval(markersShown), "after Back: the cars back");

  // (review round 2, 2026-12-04: it cleared what was typed, still picking)
  step("picking on the map, Request ride tapped again: the same form back, nothing lost, no picking");
  await ria.click("req-pickup-pin");
  await ria.waitFor(`state.pickArmed === "pickup"`, "picking the pickup");
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form back");
  check(await ria.eval(`state.pickArmed === null && document.getElementById("req-pick-back").classList.contains("hidden")`), "picking ended");
  check((await ria.eval(`document.getElementById("req-dest-text").value`)) === "Riverside Mall", "the destination still typed", await ria.eval(`document.getElementById("req-dest-text").value`));
  check(await ria.eval(`!!reqForm && !!reqForm.dest`), "the destination pin kept");

  // (review round 1, 2026-12-04: these four)
  // (owner, 2026-12-07) "where you are": her EXACT position, a LIVE reading
  // (GPS on while the form is open, as GO ONLINE's) — sent with the
  // request, the driver given it only on Accept (before: her block, as the
  // map shows her — the sticky spot — kept for what he sees meanwhile)
  step("the pickup where you are: her exact live position, and her map block");
  await ria.waitFor(`loc.liveFix()`, "Ria: live GPS while the form is open", 15000);
  const here = await ria.eval(`(() => {
    const amount = document.getElementById("req-amount").value;
    document.getElementById("req-amount").value = "";
    const r = readRequestForm();
    document.getElementById("req-amount").value = amount;
    const s = currentSpot(), c = h3.cellToLatLng(s);
    // (and her block's middle, the trip's length measured from it before
    // Accept — never her point: round AS3, 2026-12-07)
    return { ok: !!r.details && r.details.pickup.spot === s && r.details.pickup.lat === state.me.lat && r.details.pickup.lng === state.me.lng && r.details.pickup.chosen === false && r.details.pickup.live === true && r.details.pickup.area.lat === c[0] && r.details.pickup.area.lng === c[1], r: JSON.stringify(r), s };
  })()`);
  check(here.ok, "her exact position and her block", here);
  // no live reading yet at Send (GPS still finding her): it waits, says so,
  // and goes on the first one (an amount that isn't one here: the Send
  // went again, and stopped at it — nothing sent); none within 15 s: "try
  // again, or pick it on the map"
  step("Send before a live reading: 'Finding your location…', then it goes on the first one");
  const amountWas = await ria.eval(`document.getElementById("req-amount").value`);
  await ria.eval(`(window.realLiveFix = loc.liveFix, loc.liveFix = () => false, document.getElementById("req-amount").value = "ten", document.getElementById("req-error").classList.add("hidden"), true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…", "said so, nothing sent", await text(ria, "req-error"));
  check(!(await ria.eval(`!!state.ride || !!askingPeer`)), "nothing sent while it waits");
  await ria.eval(`(loc.liveFix = window.realLiveFix, true)`);
  await ria.locate({ latitude: HOME.latitude + 0.0001, longitude: HOME.longitude });
  await ria.waitFor(`document.getElementById("req-error").textContent === "Amount: a number, like 10 or 7.50"`, "a live reading: Send went again (stopped at the amount)", 15000);
  check(!(await ria.eval(`!!state.ride || !!askingPeer`)), "nothing sent (the amount)");
  // (the app's wait IS 15 s — checked; then 2 s here: three real 15 s
  // waits kept this journey at its 150 s limit, 2026-12-09)
  check((await ria.eval(`REQ_FIX_WAIT_MS`)) === 15000, "Send waits 15 s for a reading", await ria.eval(`REQ_FIX_WAIT_MS`));
  await ria.eval(`(loc.liveFix = () => false, REQ_FIX_WAIT_MS = 2000, true)`);
  await ria.click("req-send");
  await new Promise((r) => setTimeout(r, 1000));
  check((await text(ria, "req-error")) === "📍 Finding your location…", "still waiting before the time is up", await text(ria, "req-error"));
  await new Promise((r) => setTimeout(r, 1500));
  check((await text(ria, "req-error")) === "Still finding where you are — try again in a moment, or tap 📍 and pick it on the map", "none in 15 s: said so", await text(ria, "req-error"));

  // (later list #18, 2026-12-10) nothing yet at 5 s: web.dev's nudge ("5
  // seconds is a good value"), one line true whatever the reason — a
  // question left unanswered (Firefox's "Not now" sends nothing) or a slow
  // GPS — as the banner says it; gone when a reading comes
  step("no reading at 5 s: '…If your browser asks, allow it'; a reading: gone");
  check((await ria.eval(`REQ_NUDGE_MS`)) === 5000, "the nudge waits 5 s", await ria.eval(`REQ_NUDGE_MS`));
  await ria.eval(`(REQ_NUDGE_MS = 2000, REQ_FIX_WAIT_MS = 15000, document.getElementById("req-error").classList.add("hidden"), true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…", "(at first: finding)", await text(ria, "req-error"));
  await ria.waitFor(`document.getElementById("req-error").textContent === "📍 Finding your location… If your browser asks, allow it"`, "said so in the form", 6000);
  // (review round 2) Send tapped again meanwhile: the line stays
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location… If your browser asks, allow it", "Send again: still said", await text(ria, "req-error"));
  await ria.eval(`(REQ_NUDGE_MS = 5000, loc.liveFix = window.realLiveFix, true)`);
  await ria.locate(HOME);
  await ria.waitFor(`document.getElementById("req-error").textContent === "Amount: a number, like 10 or 7.50"`, "a reading: Send went again (stopped at the amount)", 15000);

  // Precise Location off (iPhone) / "Approximate" (Android): every reading
  // rough — "try again" could never work; what to change, said in the form
  // (round BD4/BC2 review, 2026-12-07)
  step("only approximate readings (Precise Location off): the form says so — not 'try again'");
  // (a fresh start — away and back: nothing live — then only rough ones)
  await ria.locate({ latitude: HOME.latitude, longitude: HOME.longitude, accuracy: 5000 });
  await ria.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => true }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);
  await ria.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => false }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);
  await ria.locate({ latitude: HOME.latitude + 0.0001, longitude: HOME.longitude, accuracy: 5000 });
  await ria.waitFor(`loc.liveFix() === false && loc.quality === "approximate"`, "rough readings only: nothing live", 15000);
  await ria.eval(`(document.getElementById("req-error").classList.add("hidden"), REQ_FIX_WAIT_MS = 2000, true)`);
  await ria.click("req-send");
  await new Promise((r) => setTimeout(r, 2500));
  const approx = await text(ria, "req-error");
  check(approx.startsWith("📍 Your location is only approximate") && approx.includes("Precise"), "after 15 s: Precise Location, in the form", approx);
  await ria.eval(`(REQ_FIX_WAIT_MS = 15000, true)`);
  await ria.locate(HOME);
  await ria.waitFor(`loc.liveFix()`, "a good reading again", 15000);
  await ria.waitFor(`document.getElementById("req-error").classList.contains("hidden")`, "a good reading: the message goes");

  // a hidden page gets no readings: back after the phone was put away, the
  // reading from before isn't "where you are" — Send waits for a new one
  // (round AX2 review, 2026-12-07: it sent a spot 500 m back)
  step("back after the phone was put away: the reading from before isn't 'where she is' — Send waits for a new one");
  await ria.waitFor(`loc.liveFix()`, "a live reading", 15000);
  const amountBefore = await ria.eval(`document.getElementById("req-amount").value`);
  await ria.eval(`(document.getElementById("req-amount").value = "ten", document.getElementById("req-error").classList.add("hidden"), true)`);
  await ria.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => true }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);
await ria.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => false }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);
  check(!(await ria.eval(`loc.liveFix()`)), "the reading from before isn't live");
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…", "Send waits, says so", await text(ria, "req-error"));
  await ria.locate({ latitude: HOME.latitude + 0.0002, longitude: HOME.longitude });
  await ria.waitFor(`document.getElementById("req-error").textContent === "Amount: a number, like 10 or 7.50"`, "a new reading: Send went (stopped at the amount)", 15000);
  await ria.eval(`(document.getElementById("req-amount").value = ${JSON.stringify(amountBefore)}, document.getElementById("req-error").classList.add("hidden"), true)`);
  await ria.locate(HOME);

  step("GPS with the form: off with a pickup picked on the map, on again with ✕");
  await ria.waitFor(`loc.liveFix() && state.reqGps === true`, "Current location: live GPS", 15000);
  await ria.eval(`(state.pickArmed = "pickup", placeReqPick(${HOME.latitude + 0.001}, ${HOME.longitude + 0.001}), true)`);
  await ria.waitFor(`!loc.liveFix() && state.reqGps === false`, "a picked pickup: GPS off");
  await ria.eval(`(clearReqPlace("pickup"), true)`);
  await ria.waitFor(`loc.liveFix() && state.reqGps === true`, "✕, Current location again: GPS on", 15000);

  // a Send waiting, then she picks her spot on the map: nothing goes by
  // itself — she sends when she's ready (back to Current location after,
  // a live reading coming: still nothing; the amount would say if it went)
  step("Send waiting, she picks her spot on the map: nothing goes by itself");
  await ria.eval(`(loc.liveFix = () => false, true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…", "waiting", await text(ria, "req-error"));
  await ria.eval(`(state.pickArmed = "pickup", placeReqPick(${HOME.latitude + 0.001}, ${HOME.longitude + 0.001}), loc.liveFix = window.realLiveFix, true)`);
  await ria.eval(`(clearReqPlace("pickup"), true)`);
  await ria.waitFor(`loc.liveFix()`, "a live reading again", 15000);
  await new Promise((r) => setTimeout(r, 2000));
  check(!(await ria.eval(`${shown("req-error")} && document.getElementById("req-error").textContent.startsWith("Amount")`)), "no Send by itself", await text(ria, "req-error"));

  // location blocked or off: no reading will come — said at once
  step("location blocked: 'pick it on the map' at once, no wait");
  // (blocked for real: the browser's own permission "denied" too — round AU2)
  await ria.eval(`(window.__status = Object.getOwnPropertyDescriptor(loc, "status"), window.__perm = Object.getOwnPropertyDescriptor(loc, "permission"), Object.defineProperty(loc, "status", { get: () => "denied", configurable: true }), Object.defineProperty(loc, "permission", { get: () => "denied", configurable: true }), loc.liveFix = () => false, true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Set where to pick you up — tap 📍 and pick it on the map", "said at once", await text(ria, "req-error"));
  // (2026-12-08, owner) …an address typed: "Set where to pick you up" read
  // as if it didn't count — she had. Location is what's missing (her area)
  const pickupWas = await ria.eval(`document.getElementById("req-pickup-text").value`);
  await ria.eval(`(document.getElementById("req-pickup-text").value = "12 Main St", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Hood Ride can't get your location — allow it or turn it on, or tap 📍 and pick your pickup on the map", "an address typed: location named as what's missing", await text(ria, "req-error"));
  // (rounds DC/DD review, owner (a), 2026-12-08) …and on Android too — the
  // same line: "blocked" isn't knowable there (Chrome answers the same when
  // the PHONE's Location is off; iPhones and tablets alike) — one wording
  // true either way: allow it or turn it on
  // (round SQ review: changing the user agent after the page loaded proved
  // nothing — the platform is read once, at load. The line is the same
  // everywhere because its function never asks which platform it is on)
  // (round SR review: and calls nothing that could — only t, $ and trim; a
  // helper like the locator's location message passes the platform)
  const platformFree = await ria.eval(`(() => {
    const src = blockedPickupText.toString();
    const calls = [...src.matchAll(/([A-Za-z_$][\\w$]*)\\s*\\(/g)].map((m) => m[1]).filter((n) => n !== "function" && n !== "blockedPickupText");
    const allowed = ["t", "$", "trim"];
    // (round SS review: every NAME it reads too — a constant read without a
    // call, IOS ? … : …, passed. Its strings taken out first)
    const names = [...src.replace(/"(?:[^"\\\\]|\\\\.)*"/g, '""').matchAll(/[A-Za-z_$][\\w$]*/g)].map((m) => m[0]);
    const known = ["function", "blockedPickupText", "return", "t", "$", "value", "trim"];
    const strange = names.filter((n) => !known.includes(n));
    return { ok: calls.length > 0 && calls.every((n) => allowed.includes(n)) && strange.length === 0, calls, strange, src: src.slice(0, 200) };
  })()`);
  check(platformFree.ok, "the blocked-location line: the same on every platform (its function reads none, calls only t, $, trim)", platformFree);
  await ria.eval(`(document.getElementById("req-pickup-text").value = ${JSON.stringify(pickupWas)}, true)`);
  await ria.eval(`(Object.defineProperty(loc, "status", window.__status), window.__perm && Object.defineProperty(loc, "permission", window.__perm), loc.liveFix = window.realLiveFix, true)`);

  // a Send waiting, the form closed: nothing sent later; GPS off
  step("Send waiting, the form closed: nothing sent later, GPS off");
  await ria.eval(`(document.getElementById("req-amount").value = "", loc.liveFix = () => false, true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…", "waiting", await text(ria, "req-error"));
  await ria.eval(`(closeRequestForm(), loc.liveFix = window.realLiveFix, true)`);
  await ria.waitFor(`state.reqGps === false && !loc.liveFix()`, "the form closed: GPS off");
  await new Promise((r) => setTimeout(r, 2000));
  check(!(await ria.eval(`!!state.ride || !!askingPeer`)), "nothing sent later");
  await ria.eval(`(openRequestForm(realPeersById.get(${danId})), document.getElementById("req-amount").value = ${JSON.stringify(amountWas)}, true)`);
  await ria.waitFor(shown("req-sheet"), "the form again");

  // (round AR review, 2026-12-07) the waiting Send ends with any change she
  // makes — a chip, typing, ✕ — she sends again when ready: it went later
  // with a half-typed form, and a pinned chip left "Still finding…" (false)
  // 15 s on. (An amount that isn't one: a Send that went would stop at it
  // and say so)
  step("a waiting Send ends with any change she makes: a pinned chip, typing");
  await ria.eval(`(HoodTripStore.update(localStorage, ${riaId}, "chip-ride", { role: "rider", peer: ${danId}, pickup: { text: "", lat: ${HOME.latitude + 0.004}, lng: ${HOME.longitude}, pin: true } }, 500), renderRecentPlaces(), true)`);
  const waitingSend = async () => {
    await ria.eval(`(loc.liveFix = () => false, document.getElementById("req-amount").value = "ten", true)`);
    await ria.click("req-send");
    check((await text(ria, "req-error")) === "📍 Finding your location…", "waiting", await text(ria, "req-error"));
  };
  const noSendLater = async (what) => {
    await ria.eval(`(loc.liveFix = window.realLiveFix, true)`);
    await ria.waitFor(`loc.liveFix()`, `${what}: a live reading`, 15000);
    await ria.locate({ latitude: HOME.latitude + 0.0003, longitude: HOME.longitude });
    await new Promise((r) => setTimeout(r, 2000));
    check(!(await ria.eval(`document.getElementById("req-error").textContent.startsWith("Amount")`)), `${what}: nothing went by itself`, await text(ria, "req-error"));
    await ria.locate(HOME);
  };
  await ria.eval(`(REQ_FIX_WAIT_MS = 2000, true)`);
  await waitingSend();
  await ria.eval(`([...document.querySelectorAll("#req-pickup-recent .req-chip")].find((c) => c.textContent.startsWith("📍")).click(), true)`);
  await new Promise((r) => setTimeout(r, 2500));
  check(await ria.eval(`document.getElementById("req-error").classList.contains("hidden")`), "a pinned chip: no 'Still finding' 15 s on", await text(ria, "req-error"));
  await ria.eval(`(REQ_FIX_WAIT_MS = 15000, true)`);
  await ria.eval(`(clearReqPlace("pickup"), true)`);
  await noSendLater("a pinned chip, then ✕");
  await waitingSend();
  await ria.eval(`(document.getElementById("req-note").value = "2 ba", document.getElementById("req-note").dispatchEvent(new Event("input", { bubbles: true })), true)`);
  await noSendLater("typing");
  await ria.eval(`(document.getElementById("req-note").value = "", true)`);

  // (round AS review, 2026-12-07) …picking a place, Back, ✕ on the
  // destination: the wait ends AND its "Finding your location…" goes — it
  // stayed up, false, nothing ever going; a destination set on the map
  // ended no wait: the request went before her note
  step("a waiting Send: picking (Back), the destination's ✕ or Set — the wait and its message end");
  const destAt = [HOME.latitude + 0.03, HOME.longitude + 0.02];
  await ria.eval(`(state.pickArmed = "dest", placeReqPick(${destAt[0]}, ${destAt[1]}), true)`);
  await waitingSend();
  await ria.click("req-dest-pin");
  await ria.waitFor(`state.pickArmed === "dest"`, "picking the destination");
  await ria.click("req-pick-back");
  await ria.waitFor(shown("req-sheet"), "back to the form");
  check(await ria.eval(`document.getElementById("req-error").classList.contains("hidden")`), "Back: no 'Finding' left up", await text(ria, "req-error"));
  await noSendLater("picking, Back");
  // (later list #16, 2026-12-08) …location blocked WHILE she picks, then
  // Back: the wait ended when she went picking — no message from it after
  await waitingSend();
  await ria.click("req-dest-pin");
  await ria.waitFor(`state.pickArmed === "dest"`, "picking the destination (2)");
  await ria.eval(`(window.__st16 = Object.getOwnPropertyDescriptor(loc, "status"), Object.defineProperty(loc, "status", { get: () => "denied", configurable: true }), refreshControls(), true)`);
  await ria.click("req-pick-back");
  await ria.waitFor(shown("req-sheet"), "back to the form (2)");
  const after16 = await ria.eval(`({ hidden: document.getElementById("req-error").classList.contains("hidden"), text: document.getElementById("req-error").textContent })`);
  await ria.eval(`(Object.defineProperty(loc, "status", window.__st16), loc.liveFix = window.realLiveFix, refreshControls(), true)`);
  check(after16.hidden, "blocked while picking, then Back: no message from the ended wait", after16);
  await noSendLater("blocked while picking, Back");
  await waitingSend();
  await ria.eval(`(clearReqPlace("dest"), true)`);
  check(await ria.eval(`document.getElementById("req-error").classList.contains("hidden")`), "the destination's ✕: no 'Finding' left up", await text(ria, "req-error"));
  await noSendLater("the destination's ✕");
  await waitingSend();
  await ria.eval(`(state.pickArmed = "dest", placeReqPick(${destAt[0]}, ${destAt[1]}), true)`);
  await noSendLater("a destination set");

  // location blocked while Send waits: said at once, not "Still finding"
  step("location blocked while Send waits: 'pick it on the map' at once");
  await waitingSend();
  await ria.eval(`(window.__status = Object.getOwnPropertyDescriptor(loc, "status"), Object.defineProperty(loc, "status", { get: () => "denied", configurable: true }), refreshControls(), true)`);
  check((await text(ria, "req-error")) === "Set where to pick you up — tap 📍 and pick it on the map", "said at once", await text(ria, "req-error"));
  await ria.eval(`(Object.defineProperty(loc, "status", window.__status), loc.liveFix = window.realLiveFix, true)`);

  // (rounds AT2/AT4, 2026-12-07) "no signal" (code 2 — indoors, GPS still
  // searching) is no "blocked": Send waits for a reading, as any slow GPS
  // — it said "pick it on the map" at once, and a reading seconds later
  // sent nothing
  step("no signal yet (code 2): Send waits, not 'pick it on the map'");
  await ria.eval(`(window.__status = Object.getOwnPropertyDescriptor(loc, "status"), Object.defineProperty(loc, "status", { get: () => "unavailable", configurable: true }), loc.liveFix = () => false, document.getElementById("req-amount").value = "ten", true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…", "waits", await text(ria, "req-error"));
  await ria.eval(`(Object.defineProperty(loc, "status", window.__status), true)`);
  await ria.eval(`(stopReqFixWait(), loc.liveFix = window.realLiveFix, true)`);

  // (round AU2 review, 2026-12-07) "blocked" only when the browser says so:
  // a location question only DISMISSED (Chrome: code 1, its permission
  // still "prompt") — Send asks again, and waits; it said "Set where…" for
  // good. A real block ("denied"): at once, as before
  step("location question dismissed, not blocked: Send asks again and waits");
  const fake = (status, perm) => `(window.__st = window.__st || Object.getOwnPropertyDescriptor(loc, "status"), window.__pm = window.__pm || Object.getOwnPropertyDescriptor(loc, "permission"), Object.defineProperty(loc, "status", { get: () => ${JSON.stringify(status)}, configurable: true }), Object.defineProperty(loc, "permission", { get: () => ${JSON.stringify(perm)}, configurable: true }), true)`;
  const unfake = `(Object.defineProperty(loc, "status", window.__st), Object.defineProperty(loc, "permission", window.__pm), true)`;
  await ria.eval(`(loc.liveFix = () => false, document.getElementById("req-amount").value = "ten", window.__asked = 0, window.__wft = loc.watchFromTap, loc.watchFromTap = () => { window.__asked++; }, true)`);
  await ria.eval(fake("denied", "prompt"));
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…" && (await ria.eval(`window.__asked`)) === 1, "dismissed: asked again, waiting", [await text(ria, "req-error"), await ria.eval(`window.__asked`)]);
  await ria.eval(`(stopReqFixWait(), true)`);
  await ria.eval(fake("denied", "denied"));
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "Set where to pick you up — tap 📍 and pick it on the map", "a real block: at once", await text(ria, "req-error"));
  // …and "Still finding" (the 15 s up) when it gets blocked after: said so
  await ria.eval(unfake);
  await ria.eval(`(reqError(t("Still finding where you are — try again in a moment, or tap 📍 and pick it on the map")), true)`);
  await ria.eval(fake("denied", "denied"));
  await ria.eval(`(refreshControls(), true)`);
  check((await text(ria, "req-error")) === "Set where to pick you up — tap 📍 and pick it on the map", "blocked after 'Still finding': said so", await text(ria, "req-error"));
  // …and the Precise Location one (its 15 s up, readings rough) the same
  // (round BE2 review, 2026-12-07: it stayed up, false, once blocked)
  await ria.eval(unfake);
  await ria.eval(`(reqApproxText = "📍 Your location is only approximate (journey)", reqError(reqApproxText), true)`);
  await ria.eval(fake("denied", "denied"));
  await ria.eval(`(refreshControls(), true)`);
  check((await text(ria, "req-error")) === "Set where to pick you up — tap 📍 and pick it on the map", "blocked after 'only approximate': said so", await text(ria, "req-error"));
  await ria.eval(unfake);
  await ria.eval(`(loc.watchFromTap = window.__wft, loc.liveFix = window.realLiveFix, document.getElementById("req-error").classList.add("hidden"), true)`);

  // a phone with no form.requestSubmit (Safari before 16; iOS 13.4+ is
  // served): the waiting Send still goes on the live reading
  step("no requestSubmit (iOS before 16): the waiting Send still goes");
  await ria.eval(`(window.__rs = HTMLFormElement.prototype.requestSubmit, delete HTMLFormElement.prototype.requestSubmit, true)`);
  await waitingSend();
  await ria.eval(`(loc.liveFix = window.realLiveFix, true)`);
  await ria.locate({ latitude: HOME.latitude + 0.0003, longitude: HOME.longitude });
  await ria.waitFor(`document.getElementById("req-error").textContent === "Amount: a number, like 10 or 7.50"`, "the Send went again (stopped at the amount)", 15000);
  await ria.eval(`(HTMLFormElement.prototype.requestSubmit = window.__rs, true)`);
  await ria.locate(HOME);

  // the Share pill (location not yet allowed) never over the form: Send
  // asks for location itself
  step("the 'Share your location' pill: not over the request form");
  await ria.eval(`(hideSharePrompt(), showSharePrompt("📍 Share your location"), true)`);
  check(!(await ria.eval(`!!document.getElementById("share-location")`)), "no pill while the form is open", await ria.eval(`!!document.getElementById("share-location")`));
  await ria.eval(`(document.getElementById("req-amount").value = ${JSON.stringify(amountWas)}, document.getElementById("req-error").classList.add("hidden"), true)`);

  step("picking on the map, then the chat closes: the form and the picking end — no silent Send later");
  await ria.click("req-pickup-pin");
  await ria.waitFor(`state.pickArmed === "pickup"`, "picking the pickup");
  await ria.eval(`(closeChat(), true)`);
  check(await ria.eval(`state.pickArmed === null && !reqForm && document.getElementById("req-sheet").classList.contains("hidden") && document.getElementById("req-pick-back").classList.contains("hidden")`), "all of it ended");
  check(await ria.eval(`!${shown("pick-center")} && !${shown("pick-bar")} && ${markersShown}`), "the pin gone, the cars back");
  await openChatWith(ria, danId);
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form again");

  // (owner, 2026-12-07: a LIVE good reading only, as GO ONLINE's) a rough
  // reading, or an old one remembered: never taken as where she is — Send
  // waits for a live one, and says so
  step("no live good location (rough, or remembered): the pickup isn't guessed — Send waits, says so");
  await ria.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", loc.liveFix = () => false, true)`);
  await ria.click("req-send");
  check((await text(ria, "req-error")) === "📍 Finding your location…", "waits, says so", await text(ria, "req-error"));
  check(!(await ria.eval(`!!state.ride || !!askingPeer`)), "nothing sent");
  // (round Z2 review, 2026-12-06) she picks it on the map instead: the
  // form comes back without the message (it stayed, now false)
  await ria.click("req-pickup-pin");
  await ria.waitFor(`state.pickArmed === "pickup"`, "picking the pickup");
  await ria.click("pick-set");
  await ria.waitFor(`state.pickArmed === null && !!reqForm.pickup && ${shown("req-sheet")}`, "the form back, a pickup set");
  check(await ria.eval(`document.getElementById("req-error").classList.contains("hidden")`), "picked: the message gone", await text(ria, "req-error"));
  await ria.eval(`(reqForm.pickup = null, loc.liveFix = window.realLiveFix, renderRequestForm(), true)`);
  // (round AA2 review, 2026-12-06) "Still finding where you are" up, then a
  // live reading comes: it goes — it stayed, false, though Send would work
  await ria.eval(`(reqError(t("Still finding where you are — try again in a moment, or tap 📍 and pick it on the map")), true)`);
  await ria.locate({ latitude: HOME.latitude + 0.0002, longitude: HOME.longitude });
  await ria.waitFor(`document.getElementById("req-error").classList.contains("hidden")`, "a live reading: 'Still finding' gone");
  await ria.locate(HOME);
  await ria.eval(`(placeReqPick(${HOME.latitude + 0.03}, ${HOME.longitude + 0.02}), true)`) ;
  await ria.eval(`(state.pickArmed = "dest", placeReqPick(${HOME.latitude + 0.03}, ${HOME.longitude + 0.02}), reqForm.pickup = null, true)`);

  // (round H3 review, 2026-12-05) the keyboard's Go/Return moves on — it
  // submitted the form from the destination, before the note and amount
  step("the keyboard's Go in a field: on to the next — nothing sent; only Send sends");
  await ria.waitFor(shown("req-sheet"), "the form");
  await ria.eval(`(window.__submits = 0, document.getElementById("req-sheet").addEventListener("submit", () => window.__submits++, { capture: true }), document.getElementById("req-dest-text").focus(), true)`);
  await ria.key("Enter");
  check((await ria.eval(`window.__submits`)) === 0 && (await ria.eval(`document.activeElement && document.activeElement.id`)) === "req-note", "Go in Destination: on to the note, nothing sent", await ria.eval(`[window.__submits, document.activeElement && document.activeElement.id]`));
  // (rounds I1/I3, 2026-12-05) Safari sends the Enter that CONFIRMS a
  // Chinese/Japanese/Korean word with isComposing false and keyCode 229
  // (WebKit bug 165004): it's the typing's, not a Go — the field stays
  await ria.eval(`(document.getElementById("req-dest-text").focus(), document.getElementById("req-dest-text").dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", keyCode: 229, bubbles: true, cancelable: true })), true)`);
  check((await ria.eval(`document.activeElement && document.activeElement.id`)) === "req-dest-text", "Safari's confirming Enter: the field stays", await ria.eval(`document.activeElement && document.activeElement.id`));
  await ria.eval(`(document.getElementById("req-amount").focus(), true)`);
  await ria.key("Enter");
  check((await ria.eval(`window.__submits`)) === 0 && (await ria.eval(`document.activeElement && document.activeElement.id`)) !== "req-amount", "Go in Amount (the last): the keyboard closes, nothing sent", await ria.eval(`[window.__submits, document.activeElement && document.activeElement.id]`));

  step("sent with an address, a note and 10: the request goes");
  await ria.eval(`(() => {
    document.getElementById("req-pickup-text").value = "12 Elm St, side door";
    document.getElementById("req-note").value = "2 bags";
    // (an Arabic keyboard's digits: ١٠ is 10 — review round 1)
    document.getElementById("req-amount").value = "١٠";
    return true;
  })()`);
  await ria.click("req-send");
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "requested");
  check(!(await ria.eval(shown("req-sheet"))), "the form closed");

  step("Dan, before accepting: the length, the amount, the note — no address anywhere");
  await dan.waitFor(`realPeersById.has(${riaId}) && realPeersById.get(${riaId}).pending`, "Dan has the request");
  await dan.eval(`openChat(realPeersById.get(${riaId})), true`);
  await dan.waitFor(`!!document.querySelector("#chat-messages .req-details")`, "the details under the request");
  // (review round 4) a pickup is a place — no "· 20 min ago" under her name.
  // (owner, 2026-12-06, round AA4: "where she was" too, while it waits —
  // his number is to the pickup; her own block, with its age, kept for after)
  check(await dan.eval(`realPeersById.get(${riaId}).shared.place === true`), "where she was: the pickup, a place while it waits");
  const picked = await dan.eval(`(() => {
    const p = {};
    rememberPickup(p, { pickup_spot: "892a1072c63ffff" }, { spot: "892a1072c67ffff", age_ms: 5000 });
    const a = p.shared.place;
    rememberPickup(p, { pickup_spot: "892a1072c67ffff" }, { spot: "892a1072c67ffff", age_ms: 5000 });
    return [a, p.shared.place, p.shared.own && p.shared.own.ageAtRx];
  })()`);
  check(JSON.stringify(picked) === JSON.stringify([true, true, 5000]), "picked or where she was: a place; her own block kept with its age", picked);
  const before = await dan.eval(`document.querySelector("#chat-messages .req-details").textContent`);
  check(before.includes("to the destination") && before.includes("$10.00") && before.includes("2 bags"), "length, amount, note", before);
  const page = await dan.eval(`document.body.innerText + JSON.stringify(realPeersById.get(${riaId}).reqDetails)`);
  // (owner, 2026-12-04: the typed addresses before accepting — written for him; never an exact point)
  check(before.includes("12 Elm St, side door") && before.includes("Riverside Mall"), "both addresses shown", before);
  check(!(await dan.eval(`JSON.stringify(realPeersById.get(${riaId}).reqDetails)`)).includes("lat"), "no exact point before accepting");
  // a tap on an address copies it
  await dan.eval(`(window.__realCopy = copyText, true)`);
  await dan.eval(`(window.copyText = (t) => (window.__copied = t), true)`);
  await dan.eval(`(copyText = (t) => (window.__copied = t), document.querySelector("#chat-messages .req-details .trip-copy").click(), true)`);
  check((await dan.eval(`window.__copied`)) === "12 Elm St, side door", "the pickup address copied", await dan.eval(`window.__copied`));
  // (round SU review) the address's tap is its own too: the bubble's Copy shut
  check(!(await dan.eval(`!!document.querySelector("#chat-messages .msg-copy")`)), "the address's tap: the bubble's own Copy not opened");
  // (owner, 2026-12-09 — the standard: a copy control in sight beside the
  // text; the chat's own "Copy" chip) each address with its "Copy" chip
  const copyChips = await dan.eval(`[...document.querySelectorAll("#chat-messages .req-details .copy-chip")].map((c) => { c.scrollIntoView({ block: "nearest" }); const r = c.getBoundingClientRect(); const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return { text: c.textContent, seen: r.width > 0 && r.height > 0 && (top === c || c.contains(top)) && r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight && c.checkVisibility({ opacityProperty: true, visibilityProperty: true }) && document.getElementById("toast").classList.contains("hidden"), after: !!c.previousElementSibling && c.previousElementSibling.classList.contains("trip-copy") }; })`);
  check(copyChips.length === 2 && copyChips.every((c) => c.text === "Copy" && c.seen && c.after), "each typed address: a 'Copy' chip in sight beside it", copyChips);
  // (the look scrolled the chat: back at its newest — round SW review)
  await dan.eval(`(() => { const b = document.getElementById("chat-messages"); b.scrollTop = b.scrollHeight; return true; })()`);
  // (round SU review) another message's floating Copy, open: a copy of an
  // address closes it — it stayed up beside its message
  await dan.eval(`(receiveMsg(state.chatPeer, "see you soon (journey)"), true)`);
  await dan.waitFor(`[...document.querySelectorAll("#chat-messages .msg")].some((d) => d.textContent.includes("see you soon (journey)"))`, "Dan: a message to tap");
  await dan.eval(`(() => { const m = [...document.querySelectorAll("#chat-messages .msg")].find((d) => d.textContent.includes("see you soon (journey)")); m.click(); return true; })()`);
  check(await dan.eval(`!!document.querySelector("#chat-messages .msg-copy")`), "(another message's Copy open)");
  await dan.eval(`(document.querySelectorAll("#chat-messages .req-details .copy-chip")[1].click(), true)`);
  check((await dan.eval(`window.__copied`)) === "Riverside Mall", "its chip copies the destination", await dan.eval(`window.__copied`));
  check(!(await dan.eval(`!!document.querySelector("#chat-messages .msg-copy")`)), "an address copied: another message's open Copy closed");
  // (round ST/SV review) the chip's own tap, no other Copy open: the
  // bubble's floating "Copy" (the whole line) stays shut
  await dan.eval(`(msgCopy.close(), document.querySelectorAll("#chat-messages .req-details .copy-chip")[0].click(), true)`);
  check(!(await dan.eval(`!!document.querySelector("#chat-messages .msg-copy")`)), "the chip's tap: the bubble's own Copy not opened");
  // (round SV review) the REAL copy — the clipboard recording what's
  // written — by a REAL Enter (the browser's own key): on the address, then
  // on its chip; the bubble took the key before (its preventDefault)
  await dan.eval(`(copyText = window.__realCopy, window.copyText = window.__realCopy, window.__clip = [], navigator.clipboard.writeText = (t) => (window.__clip.push(t), setTimeout(() => (window.__said = window.__said || []).push(document.activeElement && document.activeElement.textContent), 0), Promise.resolve()), true)`);
  await dan.eval(`(document.querySelectorAll("#chat-messages .req-details .trip-copy")[0].focus(), true)`);
  await dan.key("Enter");
  await dan.eval(`(document.querySelectorAll("#chat-messages .req-details .copy-chip")[1].focus(), true)`);
  await dan.key("Enter");
  // (the chip's "Copied ✓" read in the same look: it goes back in 1.2 s —
  // round SW review)
  // (its "Copied ✓" recorded the moment it copied — it goes back in 1.2 s,
  // a busy run's checks could come later: round SX review)
  await dan.waitFor(`window.__clip.length >= 2 && (window.__said || []).length >= 2`, "both copied by Enter", 3000);
  const keyed = await dan.eval(`({ clip: window.__clip, said: window.__said, open: !!document.querySelector("#chat-messages .msg-copy") })`);
  check(keyed.clip[0] === "12 Elm St, side door" && keyed.clip[1] === "Riverside Mall" && !keyed.open, "Enter on the address and on its chip: each copied, the bubble's own Copy not opened", keyed);
  check(keyed.said[1] === "Copied ✓", "the chip: 'Copied ✓'", keyed.said);
  await dan.waitFor(`document.querySelectorAll("#chat-messages .req-details .copy-chip")[1].textContent === "Copy"`, "the chip: 'Copy' again", 3000);

  // (round BF3/BF4 review, 2026-12-07) a Decline that never reached the
  // server said "Request declined" — and, requests no longer running out,
  // Ria waited on: offline, refused or unanswered, it isn't pretended
  step("Decline refused by the server ('slow down'): said so, and the state asked again — not 'declined'");
  await dan.eval(`(() => {
    const real = userChannel.push.bind(userChannel), realSoft = softReload;
    window.__soft = 0;
    window.softReload = () => window.__soft++;
    userChannel.push = (ev, payload) => {
      if (ev !== "decline_request") return real(ev, payload);
      userChannel.push = real;
      const r = { receive: (kind, cb) => (kind === "error" && setTimeout(() => cb({ reason: "rate_limited" }), 0), r) };
      return r;
    };
    window.__restoreSoft = () => (window.softReload = realSoft);
    return true;
  })()`);
  await dan.click("btn-decline");
  await bannerIs(dan, "⏳ Slow down a sec", "refused: said so");
  check((await dan.eval(`window.__soft`)) === 1, "the state asked again", await dan.eval(`window.__soft`));
  await dan.eval(`(window.__restoreSoft(), realPeersById.get(${riaId}).pending = true, refreshControls(), true)`);
  check(await ria.eval(`!!state.ride && state.ride.status === "requested"`), "Ria's request still open");

  // (round BG review, 2026-12-07 — all four) the server's ok said nothing
  // about whether it WAS declined: gone already (her cancel, a ride started
  // from his Accept, a newer request of hers) still read "Request declined"
  step("Decline the server found nothing to decline ('done: false'): no 'Request declined'");
  await dan.eval(`(() => {
    const real = userChannel.push.bind(userChannel);
    window.__said = [];
    window.__realBanner = transientBanner;
    window.transientBanner = (x) => window.__said.push(String(x));
    userChannel.push = (ev, payload) => {
      if (ev !== "decline_request") return real(ev, payload);
      userChannel.push = real;
      const r = { receive: (kind, cb) => (kind === "ok" && setTimeout(() => cb({ done: false }), 0), r) };
      return r;
    };
    return true;
  })()`);
  await dan.click("btn-decline");
  await new Promise((r) => setTimeout(r, 300));
  const saidNothing = await dan.eval(`window.__said`);
  check(!saidNothing.includes("Request declined"), "nothing declined: not said", saidNothing);
  await dan.eval(`(window.transientBanner = window.__realBanner, realPeersById.get(${riaId}).pending = true, refreshControls(), true)`);

  step("Decline unanswered (timeout): the request back on his screen while the state is asked again");
  await dan.eval(`(() => {
    const real = userChannel.push.bind(userChannel), realSoft = softReload;
    window.__soft = 0;
    window.softReload = () => window.__soft++;
    userChannel.push = (ev, payload) => {
      if (ev !== "decline_request") return real(ev, payload);
      userChannel.push = real;
      const r = { receive: (kind, cb) => (kind === "timeout" && setTimeout(cb, 0), r) };
      return r;
    };
    window.__restoreSoft = () => (window.softReload = realSoft);
    return true;
  })()`);
  await dan.click("btn-decline");
  await dan.waitFor(`window.__soft === 1`, "the state asked again");
  check(await dan.eval(`realPeersById.get(${riaId}).pending === true && !document.getElementById("btn-decline").classList.contains("hidden")`), "the request back on his screen meanwhile");
  await dan.eval(`(window.__restoreSoft(), true)`);

  step("an Accept on its way: no Decline beside it");
  await dan.eval(`(rideActionInFlight = "Accepting…", refreshControls(), true)`);
  check(await dan.eval(`document.getElementById("btn-decline").classList.contains("hidden")`), "Decline hidden while accepting");
  await dan.eval(`(rideActionInFlight = null, refreshControls(), true)`);
  check(!(await dan.eval(`document.getElementById("btn-decline").classList.contains("hidden")`)), "back after");

  step("Decline with no connection: 'Can't reach' — the request stays");
  await dropAndWait(dan);
  await dan.click("btn-decline");
  await bannerIs(dan, "Can't reach Hood Ride — try again", "offline: said so");
  check(!(await dan.eval(`document.getElementById("btn-decline").classList.contains("hidden")`)), "Decline still there");
  await restoreAndWait(dan);
  await dan.waitFor(`!document.getElementById("btn-decline").classList.contains("hidden")`, "the request still there after the reconnect");

  step("asked again after a decline: only the newest request line has details");
  await dan.click("btn-decline");
  await bannerIs(dan, "Request declined", "the server said so");
  await ria.waitFor(`!state.ride`, "Ria: declined");
  await ria.eval(`(closeChat(), true)`);
  await openChatWith(ria, danId);
  // (review round 4) opening the form asks for a fresh reading — a tap
  await ria.eval(`(window.__checks = 0, window.__realCheck = loc.requestCheck, loc.requestCheck = () => (window.__checks++, window.__realCheck()), true)`);
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form");
  check((await ria.eval(`window.__checks`)) === 1, "a fresh reading asked for", await ria.eval(`window.__checks`));
  await ria.eval(`(loc.requestCheck = window.__realCheck, true)`);
  await ria.eval(`(state.pickArmed = "dest", placeReqPick(${HOME.latitude + 0.03}, ${HOME.longitude + 0.02}), document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-pickup-text").value = "12 Elm St, side door", document.getElementById("req-amount").value = "10", document.getElementById("req-note").value = "2 bags", true)`);
  // (review round 3, 2026-12-04) refused — too soon after the decline:
  // what was typed is still there for the next try
  await ria.click("req-send");
  await ria.waitFor(`!rideActionInFlight && !state.ride`, "refused");
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form again");
  const kept = await ria.eval(`[document.getElementById("req-dest-text").value, document.getElementById("req-pickup-text").value, document.getElementById("req-note").value, document.getElementById("req-amount").value, !!(reqForm && reqForm.dest)]`);
  check(JSON.stringify(kept) === JSON.stringify(["Riverside Mall", "12 Elm St, side door", "2 bags", "10", true]), "everything typed kept", kept);
  await server("cooldown_over");
  await ria.click("req-send");
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "requested again");
  await dan.waitFor(`realPeersById.get(${riaId}).pending`, "Dan has it");
  await dan.eval(`(closeChat(), openChat(realPeersById.get(${riaId})), true)`);
  await dan.waitFor(`document.querySelectorAll("#chat-messages .msg").length >= 2`, "the chat drawn");
  const notes = await dan.eval(`[...document.querySelectorAll("#chat-messages .msg")].filter((b) => b.textContent.startsWith("📩")).map((b) => !!b.querySelector(".req-details"))`);
  check(notes.length === 2 && !notes[0] && notes[1], "the old line without, the new one with", notes);

  // (review round 3, 2026-12-04) shared an hour ago, Dan reloads: the
  // block where she was is an hour old — not shown as just now
  step("Dan reloads: her block where she was keeps its real age");
  await server(`age_spot ${riaId}`);
  await dan.reload();
  await dan.waitFor(`realPeersById.has(${riaId}) && realPeersById.get(${riaId}).pending && !!realPeersById.get(${riaId}).shared`, "the request back");
  // (owner, 2026-12-06, round AA4: while the request waits his number is to
  // its pickup, a place with no age — her own block, kept for after it,
  // keeps its real age)
  const age = await dan.eval(`JSON.stringify({ place: realPeersById.get(${riaId}).shared.place, own: realPeersById.get(${riaId}).shared.own && realPeersById.get(${riaId}).shared.own.ageAtRx })`);
  check(JSON.parse(age).place === true && JSON.parse(age).own >= 3_600_000, "the pickup a place; her own block an hour old", age);
  await dan.eval(`(openChat(realPeersById.get(${riaId})), true)`);

  // (review round 4, 2026-12-04) asked a third time, from a place she
  // PICKED: a place for Dan (no age) — and on Accept, the 📍 meeting pin
  step("cancelled, asked again from a place she picked: a place for Dan, then the meeting pin");
  // (round AH4 review, 2026-12-06) her Cancel done on the server, its answer
  // slow — the push timed out and the reload found the request gone: taken
  // as "ended while away", her trip went with it. Her own Cancel keeps it,
  // fast or slow
  check(await ria.eval(`draftKept()`), "(her trip kept since Send)");
  await ria.eval(`(() => {
    const push = userChannel.push.bind(userChannel);
    window.__origPushCx = push;
    userChannel.push = (ev, ...a) => {
      const p = push(ev, ...a);
      if (ev !== "cancel_request") return p;
      const real = p.receive.bind(p);
      p.receive = (status, cb) => (status === "timeout" ? ((window.__cxTimeout = cb), p) : real(status, () => {}));
      return p;
    };
    return true;
  })()`);
  await ria.eval(`(endRide(), true)`);
  await dan.waitFor(`!realPeersById.get(${riaId}).pending`, "Dan: withdrawn");
  await ria.eval(`(userChannel.push = window.__origPushCx, window.__cxTimeout(), true)`);
  await ria.waitFor(`!state.ride`, "cancelled");
  await ria.eval(`new Promise((ok) => setTimeout(() => ok(true), 1500))`);
  check(await ria.eval(`draftKept() && reqDraft.values["req-dest-text"] === "Riverside Mall"`), "her own Cancel, answered slowly: her trip kept", await ria.eval(`JSON.stringify(reqDraft)`));
  await server("cooldown_over");
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form (from what was sent)");
  await ria.eval(`(state.pickArmed = "pickup", placeReqPick(${HOME.latitude + 0.002}, ${HOME.longitude + 0.002}), true)`);
  // (round T4 review, 2026-12-05) the server's "sent" comes a moment later
  // — a message from someone else up meanwhile keeps its time: the reply
  // put "⏳ Waiting for the driver…" over it at once
  await ria.eval(`(() => {
    const push = userChannel.push.bind(userChannel);
    window.__origPushRD = push;
    userChannel.push = (ev, ...a) => {
      const p = push(ev, ...a);
      if (ev !== "request_ride") return p;
      const real = p.receive.bind(p);
      p.receive = (status, cb) => (status === "ok" ? real("ok", (r) => (window.__sentHeld = () => cb(r))) : real(status, cb));
      return p;
    };
    return true;
  })()`);
  await ria.click("req-send");
  await ria.waitFor(`!!window.__sentHeld`, "the server's 'sent' (held)");
  await ria.eval(`(receiveMsg(ensurePeer({ id: 999000777, name: "Zed" }), "free at 5?"), true)`);
  await ria.eval(`(window.__sentHeld(), userChannel.push = window.__origPushRD, true)`);
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "requested a third time");
  check((await ria.banner()).includes("free at 5?"), "Zed's message kept its time over the 'sent' reply", await ria.banner());
  // (once failed in a full run at "Dan has it", 2026-12-05 — Ria's side
  // then: printed if it does again)
  try {
    await dan.waitFor(`realPeersById.get(${riaId}).pending`, "Dan has it (third)");
  } catch (e) {
    console.log("Ria then:", await ria.eval(`JSON.stringify({ ride: state.ride && state.ride.status, banner: document.getElementById("banner").textContent, live: liveNow() })`));
    throw e;
  }
  await dan.waitFor(`realPeersById.get(${riaId}).pending`, "Dan has it");
  check(await dan.eval(`realPeersById.get(${riaId}).shared.place === true`), "the place she picked: a place (no age)");
  // (round R4 review, 2026-12-05) she writes while it waits: the distance
  // still measures to the place she picked — her message's block went over
  // it (a reload put it back: two distances for one request)
  await ria.eval(`(userChannel.push("send_msg", { to: ${danId}, text: "actually we're 3", spot: "892a1072c67ffff", cid: newMessageId() }), true)`);
  await dan.waitFor(`[...(chats.get(realPeersById.get(${riaId})) || { msgs: [] }).msgs].some((m) => m.text === "actually we're 3")`, "Dan: her message");
  check(await dan.eval(`realPeersById.get(${riaId}).shared.place === true`), "her message: the distance still to the place she picked", await dan.eval(`JSON.stringify(realPeersById.get(${riaId}).shared)`));
  // (review round 5, 2026-12-04) once a request ends, the place she picked
  // is no longer where to measure to: her own block again, with its age
  const after = await dan.eval(`(() => {
    const p = { id: -7, name: "x", pending: true };
    rememberPickup(p, { pickup_spot: "892a1072c63ffff" }, { spot: "892a1072c67ffff", age_ms: 20 * 60 * 1000 });
    const open = distanceTo(p);
    p.pending = false;
    return [open, distanceTo(p)];
  })()`);
  check(!after[0].includes("ago") && after[1].includes("20 min ago"), "open: the place; ended: her own block, 20 min ago", after);
  // (round AA4 review; owner, 2026-12-06) the pickup IN her own block (the
  // corner store, or "where you are"): while it waits, his number stays to
  // that block — her later message from elsewhere moved it, a reload back
  const sameBlock = await dan.eval(`(() => {
    const p = { id: -9, name: "z", pending: true };
    rememberPickup(p, { pickup_spot: "892a1072c63ffff" }, { spot: "892a1072c63ffff", age_ms: 0 });
    const open = distanceTo(p);
    rememberOwnSpot(p, { spot: "892a1072c67ffff", age_ms: 0 });
    const afterMsg = distanceTo(p);
    const fresh = { id: -10, name: "z2", pending: true };
    rememberPickup(fresh, { pickup_spot: "892a1072c63ffff" }, { spot: "892a1072c67ffff", age_ms: 0 });
    p.pending = false;
    return { open, afterMsg, reload: distanceTo(fresh), ended: distanceTo(p) };
  })()`);
  check(sameBlock.afterMsg === sameBlock.open && sameBlock.reload === sameBlock.open && sameBlock.ended !== sameBlock.open, "a pickup in her own block: his number stays to it as she moves; ended: where she is", sameBlock);
  // (round AB2 review, 2026-12-06) her own block, kept for after: the
  // NEWER of the request's and one he holds — a reload (the request read
  // again after her message's block) put back the older; a request with no
  // block of hers dropped the one he had
  const newer = await dan.eval(`(() => {
    const A = "892a1072c63ffff", B = "892a1072c67ffff", X = "892a1072c6bffff";
    const p = { id: -11, name: "w", pending: true };
    rememberPickup(p, { pickup_spot: X }, { spot: A, age_ms: 10 * 60 * 1000 });
    rememberOwnSpot(p, { spot: B, age_ms: 0 });
    rememberPickup(p, { pickup_spot: X }, { spot: A, age_ms: 10 * 60 * 1000 });
    p.pending = false;
    const afterReload = distanceTo(p);
    const q = { id: -12, name: "v", pending: false };
    rememberShared(q, { spot: B, age_ms: 0 });
    const toB = distanceTo(q);
    q.pending = true;
    rememberPickup(q, { pickup_spot: X }, null);
    q.pending = false;
    return { afterReload, toB, noBlock: distanceTo(q) };
  })()`);
  check(newer.afterReload === newer.toB && newer.noBlock === newer.toB && !newer.toB.includes("ago"), "her own block: the newer kept through a reload, and when the request brings none", newer);
  // (round Z2 review; owner, 2026-12-06) her ✋ on his map, right by him,
  // the pickup she picked far off: his number is to the pickup — where
  // he'd drive — not her ✋; once the request ends, her ✋ again
  const handUp = await dan.eval(`(() => {
    const p = { id: -8, name: "y", pending: true, pos: { lat: loc.best.lat, lng: loc.best.lng } };
    realEntries.set(-8, { type: "hand" });
    try {
      rememberPickup(p, { pickup_spot: "892a1072c63ffff" }, { spot: "892a1072c67ffff", age_ms: 0 });
      const pickup = HoodDistance.label(loc.best, { lat: p.shared.lat, lng: p.shared.lng, ageMs: null }, metersBetween, UNIT);
      const hand = HoodDistance.label(loc.best, { lat: p.pos.lat, lng: p.pos.lng, ageMs: null }, metersBetween, UNIT);
      const open = distanceTo(p);
      p.pending = false;
      return { online: state.mode === "driver" && state.online, pickup, hand, open, ended: distanceTo(p) };
    } finally { realEntries.delete(-8); }
  })()`);
  check(handUp.online && handUp.pickup !== handUp.hand && handUp.open === handUp.pickup && handUp.ended === handUp.hand, "her ✋ on his map: the number to her picked pickup; ended: to her ✋", handUp);
  await dan.eval(`(closeChat(), openChat(realPeersById.get(${riaId})), true)`);
  // (round AA2 review, 2026-12-06) the chat's distance follows the request
  // at once — the pickup while it waits, her own block once it ends: it
  // waited for the 30 s tick (a request's start or end changes the target)
  await dan.waitFor(`state.chatPeer === realPeersById.get(${riaId}) && !document.getElementById("chat").classList.contains("hidden")`, "her chat open");
  const follows = await dan.eval(`(() => {
    const p = realPeersById.get(${riaId});
    const open = document.getElementById("chat-dist").textContent;
    p.pending = false;
    refreshControls();
    const ended = document.getElementById("chat-dist").textContent;
    const endedWant = distanceTo(p);
    p.pending = true;
    refreshControls();
    return { open, ended, endedWant, back: document.getElementById("chat-dist").textContent };
  })()`);
  check(follows.open !== follows.endedWant && follows.ended === follows.endedWant && follows.back === follows.open, "the chat's distance: the pickup while it waits, her block once it ends — at once", follows);


  step("Dan accepts: the trip in Ria's card — the addresses, a pin to open; after 'I'm here', Navigate to the destination");
  await dan.waitFor(`document.getElementById("btn-ride-action").textContent === "Accept ride"`, "Accept ride");
  // (round C4 review, 2026-12-05) Ria's phone locked as he accepts: the
  // ride comes back with the reconnect — and her draft goes with it, as at
  // a live start ("gone once a ride starts"): it pre-filled her next form
  check(await ria.eval(`!!reqDraft`), "(her draft, kept since Send)");
  await ria.drop();
  await ria.waitFor(`!liveNow()`, "Ria: disconnected");
  // (round M4 review, 2026-12-05) her picked pickup is the 📍 pin the moment
  // the ride starts — it came only with the ride channel's join reply:
  // Navigate and the card's Pickup link missed it meanwhile. Held back 3 s.
  await dan.eval(`(() => { const real = joinRideChannel; window.joinRideChannel = () => setTimeout(() => { window.joinRideChannel = real; real(); }, 3000); return true; })()`);
  await dan.click("btn-ride-action");
  await dan.waitFor(`state.ride && state.ride.status === "connected" && !!state.ride.trip`, "in the ride, with the trip");
  check(await dan.eval(`!!state.pinPos && !!state.ride.peer.pin && Math.abs(state.pinPos.lat - state.ride.trip.pickup.lat) < 1e-9`), "her pickup: the 📍 pin at once, before the ride channel answers", await dan.eval(`JSON.stringify({ pin: state.pinPos, peerPin: state.ride.peer.pin })`));
  await ria.restore();
  await ria.waitFor(`liveNow() && !reloading && state.ride && state.ride.status === "connected"`, "Ria: back, in the ride", 15000);
  check(await ria.eval(`reqDraft === null`), "the draft gone with the ride's start");
  await dan.eval(`(closeChat(), openPeerCard(state.ride.peer), true)`);
  await dan.waitFor(shown("peer-trip"), "the trip in the card");
  const card = await text(dan, "peer-trip");
  check(card.includes("12 Elm St, side door") && card.includes("Riverside Mall") && card.includes("2 bags") && card.includes("$10.00"), "everything as sent", card);
  check((await dan.eval(`document.querySelectorAll("#peer-trip .trip-open").length`)) === 2, "both places she picked open in maps");
  // (owner, 2026-12-09) …and each typed address its "Copy" chip, in sight
  const tripChips = await dan.eval(`[...document.querySelectorAll("#peer-trip .trip-copy")].map((a) => { const c = a.nextElementSibling; if (!c) return false; c.scrollIntoView({ block: "nearest" }); const r = c.getBoundingClientRect(); const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return c.classList.contains("copy-chip") && c.textContent === "Copy" && r.width > 0 && (top === c || c.contains(top)) && r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight && c.checkVisibility({ opacityProperty: true, visibilityProperty: true }) && document.getElementById("toast").classList.contains("hidden"); })`);
  check(tripChips.length === 2 && tripChips.every(Boolean), "the ride's card: a 'Copy' chip beside each address", tripChips);
  // (round ST review) …and its chip copies: the destination's, as typed
  await dan.eval(`(window.__copied = null, window.__keepCopy = copyText, copyText = (t) => (window.__copied = t), document.querySelectorAll("#peer-trip .copy-chip")[1].click(), copyText = window.__keepCopy, true)`);
  check((await dan.eval(`window.__copied`)) === "Riverside Mall", "the ride's card: its chip copies the destination", await dan.eval(`window.__copied`));
  check(await dan.eval(`state.ride.trip.pickup.chosen === true`), "(pickup: picked)");
  // (step 4, owner 2026-12-06) the ride's places in BOTH phones' Trips,
  // as she set them — the words, the pins she picked
  const tripPlaces = (p) => p.eval(`JSON.stringify((() => { const t = myTrips()[0]; return t && [t.pickup, t.dest]; })())`);
  for (const [who, p] of [["Dan", dan], ["Ria", ria]]) {
    await p.waitFor(`myTrips().length > 0 && !!myTrips()[0].dest`, `${who}: the trip kept, with its places`);
    const [pu, de] = JSON.parse(await tripPlaces(p));
    check(pu.text === "12 Elm St, side door" && pu.pin === true && de.text === "Riverside Mall" && de.pin === true && Number.isFinite(de.lat), `${who}'s Trips: pickup and destination as she set them`, [pu, de]);
  }
  // …in the Trips list: each place, its words to copy, "Open in maps"
  await dan.eval(`(closePeerCard(), openTripsSheet(), true)`);
  const row = await dan.eval(`document.querySelector("#trips-list .trip-row").textContent`);
  check(row.includes("12 Elm St, side door") && row.includes("Riverside Mall"), "the Trips row shows both places", row);
  // (owner, 2026-12-07) …and the ride's price as she set it — just the price,
  // as the driver saw it before accepting, on BOTH phones
  for (const [who, p] of [["Dan", dan], ["Ria", ria]]) {
    const price = await p.eval(`myTrips()[0].price`);
    check(price === 10, `${who}'s trip: the price kept`, price);
  }
  const priceLine = await dan.eval(`(document.querySelector("#trips-list .trip-row .trip-price") || {}).textContent || null`);
  check(priceLine === "$10.00", "the Trips row: the price, just the price", priceLine);
  check((await dan.eval(`document.querySelectorAll("#trips-list .trip-row .trip-open").length`)) === 2, "each opens in maps");
  // (round ST review) …and each typed address its "Copy", in Trips too
  const tripsChips = await dan.eval(`[...document.querySelector("#trips-list .trip-row").querySelectorAll(".trip-copy")].map((a) => { const c = a.nextElementSibling; if (!c) return false; c.scrollIntoView({ block: "nearest" }); const r = c.getBoundingClientRect(); const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return c.classList.contains("copy-chip") && c.textContent === "Copy" && r.width > 0 && (top === c || c.contains(top)) && r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight && c.checkVisibility({ opacityProperty: true, visibilityProperty: true }) && document.getElementById("toast").classList.contains("hidden"); })`);
  check(tripsChips.length === 2 && tripsChips.every(Boolean), "Trips: a 'Copy' chip beside each address", tripsChips);
  // (round SU review) …and the first trip's destination chip copies it
  await dan.eval(`(window.__copied = null, window.__keepCopy = copyText, copyText = (t) => (window.__copied = t), document.querySelector("#trips-list .trip-row").querySelectorAll(".copy-chip")[1].click(), copyText = window.__keepCopy, true)`);
  check((await dan.eval(`window.__copied`)) === "Riverside Mall", "Trips: its chip copies the destination", await dan.eval(`window.__copied`));
  // (round AO review, 2026-12-06) no map app chosen yet: the chooser opens
  // OVER Trips — it opened behind it, the tap seemed to do nothing
  const navApp = await dan.eval(`localStorage.getItem("hoodride_navapp")`);
  await dan.eval(`(localStorage.removeItem("hoodride_navapp"), document.querySelector("#trips-list .trip-row .trip-open").click(), true)`);
  await dan.waitFor(shown("nav-sheet"), "the map-app chooser");
  check(await dan.eval(`(() => { const r = document.getElementById("nav-sheet").getBoundingClientRect(); const el = document.elementFromPoint(r.left + r.width / 2, r.top + 20); return !!el && !!el.closest("#nav-sheet"); })()`), "the chooser on top of Trips");
  // (round TG review) a quick double tap on its Cancel: the chooser fades
  // like any sheet, its backdrop taking the second tap — over Trips it
  // vanished at once, the second tap closed Trips under it
  await new Promise((r) => setTimeout(r, 700));
  const navCancelAt = await dan.eval(`(() => { const r = document.getElementById("nav-cancel").getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  const underNav = await dan.eval(`(() => { const s = document.getElementById("nav-sheet"), b = document.getElementById("nav-backdrop"); s.style.visibility = b.style.visibility = "hidden"; const e = document.elementFromPoint(${navCancelAt.x}, ${navCancelAt.y}); s.style.visibility = b.style.visibility = ""; return e && e.closest("#trips-sheet, #trips-backdrop") ? e.closest("#trips-sheet, #trips-backdrop").id : e && (e.id || e.className); })()`);
  check(underNav === "trips-sheet" || underNav === "trips-backdrop", "under the chooser's Cancel: Trips", underNav);
  // (what each click landed on: the second on the chooser's fading
  // backdrop — else it reached Trips)
  // (each click's real time too: a slow run past the fade shows as that)
  await dan.eval(`(window.__clickedOn = [], window.__clickedAt = [], addEventListener("click", (e) => { if (e.isTrusted) { window.__clickedOn.push(e.target.id || e.target.className); window.__clickedAt.push(performance.now()); } }, true), true)`);
  await dan.fingerTaps([navCancelAt, navCancelAt], { holdMs: 40, gapMs: 50, pauseMs: 0 });
  await new Promise((r) => setTimeout(r, 400));
  const navDbl = await dan.eval(`({ nav: !document.getElementById("nav-sheet").classList.contains("hidden"), trips: !document.getElementById("trips-sheet").classList.contains("hidden"), clicks: window.__clickedOn, realGapMs: window.__clickedAt.length === 2 ? Math.round(window.__clickedAt[1] - window.__clickedAt[0]) : null })`);
  check(!navDbl.nav && navDbl.trips && navDbl.clicks.length === 2 && navDbl.clicks[1] === "nav-backdrop", "a quick double tap on the chooser's Cancel: closed, the second tap on its fading backdrop — Trips under it stays", navDbl);
  await dan.eval(`(${JSON.stringify(navApp)} !== null && localStorage.setItem("hoodride_navapp", ${JSON.stringify(navApp)}), true)`);
  await dan.eval(`(closeTripsSheet(), openPeerCard(state.ride.peer), true)`);
  // the place she picked: the ride's 📍 meeting pin
  await dan.waitFor(`!!state.pinPos && Math.abs(state.pinPos.lat - state.ride.trip.pickup.lat) < 1e-9 && state.ride.peer.pin === state.pinPos`, "her pickup: the 📍 pin");
  // (review round 7, 2026-12-04) she moves the pin: the card's Pickup link
  // goes where Navigate goes — the pin now, not the place first sent
  step("Ria moves the meeting pin: the card's Pickup 'Open in maps' follows it");
  await ria.waitFor(`state.ride && state.ride.status === "connected"`, "Ria: in the ride");
  await ria.eval(`(placePin({ lat: ${HOME.latitude + 0.004}, lng: ${HOME.longitude + 0.004} }), true)`);
  await dan.waitFor(`!!state.pinPos && Math.abs(state.pinPos.lat - ${HOME.latitude + 0.004}) < 1e-9`, "Dan: the pin moved");
  const opened = await dan.eval(`(() => {
    const real = window.openInMaps, got = [];
    window.openInMaps = (p, e) => { e && e.preventDefault(); got.push(p); };
    document.querySelector("#peer-trip .trip-open").click();
    window.openInMaps = real;
    return got[0] || null;
  })()`);
  check(opened && Math.abs(opened.lat - (HOME.latitude + 0.004)) < 1e-9, "to the pin where it is now", opened);
  // (round D3 review, 2026-12-05) the card open while the pin goes and comes
  // back: its Pickup link follows at once — not only on the card's next opening
  const pickupLinks = `[...document.querySelectorAll("#peer-trip .trip-place")].filter((r) => r.textContent.includes("Pickup")).map((r) => r.querySelectorAll(".trip-open").length)[0]`;
  await ria.eval(`(clearPin(), true)`);
  await dan.waitFor(`!state.pinPos`, "Dan: the pin cleared");
  check((await dan.eval(pickupLinks)) === 0, "the pin cleared: no Pickup link", await dan.eval(pickupLinks));
  await ria.eval(`(placePin({ lat: ${HOME.latitude + 0.004}, lng: ${HOME.longitude + 0.004} }), true)`);
  await dan.waitFor(`!!state.pinPos`, "Dan: a pin again");
  check((await dan.eval(pickupLinks)) === 1, "a pin again: the Pickup link back", await dan.eval(pickupLinks));
  // (full review, 2026-12-04) a map tap one world over (near the 180° line
  // MapLibre gives e.g. 180.1): the place in range — not refused, not dropped
  step("a tap one world over: the place and the pin come back in range");
  const wrapped = await ria.eval(`reqPlace(${HOME.latitude}, ${HOME.longitude + 360}).lng`);
  check(Math.abs(wrapped - HOME.longitude) < 1e-9, "the picked place in range", wrapped);
  await ria.eval(`(placePin({ lat: ${HOME.latitude + 0.005}, lng: ${HOME.longitude + 360} }), true)`);
  await dan.waitFor(`!!state.pinPos && Math.abs(state.pinPos.lat - ${HOME.latitude + 0.005}) < 1e-9 && Math.abs(state.pinPos.lng - ${HOME.longitude}) < 1e-9`, "Dan: the pin, in range");
  await dan.eval(`(closePeerCard(), true)`);
  // (owner, 2026-12-10) one button, two places — each said: "to pickup",
  // then "to destination" after I'm here
  check((await dan.eval(`document.getElementById("btn-navigate").textContent.trim()`)) === "Navigate to pickup", "Navigate to pickup, to her", await dan.eval(`document.getElementById("btn-navigate").textContent`));
  // (owner, 2026-12-04) no pin and her exact position not here yet: Navigate
  // opens the map app with the pickup address she typed, as a search
  const navHref = await dan.eval(`(() => {
    const real = HoodRidePos.navTarget, realBanner = transientBanner;
    window.__navSaid = [];
    window.transientBanner = (x) => window.__navSaid.push(String(x));
    HoodRidePos.navTarget = () => null;
    HoodNavLink.choose(localStorage, "google");
    const stop = (e) => e.preventDefault();
    document.addEventListener("click", stop);
    document.getElementById("btn-navigate").click();
    document.removeEventListener("click", stop);
    HoodRidePos.navTarget = real;
    window.transientBanner = realBanner;
    return document.getElementById("btn-navigate").href;
  })()`);
  check(navHref === "https://www.google.com/maps/dir/?api=1&destination=12%20Elm%20St%2C%20side%20door", "a search for her typed pickup", navHref);
  // (owner, 2026-12-04: said so — a search for what she typed, not her)
  const navSaid = await dan.eval(`window.__navSaid`);
  check(navSaid.includes("🧭 Searching the address BT-Ria typed"), "said: a search for her address", navSaid);
  // (owner, 2026-12-07, round AX4) a "Current location" pickup — where she
  // was at Send, given him on Accept: no pin, no live position yet (her
  // phone locked) → there, said so; before her typed words. An older app's
  // block middle (live: false) → still the search
  const sentNav = await dan.eval(`(() => {
    const real = HoodRidePos.navTarget, realBanner = transientBanner, was = state.ride.trip.pickup;
    const at = { lat: ${HOME.latitude + 0.0007}, lng: ${HOME.longitude - 0.0004} };
    const go = (pickup) => {
      state.ride.trip.pickup = pickup;
      window.__navSaid = [];
      const stop = (e) => e.preventDefault();
      document.addEventListener("click", stop);
      document.getElementById("btn-navigate").click();
      document.removeEventListener("click", stop);
      return { href: document.getElementById("btn-navigate").href, said: window.__navSaid };
    };
    window.transientBanner = (x) => window.__navSaid.push(String(x));
    HoodRidePos.navTarget = () => null;
    const live = go({ ...at, chosen: false, live: true });
    const older = go({ ...at, chosen: false, live: false });
    HoodRidePos.navTarget = real;
    window.transientBanner = realBanner;
    state.ride.trip.pickup = was;
    return { live, older, want: HoodNavLink.href(at, "google", navigator.userAgent) };
  })()`);
  check(sentNav.live.href === sentNav.want, "Current location: where she was at Send", sentNav);
  check(sentNav.live.said.includes("🧭 Where BT-Ria was when they sent the request"), "said so", sentNav.live.said);
  check(sentNav.older.href === navHref, "an older app's block middle: the search, as before", sentNav.older);
  // (round R2 review, 2026-12-05) the "arrived" line's timer (60 s; 0.7 s
  // here) is a background redraw: a message up stays its time — it cut
  // "💬 Dan: I'm outside" after a moment, her chat closed on the ride map
  await ria.eval(`(HoodRidePos.ARRIVED_SHOW_MS = 700, true)`);
  await dan.click("btn-arrived");
  await dan.waitFor(`state.ride.status === "arrived"`, "arrived");
  await ria.waitFor(`state.ride && state.ride.status === "arrived"`, "Ria: arrived");
  // (her chat closed: the ride map — the banner is her only view of it)
  await ria.eval(`(closeChat(), true)`);
  await ria.eval(`(receiveMsg(state.ride.peer, "outside, blue Civic"), true)`);
  await ria.eval(`new Promise((done) => setTimeout(() => done(true), 1200))`);
  check((await ria.banner()).includes("outside, blue Civic"), "Ria: his message kept its time past the arrived timer", await ria.banner());
  await dan.waitFor(`${shown("btn-navigate")} && document.getElementById("btn-navigate").textContent.includes("Navigate to destination")`, "Navigate to destination");
  const dest = await dan.eval(`destTarget(state.ride.trip)`);
  check(Math.abs(dest.lat - (HOME.latitude + 0.03)) < 1e-9, "to the destination's pin", dest);
  // (review round 2, 2026-12-04) her position going stale in the car — the
  // destination isn't where she was: no "last seen there"
  const banners = await dan.eval(`(() => {
    const realAge = partnerAgeMs, realBanner = transientBanner, said = [], pin = state.ride.peer.pin;
    // (no pin: the case where it would be her position)
    state.ride.peer.pin = null;
    window.partnerAgeMs = () => 6 * 60 * 1000;
    window.transientBanner = (x) => said.push(String(x));
    const stop = (e) => e.preventDefault();
    document.addEventListener("click", stop);
    document.getElementById("btn-navigate").click();
    document.removeEventListener("click", stop);
    window.partnerAgeMs = realAge;
    state.ride.peer.pin = pin;
    window.transientBanner = realBanner;
    return said;
  })()`);
  check(!banners.some((b) => b.includes("last seen")), "no 'last seen there' on the way to the destination", banners);

  // (round H3 review, 2026-12-05) the ride ends with her card open on Dan's
  // phone: its trip goes with the ride — a dead "Open in maps" stayed
  // (round N4 review, 2026-12-05) …on HER phone too: the driver going
  // offline closed only his overlays — the rider's card of him kept the
  // trip, its Pickup link dead. The driver ends it here.
  step("the ride ends with each one's card of the other open: the trip leaves both");
  await dan.eval(`(openPeerCard(state.ride.peer), true)`);
  await dan.waitFor(shown("peer-trip"), "the trip in her card");
  await ria.eval(`(openPeerCard(state.ride.peer), true)`);
  await ria.waitFor(shown("peer-trip"), "the trip in his card");
  await dan.click("btn-endride");
  await dan.waitFor(`!state.ride`, "Dan: the ride over");
  await ria.waitFor(`!state.ride`, "Ria: the ride over");
  // (round Q4 review, 2026-12-05) "Ride ended" seen on both phones — the
  // cleanup put the situation line up the same moment: the ride vanished
  // without a word
  check((await ria.banner()).includes("Ride ended"), "Ria: 'Ride ended' shown", await ria.banner());
  check((await dan.banner()).includes("Ride ended"), "Dan: 'Ride ended' shown", await dan.banner());
  check(await dan.eval(`!${shown("peer-card")} || !${shown("peer-trip")}`), "no ended trip left on her card", await dan.eval(`[${shown("peer-card")}, ${shown("peer-trip")}]`));
  check(await ria.eval(`!${shown("peer-card")} || !${shown("peer-trip")}`), "no ended trip left on his card", await ria.eval(`[${shown("peer-card")}, ${shown("peer-trip")}]`));

  // (step 4, owner 2026-12-06) her next request: her places as chips — one
  // tap sets the words AND the pin as she set them; Dan (he drove) has none
  step("her next request: recent places — a tap puts back the words and the pin");
  const tripDest = JSON.parse(await ria.eval(`JSON.stringify(myTrips()[0].dest)`));
  await ria.eval(`(openRequestForm(realPeersById.get(${danId})), true)`);
  await ria.waitFor(shown("req-sheet"), "the form");
  const chips = await ria.eval(`[...document.querySelectorAll("#req-dest-recent .req-chip")].map((c) => c.textContent)`);
  check(chips.includes("Riverside Mall") && chips.includes("12 Elm St, side door"), "her places offered", chips);
  await ria.eval(`([...document.querySelectorAll("#req-dest-recent .req-chip")].find((c) => c.textContent === "Riverside Mall").click(), true)`);
  check(await ria.eval(`document.getElementById("req-dest-text").value === "Riverside Mall" && !!reqForm.dest && Math.abs(reqForm.dest.lat - ${tripDest.lat}) < 1e-9 && Math.abs(reqForm.dest.lng - ${tripDest.lng}) < 1e-9 && !!reqMarkers.dest`), "the words and the pin, as she set them", await ria.eval(`JSON.stringify(reqForm.dest)`));
  // (round AO review, 2026-12-06) a place she only PINNED (no words): its
  // chip puts back the pin AND no words — the words typed before stayed,
  // the driver read one place and was sent to another
  await ria.eval(`(HoodTripStore.update(localStorage, ${riaId}, "old-ride", { role: "rider", peer: ${danId}, dest: { text: "", lat: ${HOME.latitude + 0.05}, lng: ${HOME.longitude}, pin: true } }, 1000), true)`);
  // (round AP2 review, owner 2026-12-07) …offered under Pickup only: a
  // destination needs words — under Destination its tap emptied hers, and
  // Send said "Type where you're going"
  await ria.eval(`(renderRecentPlaces(), document.getElementById("req-pickup-text").value = "Main St", true)`);
  check(!(await ria.eval(`[...document.querySelectorAll("#req-dest-recent .req-chip")].some((c) => c.textContent.startsWith("📍"))`)), "a pinned place with no words: not offered as a destination", await ria.eval(`[...document.querySelectorAll("#req-dest-recent .req-chip")].map((c) => c.textContent)`));
  await ria.eval(`([...document.querySelectorAll("#req-pickup-recent .req-chip")].find((c) => c.textContent.startsWith("📍")).click(), true)`);
  check(await ria.eval(`document.getElementById("req-pickup-text").value === "" && !!reqForm.pickup && Math.abs(reqForm.pickup.lat - ${HOME.latitude + 0.05}) < 1e-9`), "a pinned place: its pin, and no words left over", await ria.eval(`JSON.stringify({ words: document.getElementById("req-pickup-text").value, pickup: reqForm.pickup })`));
  // (step 4 layout pass, 2026-12-06) a long place's chip: its START shows,
  // cut with "…" — it was cut at both ends, the first words gone
  await ria.eval(`(HoodTripStore.update(localStorage, ${riaId}, "long-ride", { role: "rider", peer: ${danId}, dest: { text: "Laundromat on Third Street, back entrance next to the little park", lat: null, lng: null, pin: false } }, 2000), renderRecentPlaces(), true)`);
  const chipStart = await ria.eval(`(() => { const c = [...document.querySelectorAll("#req-dest-recent .req-chip")].find((x) => x.textContent.startsWith("Laundromat")); const r = document.createRange(); r.setStart(c.firstChild, 0); r.setEnd(c.firstChild, 1); return { first: Math.round(r.getBoundingClientRect().left), box: Math.round(c.getBoundingClientRect().left) }; })()`);
  check(chipStart.first >= chipStart.box, "a long chip: its first words in sight", chipStart);
  await ria.eval(`(closeRequestForm(), reqDraft = null, true)`);
  check(await dan.eval(`HoodTripStore.recentPlaces(myTrips()).length === 0`), "Dan drove: no places offered to him");

  // (round R4 review, 2026-12-05) a request her phone knew of, gone when it
  // wakes — a whole ride may have been, none of it seen: the form she sent
  // him doesn't come back pre-filled with that trip
  step("a request gone while her phone was away: the form she sent him starts fresh");
  await ria.eval(`(() => { const dan = realPeersById.get(${danId}); reqDraft = { pickup: null, dest: null, values: { "req-pickup-text": "", "req-dest-text": "Old trip", "req-note": "", "req-amount": "" } }; state.ride = { peer: dan, status: "requested" }; return true; })()`);
  await ria.eval(`(softReload(), true)`);
  await ria.waitFor(`!state.ride && !reloading`, "Ria: woken, the request gone");
  check(await ria.eval(`reqDraft === null`), "the form she sent him: gone with the request", await ria.eval(`JSON.stringify(reqDraft)`));
  // (round S4 review, 2026-12-05) a Send whose answer never came (a timeout:
  // the server may never have had it) — the reload finds nothing: what she
  // typed is KEPT, never silently thrown away
  await ria.eval(`(() => { const dan = realPeersById.get(${danId}); reqDraft = { pickup: null, dest: null, values: { "req-pickup-text": "", "req-dest-text": "Typed, unanswered", "req-note": "", "req-amount": "" } }; state.ride = null; askingPeer = dan; return true; })()`);
  await ria.eval(`(softReload(), true)`);
  await ria.waitFor(`!reloading`, "Ria: re-read");
  check(await ria.eval(`!!reqDraft && reqDraft.values["req-dest-text"] === "Typed, unanswered"`), "a send never answered: what she typed kept", await ria.eval(`JSON.stringify(reqDraft)`));
  // (round S4 review) …and a request the re-read finds OPEN closes a form
  // opened meanwhile — its Send would do nothing, with no word
  await ria.eval(`(openChat(realPeersById.get(${danId})), true)`);
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form");
  await ria.eval(`(() => { const real = HoodRehydrate.freshState; HoodRehydrate.freshState = async (o) => { const st = await real(o); HoodRehydrate.freshState = real; return Object.assign({}, st, { open_request: { driver: { id: ${danId}, name: "BT-Dan" } } }); }; return true; })()`);
  await ria.eval(`(softReload(), true)`);
  await ria.waitFor(`!reloading`, "Ria: re-read (a request open)");
  check(await ria.eval(`!${shown("req-sheet")}`), "a request found open: the form closed");
  await ria.eval(`(state.ride = null, refreshControls(), true)`);

  step("the demo: the same form; the pretend driver's ride carries the trip");
  const vic = await browser.visitor("BT-ReqDemo");
  vic.formByHand = true;
  await vic.goto(`${BASE}/?demo`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1`, "the demo", 15000);
  await vic.eval(`(openPeerCard(drivers[0]), true)`);
  await vic.click("btn-msg");
  await vic.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", true)`);
  await vic.click("req-send");
  await vic.waitFor(`state.ride && state.ride.status === "connected"`, "the pretend ride", 10000);
  // (round Q4 review, 2026-12-05) the pretend driver's first message shows
  // as a banner (the situation line replaced it at once) — and a message
  // stays its time, not cut by the 1.5 s tick
  check((await vic.banner()).includes("accepted! omw"), "demo: 'accepted! omw 🚗' shown", await vic.banner());
  await vic.eval(`(receiveMsg(state.ride.peer, "two minutes away"), true)`);
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 2000))`);
  check((await vic.banner()).includes("two minutes away"), "demo: a driver's message still up after 2 s", await vic.banner());
  check((await vic.eval(`state.ride.trip && state.ride.trip.dest_text`)) === "Riverside Mall", "the trip with it");
  // (owner (b), later list #22, 2026-12-08) with a pickup pin, the banner's
  // distance is the driver's to the PIN — said so; her chat header says
  // his distance to her: two "away"s, two numbers, nothing said why
  const lines22 = await vic.eval(`(() => {
    const none = contextBanner();
    placePin({ lat: state.me.lat + 0.004, lng: state.me.lng });
    const pinned = contextBanner();
    return { none, pinned };
  })()`);
  check(/ away$|· nearby$/.test(lines22.none) && /· (\d+(\.\d+)? (mi|ft|km|m) from the pickup|near the pickup)$/.test(lines22.pinned), "no pin: 'away'; a pin: '… from the pickup'", lines22);

  // (review round 2, 2026-12-04) the demo driver's pretend request: the
  // addresses before accepting, as the real one; her chosen pickup the pin
  step("the demo, as a driver: the pretend request shows its addresses; Accept places her pickup as the 📍 pin");
  const dex = await browser.visitor("BT-ReqDemoDrv");
  await dex.goto(`${BASE}/?demo`);
  await dex.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1 && !!state.me`, "the demo", 15000);
  // (round U2 review, 2026-12-05) a trip typed before driving: a ride as the
  // driver clears it too, as the real app
  await dex.eval(`(reqDraft = { pickup: null, dest: null, values: { "req-pickup-text": "", "req-dest-text": "Old", "req-note": "", "req-amount": "" } }, true)`);
  await dex.click("btn-mode");
  await dex.waitFor(`state.mode === "driver"`, "Drive mode");
  // (rounds U4/V4/W2 review, 2026-12-05) her request comes ALL AT ONCE —
  // waiting only with its line, as the real app's — and her message after
  // its banner has had its time: both seen, one after the other (pending
  // recorded at each banner)
  // (watched from before going online — her ask comes 3 s on: round SL review)
  await dex.eval(`(() => { window.__seen = []; const b = document.getElementById("banner"); new MutationObserver(() => { if (!b.classList.contains("hidden") && b.textContent) window.__seen.push([Math.round(performance.now()), b.textContent.slice(0, 40), [...chats.keys()].some((p) => p.kind === "rider" && p.pending)]); }).observe(b, { childList: true, characterData: true, subtree: true, attributes: true }); return true; })()`);
  // (her first ask: 3 s on, not 14 — watched from before, above; her message keeps its
  // real 6.2 s; the journey was at its time limit, 2026-12-09)
  await dex.eval(`(() => { const st = window.setTimeout; window.__st0 = st; window.setTimeout = (f, ms, ...a) => st(f, ms === 14000 ? 3000 : ms, ...a); return true; })()`);
  await dex.click("btn-online");
  await dex.waitFor(`state.online`, "online");
  // (the phone ask, if it comes: skipped)
  if (await dex.eval(shown("phoneask-sheet"))) await dex.click("phoneask-skip");
  await dex.waitFor(`[...chats.keys()].some((p) => p.kind === "rider" && p.pending && p.reqDetails) && window.__seen.some((s) => s[1].includes("laundromat"))`, "her request, then her message", 40000);
  await dex.eval(`(window.setTimeout = window.__st0, true)`);
  const seen = JSON.parse(await dex.eval(`JSON.stringify(window.__seen)`));
  const reqI = seen.findIndex((s) => s[1].includes("wants a ride"));
  const msgAt = seen.find((s) => s[1].includes("laundromat"));
  check(reqI >= 0 && !!msgAt && msgAt[0] - seen[reqI][0] >= 5000, "her request's banner its time, then her message", seen);
  check(reqI >= 0 && seen.slice(0, reqI).every((s) => s[2] === false), "never waiting before her request (its line) came", seen);
  await dex.eval(`(openChat([...chats.keys()].find((p) => p.kind === "rider" && p.pending)), true)`);
  await dex.waitFor(`!!document.querySelector("#chat-messages .req-details")`, "the details under her line");
  const demoLine = await dex.eval(`document.querySelector("#chat-messages .req-details").textContent`);
  check(demoLine.includes("Laundromat on 3rd") && demoLine.includes("Riverside Mall"), "both addresses before accepting", demoLine);
  // (round V2 review, 2026-12-05) declined, she asks again: a request of
  // its own — its line with the details, as the real app's every request
  // (it came as a bare message: an Accept, no addresses). The demo's 14 s
  // wait shortened here
  await dex.eval(`(() => { const st = window.setTimeout; window.__st = st; window.setTimeout = (f, ms, ...a) => st(f, ms === 14000 ? 50 : ms, ...a); return true; })()`);
  await dex.waitFor(`!document.getElementById("btn-decline").classList.contains("hidden")`, "Decline");
  await dex.click("btn-decline");
  await dex.waitFor(`[...chats.keys()].some((p) => p.kind === "rider" && p.pending)`, "she asks again", 15000);
  await dex.waitFor(`document.querySelectorAll("#chat-messages .req-details").length >= 1 && [...document.querySelectorAll("#chat-messages .msg")].filter((m) => m.textContent.includes("requested a ride")).length >= 2`, "her second request: its own line, with its details", 10000);
  await dex.eval(`(window.setTimeout = window.__st, true)`);
  // (round W2 review, 2026-12-05) declined again, the driver writes to her:
  // her answer and then a request OF ITS OWN — its line — never a bare
  // "waiting" (an Accept, the 📋 count, no line, no time)
  await dex.waitFor(`!document.getElementById("btn-decline").classList.contains("hidden")`, "Decline again");
  await dex.click("btn-decline");
  await dex.waitFor(`![...chats.keys()].some((p) => p.kind === "rider" && p.pending)`, "declined");
  await dex.eval(`(document.getElementById("chat-input").value = "where exactly?", document.getElementById("chat-form").requestSubmit(), true)`);
  await dex.waitFor(`[...chats.keys()].some((p) => p.kind === "rider" && p.pending)`, "she asks after his message", 10000);
  check(await dex.eval(`[...document.querySelectorAll("#chat-messages .msg")].filter((m) => m.textContent.includes("requested a ride")).length >= 3 && [...chats.keys()].some((p) => p.kind === "rider" && p.pending && typeof p.reqAt === "number")`), "asked after his message: its own request line, its time");
  // (rounds X2/X4 review, 2026-12-06) accepted before her later message's
  // 6 s: it never comes — "can you grab me?" after the ride started read
  // backwards. Her message waits on her request still waiting
  await dex.eval(`(window.__asker = [...chats.keys()].find((p) => p.kind === "rider" && p.pending), demoSayLater(__asker, "LATE-ASK"), true)`);
  await dex.click("btn-ride-action");
  await dex.waitFor(`state.ride && state.ride.status === "connected"`, "the pretend ride");
  check((await dex.banner()).includes("sweet, see you soon!"), "demo driver: the rider's 'sweet, see you soon!' shown", await dex.banner());
  check(await dex.eval(`reqDraft === null`), "demo driver: a ride started — the old trip's form gone", await dex.eval(`JSON.stringify(reqDraft)`));
  // (round AF2 review, 2026-12-06) her card with the trip, the phone
  // sideways in a car mount (667×375): the card fits between the top bar
  // and the bottom buttons — its name and distance were above the screen,
  // out of reach (no scrolling); the trip scrolls inside it
  await dex.phone(667, 375);
  await dex.eval(`(closeChat(), openPeerCard(state.ride.peer), true)`);
  await dex.waitFor(`${shown("peer-card")} && ${shown("peer-trip")}`, "her card, with the trip");
  await dex.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const fit = await dex.eval(`(() => {
    const c = document.getElementById("peer-card").getBoundingClientRect();
    const bar = document.querySelector(".topbar").getBoundingClientRect();
    const name = document.getElementById("peer-name").getBoundingClientRect();
    const info = document.querySelector("#peer-card .peer-info");
    return { top: Math.round(c.top), bottom: Math.round(c.bottom), bar: Math.round(bar.bottom), h: innerHeight, nameTop: Math.round(name.top), nameH: Math.round(name.height), scrolls: info.scrollHeight > info.clientHeight };
  })()`);
  // (round AG2 review, 2026-12-06) …and the name a full line: scrolling, the
  // column's lines shrank — the name to 0 px, gone
  check(fit.top >= fit.bar && fit.bottom <= fit.h && fit.nameTop >= fit.top && fit.nameH >= 16 && fit.scrolls, "sideways: her card on screen, its name in sight", fit);
  // (step 4 layout pass, 2026-12-06) a long unbroken address wraps in the
  // card — it ran out sideways, a slice of it in sight
  await dex.eval(`(state.ride.trip.dest_text = "Bundesbahnbeamtenwitwenunterstuetzungskassenverwaltungsgesellschaft", openPeerCard(state.ride.peer), true)`);
  const wide = await dex.eval(`(() => { const i = document.querySelector("#peer-card .peer-info"); return { scroll: i.scrollWidth, client: i.clientWidth }; })()`);
  check(wide.scroll <= wide.client + 1, "a long unbroken address: wrapped in the card, nothing out sideways", wide);
  await dex.eval(`(closePeerCard(), true)`);
  await dex.phone(390, 844);
  await dex.eval(`new Promise((ok) => setTimeout(() => ok(true), 6600))`);
  check(await dex.eval(`!chats.get(window.__asker).msgs.some((m) => m.text === "LATE-ASK")`), "accepted quickly: her later 'grab me' never comes", await dex.eval(`chats.get(window.__asker).msgs.map((m) => m.text).slice(-3)`));
  const demoPin = await dex.eval(`state.pinPos && state.ride.peer.pin === state.pinPos && Math.abs(state.pinPos.lat - state.ride.trip.pickup.lat) < 1e-9`);
  check(demoPin === true, "her chosen pickup: the 📍 pin", await dex.eval(`JSON.stringify(state.pinPos)`));
  // (round M4 review, 2026-12-05) the demo's pin moved: the card's Pickup
  // link follows it, as the real one; the ride over, the pin goes with it
  await dex.eval(`(placePin({ lat: state.pinPos.lat + 0.003, lng: state.pinPos.lng + 0.003 }), true)`);
  check(await dex.eval(`!!state.ride.peer.pin && state.ride.peer.pin.lat === state.pinPos.lat`), "demo: the moved pin is the ride's pickup", await dex.eval(`JSON.stringify({ pin: state.pinPos, peerPin: state.ride.peer.pin })`));
  const demoPeer = await dex.eval(`(window.__demoPeer = state.ride.peer, true)`);
  await dex.eval(`(endRide(), true)`);
  check(await dex.eval(`!state.ride && !window.__demoPeer.pin`), "demo: the ride over, its pin gone from the driver", demoPeer);
  check(ria.errors.length === 0 && dan.errors.length === 0 && vic.errors.length === 0 && dex.errors.length === 0, "no page errors", [ria.errors, dan.errors, vic.errors, dex.errors]);
});
