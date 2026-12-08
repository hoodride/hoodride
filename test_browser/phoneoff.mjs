// The PHONE's Location switched off (round AU4/AV review, 2026-12-07).
// Android Chrome then answers "denied" — as for a blocked site — and its
// permission check says "ask" (or "blocked", once Chrome's own "turn on
// location?" was declined), never "allowed": Chromium's
// geolocation_permission_context_android.cc. The app can't tell which
// switch is off, so on Android it names both, the phone's first. And
// switching Location back on from the swipe-down panel never hides the
// page (no reload on return): once the check says "allowed" again, GPS
// restarts by itself.
// (test_js/location.test.mjs, locator.test.mjs: the rules themselves)
import { journey, step, check, HOME } from "./cdp.mjs";
import { goOnline, onMapOnServer, bannerLike } from "./app.mjs";

const ANDROID =
  "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";

// the phone's switch, as Chrome reports it: while sessionStorage.phoneOff,
// every GPS ask fails "denied" and the check says "ask" — or "blocked"
// (sessionStorage.phoneOffAnswer) once Chrome's "turn on location?" was
// declined lately. GPS starts are
// counted (window.__watching); a live watch's error callback is kept, to
// switch the phone off mid-shift
const PHONE = `(() => {
  const g = navigator.geolocation;
  const watch = g.watchPosition.bind(g);
  const once = g.getCurrentPosition.bind(g);
  const off = () => sessionStorage.getItem("phoneOff") === "1";
  const denied = (err) => setTimeout(() => err && err({ code: 1, message: "User denied Geolocation" }), 50);
  g.watchPosition = (ok, err, o) => {
    window.__watching = (window.__watching || 0) + 1;
    window.__watchErr = err;
    // (the last reading kept, to hand it back as a phone does — remembered)
    window.__watchOk = ok;
    if (off()) return (denied(err), 999);
    return watch((pos) => ((window.__lastPos = pos), ok(pos)), err, o);
  };
  g.getCurrentPosition = (ok, err, o) => (off() ? denied(err) : once(ok, err, o));
  const query = navigator.permissions.query.bind(navigator.permissions);
  navigator.permissions.query = (d) =>
    d && d.name === "geolocation" && off()
      ? Promise.resolve({ state: sessionStorage.getItem("phoneOffAnswer") || "prompt", name: "geolocation" })
      : query(d);
})()`;

const STEPS = "📍 Hood Ride can't get your location — to drive: turn on Location (swipe down › Location). Still not working? Allow Hood Ride: ";

await journey("phoneoff: the phone's Location off — both switches named; back on, GPS restarts by itself", async (browser) => {
  step("Dan (driver, Android) goes online");
  const dan = await browser.person("BT-Dan");
  await dan.asDevice({ userAgent: ANDROID, touchPoints: 5 });
  await dan.onEveryPage(PHONE);
  await goOnline(dan);
  await onMapOnServer(dan);
  await dan.waitFor(`loc.liveFix()`, "a live reading");

  // (round AY review: an iPhone may hand back its REMEMBERED reading first
  // when the page shows again — its own time says it's from before)
  step("he switches apps and back: a remembered reading handed back isn't 'where he is'; a new one is");
  await dan.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => true }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);
await dan.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => false }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);
  check(!(await dan.eval(`loc.liveFix()`)), "back: the reading from before isn't live");
  await dan.eval(`(() => { const p = window.__lastPos; window.__watchOk({ coords: p.coords, timestamp: p.timestamp }); return true; })()`);
  check(!(await dan.eval(`loc.liveFix()`)), "the remembered one handed back: still not live");
  await dan.locate({ latitude: HOME.latitude + 0.0002, longitude: HOME.longitude });
  await dan.waitFor(`loc.liveFix()`, "a new reading: live", 10000);

  step("mid-shift he switches the phone's Location off: the phone's switch first, then the site's steps");
  await dan.eval(`(window.__noReload = true, sessionStorage.setItem("phoneOff", "1"), window.__watchErr({ code: 1, message: "User denied Geolocation" }), true)`);
  await bannerLike(dan, STEPS);
  check(!(await dan.banner()).includes("blocked"), "not 'blocked' — the app can't know that", await dan.banner());
  check(await dan.eval(`loc.status === "denied" && !loc.liveFix()`), "nothing sent: riders can't see him");

  step("still off: GPS isn't retried over and over");
  const tries = await dan.eval(`window.__watching`);
  await new Promise((r) => setTimeout(r, 4000)); // (two app ticks and more)
  check((await dan.eval(`window.__watching`)) === tries, "no retries while the check says 'ask'", { tries, now: await dan.eval(`window.__watching`) });

  step("he switches it back on from the swipe-down panel (the page never hides): GPS restarts by itself");
  await dan.eval(`(sessionStorage.removeItem("phoneOff"), true)`);
  await dan.waitFor(`loc.liveFix()`, "a live reading again — no tap", 10000);
  check(await dan.eval(`window.__noReload === true`), "no reload");
  check(await dan.eval(`state.online === true`), "still online");
  await dan.waitFor(`!document.getElementById("banner").textContent.includes("can't get your location")`, "the steps gone");

  // (round AW review: a "denied" from the CHECK alone, no GPS ask failing)
  step("his page reloads mid-shift with the phone's Location off (Chrome's check: 'blocked'): the steps; back on, GPS restarts");
  await dan.eval(`(sessionStorage.setItem("phoneOff", "1"), sessionStorage.setItem("phoneOffAnswer", "denied"), true)`);
  await dan.reload();
  await dan.waitFor(`typeof state !== "undefined" && state.online === true && loc.status === "denied"`, "shift resumed, location 'denied'", 15000);
  await dan.eval(`(window.__noReload = true, clearTimeout(bannerTimer), bannerTimer = null, setBanner(contextBanner()), true)`);
  await bannerLike(dan, "Riders can't see you. " + STEPS);
  await dan.eval(`(sessionStorage.removeItem("phoneOff"), sessionStorage.removeItem("phoneOffAnswer"), true)`);
  await dan.waitFor(`loc.liveFix()`, "a live reading again — no tap, no reload", 10000);
  check(await dan.eval(`window.__noReload === true`), "no reload");

  step("the site really blocked: the same Android steps, and GPS stays off");
  await dan.locationPermission("denied");
  await dan.eval(`(window.__watchErr({ code: 1, message: "User denied Geolocation" }), true)`);
  await bannerLike(dan, STEPS);
  const blocked = await dan.eval(`window.__watching`);
  await new Promise((r) => setTimeout(r, 4000));
  check((await dan.eval(`window.__watching`)) === blocked, "no retries while it's blocked");
  check(await dan.eval(`loc.status === "denied"`), "still blocked");
  await dan.locationPermission("granted");
});
