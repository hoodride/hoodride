// The request form (owner, 2026-12-05: never silently lose what she typed)
// is held through the app's QUIET reloads, as the car form is
// (carformupdate.mjs): a new version while she's out of the app (copying an
// address from a maps app), and back from location Settings (the form asks
// her to allow it). Found by round U3's review, 2026-12-05.
import { journey, step, check, server } from "./cdp.mjs";

const HIDE = `(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => true }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`;
const SHOW = `(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => false }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`;
const FORM_OPEN = `!document.getElementById("req-sheet").classList.contains("hidden")`;

await journey("requestformupdate: a new version with the request form open — no reload; back from location Settings — reloaded; nothing typed lost", async (browser) => {
  step("Ria opens a request form and starts filling it in");
  const p = await browser.person("BT-ReqUpdRia");
  await p.phone(390, 844);
  await p.open();
  await p.waitFor(`typeof liveNow === "function" && liveNow()`, "the app live", 15000);
  await p.eval(`(openRequestForm(ensurePeer({ id: 999000888, name: "Zed" })), true)`);
  await p.waitFor(FORM_OPEN, "the form open");
  await p.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-note").value = "2 bags", true)`);

  step("a new version is deployed; she steps out of the app: no reload");
  await server("new_build");
  await p.drop();
  await p.restore();
  await p.waitFor(`serverBuild === "journey-new-build" && liveNow()`, "the app knows of the new version", 15000);
  const loads = String(await p.eval(`performance.timeOrigin`));
  await p.eval(HIDE);
  await new Promise((r) => setTimeout(r, 3000));
  check(String(await p.eval(`performance.timeOrigin`)) === loads, "not reloaded while the form is open");
  await p.eval(SHOW);
  check(await p.eval(`${FORM_OPEN} && document.getElementById("req-dest-text").value === "Riverside Mall" && document.getElementById("req-note").value === "2 bags"`), "back: the form and what she typed still there");

  step("…and while she picks a place on the map: no reload either");
  await p.click("req-pickup-pin");
  await p.waitFor(`state.pickArmed === "pickup"`, "picking");
  await p.eval(HIDE);
  await new Promise((r) => setTimeout(r, 3000));
  check(String(await p.eval(`performance.timeOrigin`)) === loads, "not reloaded while picking");
  await p.eval(SHOW);
  await p.click("req-pick-back");
  await p.waitFor(FORM_OPEN, "the form back");

  // (round AA4 review; owner, 2026-12-06) the form closed, her trip kept
  // for the next driver (declined, or she looked at the map): a quiet
  // reload wiped it — the next form came up empty, nothing said
  step("the form closed, her trip kept: out of the app — no reload, the next form has it");
  await p.click("req-cancel");
  await p.waitFor(`!(${FORM_OPEN}) && !!reqDraft`, "closed, her trip kept");
  await p.eval(HIDE);
  await new Promise((r) => setTimeout(r, 3000));
  check(String(await p.eval(`performance.timeOrigin`)) === loads, "not reloaded while her trip is kept");
  await p.eval(SHOW);
  await p.eval(`(openRequestForm(ensurePeer({ id: 999000889, name: "Yan" })), true)`);
  await p.waitFor(FORM_OPEN, "the next driver's form");
  check(await p.eval(`document.getElementById("req-dest-text").value === "Riverside Mall" && document.getElementById("req-note").value === "2 bags"`), "the next form: her trip, as typed");

  // (round AS4 review, owner 2026-12-07) the form now needs live GPS for
  // "Current location": back from Settings with it OPEN, the reload that
  // takes the new "allow" goes ahead too (iPhone Safari keeps its "no" for
  // the open page) — held, she was stuck on "Set where to pick you up".
  // What she typed crosses it; Request ride brings it back
  step("location blocked, the form filled in: away (to Settings) and back — reloaded for the new 'allow', nothing lost");
  await p.locationPermission("denied");
  // (blocked for real: a reading asked for with the browser's "no" —
  // loc.status is read-only, setting it did nothing: round AB, 2026-12-06)
  await p.eval(`(loc.requestCheck(), true)`);
  await p.waitFor(`loc.status === "denied"`, "location blocked");
  const before = String(await p.eval(`performance.timeOrigin`));
  await p.eval(HIDE);
  await p.eval(SHOW);
  await p.waitFor(`performance.timeOrigin !== ${before} && typeof liveNow === "function" && liveNow()`, "reloaded for the new 'allow', the form open", 15000);
  check(await p.eval(`!!reqDraft && reqDraft.values["req-dest-text"] === "Riverside Mall" && reqDraft.values["req-note"] === "2 bags"`), "what she typed crossed the reload", await p.eval(`JSON.stringify(reqDraft)`));
  await p.eval(`(openRequestForm(ensurePeer({ id: 999000890, name: "Xia" })), true)`);
  await p.waitFor(FORM_OPEN, "the form again");
  check(await p.eval(`document.getElementById("req-note").value === "2 bags"`), "the form: what she typed, back");

  // (owner "C", 2026-12-06) the form closed, her trip kept, back from
  // Settings: the reload that takes the new "allow" goes ahead — her trip
  // crosses it in this tab, read and deleted as the page starts (it was
  // held for the trip, then offered as a tap: never made, or her trip gone
  // — rounds AB/AC/AD)
  step("her trip kept, back from location Settings: reloaded — her trip still there");
  await p.eval(`(closeRequestForm(), true)`);
  check(await p.eval(`draftKept()`), "(her trip kept, the form closed)");
  // (blocked for real: a reading asked for with the browser's "no" —
  // loc.status is read-only, setting it did nothing: round AB, 2026-12-06)
  await p.eval(`(loc.requestCheck(), true)`);
  await p.waitFor(`loc.status === "denied"`, "location blocked");
  const kept = String(await p.eval(`performance.timeOrigin`));
  await p.eval(HIDE);
  await p.eval(SHOW);
  await p.waitFor(`performance.timeOrigin !== ${kept} && typeof liveNow === "function" && liveNow()`, "reloaded for the new 'allow'", 15000);
  check(await p.eval(`!!reqDraft && reqDraft.values["req-dest-text"] === "Riverside Mall" && reqDraft.values["req-note"] === "2 bags"`), "her trip crossed the reload", await p.eval(`JSON.stringify(reqDraft)`));
  check(await p.eval(`sessionStorage.getItem("hoodride_trip_across_reload") === null`), "…and isn't kept on the phone: read and gone");
  await p.eval(`(openRequestForm(ensurePeer({ id: 999000890, name: "Xia" })), true)`);
  await p.waitFor(FORM_OPEN, "the next driver's form");
  check(await p.eval(`document.getElementById("req-dest-text").value === "Riverside Mall" && document.getElementById("req-note").value === "2 bags"`), "the next form: her trip, as typed");
  await p.eval(`(closeRequestForm(), true)`);
  // a reload she makes herself: her trip goes, as ever (memory only)
  const before2 = String(await p.eval(`performance.timeOrigin`));
  await p.eval(`(location.reload(), true)`);
  await p.waitFor(`performance.timeOrigin !== ${before2} && typeof liveNow === "function" && liveNow()`, "her own reload", 15000);
  check(await p.eval(`reqDraft === null`), "her own reload: her trip gone, as ever");

  // (round AI4 review, 2026-12-06) new Terms published, the form open with
  // her trip: the app is refused and reloads to ask for them — her trip
  // went with it, silently. It crosses that reload as the Settings one
  step("new Terms, the form open: reloaded to ask for them — agreed, her trip still there");
  await p.eval(`(openRequestForm(ensurePeer({ id: 999000891, name: "Wen" })), true)`);
  await p.waitFor(FORM_OPEN, "the form open");
  await p.eval(`(document.getElementById("req-dest-text").value = "City Library", document.getElementById("req-note").value = "blue coat", true)`);
  const atTerms = String(await p.eval(`performance.timeOrigin`));
  await server("terms_new");
  await p.eval(`(window.__refused = refreshSocketToken().then(() => true), true)`);
  await p.waitFor(`document.getElementById("screen-terms") && document.getElementById("screen-terms").classList.contains("active") && String(performance.timeOrigin) !== "${atTerms}"`, "reloaded: the Terms asked", 20000);
  await p.click("btn-agree");
  await p.waitFor(`typeof liveNow === "function" && liveNow()`, "agreed: the app", 15000);
  check(await p.eval(`!!reqDraft && reqDraft.values["req-dest-text"] === "City Library" && reqDraft.values["req-note"] === "blue coat"`), "her trip crossed the Terms reload", await p.eval(`JSON.stringify(reqDraft)`));
  check(await p.eval(`sessionStorage.getItem("hoodride_trip_across_reload") === null`), "…read and gone from the phone");

  // (round AJ2 review, 2026-12-06) her trip kept, new Terms while the CAR
  // form is open: the reload waits for it to close — then went without her
  // trip. Every reload of the app's own goes through one hand-over now
  step("new Terms with the car form open, her trip kept: closed, reloaded — agreed, her trip still there");
  await p.eval(`(closeRequestForm(), true)`);
  check(await p.eval(`draftKept()`), "(her trip kept)");
  await p.eval(`(openCarSheet(), true)`);
  await p.waitFor(`carSheetOpen()`, "the car form open");
  const atTerms2 = String(await p.eval(`performance.timeOrigin`));
  await server("terms_newer");
  await p.eval(`(window.__refused2 = refreshSocketToken().then(() => true), true)`);
  await p.waitFor(`reloadAfterCarForm === true`, "refused: the reload held for the car form", 10000);
  await p.eval(`(closeCarSheet(), true)`);
  await p.waitFor(`document.getElementById("screen-terms") && document.getElementById("screen-terms").classList.contains("active") && String(performance.timeOrigin) !== "${atTerms2}"`, "closed: reloaded, the Terms asked", 20000);
  await p.click("btn-agree");
  await p.waitFor(`typeof liveNow === "function" && liveNow()`, "agreed: the app", 15000);
  check(await p.eval(`!!reqDraft && reqDraft.values["req-dest-text"] === "City Library"`), "her trip crossed the car form's Terms reload", await p.eval(`JSON.stringify(reqDraft)`));

  // …and once her trip is gone (✋ down clears it), nothing holds the update
  step("her trip cleared: the quiet update goes ahead");
  await p.eval(`(closeRequestForm(), setHand(false), true)`);
  check(await p.eval(`reqDraft === null && !HoodUpdate.isBusy(busyView())`), "(nothing busy now)", await p.eval(`JSON.stringify(busyView())`));
  check(p.errors.length === 0, "no page errors", p.errors);
  await p.close();
});
