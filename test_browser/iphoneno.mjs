// A WEBSITE's "Don't Allow" on an iPhone (owner's iPhone, Brave, 2026-12-30).
// WebKit remembers it per website: after two it refuses without asking until
// 24 hours after the last try, while its check still says "ask"
// (WKWebGeolocationPolicyDeciderIOS.mm). The steps named only the phone's
// switch, which doesn't undo it: they now end with the way out, Safari — and
// a reload mid-shift no longer asks by itself after a "no" (each refused try
// starts the 24 hours again); the button's tap does.
// (Chrome stands in for the iPhone: its real question can't be shown here.
// test_js/location.test.mjs, locator.test.mjs: the rules themselves)
import { journey, step, check } from "./cdp.mjs";
import { goOnline, onMapOnServer, bannerLike } from "./app.mjs";

const BRAVE_IPHONE =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.7 Mobile/15E148 Safari/604.1 Brave/1";

// while sessionStorage.siteNo every ask is refused; the check says "ask"
// either way, as an iPhone's does. Asks are counted per page.
const IPHONE = `(() => {
  const g = navigator.geolocation;
  const watch = g.watchPosition.bind(g);
  const once = g.getCurrentPosition.bind(g);
  const no = () => sessionStorage.getItem("siteNo") === "1";
  const refuse = (err) => setTimeout(() => err && err({ code: 1, message: "User denied Geolocation" }), 50);
  window.__asks = 0;
  g.watchPosition = (ok, err, o) => {
    window.__asks++;
    window.__watchErr = err;
    // (stamped now, as a phone's are: Chrome's pretend GPS keeps the time it was
    // set, and one over 15 s old isn't "where you are" on an iPhone — applestale)
    const fresh = (pos) => {
      window.__age = Date.now() - pos.timestamp;
      ok({ coords: pos.coords, timestamp: Date.now() });
    };
    return no() ? (refuse(err), 999) : watch(fresh, err, o);
  };
  g.getCurrentPosition = (ok, err, o) => (window.__asks++, no() ? refuse(err) : once(ok, err, o));
  const query = navigator.permissions.query.bind(navigator.permissions);
  navigator.permissions.query = (d) =>
    d && d.name === "geolocation" ? Promise.resolve({ state: "prompt", name: "geolocation" }) : query(d);
})()`;

const START = "📍 Location is blocked for Hood Ride — allow it to drive: Settings › Privacy & Security › Location Services › Brave › While Using the App";
const WAY_OUT = "Still not working? Open Hood Ride in Safari and allow location there.";
const button = `!!document.getElementById("share-location")`;

await journey("iphoneno: an iPhone's Don't Allow — the steps end with Safari, and a reload doesn't ask by itself", async (browser) => {
  step("Dan (driver, iPhone, Brave) goes online");
  const dan = await browser.person("BT-Dan");
  await dan.asDevice({ userAgent: BRAVE_IPHONE, touchPoints: 5 });
  await dan.onEveryPage(IPHONE);
  await goOnline(dan);
  await onMapOnServer(dan);

  step("allowed so far: a reload mid-shift starts GPS by itself");
  await dan.reload();
  await dan.waitFor(`typeof state !== "undefined" && state.online === true && loc.liveFix()`, "the shift and GPS resumed", 15000);

  step("the website is refused: the phone's switch, then the way out");
  await dan.eval(`(sessionStorage.setItem("siteNo", "1"), window.__watchErr({ code: 1, message: "User denied Geolocation" }), true)`);
  await bannerLike(dan, START, WAY_OUT);

  step("he reloads mid-shift, still refused: the button — nothing asked by itself");
  await dan.reload();
  await dan.waitFor(`typeof state !== "undefined" && state.online === true && ${button}`, "the shift resumed, the button shown", 15000);
  await new Promise((r) => setTimeout(r, 4000)); // (two app ticks and more)
  check((await dan.eval(`window.__asks`)) === 0, "no ask without a tap", await dan.eval(`window.__asks`));

  step("his tap asks; still refused: the steps again, the button gone");
  await dan.click("share-location");
  await bannerLike(dan, START, WAY_OUT);
  check((await dan.eval(`window.__asks`)) === 1, "one ask, from the tap", await dan.eval(`window.__asks`));
  check(!(await dan.eval(button)), "the button gone");

  step("the 24 hours over: reload, tap, allowed — live again");
  await dan.eval(`(sessionStorage.removeItem("siteNo"), true)`);
  await dan.reload();
  await dan.waitFor(`typeof state !== "undefined" && state.online === true && ${button}`, "the button", 15000);
  await dan.click("share-location");
  await dan.waitFor(`loc.liveFix()`, "a live reading", 10000);

  step("…and the next reload resumes by itself, as before");
  await dan.reload();
  await dan.waitFor(`typeof state !== "undefined" && state.online === true && loc.liveFix()`, "GPS resumed with no tap", 15000);

  // the steps went after 12 s — too soon to read, let alone follow (owner,
  // 2026-12-30). Flutter's own messages with something to do stay too
  step("off shift, GO ONLINE refused: the steps stay past 12 s, with a ✕ big enough to tap");
  // (GPS can be back before the connection: a tap then is refused)
  await dan.waitFor(`liveNow()`, "connected");
  await dan.click("btn-online");
  await dan.waitFor(`!state.online`, "offline");
  await dan.eval(`(sessionStorage.setItem("siteNo", "1"), true)`);
  await dan.click("btn-online");
  await bannerLike(dan, START, WAY_OUT);
  await new Promise((r) => setTimeout(r, 13500));
  await bannerLike(dan, START, WAY_OUT, "still there");
  const x = await dan.eval(`(() => { const b = document.querySelector("#banner .banner-close"); if (!b) return null; const r = b.getBoundingClientRect(); const top = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2); return { w: r.width, h: r.height, label: b.getAttribute("aria-label"), onTop: top === b, app: document.querySelector("#banner").getBoundingClientRect().right >= r.right }; })()`);
  check(x && x.w >= 44 && x.h >= 44 && x.label === "Close" && x.onTop && x.app, "the ✕: 44 px, named, reachable, inside the box", x);

  step("✕: gone; the next refused tap says it again");
  await dan.eval(`(document.querySelector("#banner .banner-close").click(), true)`);
  await dan.waitFor(`document.getElementById("banner").classList.contains("hidden")`, "closed");
  await dan.click("btn-online");
  await bannerLike(dan, START, WAY_OUT);

  step("GO ONLINE again with the steps still up: asked again, said once");
  await dan.eval(`(window.__asks = 0, true)`);
  await dan.click("btn-online");
  await dan.waitFor(`window.__asks === 1 && !!document.querySelector("#banner .banner-close")`, "asked again, the steps back");
  await bannerLike(dan, START, WAY_OUT);
  const once = await dan.eval(`({ boxes: document.querySelectorAll(".banner:not(.hidden)").length, closes: document.querySelectorAll("#banner .banner-close").length, online: state.online, waiting: loc.pending.online })`);
  check(once.closes === 1 && !once.online && !once.waiting, "one ✕, not online, nothing left waiting", once);

  step("something to say meanwhile (the connection lost): it gives way");
  await dan.eval(`(socket.disconnect(), connWatch.down(), true)`);
  await dan.waitFor(`contextBanner() && document.getElementById("banner").textContent.includes("Reconnecting")`, "Reconnecting… shown, not the steps", 15000);
  check(!(await dan.eval(`!!document.querySelector("#banner .banner-close")`)), "no ✕ on it");
});
