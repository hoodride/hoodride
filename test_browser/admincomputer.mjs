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
  // (round 49: as the page goes, what it marked itself — kept in the tab's
  // sessionStorage, read once back on this address)
  await cleo.eval(`(addEventListener("pagehide", () => sessionStorage.setItem("__leaving", document.getElementById("admin-google").dataset.leaving || "")), true)`);
  await cleo.click("admin-google");
  while (held.count("https://accounts.google.com/") < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 50));
  check(held.count("https://accounts.google.com/") >= 1, "on to Google (the server allowed the start)");
  // (round 49: the page itself marks it's leaving — the reset after a
  // back/forward-cache return depends on it; a test that set it proved nothing)
  await cleo.goto(`${BASE}/privacy`);
  check((await cleo.eval(`sessionStorage.getItem("__leaving")`)) === "1", "leaving for Google: marked by the page itself");
  // (any account — no login_hint: AdminWebTest)
  await cleo.close();

  // (owner, 2026-12-31) a page opened signed out, then signed in in another
  // tab: it ran the check for nobody, 30 s, "didn't work". Now: seen as the
  // tab is come back to; on the tap, straight on — the check not waited for
  step("signed in meanwhile in another tab: the old page knows — on the tap, and as she comes back to it");
  const sue = await browser.visitor("BT-AdminSue");
  const heldSue = await sue.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  // (its check never answers, as the owner's did)
  await sue.onEveryPage(`(() => { window.turnstile = { render: () => "w", reset: () => {}, remove: () => {} }; })()`);
  await sue.goto(`${BASE}/admin`);
  check(await sue.eval(`document.getElementById("admin-google").hasAttribute("data-turnstile")`), "opened signed out: the check's button");
  await sue.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-AdminSue", agree_terms: true})}).then((r) => r.ok)`);
  await sue.eval(`(addEventListener("pagehide", () => sessionStorage.setItem("__left", "1")), true)`);
  // (asked first, THEN the check — never both)
  await sue.eval(`(() => { const real = HoodTurnstile.start; HoodTurnstile.start = function () { sessionStorage.setItem("__checked", "1"); return real.apply(this, arguments); }; return true; })()`);
  const t3 = Date.now();
  await sue.click("admin-google");
  while (Date.now() - t3 < 10000) {
    const left = await sue.eval(`sessionStorage.getItem("__left") === "1" || document.getElementById("admin-google").dataset.leaving === "1"`).catch(() => true);
    if (left) break;
    await new Promise((r) => setTimeout(r, 100));
  }
  check(Date.now() - t3 < 9000, "on the tap: straight on, not after the check's 30 s", Date.now() - t3);
  void heldSue;
  await sue.goto(`${BASE}/admin`);
  check((await sue.eval(`sessionStorage.getItem("__checked")`)) === null, "signed in already: the check never started");
  check((await sue.eval(`document.body.innerText`)).includes("Switch accounts"), "signed in now, not the admin: Switch accounts there");
  await sue.close();
  const tia = await browser.visitor("BT-AdminTia");
  await tia.holdRequests(["https://challenges.cloudflare.com/*"]);
  await tia.onEveryPage(`(() => { window.turnstile = { render: () => "w", reset: () => {}, remove: () => {} }; })()`);
  await tia.goto(`${BASE}/admin`);
  await tia.eval(`(window.__stay = 1, document.dispatchEvent(new Event("visibilitychange")), true)`);
  await new Promise((r) => setTimeout(r, 800));
  check(await tia.eval(`window.__stay === 1`), "still signed out: left alone");
  await tia.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-AdminTia", agree_terms: true})}).then((r) => r.ok)`);
  await tia.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await tia.waitFor(`window.__stay !== 1 && !!document.getElementById("admin-google") && !document.getElementById("admin-google").hasAttribute("data-turnstile")`, "come back to: the page as it is now", 10000);
  await tia.close();

  step("the check fails in his browser as the page opens: nothing said yet; on the tap it tries again, then he's told it didn't work");
  const dev = await browser.visitor("BT-AdminDev");
  const held2 = await dev.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await dev.onEveryPage(STAND_IN("error"));
  await dev.goto(`${BASE}/admin`);
  await dev.waitFor(`window.__answered === true`, "the early check failed", 10000);
  check(await dev.eval(`document.getElementById("admin-blocked").hidden && document.getElementById("admin-failed").hidden`), "nothing said before the tap");
  await dev.click("admin-google");
  // (owner, 2026-12-12: the check failing — "didn't work", no cause named)
  await dev.waitFor(`!document.getElementById("admin-failed").hidden`, "told: Sign-in didn't work — try again");
  check(await dev.eval(`document.getElementById("admin-blocked").hidden`), "no blocker named");
  // (round 46: told — the button ready again, not grayed)
  check((await dev.eval(`document.getElementById("admin-google").getAttribute("aria-disabled")`)) !== "true", "failed: the button ready again");
  // (and Cloudflare's script not loading at all — a blocker: its advice)
  await dev.eval(`(document.getElementById("admin-failed").hidden = true, delete window.turnstile, HoodTurnstile.load = () => Promise.reject(new Error("blocked")), true)`);
  await dev.click("admin-google");
  await dev.waitFor(`!document.getElementById("admin-blocked").hidden`, "told: allow challenges.cloudflare.com, or another browser");
  check((await dev.eval(`document.getElementById("admin-google").getAttribute("aria-disabled")`)) !== "true", "blocked: the button ready again");
  // (owner, 2026-12-20) the check passed in his browser, but the SERVER can't
  // reach Cloudflare: refused — told to try again in a moment, never on to
  // Google, the button ready again
  await server("turnstile_down");
  const ads = await browser.visitor("BT-AdminDown");
  const heldDown = await ads.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await ads.onEveryPage(STAND_IN("pass"));
  await ads.goto(`${BASE}/admin`);
  await ads.waitFor(`window.__answered === true`, "the early check passed", 10000);
  await ads.click("admin-google");
  await ads.waitFor(`!document.getElementById("admin-unavailable").hidden`, "told: Couldn't check right now — try again in a moment", 15000);
  check(await ads.eval(`document.getElementById("admin-failed").hidden && document.getElementById("admin-blocked").hidden`), "only that message");
  check(heldDown.count("https://accounts.google.com/") === 0, "never on to Google without the check");
  check((await ads.eval(`document.getElementById("admin-google").getAttribute("aria-disabled")`)) !== "true", "unavailable: the button ready again");
  await ads.close();
  await server("turnstile_on");

  // (round 47) on to Google, the page kept by the back/forward cache: shown
  // again, the button ready (its answer stood in by one that never comes)
  const kept = await dev.eval(`(() => {
    HoodTurnstile.start = () => new Promise(() => {});
    const b = document.getElementById("admin-google");
    b.click();
    const busy = b.getAttribute("aria-disabled");
    // (round 48: back from another page mid-check — not gone: still busy)
    window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true }));
    const midway = b.getAttribute("aria-disabled");
    // (gone to Google, then back — a pageshow not from the cache: nothing)
    b.dataset.leaving = "1";
    window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: false }));
    const fresh = b.getAttribute("aria-disabled");
    window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true }));
    const after = b.getAttribute("aria-disabled");
    // (round 50: on its way to Google, the trip stopped — navigateerror:
    // ready again; its event stood in for)
    b.click();
    b.dataset.leaving = "1";
    const busy2 = b.getAttribute("aria-disabled");
    navigation.dispatchEvent(new ErrorEvent("navigateerror", { message: "aborted" }));
    return { busy, midway, fresh, after, busy2, stopped: b.getAttribute("aria-disabled") };
  })()`);
  check(kept.busy2 === "true" && kept.stopped !== "true", "the trip to Google stopped: the button ready again", kept);
  check(kept.busy === "true" && kept.midway === "true" && kept.fresh === "true" && kept.after !== "true", "back mid-check: still busy; back from Google (the page kept): ready again", kept);
  check(held2.count("https://accounts.google.com/") === 0, "not sent to Google");
  check(dev.errors.length === 0, "no page errors", dev.errors);
  await dev.close();

  // (round 40) a weak signal: the check passes, but its pass, POSTed to
  // /auth/start, neither answers nor fails — the button stayed busy, every
  // later tap doing nothing, till a reload. Given up after the page's own
  // limit (data-wait-ms, from Limits — shortened here): "Sign-in didn't
  // work — try again", and the button works again
  step("the pass's POST never answers: given up after the page's limit — told, and the button works again");
  const eve = await browser.visitor("BT-AdminEve");
  const held3 = await eve.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*", `${BASE}/auth/start`]);
  await eve.onEveryPage(STAND_IN("pass"));
  await eve.goto(`${BASE}/admin`);
  const wait = await eve.eval(`Number(document.getElementById("admin-google").getAttribute("data-wait-ms"))`);
  // (its number: Limits.admin_start_wait_ms — AdminWebTest checks it's that)
  check(Number.isInteger(wait) && wait > 1500, "the page carries the limit", wait);
  await eve.eval(`(document.getElementById("admin-google").setAttribute("data-wait-ms", "1500"), true)`);
  await eve.waitFor(`window.__answered === true`, "the check done", 10000);
  await eve.click("admin-google");
  // (round 45) while it waits, it looks it — grayed, a wait cursor, as the
  // app's own sign-in button; it looked ready, and taps did nothing
  const waiting = await eve.eval(`(() => { const b = document.getElementById("admin-google"), s = getComputedStyle(b); return { aria: b.getAttribute("aria-disabled"), opacity: Number(s.opacity), cursor: s.cursor }; })()`);
  check(waiting.aria === "true" && waiting.opacity < 1 && waiting.cursor === "wait", "while it waits: the button grayed, a wait cursor", waiting);
  await eve.waitFor(`!document.getElementById("admin-failed").hidden`, "told: Sign-in didn't work — try again", 10000);
  const ready = await eve.eval(`(() => { const b = document.getElementById("admin-google"); return { aria: b.getAttribute("aria-disabled"), opacity: Number(getComputedStyle(b).opacity) }; })()`);
  check(ready.aria !== "true" && ready.opacity === 1, "told: the button ready again", ready);
  check(held3.count(`${BASE}/auth/start`) === 1, "one POST, held", held3.count(`${BASE}/auth/start`));
  await eve.eval(`(document.getElementById("admin-failed").hidden = true, true)`);
  // (the stand-in's next check passes too: a fresh pass for the second tap)
  await eve.eval(`(window.turnstile.reset = () => setTimeout(() => window.__ts.callback("XXXX.DUMMY.TOKEN.XXXX"), 100), true)`);
  await eve.click("admin-google");
  await eve.waitFor(`!document.getElementById("admin-failed").hidden`, "the second tap works again — told again", 10000);
  check(held3.count(`${BASE}/auth/start`) === 2, "a second POST sent (not stuck busy)", held3.count(`${BASE}/auth/start`));

  // (round 41) the answer's head came, its body never (the stats poller's
  // own case, round 38): the same limit covers the body — given up, told
  step("the pass's answer starts but its body never ends: given up too — told");
  await eve.eval(`(() => {
    window.__realFetch = window.__realFetch || fetch;
    window.fetch = (url, opts) => {
      if (String(url).includes("/auth/start")) {
        const sig = opts && opts.signal;
        return Promise.resolve(new Response(new ReadableStream({ start(c) { sig && sig.addEventListener("abort", () => c.error(new DOMException("gave up", "AbortError"))); } }), { status: 200, headers: { "content-type": "application/json" } }));
      }
      return window.__realFetch(url, opts);
    };
    document.getElementById("admin-failed").hidden = true;
    return true;
  })()`);
  await eve.click("admin-google");
  await eve.waitFor(`!document.getElementById("admin-failed").hidden`, "body never ended: told — try again", 10000);
  check((await eve.eval(`document.getElementById("admin-google").getAttribute("aria-disabled")`)) !== "true", "body stalled, told: the button ready again");
  await eve.eval(`(window.fetch = window.__realFetch, true)`);
  await held3.release();
  check(eve.errors.length === 0, "no page errors", eve.errors);
  await eve.close();
  await server("turnstile_off");
});
