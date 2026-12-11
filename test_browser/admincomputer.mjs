// The admin's sign-in from a computer (owner, 2026-12-11): the app itself is
// phone-only — a computer gets "scan with your phone" — so /admin signs in
// by itself. Signed out there: "Sign in with Google", Cloudflare's check
// first (a stand-in for its widget — nothing leaves the machine, as
// turnstile.mjs), its pass POSTed, the server's check, then off to Google as
// the ADMIN's sign-in (stopped there) — never via the app's page.
import { journey, step, check, BASE, server } from "./cdp.mjs";

// Cloudflare's widget, a stand-in answering `answer`
const STAND_IN = (answer) => `(() => {
  window.turnstile = {
    render: (el, opts) => { window.__ts = opts; return "w1"; },
    execute: () => setTimeout(() => {
      if (${JSON.stringify(answer)} !== "pass") return window.__ts["error-callback"]();
      window.__ts.callback("XXXX.DUMMY.TOKEN.XXXX");
    }, 200),
    remove: () => {},
  };
  return true;
})()`;

await journey("admincomputer: signed out on /admin (a computer): Sign in with Google there — the check, then Google as the admin's sign-in", async (browser) => {
  await server("turnstile_on");

  step("Cleo, not signed in, opens /admin: Sign in with Google right there — no 'open the app first'");
  const cleo = await browser.visitor("BT-AdminCleo");
  const held = await cleo.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await cleo.goto(`${BASE}/admin`);
  check(await cleo.eval(`!!document.getElementById("admin-google") && document.getElementById("admin-google").dataset.turnstile === "1x00000000000000000000AA"`), "the button, with the check's key");
  check(!(await cleo.eval(`document.body.innerText`)).includes("Sign in to Hood Ride first"), "never sent to the app first");

  step("she taps it: the check passes, the server allows the start, off to Google — as the admin's sign-in");
  await cleo.eval(STAND_IN("pass"));
  await cleo.click("admin-google");
  await cleo.waitFor(`window.__ts && window.__ts.action === "signin"`, "the check ran, for sign-in");
  const t0 = Date.now();
  while (held.count("https://accounts.google.com/") < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 100));
  check(held.count("https://accounts.google.com/") >= 1, "on to Google (the server allowed the start)");
  // (any account — no login_hint: AdminWebTest)
  await cleo.close();

  step("the check can't run in his browser: he's told what to do, nothing started");
  const dev = await browser.visitor("BT-AdminDev");
  const held2 = await dev.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await dev.goto(`${BASE}/admin`);
  await dev.eval(STAND_IN("error"));
  await dev.click("admin-google");
  await dev.waitFor(`!document.getElementById("admin-blocked").hidden`, "told: allow challenges.cloudflare.com, or another browser");
  check(held2.count("https://accounts.google.com/") === 0, "not sent to Google");
  check(dev.errors.length === 0, "no page errors", dev.errors);
  await dev.close();
  await server("turnstile_off");
});
