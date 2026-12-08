// A 401/403 that isn't Hood Ride's own answer (sign-in review, 2026-12-05):
// a Cloudflare challenge page, a café Wi-Fi's login page. The app took any
// 401/403 on opening as "signed out" — the sign-in screen, and what the
// phone keeps (chats, trips, your number) erased, though the session was
// fine (boot.js). Now only our own refusal means signed out
// (HoodBoot.classify, as ownRefusal): anything else is "Can't reach Hood
// Ride — retrying…", and nothing is erased.
import { journey, step, check } from "./cdp.mjs";

await journey("bootproxy: a proxy's 403 while opening the app — retrying, never signed out, nothing erased", async (browser) => {
  // (her own number: kept on this phone only, erased only at sign-out — as
  // her chats and trips, HoodTripStore; a chat no longer on the server's
  // list is tidied away at start, so it can't stand in here)
  step("Ann is signed in, with her number kept on her phone");
  const ann = await browser.person("BT-ProxyAnn");
  const annId = await ann.id();
  await ann.eval(`HoodTripStore.savePhone(window.localStorage, ${annId}, "+1 555 0100"), true`);
  const kept = () => ann.eval(`HoodTripStore.readPhone(window.localStorage, ${annId})`);
  check((await kept()) === "+1 555 0100", "(her number is on her phone)", await kept());

  step("She opens the app; the first answer is a challenge page (403, HTML) from something in between");
  // what this page showed while starting: the sign-in buttons ever? the
  // "retrying" line ever? (watched from before the app's own scripts)
  await ann.onEveryPage(`(() => {
    window.__boot = { signIn: false, retrying: false };
    const look = () => {
      const b = document.getElementById("auth-buttons");
      if (b && !b.classList.contains("hidden") && b.offsetParent !== null) window.__boot.signIn = true;
      const s = document.getElementById("boot-status");
      if (s && /retrying/i.test(s.textContent)) window.__boot.retrying = true;
    };
    setInterval(look, 20);
  })()`);
  const challenge = await ann.answerWith(
    "*/api/state*",
    "<!DOCTYPE html><html><body>Just a moment...</body></html>",
    1,
    [{ name: "cf-mitigated", value: "challenge" }],
    { status: 403, type: "text/html" }
  );
  await ann.reload();
  await ann.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser`, "the app connected after the retry", 20000);
  check(challenge.count() === 1, "the challenge answered once", challenge.count());
  await challenge.stop();

  const seen = await ann.eval(`window.__boot`);
  check(seen.retrying, "she saw 'retrying', not the sign-in screen", seen);
  check(!seen.signIn, "the sign-in buttons never showed", seen);
  check((await kept()) === "+1 555 0100", "her number is still on her phone (nothing erased)", await kept());
  await ann.close();
});
