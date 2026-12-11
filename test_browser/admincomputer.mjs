// The admin's sign-in from a computer (owner, 2026-12-11): the app itself is
// phone-only — a computer gets "scan with your phone" — so /admin signs in
// by itself. Signed out there: "Sign in with Google", Cloudflare's check
// first (a stand-in for its widget — nothing leaves the machine, as
// turnstile.mjs), its pass POSTed, the server's check, then off to Google as
// the ADMIN's sign-in (stopped there) — never via the app's page.
import { journey, step, check, BASE, server } from "./cdp.mjs";

// Cloudflare's widget, a stand-in answering `answer` — in place before the
// page's own scripts (onEveryPage), as the real one is by the time it runs
const STAND_IN = (answer) => `(() => {
  window.turnstile = {
    // (Cloudflare's default mode: it runs as soon as it's rendered)
    render: (el, opts) => {
      window.__ts = opts;
      window.__renderedAt = Date.now();
      setTimeout(() => {
        window.__answered = true;
        ${JSON.stringify(answer)} === "pass" ? opts.callback("XXXX.DUMMY.TOKEN.XXXX") : opts["error-callback"]();
      }, 200);
      return "w1";
    },
    execute: () => {},
    reset: () => setTimeout(() => window.__ts["error-callback"](), 100),
    remove: () => {},
  };
})()`;

await journey("admincomputer: signed out on /admin (a computer): Sign in with Google there — the check done as the page opens, then Google as the admin's sign-in", async (browser) => {
  await server("turnstile_on");

  step("Cleo, not signed in, opens /admin: Sign in with Google right there — no 'open the app first'");
  const cleo = await browser.visitor("BT-AdminCleo");
  const held = await cleo.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await cleo.onEveryPage(STAND_IN("pass"));
  await cleo.goto(`${BASE}/admin`);
  check(await cleo.eval(`!!document.getElementById("admin-google") && document.getElementById("admin-google").dataset.turnstile === "1x00000000000000000000AA"`), "the button, with the check's key");
  check(!(await cleo.eval(`document.body.innerText`)).includes("Sign in to Hood Ride first"), "never sent to the app first");

  step("the check runs as the page opens (Cloudflare's default) — done before she taps");
  await cleo.waitFor(`window.__answered === true`, "the check done, no tap yet", 10000);
  check(await cleo.eval(`window.__ts.action === "signin" && window.__ts.execution !== "execute"`), "for sign-in, in Cloudflare's default mode");

  step("she taps it: straight on to Google with the ready pass — as the admin's sign-in");
  const t0 = Date.now();
  await cleo.click("admin-google");
  while (held.count("https://accounts.google.com/") < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 50));
  check(held.count("https://accounts.google.com/") >= 1, "on to Google (the server allowed the start)");
  // (any account — no login_hint: AdminWebTest)
  await cleo.close();

  step("the check fails in his browser as the page opens: nothing said yet; on the tap it tries again, then he's told");
  const dev = await browser.visitor("BT-AdminDev");
  const held2 = await dev.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await dev.onEveryPage(STAND_IN("error"));
  await dev.goto(`${BASE}/admin`);
  await dev.waitFor(`window.__answered === true`, "the early check failed", 10000);
  check(await dev.eval(`document.getElementById("admin-blocked").hidden`), "nothing said before the tap");
  await dev.click("admin-google");
  await dev.waitFor(`!document.getElementById("admin-blocked").hidden`, "told: allow challenges.cloudflare.com, or another browser");
  check(held2.count("https://accounts.google.com/") === 0, "not sent to Google");
  check(dev.errors.length === 0, "no page errors", dev.errors);
  await dev.close();
  await server("turnstile_off");
});
