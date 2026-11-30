// What a reload says when the server no longer has a rider's ✋ or a
// driver's shift: what happened, never why (owner, 2026-11-26/30). It used
// to say "Connection reset" — a guess: a car whose positions stopped coming
// while connected is taken off the map with no reset at all.
import { journey, step, check, server } from "./cdp.mjs";
import { goOnline } from "./app.mjs";

// every banner asked for (two in one moment: only the last shows)
const record = (p) =>
  p.eval(`(() => {
    window.__banners = [];
    const tb = transientBanner;
    window.transientBanner = function (text) { window.__banners.push(String(text)); return tb.apply(this, arguments); };
    return true;
  })()`);

// the phone hears nothing more from the server (as when it was away), so
// only the reload finds out what's gone
const deafen = (p) => p.eval(`(socket.conn.onmessage = () => {}, true)`);

await journey("lostfacts: a ✋ and a shift gone from the server — the reload says so as facts, never 'Connection reset'", async (browser) => {
  step("Dan goes online; Rita raises her ✋");
  const dan = await browser.person("BT-FactDan");
  const rita = await browser.person("BT-FactRita");
  const [danId, ritaId] = [await dan.id(), await rita.id()];
  await goOnline(dan);
  await rita.waitFor(`!document.getElementById("btn-hand").classList.contains("hidden")`, "✋ shown");
  await rita.click("btn-hand");
  await rita.waitFor(`state.handRaised === true`, "✋ up", 15000);

  step("the server takes both off the map, telling neither phone; each app reloads");
  for (const p of [dan, rita]) {
    await record(p);
    await deafen(p);
  }
  await server(`drop_marks ${danId}`);
  await server(`drop_marks ${ritaId}`);
  for (const p of [dan, rita]) await p.eval(`(softReload(), true)`);
  await dan.waitFor(`window.__banners.length > 0 && !reloading`, "Dan told", 15000);
  await rita.waitFor(`window.__banners.length > 0 && !reloading`, "Rita told", 15000);

  step("each told what happened — and nothing about a connection");
  const [d, r] = [await dan.eval(`window.__banners`), await rita.eval(`window.__banners`)];
  check(r.some((t) => t.startsWith("Your ✋ ended")), "Rita: 'Your ✋ ended — tap ✋ again…'", r);
  check(d.some((t) => t.startsWith("You're no longer online")), "Dan: 'You're no longer online — tap GO ONLINE…'", d);
  check(![...d, ...r].some((t) => /connection|reset/i.test(t)), "never 'Connection reset'", [...d, ...r]);
});
