// iPhone/iPad: Core Location "sometimes returns cached events" — Apple: check
// each reading's timestamp (its sample throws away events over 15 s old:
// https://developer.apple.com/library/archive/documentation/UserExperience/Conceptual/LocationAwarenessPG/CoreLocation/CoreLocation.html).
// WebKit hands the reading's own time through. A remembered reading — a
// form opened after unlocking, a page back from hidden — was taken as where
// the rider is: her home went out as her exact pickup (round AZ2 review,
// 2026-12-07; owner: Apple's rule). Now one over 15 s old by its own time
// isn't live; it still moves the dot. An iPad says it's a Mac: told apart
// by its touchscreen. (test_js/locator.test.mjs: the rule itself)
import { journey, step, check } from "./cdp.mjs";
import { goOnline } from "./app.mjs";

const IPHONE =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1";
const IPAD_AS_MAC = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15";

// the live watch's own callback kept, to hand it readings with their own time
const KEEP = `(() => {
  const g = navigator.geolocation;
  const watch = g.watchPosition.bind(g);
  g.watchPosition = (ok, err, o) => ((window.__watchOk = ok), watch(ok, err, o));
})()`;

// a reading at home with its own time `ageMs` ago
const reading = (ageMs) =>
  `(window.__watchOk({ coords: { latitude: 40.7154, longitude: -74.0086, accuracy: 10 }, timestamp: Date.now() - ${ageMs} }), loc.liveFix())`;

await journey("applestale: iPhone/iPad — a remembered reading (over 15 s old by its own time) isn't where you are", async (browser) => {
  for (const [name, userAgent] of [["BT-Ivy", IPHONE], ["BT-Pia", IPAD_AS_MAC]]) {
    step(`${name} (${userAgent === IPHONE ? "iPhone" : "iPad, saying it's a Mac"}) goes online, then switches apps and back`);
    const p = await browser.person(name);
    await p.asDevice({ userAgent, touchPoints: 5 });
    await p.onEveryPage(KEEP);
    await goOnline(p);
    await p.waitFor(`typeof window.__watchOk === "function"`, "the live watch");
    await p.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => true }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);
    await p.eval(`(() => { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "visible" }); Object.defineProperty(document, "hidden", { configurable: true, get: () => false }); document.dispatchEvent(new Event("visibilitychange")); return true; })()`);

    step(`${name}: a remembered reading handed back (10 min old) isn't live; a new one is`);
    check((await p.eval(reading(10 * 60_000))) === false, "10 min old: not live");
    check((await p.eval(reading(20_000))) === false, "20 s old: not live");
    check((await p.eval(reading(1_000))) === true, "1 s old: live");
    await p.close();
  }
});
