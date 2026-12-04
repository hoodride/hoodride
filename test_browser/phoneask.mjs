// A driver's first Go online asks, once, for a phone number riders can
// call about something left in the car (owner, 2026-12-03). Optional: Add
// opens the number form, Skip (or closing it) is remembered per account on
// this phone. Never asked when a number is already saved. The demo: once
// per page. (Every other journey has it answered already — cdp.mjs
// phoneAsked; askPhoneAgain takes that back here.)
import { journey, step, check, BASE } from "./cdp.mjs";
import { savePayments } from "./app.mjs";

const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;

// a driver with a car and payment methods, in driver mode, not yet asked
async function readyToDrive(p) {
  const saved = await p.eval(`fetch("/api/car", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({color: "Blue", make: "Toyota", model: "Prius"})}).then(r => r.ok)`);
  check(saved, `${p.name}: car saved`);
  await savePayments(p);
  await p.open();
  if ((await p.eval("state.mode")) !== "driver") await p.click("btn-mode");
  await p.waitFor(`state.mode === "driver" && state.myCar !== undefined && state.myPayments !== undefined`, `${p.name}: driver mode`);
  await p.askPhoneAgain();
}
async function online(p) {
  await p.click("btn-online");
  await p.waitFor("state.online", `${p.name}: online`);
}
async function offline(p) {
  await p.click("btn-online");
  await p.waitFor("!state.online", `${p.name}: offline`);
}

await journey("phoneask: a driver's first Go online asks once for a number riders can call", async (browser) => {
  step("Dan goes online the first time: asked — Skip, remembered, and it isn't asked again");
  const dan = await browser.person("BT-Dan");
  await readyToDrive(dan);
  await online(dan);
  await dan.waitFor(shown("phoneask-sheet"), "asked");
  check((await dan.eval(`document.getElementById("phoneask-title").textContent`)) === "Add your phone number?", "the question");
  await dan.click("phoneask-skip");
  await dan.waitFor(`!${shown("phoneask-sheet")}`, "Skip: closed");
  // (checked here, before any page load: the harness's own note would hide
  // a Skip that saved nothing)
  check(await dan.eval(`HoodTripStore.askedPhone(localStorage, state.realUser.id)`), "Skip remembered on this phone");
  check(await dan.eval(`state.online`), "still online");
  check(!(await dan.eval(`!!HoodTripStore.readPhone(localStorage, state.realUser.id)`)), "no number saved");
  await offline(dan);
  await online(dan);
  check(!(await dan.eval(shown("phoneask-sheet"))), "online again: not asked");
  await offline(dan);

  step("Eve: asked — Add opens the number form; saved, it's her number, and she's never asked again");
  const eve = await browser.person("BT-Eve");
  await readyToDrive(eve);
  await online(eve);
  await eve.waitFor(shown("phoneask-sheet"), "asked");
  await eve.click("phoneask-add");
  await eve.waitFor(`${shown("phone-sheet")} && !${shown("phoneask-sheet")}`, "the number form");
  await eve.eval(`(document.getElementById("phone-input").value = "555 010 0166", true)`);
  await eve.click("phone-save");
  await eve.waitFor(`!${shown("phone-sheet")}`, "saved");
  check((await eve.eval(`HoodTripStore.readPhone(localStorage, state.realUser.id)`)) === "555 010 0166", "her number");
  check(await eve.eval(`state.online`), "still online");
  await offline(eve);
  await eve.askPhoneAgain();
  await online(eve);
  check(!(await eve.eval(shown("phoneask-sheet"))), "a number saved: never asked (even with the note gone)");

  // (review round 1, 2026-12-03: these four)
  step("asked, then offline at once (the server refused): the question goes — still to be asked");
  const fay = await browser.person("BT-Fay");
  await readyToDrive(fay);
  await online(fay);
  await fay.waitFor(shown("phoneask-sheet"), "asked");
  await fay.eval(`(setOnline(false), true)`);
  await fay.waitFor(`!state.online`, "offline");
  check(!(await fay.eval(shown("phoneask-sheet"))), "the question gone with going online");
  check(!(await fay.eval(`HoodTripStore.askedPhone(localStorage, state.realUser.id)`)), "not counted as answered");

  // (review round 2: offline not by a tap — the app's re-read after a lost
  // connection found the car taken off the map)
  step("asked, then a reconnect finds the car off the map: the question goes");
  await online(fay);
  await fay.waitFor(shown("phoneask-sheet"), "asked");
  await fay.eval(`(async () => {
    const st = await (await apiFetch("/api/state?chats=list")).json();
    st.on_map = false; // (as the server says after the car was taken off)
    resetMirror();
    hydrate(st);
    return true;
  })()`);
  check(!(await fay.eval(`state.online`)), "offline after the re-read");
  check(!(await fay.eval(shown("phoneask-sheet"))), "the question gone");
  await fay.eval(`(pushDriverOffline(), true)`);

  step("a chat open when going online completes (a waiting tap): not asked over it — asked next time");
  const eveId = await eve.id();
  await fay.eval(`(openChat(ensurePeer({ id: ${eveId}, name: "BT-Eve" })), true)`);
  await fay.waitFor(`!document.getElementById("chat").classList.contains("hidden")`, "the chat panel open");
  await fay.eval(`(setOnline(true), true)`);
  await fay.waitFor(`state.online`, "online");
  check(!(await fay.eval(shown("phoneask-sheet"))), "not asked over the chat");
  await fay.eval(`(closeChat(), true)`);
  await offline(fay);
  await online(fay);
  await fay.waitFor(shown("phoneask-sheet"), "asked now");
  await fay.click("phoneask-skip");
  await offline(fay);

  step("this phone keeps nothing (storage blocked): asked once on this page, not at every Go online");
  // (a fresh page: answered on the last one counts only there)
  await fay.reload();
  await fay.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser && state.mode === "driver"`, "a fresh page");
  await fay.askPhoneAgain();
  await fay.eval(`(window.__storage = storageOrNull, storageOrNull = () => null, true)`);
  await online(fay);
  await fay.waitFor(shown("phoneask-sheet"), "asked");
  await fay.click("phoneask-skip");
  await offline(fay);
  await online(fay);
  check(!(await fay.eval(shown("phoneask-sheet"))), "not asked again on this page");
  await fay.eval(`(storageOrNull = window.__storage, true)`);

  step("online, and the page reloads: back online without being asked (only a tap asks)");
  await fay.askPhoneAgain();
  // (the page's own reload — the harness's would answer the ask again)
  // (a mark on this page: the wait is for the NEW one — the old one was
  // still online, and passed it before the reload began)
  await fay.eval(`(window.__oldPage = true, setTimeout(() => location.reload(), 0), true)`);
  await fay.waitFor(`!window.__oldPage && typeof state !== "undefined" && state.online && typeof liveNow === "function" && liveNow() && typeof HoodTripStore !== "undefined"`, "back online after the reload", 15000);
  check(!(await fay.eval(`HoodTripStore.askedPhone(localStorage, state.realUser.id)`)), "(the note still gone)");
  check(!(await fay.eval(shown("phoneask-sheet"))), "not asked");

  step("the demo: asked at the first Go online, once per page");
  const vic = await browser.visitor("BT-AskDemo");
  await vic.goto(`${BASE}/?demo`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1`, "the demo", 15000);
  await vic.askPhoneAgain();
  if ((await vic.eval("state.mode")) !== "driver") await vic.click("btn-mode");
  await vic.waitFor(`state.mode === "driver"`, "driver mode");
  await vic.click("btn-online");
  await vic.waitFor(shown("phoneask-sheet"), "asked");
  await vic.click("phoneask-skip");
  await vic.waitFor(`!${shown("phoneask-sheet")}`, "closed");
  await vic.click("btn-online");
  await vic.waitFor("!state.online", "offline");
  await vic.click("btn-online");
  await vic.waitFor("state.online", "online again");
  check(!(await vic.eval(shown("phoneask-sheet"))), "not asked again");
  check(!(await vic.eval(`Object.keys(localStorage).some((k) => k.startsWith("hoodride_phoneasked_"))`)), "nothing kept on the device");
  check(dan.errors.length === 0 && eve.errors.length === 0 && fay.errors.length === 0 && vic.errors.length === 0, "no page errors", [dan.errors, eve.errors, fay.errors, vic.errors]);
});
