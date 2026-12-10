// The app's own reloads never lose what was typed (owner, 2026-12-06 —
// round AJ2's list of every reload): the payment and phone forms hold the
// quiet update reload and the reload back from Settings, as the car form
// does (carformupdate.mjs); unsent chat text crosses the reload that asks
// for new Terms (she can't send it before agreeing); and "Update available"
// — offered because her kept trip held the quiet reload — keeps her trip.
import { journey, step, check, server, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith } from "./app.mjs";

const HIDE = `(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => true }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`;
const SHOW = `(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => false }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`;
const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const FAR = { latitude: HOME.latitude - 0.006, longitude: HOME.longitude };
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const origin = (p) => p.eval(`String(performance.timeOrigin)`);

// a new version the app has heard of, hidden: busy → "Update available"
// offered, no reload
async function updateWhileHidden(p, build) {
  await server(`build ${build}`);
  await p.drop();
  await p.restore();
  await p.waitFor(`serverBuild === "journey-${build}" && liveNow()`, `the app knows of ${build}`, 15000);
  const before = await origin(p);
  await p.eval(HIDE);
  await p.waitFor(`!!document.getElementById("update-available")`, "'Update available' offered (no reload)", 5000);
  await new Promise((r) => setTimeout(r, 2500));
  const after = await origin(p);
  await p.eval(SHOW);
  return before === after;
}

await journey("formsupdate: the payment and phone forms, unsent chat text and a kept trip through the app's own reloads", async (browser) => {
  const ria = await browser.person("BT-FormsRia");
  const dan = await browser.person("BT-FormsDan", AWAY);
  const eve = await browser.person("BT-FormsEve", FAR);
  await ria.phone(390, 844);
  await goOnline(dan);
  await goOnline(eve);
  const [danId, eveId] = [await dan.id(), await eve.id()];
  await sees(ria, danId);
  await sees(ria, eveId);

  step("the phone form open, a number typed: a new version waits");
  await ria.eval(`(openPhoneSheet(), true)`);
  await ria.waitFor(`phoneSheetOpen()`, "the phone form");
  await ria.eval(`(document.getElementById("phone-input").value = "555 0142", true)`);
  check(await updateWhileHidden(ria, "p1"), "not reloaded with the phone form open");
  check(await ria.eval(`phoneSheetOpen() && document.getElementById("phone-input").value === "555 0142"`), "the number still there");
  await ria.click("phone-cancel");

  step("the payment form open, a tag typed: a new version waits");
  await ria.eval(`(openPaySheet(), true)`);
  await ria.waitFor(`paySheetOpen()`, "the payment form");
  await ria.eval(`(document.getElementById("pay-input").value = "Zelle", true)`);
  check(await updateWhileHidden(ria, "p2"), "not reloaded with the payment form open");
  check(await ria.eval(`paySheetOpen() && document.getElementById("pay-input").value === "Zelle"`), "the tag still there");

  step("…and back from location Settings with it open: no reload either");
  await ria.locationPermission("denied");
  await ria.eval(`(loc.requestCheck(), true)`);
  await ria.waitFor(`loc.status === "denied"`, "location blocked");
  const atSettings = await origin(ria);
  await ria.eval(HIDE);
  await ria.eval(SHOW);
  await new Promise((r) => setTimeout(r, 2500));
  check((await origin(ria)) === atSettings, "not reloaded back from Settings with the payment form open");
  check(await ria.eval(`paySheetOpen() && document.getElementById("pay-input").value === "Zelle"`), "the tag still there");
  await ria.locationPermission("granted");
  await ria.eval(`(closePaySheet(), true)`);

  step("a chat with Dan, a message half-typed; new Terms: reloaded to ask — agreed, the text still there");
  await openChatWith(ria, danId);
  await ria.eval(`(document.getElementById("chat-input").value = "hi there", document.getElementById("chat-form").requestSubmit(), true)`);
  await ria.waitFor(`chats.get(realPeersById.get(${danId})) && chats.get(realPeersById.get(${danId})).msgs.some((m) => m.mine && m.id != null)`, "her message sent");
  await ria.eval(`(document.getElementById("chat-input").value = "be there in 5", true)`);
  const atTerms = await origin(ria);
  await server("terms_new");
  await ria.eval(`(window.__refused = refreshSocketToken().then(() => true), true)`);
  await ria.waitFor(`document.getElementById("screen-terms") && document.getElementById("screen-terms").classList.contains("active") && String(performance.timeOrigin) !== "${atTerms}"`, "reloaded: the Terms asked", 20000);
  await ria.click("btn-agree");
  await ria.waitFor(`typeof liveNow === "function" && liveNow() && realPeersById.has(${danId})`, "agreed: the app, her chats", 15000);
  check(await ria.eval(`chats.has(realPeersById.get(${danId})) && chats.get(realPeersById.get(${danId})).draft === "be there in 5"`), "her unsent text crossed the Terms reload", await ria.eval(`JSON.stringify([...chats.values()].map((c) => c.draft))`));
  check(await ria.eval(`sessionStorage.getItem("hoodride_drafts_across_reload") === null`), "…read and gone from the phone");
  await openChatWith(ria, danId);
  check((await ria.eval(`document.getElementById("chat-input").value`)) === "be there in 5", "her chat opens with it in the box", await ria.eval(`document.getElementById("chat-input").value`));
  await ria.eval(`(closeChat(), true)`);

  // (round AL review, 2026-12-06) a FIRST message, never sent: that chat is
  // only on her phone, the person unknown after a reload (cars come back
  // unnamed) — the text was dropped. Its name crosses with it
  step("a first message to Eve, never sent; new Terms: agreed — her chat with Eve back, the text in it");
  await openChatWith(ria, eveId);
  // (typed as a person types: each keystroke an input event — the draft)
  await ria.eval(`(document.getElementById("chat-input").value = "are you free?", document.getElementById("chat-input").dispatchEvent(new Event("input")), closeChat(), true)`);
  check(await ria.eval(`chats.get(realPeersById.get(${eveId})).draft === "are you free?" && !chats.get(realPeersById.get(${eveId})).server`), "(a draft, the chat only on her phone)");
  const atTerms2 = await origin(ria);
  await server("terms_newer");
  await ria.eval(`(window.__refused2 = refreshSocketToken().then(() => true), true)`);
  await ria.waitFor(`document.getElementById("screen-terms") && document.getElementById("screen-terms").classList.contains("active") && String(performance.timeOrigin) !== "${atTerms2}"`, "reloaded: the Terms asked", 20000);
  // (waiting to be put back: counted as in progress — nothing reloads it away)
  check(await ria.eval(`allDrafts().includes("are you free?")`), "her text counted while it waits");
  await ria.click("btn-agree");
  await ria.waitFor(`typeof liveNow === "function" && liveNow()`, "agreed: the app", 15000);
  check(await ria.eval(`realPeersById.has(${eveId}) && chats.has(realPeersById.get(${eveId})) && chats.get(realPeersById.get(${eveId})).draft === "are you free?" && realPeersById.get(${eveId}).name === "BT-FormsEve"`), "her chat with Eve back, named, the text in it", await ria.eval(`JSON.stringify([...chats].map(([p, c]) => [p.id, p.name, c.draft]))`));

  // (round AL review) a hand-over from ANOTHER account (a second tab signed
  // in as someone else): never put into this one
  step("a hand-over from another account: not put back");
  await ria.eval(`(sessionStorage.setItem("hoodride_drafts_across_reload", JSON.stringify({ owner: 1, drafts: { ${danId}: { text: "someone else's", name: "X", server: true } } })), sessionStorage.setItem("hoodride_trip_across_reload", JSON.stringify({ owner: 1, trip: { pickup: null, dest: null, values: { "req-pickup-text": "", "req-dest-text": "Not hers", "req-note": "", "req-amount": "" } } })), true)`);
  const atOther = await origin(ria);
  await ria.eval(`(location.reload(), true)`);
  await ria.waitFor(`String(performance.timeOrigin) !== "${atOther}" && typeof liveNow === "function" && liveNow() && realPeersById.has(${danId})`, "reloaded", 15000);
  check(await ria.eval(`reqDraft === null && !(chats.get(realPeersById.get(${danId})) || {}).draft`), "another account's trip and text: not hers, not put back", await ria.eval(`JSON.stringify({ trip: reqDraft, draft: (chats.get(realPeersById.get(${danId})) || {}).draft })`));
  check(await ria.eval(`sessionStorage.getItem("hoodride_drafts_across_reload") === null && sessionStorage.getItem("hoodride_trip_across_reload") === null`), "…and gone from the phone all the same");

  // (round AM4 review, 2026-12-06) text left in the chat box (typed, the
  // chat closed unsent) held the reload back from Settings — location
  // stayed blocked, every trip to Settings. It crosses that reload now
  step("text left in Dan's chat box, location blocked, Settings and back: reloaded — the text still his chat's");
  await openChatWith(ria, danId);
  await ria.eval(`(document.getElementById("chat-input").value = "on my way", document.getElementById("chat-input").dispatchEvent(new Event("input")), closeChat(), true)`);
  await ria.locationPermission("denied");
  await ria.eval(`(loc.requestCheck(), true)`);
  await ria.waitFor(`loc.status === "denied"`, "location blocked");
  const atBox = await origin(ria);
  await ria.eval(HIDE);
  await ria.locationPermission("granted");
  await ria.eval(SHOW);
  await ria.waitFor(`String(performance.timeOrigin) !== "${atBox}" && typeof liveNow === "function" && liveNow() && realPeersById.has(${danId})`, "reloaded back from Settings", 15000);
  check(await ria.eval(`chats.has(realPeersById.get(${danId})) && chats.get(realPeersById.get(${danId})).draft === "on my way"`), "the text still his chat's", await ria.eval(`JSON.stringify((chats.get(realPeersById.get(${danId})) || {}).draft)`));

  // (round AM2 review, 2026-12-06) a chat started on her phone, a message
  // sent, a second typed — past the first page of chats after the reload:
  // put back as a blank chat of her phone's, its history unseen; her next
  // send wrote over it. Put back as the server's (it asks for its page)
  step("Eve: a message sent, a second typed; 35 newer chats; 'Update available' — her chat with Eve keeps its history");
  const riaId = await ria.id();
  await openChatWith(ria, eveId);
  await ria.eval(`(document.getElementById("chat-input").value = "first one", document.getElementById("chat-form").requestSubmit(), true)`);
  await ria.waitFor(`chats.get(realPeersById.get(${eveId})).msgs.some((m) => m.mine && m.id != null && m.text === "first one")`, "her first message sent");
  await ria.eval(`(document.getElementById("chat-input").value = "second one", document.getElementById("chat-input").dispatchEvent(new Event("input")), closeChat(), true)`);
  check(await ria.eval(`chats.get(realPeersById.get(${eveId})).server === false`), "(the chat her phone's own — never rebuilt from the server)");
  await server(`chat_crowd 35 ${riaId} 60`);
  await updateWhileHidden(ria, "p4");
  const atCrowd = await origin(ria);
  // the reloaded page: its own state let through, the re-sync right after
  // its connect HELD — the moments before it lands, when her chat with
  // Eve is as the put-back left it
  const states = await ria.holdResponses("*/api/state*");
  await ria.click("update-available");
  check((await states.arrived(1)) >= 1, "(the reloaded page asked for its state)");
  await states.release("/api/state");
  const held = await states.arrived(1);
  await ria.waitFor(`String(performance.timeOrigin) !== "${atCrowd}" && typeof liveNow === "function" && liveNow() && hydrated && !!chatsMore`, "reloaded, more chats to come", 15000);
  await ria.eval(`(openChat(realPeersById.get(${eveId})), true)`);
  await ria.waitFor(`chats.get(realPeersById.get(${eveId})).loaded === true`, "Eve's chat: its messages asked for", 10000);
  const seen = await ria.eval(`JSON.stringify({ msgs: chats.get(realPeersById.get(${eveId})).msgs.map((m) => m.text), box: document.getElementById("chat-input").value })`);
  await states.release();
  check(held >= 0 && JSON.parse(seen).msgs.includes("first one") && JSON.parse(seen).box === "second one", "her history with Eve there, the second one in the box", seen);
  await ria.eval(`(closeChat(), true)`);

  // (later list #15, 2026-12-10) the reload back from Settings closed the
  // chat on screen (its text kept): Chrome's Page Lifecycle guide — save
  // the state when hidden, restore the VIEW after. The same chat open again
  step("Dan's chat open, a message half-typed, location blocked, Settings and back: reloaded — his chat open again, the text in the box");
  await openChatWith(ria, danId);
  await ria.eval(`(document.getElementById("chat-input").value = "almost there", document.getElementById("chat-input").dispatchEvent(new Event("input")), true)`);
  await ria.locationPermission("denied");
  await ria.eval(`(loc.requestCheck(), true)`);
  await ria.waitFor(`loc.status === "denied"`, "location blocked");
  const atOpen = await origin(ria);
  await ria.eval(HIDE);
  await ria.locationPermission("granted");
  await ria.eval(SHOW);
  await ria.waitFor(`String(performance.timeOrigin) !== "${atOpen}" && typeof liveNow === "function" && liveNow() && hydrated && realPeersById.has(${danId})`, "reloaded back from Settings", 15000);
  const view = () => ria.eval(`({ open: !document.getElementById("chat").classList.contains("hidden"), view: state.chatView, peer: state.chatPeer && state.chatPeer.id, box: document.getElementById("chat-input").value })`);
  check(same(await view(), { open: true, view: "msgs", peer: danId, box: "almost there" }), "his chat open again, the text in the box", await view());

  step("…and the chat list on screen: open again after the reload");
  await ria.eval(`(document.getElementById("chat-input").value = "", chats.get(realPeersById.get(${danId})).draft = "", closeChat(), openChatList(), true)`);
  check(await ria.eval(`state.chatView === "list" && !document.getElementById("chat").classList.contains("hidden")`), "(the list open)");
  await ria.locationPermission("denied");
  await ria.eval(`(loc.requestCheck(), true)`);
  await ria.waitFor(`loc.status === "denied"`, "location blocked");
  const atList = await origin(ria);
  await ria.eval(HIDE);
  await ria.locationPermission("granted");
  await ria.eval(SHOW);
  await ria.waitFor(`String(performance.timeOrigin) !== "${atList}" && typeof liveNow === "function" && liveNow() && hydrated`, "reloaded back from Settings", 15000);
  check(same(await ria.eval(`({ open: !document.getElementById("chat").classList.contains("hidden"), view: state.chatView })`), { open: true, view: "list" }), "the list open again", await ria.eval(`({ open: !document.getElementById("chat").classList.contains("hidden"), view: state.chatView })`));
  await ria.eval(`(closeChat(), true)`);

  // (review of #15, 2026-12-10) a chat past the first page of chats, its
  // person known no other way after the reload (Eve off duty: no car on
  // the map): it stayed closed. The first load asks for it in full
  // (open_peer, as a reconnect does)
  step("Eve's chat, past the first page of chats, open: the app's own reload — open again, named");
  await eve.click("btn-online");
  await eve.waitFor(`!state.online`, "Eve off duty");
  await server(`chat_age ${riaId} ${eveId} 7200`);
  await ria.eval(`(openChat(realPeersById.get(${eveId})), document.getElementById("chat-input").value = "", chats.get(realPeersById.get(${eveId})).draft = "", true)`);
  check(await ria.eval(`state.chatPeer && state.chatPeer.id === ${eveId} && !allDrafts()`), "(her chat open, nothing typed anywhere: no draft brings her back)", await ria.eval(`allDrafts()`));
  const atPage = await origin(ria);
  await ria.eval(`(locationReload(), true)`);
  await ria.waitFor(`String(performance.timeOrigin) !== "${atPage}" && typeof liveNow === "function" && liveNow() && hydrated`, "reloaded", 15000);
  check(await ria.eval(`chatsMore !== null`), "(more chats to come: hers past the first page)");
  const evePage = () => ria.eval(`({ open: !document.getElementById("chat").classList.contains("hidden"), view: state.chatView, peer: state.chatPeer && state.chatPeer.id, name: state.chatPeer && state.chatPeer.name })`);
  check(same(await evePage(), { open: true, view: "msgs", peer: eveId, name: "BT-FormsEve" }), "her chat open again, named", await evePage());
  await ria.eval(`(closeChat(), true)`);

  step("her trip kept, a new version: 'Update available' — her tap reloads, her trip still there");
  await ria.eval(`(openRequestForm(realPeersById.get(${danId})), document.getElementById("req-dest-text").value = "Pier 9", closeRequestForm(), true)`);
  check(await ria.eval(`draftKept()`), "(her trip kept)");
  await updateWhileHidden(ria, "p5");
  const atPill = await origin(ria);
  await ria.click("update-available");
  await ria.waitFor(`String(performance.timeOrigin) !== "${atPill}" && typeof liveNow === "function" && liveNow()`, "her tap: reloaded", 15000);
  check(await ria.eval(`!!reqDraft && reqDraft.values["req-dest-text"] === "Pier 9"`), "her trip crossed the update", await ria.eval(`JSON.stringify(reqDraft)`));
  check(ria.errors.length === 0 && dan.errors.length === 0 && eve.errors.length === 0, "no page errors", [ria.errors, dan.errors, eve.errors]);
});
