// Saved places (owner, 2026-12-08): Home, Work and your own — up to 10 —
// in Settings, kept on this phone only until you sign out; the first chips
// in the request form. A tap fills the address and the pin; the driver gets
// those, NEVER the place's name. The demo: the same, on the page only.
// (HoodTripStore.readPlaces / savePlace / removePlace; app.js "Saved places")
import { journey, step, check, HOME, BASE } from "./cdp.mjs";
import { goOnline, sees, openChatWith, signOut } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;
const rowsOf = (p) =>
  p.eval(`[...document.querySelectorAll("#places-list .place-row")].map((r) => ({ name: r.querySelector("strong").textContent, where: (r.querySelector(".trip-when") || {}).textContent || null, button: r.querySelector(".place-edit").textContent }))`);
// (a real tap lands on it: nothing over it — a script's click reaches a
// covered button too, and missed the drawer over the picker: round SA)
const onTop = (id) => `(() => { const e = document.getElementById(${JSON.stringify(id)}); const r = e.getBoundingClientRect(); const t = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!t && (t === e || e.contains(t)); })()`;
const HIDE = `(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => true }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`;
const SHOW = `(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => false }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`;
const FINISH = `(document.getAnimations().forEach((a) => { try { a.finish(); } catch (_) {} }), true)`;
// a quick double tap on a button's middle, finger taps: each press held 40
// ms, the second down 50 ms after the first lift — its click 90 ms after
// the first's, within a closed sheet's fade (0.2 s): its backdrop takes it.
// A slower one isn't caught — Google's way, accepted (owner, 2026-12-09)
// Returns what the two clicks landed on: the second must be the closed
// sheet's fading backdrop (round TG: proof it was caught there)
async function doubleTap(p, id) {
  // (the sheet settled first)
  await new Promise((r) => setTimeout(r, 700));
  await p.eval(FINISH);
  const at = await p.eval(`(() => { const r = document.getElementById(${JSON.stringify(id)}).getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  // (each click's real time too: a slow run past the 0.2 s fade shows as
  // that — not as the app's fault: round TJ)
  await p.eval(`(() => { if (!window.__clickedOnSet) { window.__clickedOnSet = true; addEventListener("click", (e) => { if (e.isTrusted) { window.__clickedOn.push(e.target.id || e.target.className); window.__clickedAt.push(performance.now()); } }, true); } window.__clickedOn = []; window.__clickedAt = []; return true; })()`);
  await p.fingerTaps([at, at], { holdMs: 40, gapMs: 50, pauseMs: 0 });
  await new Promise((r) => setTimeout(r, 400));
  const on = await p.eval(`window.__clickedOn`);
  const at2 = await p.eval(`window.__clickedAt`);
  if (at2.length === 2) on.realGapMs = Math.round(at2[1] - at2[0]);
  return on;
}
const chipsOf = (p, which) => p.eval(`[...document.querySelectorAll("#req-${which}-recent .req-chip")].map((b) => b.textContent)`);

// placing a pin: Set or Back only — a real tap on the account picture
// opens nothing, Drive is off (2026-12-09)
async function topBarOff(p, what) {
  await p.eval(FINISH);
  const at = await p.eval(`(() => { const r = document.getElementById("btn-account").getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  await p.tapAt(at.x, at.y);
  await new Promise((r) => setTimeout(r, 400));
  const st = await p.eval(`({ settings: document.getElementById("settings-sheet").classList.contains("open"), drive: document.getElementById("btn-mode").disabled, account: document.getElementById("btn-account").disabled })`);
  check(!st.settings && st.drive && st.account, `${what}: the top bar off — Set or Back first`, st);
}
async function openPlaces(p) {
  await p.eval(`(openSettings(), true)`);
  await p.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, `${p.name}: Settings`);
  await p.click("btn-places");
  await p.waitFor(shown("places-sheet"), `${p.name}: Saved places`);
}
// a place, through the editor (Add/Edit on its row, or "Add a place")
async function fill(p, { name, text }) {
  await p.waitFor(shown("place-sheet"), `${p.name}: the place's form`);
  if (name !== undefined) await p.eval(`(document.getElementById("place-name").value = ${JSON.stringify(name)}, true)`);
  if (text !== undefined) await p.eval(`(document.getElementById("place-text").value = ${JSON.stringify(text)}, true)`);
}

await journey("savedplaces: Home, Work and your own in Settings — the first chips in the request form; the driver gets the address, never the name", async (browser) => {
  step("Rita opens Saved places: Home and Work, nothing yet — Add on each");
  const rita = await browser.person("BT-SpRita");
  const dan = await browser.person("BT-SpDan", AWAY);
  rita.formByHand = true;
  await goOnline(dan);
  const [ritaId, danId] = [await rita.id(), await dan.id()];
  await rita.eval(`(openSettings(), true)`);
  await rita.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, "Settings");
  check((await rita.eval(`document.getElementById("places-note").textContent`)) === "No places yet", "the drawer: no places yet");
  await rita.click("btn-places");
  await rita.waitFor(shown("places-sheet"), "Saved places");
  const empty = await rowsOf(rita);
  check(JSON.stringify(empty) === JSON.stringify([{ name: "Home", where: null, button: "Add" }, { name: "Work", where: null, button: "Add" }]), "Home and Work, each with Add", empty);

  step("Home: an address and a pin picked on the map — saved, kept on this phone");
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[0].click(), true)`);
  // (round SE review) Save with nothing: said — and gone once she pins it
  await rita.waitFor(shown("place-sheet"), "Home's form");
  await rita.click("place-save");
  check(await rita.eval(shown("place-error")), "nothing yet: said");
  await fill(rita, { text: "12 Elm St" });
  check(await rita.eval(`document.getElementById("place-name-row").classList.contains("hidden")`), "Home: no name to type");
  await rita.click("place-pin");
  await rita.waitFor(`state.pickArmed === "place" && ${shown("pick-bar")}`, "picking its pin");
  check((await rita.banner()).includes("Move the map to put the pin on this place"), "the picker says what for", await rita.banner());
  // (round SJ review) …even while location is still being found (a ✋ tap
  // waiting): "Finding your location…" hid what the pin is for
  const overFinding = await rita.eval(`(() => { const real = loc.banner; loc.banner = () => "📍 Finding your location…"; try { setBanner(contextBanner()); return document.getElementById("banner").textContent; } finally { loc.banner = real; setBanner(contextBanner()); } })()`);
  check(overFinding.includes("Move the map to put the pin on this place"), "location still being found: the pin's hint first", overFinding);
  // (round SA review) the picker in reach — not under the Settings drawer;
  // its Back says where it goes (there's no request)
  const cover = await rita.eval(`(() => { const out = {}; for (const id of ["pick-set", "req-pick-back"]) { const e = document.getElementById(id); const r = e.getBoundingClientRect(); const t = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); out[id] = t ? (t.id || t.className) : null; } return out; })()`);
  // (the drawer's backdrop fades out in 0.2 s: within a second, in reach)
  // (the drawer's 0.2 s fade, run to its end: this headless browser lets
  // CSS transitions stall — a phone's finish in 0.2 s)
  await rita.eval(`(document.getAnimations().forEach((a) => { try { a.finish(); } catch (_) {} }), true)`);
  const reach = await rita.waitFor(`${onTop("pick-set")} && ${onTop("req-pick-back")}`, "Set and Back in reach", 1000).then(() => true, () => false);
  check(reach, "Set and Back in reach (nothing over them)", cover);
  check((await rita.eval(`document.getElementById("req-pick-back").textContent.trim()`)) === "Back", "Back — not 'Back to the request'", await rita.eval(`document.getElementById("req-pick-back").textContent`));
  // (2026-12-09, owner "go") placing a pin is one step: the top bar off —
  // a real tap on the account picture opens nothing; Drive off
  await topBarOff(rita, "a saved place's pin");
  await rita.click("pick-set");
  await rita.waitFor(`${shown("place-sheet")} && state.pickArmed === null`, "back to the place's form");
  check(!(await rita.eval(shown("place-error"))), "pinned: 'Type an address or pin it' gone");
  // (round SA review) an update reload never wipes a place being typed
  check(await rita.eval(`busyView().form === true`), "the editor open: busy — no reload under it");
  check((await rita.eval(`document.getElementById("place-pin").textContent.trim()`)) === "Picked on the map — change", "pinned", await rita.eval(`document.getElementById("place-pin").textContent`));
  check((await rita.eval(`document.getElementById("place-text").value`)) === "12 Elm St", "the address kept across the picking");
  // (owner, 2026-12-09) a pin and no address: the place is a pickup only —
  // a destination needs words — said in the editor, as it's typed
  // (the note's words when it's in sight — measured, not only its class: round SV)
  const pinOnlyNote = (p) => p.eval(`(() => { const e = document.getElementById("place-pinonly"); if (!e || e.classList.contains("hidden")) return null; const r = e.getBoundingClientRect(); const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return r.width > 0 && r.height > 0 && r.top >= 0 && r.bottom <= innerHeight && r.left >= 0 && r.right <= innerWidth && (top === e || e.contains(top)) ? e.textContent : "(not in sight)"; })()`);
  check((await pinOnlyNote(rita)) === null, "a pin and an address: no pickup-only note");
  await rita.eval(`(() => { const i = document.getElementById("place-text"); i.value = ""; i.dispatchEvent(new Event("input")); return true; })()`);
  check((await pinOnlyNote(rita)) === "Without an address, this place can only be a pickup.", "a pin, the address emptied: 'only a pickup' said", await pinOnlyNote(rita));
  await rita.eval(`(() => { const i = document.getElementById("place-text"); i.value = "12 Elm St"; i.dispatchEvent(new Event("input")); return true; })()`);
  check((await pinOnlyNote(rita)) === null, "the address typed again: the note gone");
  await rita.click("place-save");
  await rita.waitFor(shown("places-sheet"), "the list again");
  const stored = await rita.eval(`JSON.stringify(HoodTripStore.readPlaces(localStorage, ${ritaId}))`);
  check(JSON.parse(stored).length === 1 && JSON.parse(stored)[0].kind === "home" && JSON.parse(stored)[0].pin === true, "kept on the phone, with its pin", stored);
  // (round SG review) the drawer closed for the pin: the list's Close back
  // to Settings, as without a pin (it left her on the map)
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("places-close");
  await rita.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, "Close: back in Settings", 3000);
  // (round SH review) …at the Saved places row, as without a pin (it went
  // to the drawer's top — sideways, scrolled away from the row)
  check((await rita.eval(`document.activeElement && document.activeElement.id`)) === "btn-places", "back at the Saved places row", await rita.eval(`document.activeElement && document.activeElement.id`));
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("btn-places");
  await rita.waitFor(shown("places-sheet"), "the list again");
  // (round SG review) typed words set their own direction — a Latin address
  // in a right-to-left page kept its house number where it was typed
  const dirs = await rita.eval(`["place-name", "place-text", "req-pickup-text", "req-dest-text", "req-note"].map((id) => document.getElementById(id).dir)`);
  check(dirs.every((d) => d === "auto"), "the boxes: dir=auto", dirs);

  step("Work typed; one of her own, then renamed; nothing to save, or no name: said");
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[1].click(), true)`);
  await fill(rita, { text: "Pier 9" });
  await rita.click("place-save");
  await rita.waitFor(shown("places-sheet"), "the list");
  await rita.click("places-add");
  // (round SG review) nothing filled in: what's first in the form, first —
  // its two lines came one Save at a time, the address first
  await fill(rita, { name: "", text: "" });
  await rita.click("place-save");
  check((await rita.eval(`document.getElementById("place-error").textContent`)) === "Give it a name", "nothing filled in: the name first", await rita.eval(`document.getElementById("place-error").textContent`));
  // (round SH review) …also before an address too long
  await fill(rita, { name: "", text: "y".repeat(150) });
  await rita.click("place-save");
  check((await rita.eval(`document.getElementById("place-error").textContent`)) === "Give it a name", "no name, a long address: the name first", await rita.eval(`document.getElementById("place-error").textContent`));
  await fill(rita, { name: "", text: "4 Oak Ave" });
  await rita.click("place-save");
  check((await rita.eval(`document.getElementById("place-error").textContent`)) === "Give it a name", "no name: said");
  await rita.eval(`(() => { const e = document.getElementById("place-name"); e.value = "M"; e.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  check(!(await rita.eval(shown("place-error"))), "typing a name: 'Give it a name' gone");
  await fill(rita, { name: "Mom's", text: "   " });
  await rita.click("place-save");
  check((await rita.eval(`document.getElementById("place-error").textContent`)) === "Type an address or pin it on the map", "nothing to save: said");
  // (round SA review) an address a request couldn't send: said here, not at
  // every Send that uses it
  await fill(rita, { name: "Mom's", text: "x".repeat(101) });
  await rita.click("place-save");
  check((await rita.eval(`document.getElementById("place-error").textContent`)) === "Address: too long — at most 100", "too long for a request: said", await rita.eval(`document.getElementById("place-error").textContent`));
  // (round SA review) storage blocked: "try again" can't help — the fact
  await rita.eval(`(window.__realStore = window.storageOrNull, window.storageOrNull = () => null, true)`);
  await fill(rita, { name: "Mom's", text: "4 Oak Ave" });
  await rita.click("place-save");
  check((await rita.eval(`document.getElementById("place-error").textContent`)) === "Can't save on this phone", "storage blocked: said so", await rita.eval(`document.getElementById("place-error").textContent`));
  // (round SE review) …and said on the list before she types one: Add off
  await rita.click("place-cancel");
  await rita.waitFor(shown("places-sheet"), "the list (storage blocked)");
  const blocked = await rita.eval(`({ kept: document.getElementById("places-kept").textContent, add: document.getElementById("places-add").disabled })`);
  check(blocked.kept === "Can't save on this phone" && blocked.add, "storage blocked: the list says so, Add off", blocked);
  // (round SF review) …and Trips too — it said "Kept on this phone"
  const tripsLine = await rita.eval(`(() => { openTripsSheet(); const t = document.getElementById("trips-kept").textContent; closeTripsSheet(); return t; })()`);
  check(tripsLine === "Can't save on this phone", "storage blocked: Trips says so too", tripsLine);
  // (round SG review) a phone that reads but can't write (full, or private
  // modes): the same — it said "Saved on this phone" while each save failed
  await rita.eval(`(window.storageOrNull = () => ({ getItem: (k) => window.__realStore().getItem(k), setItem: () => { throw new Error("QuotaExceededError"); }, removeItem: () => {}, key: (i) => window.__realStore().key(i), get length() { return window.__realStore().length; } }), renderPlaces(), true)`);
  const readOnly = await rita.eval(`({ kept: document.getElementById("places-kept").textContent, add: document.getElementById("places-add").disabled })`);
  // (round SI review) …her places there ARE saved: "Can't save MORE"
  // (round SO review: edits and removals can't be kept either — "more" said only new ones)
  check(readOnly.kept === "Can't save changes on this phone" && readOnly.add, "reads but can't write, places kept: 'Can't save changes', Add off", readOnly);
  // (round SJ review) …its Save says the same: "more" (her places ARE kept)
  await new Promise((r) => setTimeout(r, 700));
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[0].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Home's form (can't write)");
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("place-save");
  // (round SK review) Home is an existing place: its change can't be kept
  check((await rita.eval(`document.getElementById("place-error").textContent`)) === "Can't save changes on this phone", "Save of an existing place, can't write: 'Can't save changes'", await rita.eval(`document.getElementById("place-error").textContent`));
  // (round SJ review) Remove refused by the phone: said, the form stays —
  // it closed with the place still there, nothing said
  await rita.click("place-remove");
  await new Promise((r) => setTimeout(r, 300));
  const removed = await rita.eval(`({ form: ${shown("place-sheet")}, err: document.getElementById("place-error").textContent })`);
  check(removed.form && removed.err === "Can't remove it on this phone", "Remove refused: said, the form stays", removed);
  await rita.click("place-cancel");
  await rita.waitFor(shown("places-sheet"), "the list (can't write)");
  // (round SH review) Trips, though, make room — the oldest dropped for the
  // newest — on a phone holding data: "Kept…" stays true there
  // (a trip of hers on the phone: the room trips make — round SI review)
  const tripsFull = await rita.eval(`(() => { HoodTripStore.update(window.__realStore(), ${ritaId}, "journey-trip", { role: "rider", peer: 2 }, Date.now()); openTripsSheet(); const t = document.getElementById("trips-kept").textContent; closeTripsSheet(); window.__realStore().removeItem("hoodride_trips_" + ${ritaId}); return t; })()`);
  check(tripsFull === "Kept on this phone until you sign out", "storage full: Trips still kept (they make room)", tripsFull);
  // (round SI review) …but only HER trips make room: a phone full of other
  // things, none of her trips on it, can't keep the next
  const noTrips = await rita.eval(`tripsKeepable({ getItem: () => null, setItem: () => { throw new Error("QuotaExceededError"); }, removeItem: () => {}, key: () => "other", length: 5 })`);
  check(noTrips === false, "full of other things, no trips of hers: can't keep", noTrips);
  await rita.eval(`(window.storageOrNull = window.__realStore, true)`);
  await rita.eval(`(renderPlaces(), true)`);
  check((await rita.eval(`document.getElementById("places-kept").textContent`)) === "Saved on this phone until you sign out", "storage back: the usual line");
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("places-add");
  await fill(rita, { name: "Mom's", text: "4 Oak Ave" });
  await rita.click("place-save");
  await rita.waitFor(shown("places-sheet"), "the list");
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[2].click(), true)`);
  await fill(rita, { name: "Mom" });
  check(await rita.eval(`${shown("place-remove")}`), "an existing place: Remove offered");
  await rita.click("place-save");
  await rita.waitFor(shown("places-sheet"), "the list");
  const three = await rowsOf(rita);
  check(three.map((r) => [r.name, r.where, r.button]).join("|") === "Home,12 Elm St,Edit|Work,Pier 9,Edit|Mom,4 Oak Ave,Edit", "Home, Work, Mom — each with Edit", three);
  await rita.click("places-close");
  check((await rita.eval(`document.getElementById("places-note").textContent`)) === "Home · Work · +1", "the drawer: Home · Work · +1", await rita.eval(`document.getElementById("places-note").textContent`));
  check((await rita.eval(`document.querySelectorAll("#places-note bdi").length`)) === 3, "each name and the +1 isolated (right-to-left pages: '1+' — round SF)");
  await rita.eval(`(closeSettings(), true)`);

  step("the request form: her places the first chips; a tap fills the address and pin — and the driver gets those, never the name");
  await sees(rita, danId);
  await openChatWith(rita, danId);
  await rita.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await rita.click("btn-ride-action");
  await rita.waitFor(shown("req-sheet"), "the form");
  // (round SB review) on an ordinary phone (390×844) the saved chips' row
  // was squeezed to 0 px — there, but not seen, not tappable
  await rita.phone(390, 844);
  await rita.waitFor(`document.querySelector("#req-pickup-recent .req-chip") && document.getElementById("req-pickup-recent").getBoundingClientRect().height > 20`, "the chips' row has its height", 3000).catch(() => {});
  const chipSeen = await rita.eval(`(() => { const c = document.querySelector("#req-pickup-recent .req-chip"); c.scrollIntoView({ block: "nearest" }); const r = c.getBoundingClientRect(); const t = document.elementFromPoint(r.left + Math.min(20, r.width / 2), r.top + r.height / 2); return { h: Math.round(document.getElementById("req-pickup-recent").getBoundingClientRect().height), top: !!t && (t === c || c.contains(t)) }; })()`);
  check(chipSeen.h >= 30 && chipSeen.top, "a phone: the chips seen and tappable", chipSeen);
  const pickupChips = await chipsOf(rita, "pickup");
  check(pickupChips.slice(0, 3).join("|") === "Home|Work|Mom", "her places first, by name", pickupChips);
  await rita.eval(`(document.querySelector("#req-pickup-recent .req-chip").click(), true)`);
  check((await rita.eval(`document.getElementById("req-pickup-text").value`)) === "12 Elm St" && (await rita.eval(`!!reqForm.pickup`)), "Home: its address, its pin", await rita.eval(`document.getElementById("req-pickup-text").value`));
  await rita.eval(`(document.querySelectorAll("#req-dest-recent .req-chip")[1].click(), true)`);
  check((await rita.eval(`document.getElementById("req-dest-text").value`)) === "Pier 9", "Work as the destination: its address");
  // (round SC review) picking her pickup on the map, she edits Mom's
  // address from the drawer: back at the form, Mom's chip fills the NEW one
  await rita.click("req-pickup-pin");
  await rita.waitFor(`state.pickArmed === "pickup"`, "picking the pickup");
  await topBarOff(rita, "the request's pickup pin");
  await rita.eval(`(openSettings(), true)`);
  await rita.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, "Settings over the picker");
  await rita.click("btn-places");
  await rita.waitFor(shown("places-sheet"), "Saved places");
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[2].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Mom's form");
  await fill(rita, { text: "4 Oak Ave Apt 2" });
  await rita.click("place-save");
  await rita.waitFor(shown("places-sheet"), "the list");
  await rita.click("places-close");
  await rita.eval(`(closeSettings(), true)`);
  await rita.click("req-pick-back");
  await rita.waitFor(shown("req-sheet"), "back at the form");
  await rita.eval(`([...document.querySelectorAll("#req-pickup-recent .req-chip")].find((b) => b.textContent === "Mom").click(), true)`);
  check((await rita.eval(`document.getElementById("req-pickup-text").value`)) === "4 Oak Ave Apt 2", "Mom's chip: her new address", await rita.eval(`document.getElementById("req-pickup-text").value`));
  await rita.eval(`(document.querySelector("#req-pickup-recent .req-chip").click(), true)`);
  // (round SB review) picking her pickup on the map, she opens Settings and
  // pins a saved place: the request's pick ended properly — its form's
  // words kept for the next "Request ride", no markers or GPS left behind
  await rita.click("req-pickup-pin");
  await rita.waitFor(`state.pickArmed === "pickup"`, "picking the pickup");
  await rita.eval(`(openSettings(), true)`);
  await rita.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, "Settings over the picker");
  await rita.click("btn-places");
  await rita.waitFor(shown("places-sheet"), "Saved places");
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[1].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Work's form");
  await rita.click("place-pin");
  await rita.waitFor(`state.pickArmed === "place"`, "picking Work's pin");
  const leftover = await rita.eval(`({ form: !!reqForm, gps: !!state.reqGps, draft: !!reqDraft && reqDraft.values["req-dest-text"] === "Pier 9" })`);
  check(!leftover.form && !leftover.gps && leftover.draft, "the request's pick ended, its words kept", leftover);
  await rita.click("req-pick-back");
  await rita.waitFor(shown("place-sheet"), "Work's form again");
  await rita.click("place-cancel");
  await rita.waitFor(shown("places-sheet"), "the list");
  await rita.click("places-close");
  await rita.click("btn-ride-action");
  await rita.waitFor(shown("req-sheet"), "the form again, her words in it");
  check((await rita.eval(`document.getElementById("req-dest-text").value`)) === "Pier 9", "the destination she'd set, kept");
  await rita.click("req-send");
  await rita.waitFor(`state.ride && state.ride.status === "requested"`, "sent");
  await dan.waitFor(`realPeersById.has(${ritaId}) && !!realPeersById.get(${ritaId}).reqDetails`, "Dan: her request");
  // (round SK review) sideways, long words (Tamil): Accept stays on Chat's
  // row — it dropped under the list's fade
  await dan.phone(760, 360);
  await dan.waitFor(`!document.getElementById("btn-requests").classList.contains("hidden")`, "Dan: Requests");
  await dan.click("btn-requests");
  await dan.waitFor(`!document.getElementById("requests-sheet").classList.contains("hidden")`, "Dan: the list");
  const oneRow = await dan.eval(`(() => { const a = document.querySelector("#requests-list .req-row-accept"), c = document.querySelector("#requests-list .req-row-chat"); a.textContent = "பயணத்தை ஏற்கவும்"; c.textContent = "💬 அரட்டை"; const ra = a.getBoundingClientRect(), rc = c.getBoundingClientRect(); return { a: Math.round(ra.top), c: Math.round(rc.top), seen: ra.width > 0 && rc.width > 0 && rc.right <= innerWidth + 1 }; })()`);
  // (round SN review: the list really on screen — hidden, every top read 0)
  check(oneRow.seen && Math.abs(oneRow.a - oneRow.c) <= 2, "sideways, long words: Accept on Chat's row", oneRow);
  // (round SM review) …and a 320 px phone, its longest words (an ended
  // request's line in Tamil): inside each button — on one row they can't
  // wrap below each other any more, so a long word spilled past its edge
  await dan.phone(320, 568);
  const spill = await dan.eval(`(() => { const a = document.querySelector("#requests-list .req-row-accept"), c = document.querySelector("#requests-list .req-row-chat"); a.textContent = "கோரிக்கை நிராகரிக்கப்பட்டது"; c.textContent = "💬 அரட்டை"; const row = a.parentElement.getBoundingClientRect(); return [a, c].map((b) => { const r = b.getBoundingClientRect(); return { text: b.textContent, over: b.scrollWidth - b.clientWidth, inRow: r.left >= row.left - 1 && r.right <= row.right + 1, seen: r.width > 0 && row.width > 0 && row.right <= innerWidth + 1 }; }); })()`);
  check(spill.every((b) => b.seen && b.over <= 1 && b.inRow), "a small phone, long words: each button's words inside it", spill);
  await dan.eval(`(closeRequestsSheet(), renderRequests && renderRequests(), true)`).catch(() => {});
  await dan.phone(390, 844);
  // (round SK review, older) a small phone, a long "Send" (Russian): the
  // button within the screen — it ran off its edge
  await rita.phone(320, 568);
  await rita.eval(`(openChat(realPeersById.get(${danId})), true)`);
  await rita.waitFor(`!document.getElementById("chat").classList.contains("hidden")`, "Rita: the chat");
  const sendIn = await rita.eval(`(() => { const b = document.querySelector("#chat-form button"); const was = b.textContent; b.textContent = "Отправить"; const r = b.getBoundingClientRect(); b.textContent = was; return { right: Math.round(r.right), w: innerWidth }; })()`);
  check(sendIn.right <= sendIn.w, "a small phone, a long Send: within the screen", sendIn);
  await rita.phone(390, 844);
  const sent = await dan.eval(`JSON.stringify(realPeersById.get(${ritaId}).reqDetails)`);
  check(sent.includes("12 Elm St") && sent.includes("Pier 9") && !/Home|Work|Mom/.test(sent), "the driver: the addresses — no name", sent);
  // (round SF review) her request waiting, she pins a saved place; the app
  // reconnects: her pin step stays (every reconnect threw her out of it)
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[2].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Mom's form");
  await rita.click("place-pin");
  await rita.waitFor(`state.pickArmed === "place"`, "pinning Mom's");
  await rita.drop();
  await rita.waitFor(`!liveNow()`, "offline", 5000);
  await rita.restore();
  await rita.waitFor(`liveNow()`, "back online", 15000);
  await new Promise((r) => setTimeout(r, 1500));
  check((await rita.eval(`state.pickArmed`)) === "place", "a reconnect: still pinning Mom's", await rita.eval(`state.pickArmed`));
  // (round SF review) a ride starting meanwhile: back to the place, and once
  // she's done with it the map — not the places list over her ride
  await rita.eval(`(placePickForRide(), true)`);
  await rita.waitFor(shown("place-sheet"), "a ride's start: back at the place");
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("place-cancel");
  await new Promise((r) => setTimeout(r, 300));
  check(!(await rita.eval(shown("places-sheet"))), "done with the place: the map, not the list over the ride");
  // (round SG review) the editor open (not pinning) as a ride starts: done
  // with it, the map — the list opened over her ride
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[2].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Mom's form");
  await rita.eval(`(placePickForRide(), true)`);
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("place-cancel");
  await new Promise((r) => setTimeout(r, 300));
  check(!(await rita.eval(shown("places-sheet"))), "the editor open as a ride starts: then the map, not the list");
  // (round SH review) …nor Settings: the drawer stayed open over the ride
  check(!(await rita.eval(`document.getElementById("settings-sheet").classList.contains("open")`)), "…and not Settings either");
  await rita.eval(`(closeSettings(), true)`);
  // (round SI review) a pin from Settings, saved: the list open as a ride
  // starts — its Close: the map, not Settings over the ride
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[2].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Mom's form");
  await rita.click("place-pin");
  await rita.waitFor(`state.pickArmed === "place"`, "pinning Mom's");
  await rita.click("pick-set");
  await rita.waitFor(shown("place-sheet"), "Mom's form again");
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("place-save");
  await rita.waitFor(shown("places-sheet"), "the list");
  await rita.eval(`(placePickForRide(), true)`);
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("places-close");
  await new Promise((r) => setTimeout(r, 300));
  check(!(await rita.eval(`document.getElementById("settings-sheet").classList.contains("open")`)), "the list open as a ride starts: Close → the map, not Settings");
  // (round SI review) a re-read making her a driver: the Saved places row
  // gone at once (riders only)
  await rita.eval(`(state.mode = "driver", endPlacesForDriver(), true)`);
  check(await rita.eval(`document.getElementById("btn-places").classList.contains("hidden")`), "a driver now: no Saved places row");
  await rita.eval(`(state.mode = "rider", renderSettings(), true)`);
  // (round SG review) a leftover "a ride came" — the editor hidden by a
  // switch to driver, never closed — kept the list away at her next Save
  await rita.eval(`(placeAfterRide = true, endPlacesForDriver(), true)`);
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[2].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Mom's form");
  await rita.click("place-save");
  await rita.waitFor(shown("places-sheet"), "saved: the list, as always", 3000);
  await rita.click("places-close");
  await rita.eval(`(closeSettings(), true)`);
  // (round SG review) Dan accepts — a ride; she pins a saved place; the app
  // reconnects: still pinning (every reconnect in a ride threw her out)
  await dan.eval(`(openChat(realPeersById.get(${ritaId})), true)`);
  await dan.waitFor(`document.getElementById("btn-ride-action").textContent === "Accept ride"`, "Dan: Accept ride");
  await dan.click("btn-ride-action");
  const riding = `state.ride && ["connected", "arrived"].includes(state.ride.status)`;
  await rita.waitFor(riding, "Rita's ride started", 15000);
  await new Promise((r) => setTimeout(r, 1000));
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[2].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "Mom's form (in the ride)");
  // (round SH review) her name box cleared, then the pin: the title said
  // "Add a place" for a place she was editing
  await rita.eval(`(document.getElementById("place-name").value = "", true)`);
  await rita.click("place-pin");
  await rita.waitFor(`state.pickArmed === "place"`, "pinning Mom's (in the ride)");
  await rita.drop();
  await rita.waitFor(`!liveNow()`, "offline", 5000);
  await rita.restore();
  await rita.waitFor(`liveNow() && hydrated`, "back online", 15000);
  await new Promise((r) => setTimeout(r, 1500));
  check((await rita.eval(`state.pickArmed`)) === "place", "in a ride, a reconnect: still pinning Mom's", await rita.eval(`state.pickArmed`));
  // (Set — the editor drawn again with the pin: the title from the box
  // before — round SH review)
  await rita.click("pick-set");
  await rita.waitFor(shown("place-sheet"), "back at Mom's");
  check((await rita.eval(`document.getElementById("place-title").textContent`)) === "Mom", "the title: the place's name, not 'Add a place'", await rita.eval(`document.getElementById("place-title").textContent`));
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("place-cancel");
  await new Promise((r) => setTimeout(r, 300));
  await rita.eval(`(closePlacesSheet(), closeSettings(), true)`);
  await rita.click("btn-endride");
  await rita.waitFor(`!state.ride`, "Rita: the ride ended");
  // (after the ride: Dan on the map again, his chat open — for the form)
  await dan.waitFor(`!state.ride`, "Dan: the ride ended", 15000);
  if (!(await dan.eval(`state.online`))) await goOnline(dan);
  await sees(rita, danId);
  await openChatWith(rita, danId);
  await rita.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride again", 15000);

  // (round SA review) a long place on a wide screen: within the form (cut
  // with "…"), never spilling past it
  await rita.phone(844, 390);
  await rita.click("btn-ride-action");
  await rita.waitFor(shown("req-sheet"), "the form again (sideways)");
  const fits = await rita.eval(`(() => {
    const box = document.getElementById("req-pickup-recent");
    const b = document.createElement("button");
    b.className = "btn btn-small req-chip";
    b.textContent = "A very long recent address ".repeat(8);
    box.append(b);
    box.classList.remove("hidden");
    // (no chip wider than its row; the form never scrolls sideways — the
    // row of chips does, with saved places in it)
    const body = document.getElementById("req-body");
    const out = b.getBoundingClientRect().width <= box.getBoundingClientRect().width + 1 && body.scrollWidth <= body.clientWidth + 1;
    b.remove();
    return out;
  })()`);
  check(fits, "a long chip: within the form");
  await rita.eval(`(closeRequestForm(), true)`);

  // (round SC review) her recent places with saved ones, on a small phone:
  // all seen — one sideways row of everything hid them past the edge
  await rita.phone(360, 640);
  await rita.eval(`(window.__rp = HoodTripStore.recentPlaces, HoodTripStore.recentPlaces = () => [(() => { const h = HoodTripStore.readPlaces(localStorage, ${ritaId}).find((p) => p.kind === "home"); return { text: "12 Elm St", lat: h.lat + 0.002, lng: h.lng, pin: true, at: Date.now() + 1 }; })(), ...["1 Ash St", "Pier 9", "3 Cod Ln"].map((text, i) => ({ text, lat: 0.001, lng: 0.001, pin: text === "Pier 9", at: Date.now() - i }))], true)`);
  await rita.click("btn-ride-action");
  await rita.waitFor(shown("req-sheet"), "the form (small phone)");
  await rita.eval(FINISH);
  // (round SF review) her places scrolled along, then a pin placed: the row
  // where she'd left it (it went back to the start)
  {
    const extra = await rita.eval(`(() => { const ids = []; for (let i = 0; i < 6; i++) { const r = HoodTripStore.savePlace(localStorage, ${ritaId}, { kind: "own", name: i === 0 ? "My grandmother's house by the old mill" : "Extra " + i, text: "x " + i }); ids.push(r.place.id); } return ids; })()`);
    await rita.eval(`(closeRequestForm(), true)`);
    await rita.click("btn-ride-action");
    await rita.waitFor(shown("req-sheet"), "the form, many places");
    await rita.eval(FINISH);
    // (round SK review) a long saved name: at most 70% of the screen — the
    // next chips peek in (the recent chips' rule overrode it: whole row)
    const capped = await rita.eval(`(() => { const c = [...document.querySelectorAll("#req-pickup-recent .req-chip-saved")].find((x) => x.textContent.startsWith("My grandmother")); return { w: Math.round(c.getBoundingClientRect().width), max: Math.round(innerWidth * 0.7) }; })()`);
    check(capped.w <= capped.max + 1, "a long saved name: at most 70% of the screen", capped);
    const moved = await rita.eval(`(() => { const row = document.querySelector("#req-pickup-recent .req-saved-row"); row.scrollLeft = 80; return row.scrollLeft; })()`);
    await new Promise((r) => setTimeout(r, 200));
    await rita.click("req-pickup-pin");
    await rita.waitFor(`state.pickArmed === "pickup"`, "picking the pickup");
    await rita.click("req-pick-back");
    await rita.waitFor(shown("req-sheet"), "back at the form");
    await new Promise((r) => setTimeout(r, 300));
    const kept = await rita.eval(`document.querySelector("#req-pickup-recent .req-saved-row").scrollLeft`);
    check(moved > 40 && Math.abs(kept - moved) < 2, "her places' row: where she'd left it", { moved, kept });
    // (round SJ review) …but a NEW form starts at its start (Home first) —
    // the last form's scroll carried into the next
    await rita.eval(`(closeRequestForm(), true)`);
    await rita.click("btn-ride-action");
    await rita.waitFor(shown("req-sheet"), "a new form");
    await new Promise((r) => setTimeout(r, 300));
    check((await rita.eval(`document.querySelector("#req-pickup-recent .req-saved-row").scrollLeft`)) === 0, "a new form: her places' row at its start");
    await rita.eval(`(() => { for (const id of ${JSON.stringify(extra)}) HoodTripStore.removePlace(localStorage, ${ritaId}, id); closeRequestForm(); return true; })()`);
    await rita.click("btn-ride-action");
    await rita.waitFor(shown("req-sheet"), "the form again");
    await rita.eval(FINISH);
  }
  const recentSeen = await rita.eval(`(() => {
    const box = document.getElementById("req-pickup-recent");
    const b = box.getBoundingClientRect();
    const recent = [...box.querySelectorAll(".req-chip:not(.req-chip-saved)")];
    // (round SO review: the box itself on the screen, and her saved ones
    // there — their own sideways row, inside the box)
    const row = box.querySelector(".req-saved-row"), rr = row && row.getBoundingClientRect();
    return {
      n: recent.length,
      out: recent.filter((c) => { const r = c.getBoundingClientRect(); return r.left < b.left - 1 || r.right > b.right + 1; }).map((c) => c.textContent),
      onScreen: b.width > 0 && b.left >= -1 && b.right <= innerWidth + 1,
      saved: !!row && row.querySelectorAll(".req-chip-saved").length > 0 && rr.left >= b.left - 1 && rr.right <= b.right + 1,
    };
  })()`);
  check(recentSeen.n === 3 && recentSeen.out.length === 0 && recentSeen.onScreen && recentSeen.saved, "a small phone: her recent places all seen, saved ones too", recentSeen);
  // (round SK review) Home is pinned at its door; a recent "12 Elm St"
  // pinned 200 m off (the back gate) is another spot: offered too
  check(await rita.eval(`[...document.querySelectorAll("#req-pickup-recent .req-chip:not(.req-chip-saved)")].some((c) => c.textContent === "12 Elm St")`), "a recent place at a saved one's words, pinned elsewhere: offered");
  // (round SJ review) a recent place's words — its date, for a pinned one —
  // cut only when the row itself is too narrow (a 70%-of-screen cap cut
  // them with room to spare)
  const cutWithRoom = await rita.eval(`(() => {
    const box = document.getElementById("req-pickup-recent");
    const b = document.createElement("button");
    b.className = "btn btn-small req-chip";
    b.textContent = "📍 Pinned place · Dec 9, 2026 — a long one, longer than the row itself";
    box.append(b);
    const room = box.getBoundingClientRect().width;
    const w = b.getBoundingClientRect().width;
    const cut = b.scrollWidth > b.clientWidth + 1;
    b.remove();
    return { room: Math.round(room), w: Math.round(w), cut };
  })()`);
  // (round SK review) …and never cut: a long one wraps — its date is what
  // tells pinned places apart (cut on small phones in pt-BR, ms, ta, sw)
  // (round SL review: …and within the row — not cut but run off the edge)
  check(!cutWithRoom.cut && cutWithRoom.w <= cutWithRoom.room + 1, "a recent place's words: never cut — a long one wraps, within the row", cutWithRoom);
  // (round SI review) Work saved as words only; a recent "Pier 9" PINNED —
  // more exact: offered still (the words alone hid it)
  check(await rita.eval(`[...document.querySelectorAll("#req-dest-recent .req-chip:not(.req-chip-saved)")].some((c) => c.textContent === "Pier 9")`), "a pinned recent place at a saved place's words (no pin): offered");
  // (round SL review) a place saved with a pin and no words — her gate —
  // and a recent pickup that was that pin: offered once, by name (no words
  // to match by, so the recent one came too, "📍 Pinned place")
  {
    await rita.eval(`(closeRequestForm(), true)`);
    const gate = await rita.eval(`(() => { const r = HoodTripStore.savePlace(localStorage, ${ritaId}, { kind: "own", name: "Gate", text: "", lat: 40.7301, lng: -74.0101, pin: true }); return r.place ? r.place.id : "not saved: " + JSON.stringify(r); })()`);
    check(typeof gate !== "string" || !gate.startsWith("not saved"), "a pin-only place saved", gate);
    // (round ST review) reopened: its note said at once (no typing) — and
    // its pin cleared, gone
    await rita.eval(`(openPlaceEditor(HoodTripStore.readPlaces(localStorage, ${ritaId}).find((p) => p.id === ${JSON.stringify(gate)})), true)`);
    // (round SU review: the editor really there, the note in sight)
    const reopened = await rita.eval(`(() => { const e = document.getElementById("place-pinonly"), r = e.getBoundingClientRect(); return { editor: !document.getElementById("place-sheet").classList.contains("hidden"), seen: r.width > 0 && r.height > 0 && r.top >= 0 && r.bottom <= innerHeight && ((t) => t === e || e.contains(t))(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)) }; })()`);
    check(reopened.editor && reopened.seen && (await pinOnlyNote(rita)) === "Without an address, this place can only be a pickup.", "a pin-only place reopened: 'only a pickup' said, in sight", reopened);
    await rita.click("place-pin-clear");
    check((await pinOnlyNote(rita)) === null, "its pin cleared: the note gone");
    await rita.eval(`(closePlaceEditor(), closePlacesSheet && closePlacesSheet(), true)`).catch(() => {});
    await rita.eval(`(HoodTripStore.recentPlaces = () => [{ text: "", lat: 40.7301, lng: -74.0101, pin: true, at: Date.now() }], true)`);
    await rita.click("btn-ride-action");
    await rita.waitFor(shown("req-sheet"), "the form (a pin-only place)");
    await rita.eval(FINISH);
    const pinOnly = await rita.eval(`({ saved: [...document.querySelectorAll("#req-pickup-recent .req-chip-saved")].map((c) => c.textContent).filter((t) => t.includes("Gate")), recent: [...document.querySelectorAll("#req-pickup-recent .req-chip:not(.req-chip-saved)")].map((c) => c.textContent) })`);
    check(pinOnly.saved.length === 1 && pinOnly.recent.length === 0, "a pin-only saved place and its pin as a recent pickup: offered once, by name", pinOnly);
    await rita.eval(`(closeRequestForm(), HoodTripStore.removePlace(localStorage, ${ritaId}, ${JSON.stringify(gate)}), true)`);
  }
  await rita.eval(`(HoodTripStore.recentPlaces = window.__rp, closeRequestForm(), true)`);
  await rita.phone(390, 844);

  step("up to 10 in all: the 11th refused — 'Add a place' off, said why");
  await rita.eval(`(() => { for (let i = 0; i < 7; i++) HoodTripStore.savePlace(localStorage, ${ritaId}, { kind: "own", name: "P" + i, text: "addr " + i }); return true; })()`);
  await openPlaces(rita);
  check(await rita.eval(`document.getElementById("places-add").disabled && ${shown("places-full")}`), "10: Add off, 'Up to 10 places — remove one to add another'");
  // (round SG review) 10 places on a short screen: the list scrolls (its
  // "more below" shadow), Add and Close always in sight — a taller list
  // pushed Close below the screen, sideways and on a small phone
  for (const [w, h] of [[760, 360], [320, 568]]) {
    await rita.phone(w, h);
    await new Promise((r) => setTimeout(r, 300));
    const fit = await rita.eval(`(() => { const ok = (id) => { const r = document.getElementById(id).getBoundingClientRect(); return r.bottom <= innerHeight && r.top >= 0; }; const l = document.getElementById("places-list"); return { close: ok("places-close"), add: ok("places-add"), scrolls: l.scrollHeight > l.clientHeight }; })()`);
    check(fit.close && fit.add && fit.scrolls, `${w}×${h}, 10 places: Add and Close in sight, the list scrolls`, fit);
  }
  await rita.phone(390, 844);
  await rita.click("places-close");
  // (round SE review) 10 kept, no Home: Home's Add off too — it said so only
  // after she'd typed one
  await rita.eval(`(() => { const h = HoodTripStore.readPlaces(localStorage, ${ritaId}).find((p) => p.kind === "home"); HoodTripStore.removePlace(localStorage, ${ritaId}, h.id); HoodTripStore.savePlace(localStorage, ${ritaId}, { kind: "own", name: "P7", text: "addr 7" }); return true; })()`);
  await rita.click("btn-places");
  await rita.waitFor(shown("places-sheet"), "the list (10, no Home)");
  check(await rita.eval(`(() => { const b = document.querySelectorAll("#places-list .place-edit")[0]; return b.textContent === "Add" && b.disabled; })()`), "10 kept: Home's Add off");
  // (round SE review) a double tap on Close: its second tap landed on the
  // drawer under it — on a small phone (320×568) its language button, the
  // language list opened
  // (round SI review) the list scrolled, closed, opened again: at its top
  await rita.eval(`(document.getElementById("places-list").scrollTop = 100, true)`);
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("places-close");
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("btn-places");
  await rita.waitFor(shown("places-sheet"), "the list again");
  check((await rita.eval(`document.getElementById("places-list").scrollTop`)) === 0, "opened again: at its top", await rita.eval(`document.getElementById("places-list").scrollTop`));
  await rita.phone(320, 568);
  const smallClicks = await doubleTap(rita, "places-close");
  const after = await rita.eval(`({ list: ${shown("places-sheet")}, lang: ${shown("lang-sheet")} })`);
  check(!after.list && !after.lang && smallClicks.length === 2 && smallClicks[1] === "places-backdrop", "a double tap on Close: closed — the second on its fading backdrop, nothing under it opened", { ...after, smallClicks, realGapMs: smallClicks.realGapMs });
  // (round SF review) sideways, the drawer's backdrop under Close: the
  // second tap closed the drawer too
  await rita.phone(760, 360);
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("btn-places");
  await rita.waitFor(shown("places-sheet"), "the list (sideways)");
  const sideClicks = await doubleTap(rita, "places-close");
  const side = await rita.eval(`({ list: ${shown("places-sheet")}, drawer: document.getElementById("settings-sheet").classList.contains("open") })`);
  check(!side.list && side.drawer && sideClicks.length === 2 && sideClicks[1] === "places-backdrop", "sideways, a double tap on Close: the list closed, the second on its fading backdrop, the drawer stays", { ...side, sideClicks, realGapMs: sideClicks.realGapMs });
  await rita.phone(390, 844);
  // (owner, 2026-12-09) Close, then a quick tap on ANOTHER row of the
  // drawer: it opens. A 0.6 s "ignore every tap" after Trips' or Saved
  // places' Close ate it — the row lit up, nothing opened. Now Google's
  // way: the closed sheet's backdrop takes taps only while it fades (0.2
  // s). Finger taps; the clicks' real times measured in the page: a slow
  // run can't make the old 0.6 s pass unseen
  const centerOf = (id) => rita.eval(`(() => { const e = document.getElementById(${JSON.stringify(id)}); e.scrollIntoView({ block: "nearest" }); const r = e.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  const tapId = async (id) => {
    const at = await centerOf(id);
    await rita.fingerTap(at.x, at.y, 80);
    return at;
  };
  await rita.eval(`(() => { if (!window.__tapLog) { window.__tapLog = []; addEventListener("click", (e) => window.__tapLog.push({ t: "click", now: performance.now() }), { capture: true }); } return true; })()`);
  const clickToClick = () => rita.eval(`(() => { const c = window.__tapLog; return c.length < 2 ? null : Math.round(c[c.length - 1].now - c[c.length - 2].now); })()`);
  const quick = [];
  for (const [opener, sheet, close, next, nextSheet, nextClose] of [
    ["btn-places", "places-sheet", "places-close", "btn-trips", "trips-sheet", "trips-close"],
    ["btn-trips", "trips-sheet", "trips-close", "btn-phone", "phone-sheet", "phone-cancel"],
  ]) {
    await new Promise((r) => setTimeout(r, 700));
    await tapId(opener);
    await rita.waitFor(shown(sheet), sheet);
    await new Promise((r) => setTimeout(r, 700));
    const closeAt = await centerOf(close);
    const nextAt = await centerOf(next);
    await rita.fingerTaps([closeAt, nextAt], { gapMs: 300 });
    const real = await clickToClick();
    await new Promise((r) => setTimeout(r, 300));
    const opened = await rita.eval(shown(nextSheet));
    quick.push({ after: close, next, opened, real });
    if (opened) {
      await new Promise((r) => setTimeout(r, 700));
      await rita.click(nextClose);
    }
  }
  check(quick.every((q) => q.opened && q.real !== null && q.real < 600), "Close, then another row right after (its click under 0.6 s after Close's): it opens", quick);
  // (round SE review) Trips: a quick double tap on its Close — closed,
  // nothing under it opened (its second tap on the fading backdrop), the
  // drawer stays
  await new Promise((r) => setTimeout(r, 700));
  await tapId("btn-trips");
  await rita.waitFor(shown("trips-sheet"), "Trips (a double tap)");
  // (under Close, once it's gone: a drawer row — else this proves nothing)
  const underTripsClose = await rita.eval(`(() => { const r = document.getElementById("trips-close").getBoundingClientRect(); const x = r.left + r.width / 2, y = r.top + r.height / 2; const s = document.getElementById("trips-sheet"), b = document.getElementById("trips-backdrop"); s.style.visibility = b.style.visibility = "hidden"; const e = document.elementFromPoint(x, y); s.style.visibility = b.style.visibility = ""; const row = e && e.closest(".drawer-row, #settings-backdrop"); return row ? "row:" + (row.id || row.className) : "none:" + (e && (e.id || e.className)); })()`);
  check(String(underTripsClose).startsWith("row:"), "under Trips' Close: a drawer row (or the drawer's backdrop)", underTripsClose);
  const tripsClicks = await doubleTap(rita, "trips-close");
  const tripsDbl = await rita.eval(`({ open: [...document.querySelectorAll('[role="dialog"]')].filter((d) => d.id !== "settings-sheet" && !d.classList.contains("hidden")).map((d) => d.id), drawer: document.getElementById("settings-sheet").classList.contains("open") })`);
  check(tripsDbl.open.length === 0 && tripsDbl.drawer && tripsClicks.length === 2 && tripsClicks[1] === "trips-backdrop", "Trips: a quick double tap on Close — closed, the second on its fading backdrop, the drawer stays", { ...tripsDbl, tripsClicks, realGapMs: tripsClicks.realGapMs });
  // …and just opened: a quick finger tap INSIDE it is taken (the old
  // just-shown guard ate any tap for 0.6 s; Google's guards nothing)
  await new Promise((r) => setTimeout(r, 700));
  await tapId("btn-places");
  await rita.waitFor(shown("places-sheet"), "the list (quick taps)");
  // (10 kept: Add is off — a place's own Edit instead)
  const editAt = await rita.eval(`(() => { const b = [...document.querySelectorAll("#places-list .place-edit")].find((x) => !x.disabled); const r = b.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  await rita.fingerTap(editAt.x, editAt.y, 80);
  const editMs = await clickToClick();
  const addOpened = await rita.eval(shown("place-sheet"));
  check(addOpened && editMs !== null && editMs < 600, "just opened, a tap inside right after: Edit opens the editor", { addOpened, editMs });
  // …and in the editor, just opened, its Cancel as quick
  await tapId("place-cancel");
  const cancelMs = await clickToClick();
  const cancelTaken = await rita.eval(`({ editor: ${shown("place-sheet")}, list: ${shown("places-sheet")} })`);
  check(!cancelTaken.editor && cancelTaken.list && cancelMs !== null && cancelMs < 600, "…its Cancel, as quick: back to the list", { ...cancelTaken, cancelMs });
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("places-close");
  await rita.eval(`(closeSettings(), true)`);
  // (round SC review) location blocked: away and back reloads once (to
  // pick up a change in Settings) — not with a place being typed
  step("location blocked, a place half typed: away and back — nothing lost");
  await rita.locationPermission("denied");
  await rita.eval(`(document.getElementById("btn-locate").click(), true)`);
  await rita.waitFor(`loc.status === "denied"`, "location blocked, as the app sees it");
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[3].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "a place's form");
  await rita.eval(`(document.getElementById("place-name").value = "Gym", true)`);
  const before = await rita.eval(`String(performance.timeOrigin)`);
  await rita.eval(HIDE);
  await rita.eval(SHOW);
  await new Promise((r) => setTimeout(r, 3000));
  check((await rita.eval(`String(performance.timeOrigin)`)) === before, "not reloaded on return with a place being typed");
  check(await rita.eval(`${shown("place-sheet")} && document.getElementById("place-name").value === "Gym"`), "what she typed still there");
  await rita.click("place-cancel");
  await rita.waitFor(shown("places-sheet"), "the list");
  await rita.click("places-close");
  await rita.eval(`(closeSettings(), true)`);
  await rita.locationPermission("granted");

  // (round SD review) new Terms held while she pins a place; meanwhile she
  // opens and closes her phone form from the drawer: its close fired the
  // held reload — the place she was pinning gone
  step("new Terms held during a place's pin: closing another form doesn't reload over it");
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[3].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "a place's form");
  await rita.eval(`(document.getElementById("place-name").value = "Gym", true)`);
  await rita.click("place-pin");
  await rita.waitFor(`state.pickArmed === "place"`, "pinning it");
  // (as refusedReload("terms") leaves it with the pick on — carformupdate.mjs
  // proves the refusal itself)
  await rita.eval(`(reloadAfterCarForm = true, true)`);
  const atTerms = await rita.eval(`String(performance.timeOrigin)`);
  await rita.eval(`(openSettings(), openPhoneSheet(), true)`);
  await rita.waitFor(`phoneSheetOpen()`, "her phone form");
  await rita.click("phone-cancel");
  await new Promise((r) => setTimeout(r, 2000));
  check((await rita.eval(`String(performance.timeOrigin)`)) === atTerms, "not reloaded: her place still being pinned");
  check(await rita.eval(`state.pickArmed === "place" && !!placeDraft && placeDraft.name === "Gym"`), "the pick and what she typed still there");
  await rita.eval(`(reloadAfterCarForm = false, true)`);
  // (the drawer can't open over a pin any more — the top bar is off then,
  // 2026-12-09: the drawer was opened by script above, as an older app could)
  await rita.eval(`(closeSettings(), true)`);
  await rita.click("req-pick-back");
  await rita.waitFor(shown("place-sheet"), "back at the form");
  check(await rita.eval(`state.pickArmed === null && document.getElementById("place-name").value === "Gym"`), "back at the place, as typed");
  await rita.click("place-cancel");
  await rita.waitFor(shown("places-sheet"), "the list");
  await rita.click("places-close");
  await rita.eval(`(closeSettings(), true)`);

  // (round SE review; the top bar off while pinning — 2026-12-09) new Terms
  // held for a place being pinned: Drive can't be tapped meanwhile; the
  // reload comes once she's done with the place
  step("new Terms held for a place being pinned: Drive off; the reload once she leaves the place");
  await openPlaces(rita);
  await rita.eval(`(document.querySelectorAll("#places-list .place-edit")[3].click(), true)`);
  await rita.waitFor(shown("place-sheet"), "a place's form");
  await rita.click("place-pin");
  await rita.waitFor(`state.pickArmed === "place"`, "pinning it");
  await rita.eval(`(reloadAfterCarForm = true, true)`);
  const atHeld = await rita.eval(`String(performance.timeOrigin)`);
  check(await rita.eval(`document.getElementById("btn-mode").disabled`), "Drive off while pinning");
  await rita.click("req-pick-back");
  await rita.waitFor(shown("place-sheet"), "back at the place");
  check((await rita.eval(`String(performance.timeOrigin)`)) === atHeld, "not reloaded with the place open");
  await new Promise((r) => setTimeout(r, 700));
  await rita.click("place-cancel");
  await rita.waitFor(`String(performance.timeOrigin) !== ${JSON.stringify(atHeld)}`, "reloaded for the Terms once she left it", 15000);
  await rita.waitFor(`typeof liveNow === "function" && liveNow()`, "live again", 15000);

  // (round SF review) Firefox brings a button's disabled back after a reload
  // (Mozilla bug 654072): reloaded mid-pin, the account picture came back
  // off — Settings out of reach. As Firefox would: off before the app runs
  step("a reload with the account picture left off (as Firefox restores it): the app turns it back on");
  await rita.onEveryPage(`new MutationObserver((_, o) => { const b = document.getElementById("btn-account"); if (b) { b.disabled = true; o.disconnect(); } }).observe(document, { childList: true, subtree: true });`);
  const atFx = await rita.eval(`String(performance.timeOrigin)`);
  await rita.eval(`(location.reload(), true)`).catch(() => {});
  await rita.waitFor(`String(performance.timeOrigin) !== ${JSON.stringify(atFx)}`, "reloaded", 15000);
  await rita.waitFor(`typeof liveNow === "function" && liveNow()`, "live again", 15000);
  check(!(await rita.eval(`document.getElementById("btn-account").disabled`)), "the account picture on — Settings in reach");

  // (the plan: riders only — a driver's form has no places: round SB)
  step("a driver: no Saved places row");
  await dan.eval(`(openSettings(), true)`);
  await dan.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, "Dan: Settings");
  check(await dan.eval(`document.getElementById("btn-places").classList.contains("hidden")`), "Dan (driving): no Saved places");
  await dan.eval(`(closeSettings(), true)`);

  step("signed out: her places gone from the phone");
  // (round SS review: the key the check looks for IS where they're kept —
  // a renamed key passed "nothing kept" with her places still there)
  const keptBefore = await rita.eval(`({ n: HoodTripStore.readPlaces(localStorage, ${ritaId}).length, keyed: Object.keys(localStorage).some((k) => k.startsWith("hoodride_places_")) })`);
  check(keptBefore.n > 0 && keptBefore.keyed, "before sign-out: her places kept, under hoodride_places_", keptBefore);
  await signOut(rita);
  const keptAfter = await rita.eval(`({ n: HoodTripStore.readPlaces(localStorage, ${ritaId}).length, keyed: Object.keys(localStorage).some((k) => k.startsWith("hoodride_places_")) })`);
  check(keptAfter.n === 0 && !keptAfter.keyed, "nothing kept after sign-out", keptAfter);

  step("the demo: the same, on the page only");
  const vic = await browser.visitor("BT-SpDemo");
  vic.formByHand = true;
  await vic.goto(`${BASE}/?demo=1`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1`, "the demo", 15000);
  await openPlaces(vic);
  // (round SS review: nothing NEW in the phone's storage at all — not only
  // no key of one name)
  await vic.eval(`(window.__keysBefore = Object.keys(localStorage).map((k) => k + "=" + localStorage.getItem(k)), true)`);
  await vic.eval(`(document.querySelectorAll("#places-list .place-edit")[0].click(), true)`);
  await fill(vic, { text: "Demo Home St" });
  await vic.click("place-save");
  await vic.waitFor(shown("places-sheet"), "the list");
  const demoStore = await vic.eval(`(() => { const now = Object.keys(localStorage).map((k) => k + "=" + localStorage.getItem(k)); return { added: now.filter((x) => !window.__keysBefore.includes(x)), shown: document.getElementById("places-list").textContent.includes("Demo Home St") }; })()`);
  check(demoStore.shown && demoStore.added.length === 0, "the demo: saved on the page, nothing in the phone's storage", demoStore);
  // (round SS review) …and the phone number's sheet says the same as its
  // neighbours: "Kept on this phone until you sign out" isn't true there
  const phoneLines = await vic.eval(`(() => { openPhoneSheet(); const l = [...document.querySelectorAll("#phone-sheet p.muted")].map((p) => p.textContent); closePhoneSheet(); return l; })()`);
  check(phoneLines.includes("In the demo: on this page only") && !phoneLines.some((l) => l.includes("Kept on this phone until you sign out")), "the demo: the phone sheet says 'on this page only'", phoneLines);
  await vic.click("places-close");
  await vic.eval(`(closeSettings(), openPeerCard(drivers[0]), true)`);
  await vic.click("btn-msg");
  await vic.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  check((await chipsOf(vic, "pickup"))[0] === "Home", "the demo: Home the first chip", await chipsOf(vic, "pickup"));
  check([rita, dan, vic].every((p) => p.errors.length === 0), "no page errors", [rita.errors, dan.errors, vic.errors]);
});
