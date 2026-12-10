// Location blocked while she asks for a ride (later list #13, 2026-12-08;
// split out of requestdetails, 2026-12-09 — that journey had grown to its
// 150 s limit): a pickup PICKED on the map — Send needs no reading; what
// her screen says while she waits; her own ◎ tap answered (late, and
// after an "only approximate"); the location line said once the ride starts.
import { journey, step, check, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;

await journey("requestblocked: location blocked — a picked pickup sends, her screen while waiting, ◎ answered, told at the ride's start", async (browser) => {
  const ria = await browser.person("BT-BlkRia");
  ria.formByHand = true;
  const riaId = await ria.id();
  step("location blocked, a picked pickup: Send goes — and her screen says she's waiting");
  const zed = await browser.person("BT-ReqZed", AWAY);
  await goOnline(zed);
  const zedId = await zed.id();
  await sees(ria, zedId);
  await openChatWith(ria, zedId);
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride (Zed)");
  // (later list #17, 2026-12-08) his card open under the chat, then the
  // form, then picking a place: is the card still up over the map she picks on?
  await ria.eval(`(openPeerCard(realPeersById.get(${zedId})), true)`);
  // (round SL review: the card really open — else "none left" proved nothing)
  check(await ria.eval(shown("peer-card")), "his card open under the chat");
  // (a message: a chat the server has — End chat's own condition, below)
  await ria.eval(`(document.getElementById("chat-input").value = "at the mall soon", document.getElementById("chat-form").requestSubmit(), true)`);
  await ria.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.text === "at the mall soon" && m.id != null)`, "her message on the server");
  // (round SM review) End chat there now — hidden below for the wait alone
  await ria.waitFor(`!document.getElementById("chat-end").classList.contains("hidden")`, "End chat shown before her request", 3000);
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form (Zed)");
  await ria.click("req-pickup-pin");
  await ria.waitFor(`state.pickArmed === "pickup"`, "picking the pickup (Zed)");
  const card17 = await ria.eval(`(() => { const c = document.getElementById("peer-card"); if (c.classList.contains("hidden")) return null; const r = c.getBoundingClientRect(), b = document.getElementById("pick-bar").getBoundingClientRect(); return { card: [Math.round(r.top), Math.round(r.bottom)], bar: [Math.round(b.top), Math.round(b.bottom)] }; })()`);
  await ria.click("req-pick-back");
  await ria.waitFor(shown("req-sheet"), "back to the form (Zed)");
  check(card17 === null, "picking: no car card left over the map", card17);
  await ria.locationPermission("denied");
  await ria.eval(`(Object.defineProperty(loc, "status", { get: () => "denied", configurable: true }), Object.defineProperty(loc, "permission", { get: () => "denied", configurable: true }), loc.liveFix = () => false, true)`);
  await ria.eval(`(reqForm.pickup = reqPlace(${HOME.latitude + 0.002}, ${HOME.longitude}), document.getElementById("req-pickup-text").value = "", document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-amount").value = "", renderRequestForm(), true)`);
  await ria.click("req-send");
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "sent with the pin", 10000);
  await new Promise((r) => setTimeout(r, 1500));
  const pinOnly = await ria.eval(`({ banner: document.getElementById("banner").textContent, pill: (document.getElementById("share-location") || {}).textContent || null })`);
  check(pinOnly.banner.includes("Waiting for the driver") && !pinOnly.pill, "sent with a picked pickup: 'Waiting for the driver…', no location line over it", pinOnly);
  // (owner (a), 2026-12-09 — round SL review asked) her request waiting: no
  // End chat in his chat — Cancel withdraws it, one button. The chat IS one
  // End chat could end (a message went): hidden for the wait alone
  const endWhileWaiting = await ria.eval(`(() => { const c = chats.get(state.chatPeer); return { peer: state.chatPeer && state.chatPeer.id, onServer: !!c && (c.server || c.msgs.some((m) => m.id != null)), chatOpen: !document.getElementById("chat").classList.contains("hidden"), endShown: !document.getElementById("chat-end").classList.contains("hidden") }; })()`);
  check(endWhileWaiting.peer === zedId && endWhileWaiting.onServer && endWhileWaiting.chatOpen && !endWhileWaiting.endShown, "her request waiting: his chat open, no End chat", endWhileWaiting);
  // (round DA review, 2026-12-08) …but her OWN tap on ◎ is answered: the
  // hold swallowed it — the map didn't move and nothing was said
  await ria.click("btn-locate");
  await ria.waitFor(`document.getElementById("banner").textContent.includes("Location is blocked for Hood Ride")`, "Ria: ◎ answered — location blocked", 5000);
  // (round SI review) …even when its answer comes late: the browser's own
  // question can sit 25 s before she answers — a 20 s window dropped it
  const lateSaid = await ria.eval(`(async () => {
    const realTap = loc.tapLocate, realNow = Date.now;
    loc.tapLocate = () => false;
    document.getElementById("btn-locate").click();
    Date.now = () => realNow() + 25000;
    try {
      onLocMessage("📍 Location is blocked (late journey answer)");
      await new Promise((r) => setTimeout(r, 50));
      return document.getElementById("banner").textContent;
    } finally {
      Date.now = realNow;
      loc.tapLocate = realTap;
    }
  })()`);
  check(lateSaid.includes("late journey answer"), "◎ answered 25 s later: still said", lateSaid);
  // (round SK review) an "only approximate" said before the tap's own
  // answer is not that answer: the "blocked" after it is still said
  const raceSaid = await ria.eval(`(async () => {
    const realTap = loc.tapLocate;
    loc.tapLocate = () => false;
    document.getElementById("btn-locate").click();
    try {
      Object.defineProperty(loc, "status", { get: () => "watching", configurable: true });
      onLocMessage("📍 Your location is only approximate (race journey)");
      await new Promise((r) => setTimeout(r, 50));
      Object.defineProperty(loc, "status", { get: () => "denied", configurable: true });
      onLocMessage("📍 Location is blocked (race journey answer)");
      await new Promise((r) => setTimeout(r, 50));
      return document.getElementById("banner").textContent;
    } finally {
      loc.tapLocate = realTap;
    }
  })()`);
  check(raceSaid.includes("race journey answer"), "an 'approximate' first: the tap's 'blocked' answer still said", raceSaid);
  // (round DB review, 2026-12-08) only "blocked/off" waits for the ride's
  // start (location says it again then): "only approximate" — Precise
  // Location off — was held and dropped at the start: never said
  const approxSaid = await ria.eval(`(async () => {
    Object.defineProperty(loc, "status", { get: () => "watching", configurable: true });
    locTapPendingAt = -Infinity;
    onLocMessage("📍 Your location is only approximate (journey)");
    await new Promise((r) => setTimeout(r, 50));
    const said = document.getElementById("banner").textContent;
    Object.defineProperty(loc, "status", { get: () => "denied", configurable: true });
    return said;
  })()`);
  check(approxSaid.trim() === "Your location is only approximate (journey)", "waiting: 'only approximate' said — not held (its 📍 drawn as a picture)", approxSaid);
  // …and once the ride starts, the location line IS said: now it matters
  await zed.waitFor(`realPeersById.has(${riaId}) && realPeersById.get(${riaId}).pending === true`, "Zed: her request");
  await zed.click("btn-requests");
  await zed.waitFor(`!document.getElementById("requests-sheet").classList.contains("hidden")`, "Zed: the list");
  await zed.eval(`(document.querySelector("#requests-list .req-row .req-row-accept").click(), true)`);
  await ria.waitFor(`state.ride && state.ride.status === "connected"`, "Ria: the ride", 10000);
  await ria.waitFor(`document.getElementById("banner").textContent.startsWith("Location is blocked for Hood Ride")`, "Ria: told now — location blocked", 5000);
});
