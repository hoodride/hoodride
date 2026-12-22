// Cloudflare Turnstile on sign-in (review 2026-11-14; HoodTurnstile in the
// page, HoodrideWeb.Turnstile on the server). On this machine "Continue
// with Google" signs in by name (HoodSession.loginRoute) — here the page is
// told it's on the real site, so the real path runs: the check (a stand-in
// for Cloudflare's widget — nothing leaves the machine), its pass POSTed,
// the server's check, then off to Google (stopped there).
import { journey, step, check, BASE, server } from "./cdp.mjs";

// the page as on the real site with Turnstile on: the site key the server
// stamps, Google's route, and a stand-in widget answering `answer`
const REAL_SITE = (answer) => `(() => {
  if (!document.querySelector('meta[name="hoodride-turnstile"]')) {
    const m = document.createElement("meta");
    m.name = "hoodride-turnstile";
    m.content = "1x00000000000000000000AA";
    document.head.appendChild(m);
  }
  HoodSession.loginRoute = () => "google";
  // (as the real widget does even when invisible: it puts its own box,
  // about 65 px tall, into the container while it checks)
  const top = () => document.getElementById("btn-google").getBoundingClientRect().top;
  window.__buttonTop = top();
  window.turnstile = {
    render: (el, opts) => {
      window.__ts = opts;
      const w = document.createElement("div");
      w.style.height = "65px";
      el.appendChild(w);
      window.__widget = w;
      // (Cloudflare's default mode: it runs as soon as it's rendered. A pass
      // waits for the test's go: it sends the page off to Google, and a page
      // read made mid-navigation was never answered — the journey hung,
      // 2026-11-14)
      setTimeout(() => {
        window.__buttonTopDuring = top();
        if (${JSON.stringify(answer)} !== "pass") return opts["error-callback"]();
        const go = () => (window.__go ? opts.callback("XXXX.DUMMY.TOKEN.XXXX") : setTimeout(go, 50));
        go();
      }, 300);
      return "w1";
    },
    execute: () => {},
    reset: () => {
      if (${JSON.stringify(answer)} !== "pass") setTimeout(() => window.__ts["error-callback"](), 100);
    },
    remove: () => window.__widget && window.__widget.remove(),
  };
  return true;
})()`;

await journey("turnstile: sign-in passes Cloudflare's check first; without it, no start", async (browser) => {
  await server("turnstile_on");

  step("Tia taps Continue with Google: the check passes, the server checks it, she's sent to Google");
  const tia = await browser.visitor("BT-Tia");
  // (Cloudflare's real script held too: the page fetches it as the sign-in
  // screen shows, and — let through — it would replace the stand-in mid-test)
  const held = await tia.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  const google = { count: () => held.count("https://accounts.google.com/") };
  await tia.goto(`${BASE}/`);
  await tia.waitFor(`!document.getElementById("btn-google").closest(".hidden")`, "the sign-in button", 15000);
  // fetched ahead, before any tap (owner, 2026-11-14: sign-in got slower)
  const t1 = Date.now();
  while (held.count("https://challenges.cloudflare.com/") < 1 && Date.now() - t1 < 5000) await new Promise((r) => setTimeout(r, 100));
  check(held.count("https://challenges.cloudflare.com/") >= 1, "Cloudflare's script fetched as the sign-in screen shows, before the tap");
  await tia.eval(REAL_SITE("pass"));
  // (round 49: as the page goes, what the app itself said — kept in the
  // tab's sessionStorage, read once back on this address)
  await tia.eval(`(addEventListener("pagehide", () => sessionStorage.setItem("__leaving", String(auth.leaving === true))), true)`);
  await tia.click("btn-google");
  await tia.waitFor(`window.__ts && window.__ts.action === "signin"`, "the check ran, for sign-in");
  // nothing on the screen moves while it checks (owner, 2026-11-14: the
  // button jumped down, then back up)
  await tia.waitFor(`window.__buttonTopDuring !== undefined`, "the check under way");
  const tops = await tia.eval(`[window.__buttonTop, window.__buttonTopDuring]`);
  check(tops[0] === tops[1], "the sign-in button stays put while the check runs", tops);
  await tia.eval(`window.__go = true`);
  const t0 = Date.now();
  while (google.count() < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 100));
  check(google.count() >= 1, "on to Google (the server allowed the start)");
  // (round 49: the app itself says it's leaving — the step below stands
  // in for the rest; a test that set it proved nothing)
  await tia.goto(`${BASE}/privacy`);
  check((await tia.eval(`sessionStorage.getItem("__leaving")`)) === "true", "leaving for Google: said so by the app itself");
  await tia.close();

  // (round 47) back from Google — the back/forward cache brings the page
  // back as it was when it left: "Signing in…", off for good. Ready again.
  // (Leaving stood in for: the sign-in's answer never comes, as while the
  // page goes; then the page shown again from the cache)
  step("back from Google with the page kept (back/forward cache): the sign-in button ready again");
  const ida = await browser.visitor("BT-Ida");
  await ida.goto(`${BASE}/`);
  await ida.waitFor(`!document.getElementById("btn-google").closest(".hidden")`, "the sign-in button", 15000);
  const original = await ida.eval(`document.querySelector("#btn-google span").textContent`);
  // (round 48) back from the Terms page while the check still runs — the
  // page kept, the sign-in NOT gone: still busy (ready again, a second
  // tap ran beside the first)
  await ida.eval(`(window.__leave = null, auth.signIn = () => new Promise((ok) => (window.__leave = ok)), document.getElementById("btn-google").click(), true)`);
  await ida.waitFor(`document.getElementById("btn-google").disabled`, "signing in");
  // (round 49: one sign-in at a time — every sign-in button off while it
  // runs, Tailscale's and the double-submit guides' way: Facebook tapped
  // meanwhile left Google's greyed for good)
  check(await ida.eval(`document.getElementById("btn-facebook").disabled`), "the other sign-in button off too while it runs");
  const midway = await ida.eval(`(() => { window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true })); return document.getElementById("btn-google").disabled; })()`);
  check(midway === true, "back from the Terms page mid-check: still signing in", midway);
  // …and once it has left for Google (auth.leaving), back: ready again
  // (a page shown, not from the back/forward cache: nothing to undo)
  const fresh = await ida.eval(`(() => { auth.leaving = true; window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: false })); return document.getElementById("btn-google").disabled; })()`);
  check(fresh === true, "a pageshow not from the cache: still signing in", fresh);
  const back = await ida.eval(`(() => { auth.leaving = true; window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true })); const b = document.getElementById("btn-google"); return { disabled: b.disabled, label: b.querySelector("span").textContent }; })()`);
  check(!back.disabled && back.label === original, "back from Google (the page kept): the button ready again, its own words", { back, original });
  check(!(await ida.eval(`document.getElementById("btn-facebook").disabled`)), "…and the other sign-in button with it");
  // (round 50) on its way to Google, the trip stopped (the browser's Stop,
  // a dead link): the page stays, nothing returns — every button was off
  // for good. The Navigation API's navigateerror (MDN; Stop aborts the
  // navigation): ready again. (Its event stood in for, as Stop can't be
  // pressed from here)
  await ida.eval(`(auth.signIn = () => new Promise(() => {}), document.getElementById("btn-google").click(), true)`);
  await ida.waitFor(`document.getElementById("btn-google").disabled`, "signing in again");
  const stopped = await ida.eval(`(() => { auth.leaving = true; navigation.dispatchEvent(new ErrorEvent("navigateerror", { message: "aborted" })); return { google: document.getElementById("btn-google").disabled, facebook: document.getElementById("btn-facebook").disabled, label: document.querySelector("#btn-google span").textContent }; })()`);
  check(!stopped.google && !stopped.facebook && stopped.label === original, "the trip to Google stopped: every sign-in button ready again", { stopped, original });
  // (a sign-in that failed: every sign-in button back)
  await ida.eval(`(auth.signIn = async () => ({ real: false, reason: "failed" }), document.getElementById("btn-google").click(), true)`);
  await ida.waitFor(`!document.getElementById("btn-google").disabled && !document.getElementById("btn-facebook").disabled`, "failed: both buttons back", 10000);
  await ida.close();

  // (owner, 2026-12-11: the tap waited for the check) Cloudflare's default:
  // the check runs as the sign-in screen shows — done before the tap
  step("Uma opens the app: the check runs as the sign-in screen shows — her tap goes straight on to Google");
  const uma = await browser.visitor("BT-Uma");
  const held3 = await uma.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await uma.onEveryPage(`window.turnstile = {
    render: (el, opts) => { window.__ts = opts; setTimeout(() => { window.__answered = true; opts.callback("XXXX.DUMMY.TOKEN.XXXX"); }, 200); return "w1"; },
    execute: () => {}, reset: () => {}, remove: () => {},
  };`);
  await uma.goto(`${BASE}/`);
  await uma.waitFor(`!document.getElementById("btn-google").closest(".hidden")`, "the sign-in button", 15000);
  await uma.waitFor(`window.__answered === true`, "the check done, no tap yet", 10000);
  check(await uma.eval(`window.__ts.action === "signin" && window.__ts.execution !== "execute" && window.__ts["refresh-expired"] === "auto"`), "Cloudflare's default mode, renewed by Cloudflare");
  await uma.eval(`HoodSession.loginRoute = () => "google"; true`);
  await uma.click("btn-google");
  const t3 = Date.now();
  while (held3.count("https://accounts.google.com/") < 1 && Date.now() - t3 < 10000) await new Promise((r) => setTimeout(r, 50));
  check(held3.count("https://accounts.google.com/") >= 1, "on to Google with the ready pass");
  await uma.close();

  step("a script skipping the check: the start sends it back to the sign-in screen, not to Google");
  const bot = await browser.visitor("BT-Bot");
  await bot.holdRequests("https://challenges.cloudflare.com/*");
  await bot.goto(`${BASE}/`);
  const landed = await bot.eval(`fetch("/auth/google").then((r) => new URL(r.url).pathname, (e) => "error: " + e.message)`);
  check(landed === "/", "a start without a passed check goes back to /", landed);

  // (owner, 2026-12-12) said as what is known: Cloudflare's script not
  // loading — a blocker's doing, its advice; the check itself failing —
  // "didn't work", no cause named
  step("Cloudflare's check ran and failed: told it didn't work — no cause named");
  await bot.eval(REAL_SITE("error"));
  await bot.click("btn-google");
  await bot.waitFor(`document.querySelector("#btn-google span").textContent === "Couldn't sign in — try again"`, "the message: couldn't sign in, try again");
  check(!(await bot.eval(`document.querySelector("#btn-google span").textContent.includes("challenges.cloudflare.com")`)), "no blocker named");
  await bot.waitFor(`!document.getElementById("btn-google").disabled`, "the button back", 10000);

  // (owner, 2026-12-20) the pass ready, but the SERVER can't reach
  // Cloudflare to check it — asked twice, then refused: said as that, and
  // nobody goes on to Google without a check
  step("the server can't reach Cloudflare: refused — told to try again in a moment");
  await server("turnstile_down");
  const down = await browser.visitor("BT-Down");
  const heldDown = await down.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await down.goto(`${BASE}/`);
  await down.eval(REAL_SITE("pass"));
  await down.eval(`(window.__go = true, true)`);
  await down.click("btn-google");
  await down.waitFor(`document.querySelector("#btn-google span").textContent === "Couldn't check right now — try again in a moment"`, "the message: couldn't check right now", 15000);
  check(heldDown.count("https://accounts.google.com/") === 0, "never on to Google without the check");
  check((await down.eval(`fetch("/auth/google").then((r) => new URL(r.url).pathname)`)) === "/", "no start allowed");
  await down.waitFor(`!document.getElementById("btn-google").disabled`, "the button back", 10000);
  await down.close();
  await server("turnstile_on");

  step("Cloudflare's script can't load in her browser (a blocker): she's told what to do");
  await bot.eval(`(delete window.turnstile, HoodTurnstile.load = () => Promise.reject(new Error("blocked")), true)`);
  await bot.click("btn-google");
  await bot.waitFor(
    `document.querySelector("#btn-google span").textContent.includes("challenges.cloudflare.com")`,
    "the message: allow challenges.cloudflare.com, or another browser"
  );

  // (round 44) the check wanting a click (.shown: Cloudflare's box, 300 ×
  // 65): on a phone on its side it lay over the agreement line's Terms and
  // Privacy Policy — the footer in the page's flow under it, the box out of
  // it. Shown, it takes its own room; the footer moves down, all tappable
  step("the check wanting a click, a phone on its side: its box, the sign-in button and the footer's links all tappable");
  for (const [w, h] of [[844, 390], [320, 568]]) {
    await bot.phone(w, h);
    const lay = await bot.eval(`(() => {
      const box = document.getElementById("turnstile-box");
      let fake = document.getElementById("__ts_fake");
      if (!fake) { fake = document.createElement("div"); fake.id = "__ts_fake"; fake.style.cssText = "width:300px;height:65px;background:#888"; box.appendChild(fake); }
      box.classList.add("shown");
      const at = (e) => { e.scrollIntoView({ block: "center" }); const r = e.getClientRects()[0]; const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!hit && e.contains(hit); };
      return { box: at(fake), google: at(document.getElementById("btn-google")), links: [...document.querySelectorAll(".fineprint a")].map(at) };
    })()`);
    check(lay.box && lay.google && lay.links.length === 2 && lay.links.every(Boolean), `${w}×${h}: the check's box, the button, Terms and Privacy — each tappable`, lay);
  }
  await bot.close();
  await server("turnstile_off");
});
