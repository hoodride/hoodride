// (reviews of 2026.12.7) The app's own state (GET /api/state — asked at every
// open and reconnect), sent BEFORE a new sign-in and answered AFTER it, in a
// real browser: the whole session is in the cookie, so a late answer that
// sends the cookie again puts the OLD one back over the new one — signed out,
// the old sign-in being gone. The answer finished on the server, its cookie
// decided, and held there (server "hold_answer") while the person signs in
// again in another tab; then let through.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

const me = (p) => p.eval(`fetch("/api/me").then((r) => r.json()).then((b) => b.user && b.user.name)`);

await journey("signinrace: an answer from before a new sign-in never signs you out", async (browser) => {
  const rex = await browser.person("BT-RaceRex");
  await rex.goto(`${BASE}/privacy`);
  check((await me(rex)) === "BT-RaceRex", "signed in", await me(rex));

  step("the app's state asked, its answer held on the server");
  await server("hold_answer /api/state");
  await rex.eval(`(window.__late = null, fetch("/api/state").then((r) => r.text().then(() => { window.__late = r.status; })), true)`);
  const t0 = Date.now();
  while ((await serverAsk("answer_held")) !== "yes") {
    if (Date.now() - t0 > 15000) throw new Error("no answer held");
    await new Promise((r) => setTimeout(r, 50));
  }

  step("signed in again in another tab; the late answer then arrives");
  const tab = await rex.openSameProfileTab();
  await tab.goto(`${BASE}/privacy`);
  await tab.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-RaceRex", agree_terms: true})}).then((r) => r.json())`);
  check((await me(tab)) === "BT-RaceRex", "signed in again", await me(tab));
  await server("let_answer_go");
  await rex.waitFor(`window.__late === 200`, "the late answer", 15000);
  check((await me(tab)) === "BT-RaceRex", "still signed in after the late answer", await me(tab));
});
