// Approvals, part 2 of 2 (split from adminapprove: one journey ran past the
// runner's 170 s on a slow run — review round 30). Approvals (admin batch 2, part 3 — owner, 2026-12-11; Hoodride.Approvals):
// the admin turns on "Drivers only" — a driver online who isn't approved is
// taken off the map, back to rider mode, told why; a rider's Drive opens
// "Apply to be a driver" (one tap) instead of switching; approved, Drive
// works. Then "Everyone": someone new opens on "Waiting for approval", the
// server refusing the rest; approved, the app.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
import { goOnline } from "./app.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

const text = (p) => p.eval(`document.body.innerText`);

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

async function setMode(ann, mode) {
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, `(document.querySelector('input[name="mode"][value="${mode}"]').checked = true, document.querySelector('form[action="/admin/approval"]').requestSubmit())`, `saved: ${mode}`);
  check((await text(ann)).includes("Saved."), `${mode}: saved`, await text(ann));
}

const sheetShown = `!document.getElementById("drive-sheet").classList.contains("hidden")`;

await journey("adminapprove2: Drivers only — turned down then approved, approvals turned off or signed out with the sheet open, approved from People, Apply then Close; Everyone turned on meanwhile", async (browser) => {
  await server("admin_reset");

  step("Ann is an admin");
  const ann = await browser.person("BT-ApAnn");
  await becomeAdmin(ann, "BT-ApAnn");

  // (review round 1: a turned-down driver approved later got the old
  // "Not approved" sheet, never asked again; Apply answering "approved"
  // left a sheet with nothing to tap; the sheet vanished without its fade)
  step("Drivers only: Hal, turned down, approved later — Drive switches at once; the sheet fades");
  await setMode(ann, "drivers");
  const hal = await browser.person("BT-ApHal");
  const halId = await hal.id();
  await server(`reject_why ${halId}`);
  await hal.reload();
  await hal.waitFor(`!!state.realUser && !!state.drive && state.drive.status === "rejected"`, "Hal: turned down", 20000);
  await hal.click("btn-mode");
  await hal.waitFor(sheetShown, "the sheet", 5000);
  check((await hal.eval(`document.getElementById("drive-title").textContent`)) === "Not approved to drive", "Not approved to drive");
  // (review round 2: asked again on the tap, the admin's reason was lost)
  check((await hal.eval(`document.getElementById("drive-desc").textContent`)) === "Not from our area", "the admin's reason", await hal.eval(`document.getElementById("drive-desc").textContent`));
  await hal.click("drive-close");
  check(await hal.eval(`document.getElementById("drive-sheet").classList.contains("closing")`), "the sheet fades out");
  await hal.waitFor(`!document.querySelector(".closing")`, "faded", 5000);
  await server(`approve ${halId}`);
  await hal.click("btn-mode");
  await hal.waitFor(`state.mode === "driver"`, "Hal: a driver", 10000);
  check(!(await hal.eval(sheetShown)), "no sheet");

  step("Jo's sheet open, approvals turned off meanwhile: Apply — she drives, the sheet gone");
  const jo = await browser.person("BT-ApJo");
  await jo.click("btn-mode");
  await jo.waitFor(sheetShown, "the sheet", 5000);
  await setMode(ann, "off");
  await jo.click("drive-apply");
  await jo.waitFor(`state.mode === "driver" && !(${sheetShown})`, "Jo: a driver, no sheet", 10000);

  // (round 3) signed out meanwhile: Apply goes to the sign-in screen —
  // never "Couldn't save that"
  step("Kim's sheet open, signed out elsewhere meanwhile: Apply — the sign-in screen");
  await setMode(ann, "drivers");
  const kim = await browser.person("BT-ApKim");
  await kim.click("btn-mode");
  await kim.waitFor(sheetShown, "the sheet", 5000);
  await server(`sign_out_everywhere ${await kim.id()}`);
  await kim.click("drive-apply");
  await kim.waitFor(`document.getElementById("screen-login").classList.contains("active")`, "Kim: the sign-in screen", 15000);

  // (round 4) "not asked yet" but approved from People meanwhile: Drive
  // asks the server first — it said "needs approval"
  step("Lee approved from People without asking: Drive switches at once");
  const lee = await browser.person("BT-ApLee");
  await lee.waitFor(`!!state.drive && state.drive.status === "none"`, "Lee: not asked", 15000);
  await server(`approve ${await lee.id()}`);
  await lee.click("btn-mode");
  await lee.waitFor(`state.mode === "driver" && !(${sheetShown})`, "Lee: a driver, no sheet", 10000);

  // (round 4) Apply, then Close before the answer: nothing reopens
  step("Mia taps Apply, then Close at once: the sheet stays closed, still a rider");
  const mia = await browser.person("BT-ApMia");
  await mia.click("btn-mode");
  await mia.waitFor(sheetShown, "the sheet", 5000);
  await mia.eval(`(document.getElementById("drive-apply").click(), document.getElementById("drive-close").click(), true)`);
  // (the standard: Apply's answer in — her application noted "waiting" —
  // then looked at once; never a sleep: round 30)
  await mia.waitFor(`!!state.drive && state.drive.status === "waiting"`, "Apply's answer in", 10000);
  check(!(await mia.eval(sheetShown)) && (await mia.eval(`state.mode`)) === "rider", "closed, a rider");
  check((await mia.eval(`state.drive && state.drive.status`)) === "waiting", "her ask noted: waiting");

  // (round 5) Drive's re-check answered "waiting for approval" (Everyone
  // turned on meanwhile): that screen — it read as "approvals off" and drove
  step("Ned, not asked; Everyone turned on meanwhile; he taps Drive: his waiting screen, never Drive");
  await setMode(ann, "drivers");
  const ned = await browser.person("BT-ApNed");
  await ned.waitFor(`!!state.drive && state.drive.status === "none"`, "Ned: not asked", 15000);
  await setMode(ann, "everyone");
  await ned.click("btn-mode");
  await ned.waitFor(`document.getElementById("screen-banned").classList.contains("active")`, "Ned: his waiting screen", 20000);

  // (round 6) signed out elsewhere: Drive's re-check answered "no one" —
  // the sign-in screen, never Drive on a dead session
  step("Oli, not asked, signed out elsewhere; he taps Drive: the sign-in screen");
  await setMode(ann, "drivers");
  const oli = await browser.person("BT-ApOli");
  await oli.waitFor(`!!state.drive && state.drive.status === "none"`, "Oli: not asked", 15000);
  await server(`sign_out_everywhere ${await oli.id()}`);
  await oli.click("btn-mode");
  await oli.waitFor(`document.getElementById("screen-login").classList.contains("active")`, "Oli: the sign-in screen", 20000);

  check(
    [ann, hal, jo, lee, mia, ned].every((p) => p.errors.length === 0),
    "no page errors",
    [ann.errors, hal.errors, jo.errors, lee.errors, mia.errors, ned.errors]
  );

  await server("admin_reset");
});
