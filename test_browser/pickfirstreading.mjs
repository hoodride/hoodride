// The place picker holds still (round C2 review, 2026-12-05): a rider's
// FIRST location reading brings the map to her — except while she's
// picking a place on it: the map slid to her mid-pick and "Set destination
// here" took her own spot.
import { journey, step, check, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
// (her reading, when it comes: well away from where the map is)
const RIA_AT = { latitude: HOME.latitude - 0.012, longitude: HOME.longitude - 0.01 };

await journey("pickfirstreading: her first location reading never moves the map while she picks a place", async (browser) => {
  step("Ria, location not allowed yet, asks Dan and starts picking her destination");
  const dan = await browser.person("BT-PfDan", AWAY);
  await goOnline(dan);
  const danId = await dan.id();
  const ria = await browser.visitor("BT-PfRia", RIA_AT);
  await ria.locationPermission("denied");
  await ria.signIn();
  ria.formByHand = true;
  check(await ria.eval(`!state.haveFix`), "(no reading yet)");
  await sees(ria, danId);
  await openChatWith(ria, danId);
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await ria.click("btn-ride-action");
  await ria.waitFor(`!document.getElementById("req-sheet").classList.contains("hidden")`, "the form");
  // (round E3 review, 2026-12-05) no reading yet: the picker starts where
  // her map is — it flew to the app's default spot (New York) at street level
  const there = [HOME.longitude + 0.05, HOME.latitude + 0.04];
  await ria.eval(`(map.jumpTo({ center: [${there[0]}, ${there[1]}] }), true)`);
  await ria.click("req-dest-pin");
  await ria.waitFor(`state.pickArmed === "dest" && !map.isMoving()`, "picking, the map still");
  const startedAt = await ria.eval(`map.getCenter().toArray()`);
  check(Math.abs(startedAt[0] - there[0]) < 1e-6 && Math.abs(startedAt[1] - there[1]) < 1e-6, "the picker starts where her map was", { startedAt, there });
  const before = await ria.eval(`map.getCenter().toArray()`);

  step("she allows location: her first reading comes — the map stays where she's picking");
  await ria.locationPermission("granted");
  await ria.eval(`(loc.requestCheck(), true)`);
  await ria.waitFor(`state.haveFix`, "the first reading", 15000);
  await ria.eval(`new Promise((done) => setTimeout(() => done(true), 1200))`);
  await ria.waitFor(`!map.isMoving()`, "the map at rest");
  const after = await ria.eval(`map.getCenter().toArray()`);
  check(await ria.eval(`state.pickArmed === "dest"`), "still picking");
  check(Math.abs(after[0] - before[0]) < 1e-7 && Math.abs(after[1] - before[1]) < 1e-7, "the map didn't move", { before, after });
  check(ria.errors.length === 0 && dan.errors.length === 0, "no page errors", [ria.errors, dan.errors]);
});
