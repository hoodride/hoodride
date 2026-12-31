// More of the "location is blocked" message that stays until closed (the
// rest: blockedstays.mjs): it goes by itself once location works or the
// screen moves on, Android and a computer have it too, and the messages
// that aren't a "no" don't (2026-12-30)
import { journey, step, check } from "./cdp.mjs";
import { bannerLike } from "./app.mjs";

const SAFARI_IPHONE =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.7 Mobile/15E148 Safari/604.1";
const ANDROID =
  "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36";
const REFUSED = `(() => {
  const no = (ok, err) => (setTimeout(() => err && err({ code: 1, message: "User denied Geolocation" }), 50), 999);
  // (stamped now, as a phone's are: applestale)
  const fresh = (ok) => (pos) => ok({ coords: pos.coords, timestamp: Date.now() });
  const g = navigator.geolocation, watch = g.watchPosition.bind(g);
  g.watchPosition = (ok, err, o) => (sessionStorage.getItem("siteOk") ? watch(fresh(ok), err, o) : no(ok, err));
  const once = g.getCurrentPosition.bind(g);
  g.getCurrentPosition = (ok, err, o) => (sessionStorage.getItem("siteOk") ? once(fresh(ok), err, o) : no(ok, err));
  navigator.permissions.query = () => Promise.resolve({ state: "prompt" });
})()`;
const settled = () => new Promise((r) => setTimeout(r, 500));
const closes = `!!document.querySelector("#banner .banner-close")`;

// the box, its ✕, and what's drawn over it: at its top, then scrolled to its end
const look = (p) =>
  p.eval(`(() => {
    const b = document.getElementById("banner"), x = b.querySelector(".banner-close");
    const at = () => {
      const r = b.getBoundingClientRect(), c = x.getBoundingClientRect();
      const rows = [];
      for (let y = r.top + 6; y < r.bottom - 4; y += 8)
        for (const dx of [20, r.width / 2, r.width - 20]) {
          const e = document.elementFromPoint(r.left + dx, y);
          if (!e || !b.contains(e)) rows.push([Math.round(r.left + dx), Math.round(y), e && (e.id || e.className)]);
        }
      return { covered: rows, x: document.elementFromPoint(c.x + c.width / 2, c.y + c.height / 2) === x, size: [c.width, c.height],
               inBox: c.top >= r.top - 1 && c.left >= r.left - 1 && c.right <= r.right + 1, side: c.x + c.width / 2 < r.x + r.width / 2 ? "left" : "right",
               onScreen: r.top >= 0 && r.bottom <= innerHeight && r.left >= 0 && r.right <= innerWidth };
    };
    b.scrollTop = 0;
    const top = at();
    b.scrollTop = b.scrollHeight;
    const end = at();
    // the last line, once scrolled: inside the box
    const range = document.createRange();
    range.selectNodeContents(b);
    const lines = [...range.getClientRects()].filter((r) => r.height > 0);
    const last = Math.max(...lines.map((r) => r.bottom));
    const res = { top, end, lastLineIn: last <= b.getBoundingClientRect().bottom + 1, scrolls: b.scrollHeight > b.clientHeight + 1, wide: b.scrollWidth > b.clientWidth + 1 };
    b.scrollTop = 0;
    return res;
  })()`);
function fine(m, side, what) {
  for (const k of ["top", "end"]) {
    check(m[k].covered.length === 0 && m[k].onScreen, `${what} (${k}): nothing over the box, all of it on screen`, m[k]);
    check(m[k].x && m[k].inBox && m[k].side === side && m[k].size.every((n) => n >= 44), `${what} (${k}): the ✕ reachable, 44 px, on the ${side}`, m[k]);
  }
  check(m.lastLineIn && !m.wide, `${what}: the last line can be read`, m);
}

const hidden = `document.getElementById("banner").classList.contains("hidden")`;
// (on screen: a hidden box keeps its last text)
const gone = `(${hidden} || !${closes})`;

await journey("blockedstays2: the blocked message goes when location works or the screen moves on; Android and computers too", async (browser) => {
  const ria = await browser.person("BT-Stay2Ria");
  await ria.asDevice({ userAgent: SAFARI_IPHONE, touchPoints: 5 });
  await ria.phone(390, 750);
  await ria.onEveryPage(REFUSED);
  await ria.reload();
  await ria.waitFor(`typeof liveNow === "function" && liveNow()`, "connected", 15000);
  const blocked = async () => {
    await ria.click("btn-hand");
    await ria.waitFor(closes, "the message with its ✕");
  };

  step("◎ refused: the steps stay as well");
  await ria.click("btn-locate");
  await ria.waitFor(closes, "◎: the message with its ✕");
  await bannerLike(ria, "📍 Location is blocked for Hood Ride");

  step("location works with the message up (◎ gets a reading): it goes, no ✕ tapped");
  await ria.eval(`(sessionStorage.setItem("siteOk", "1"), true)`);
  await ria.click("btn-locate");
  await ria.waitFor(`loc.status !== "denied" && ${gone}`, "the message gone by itself", 15000);

  step("switching to Drive with it up: 'allow it to ask for a ride' doesn't stay on the driver's screen");
  await ria.eval(`(sessionStorage.removeItem("siteOk"), true)`);
  await ria.reload();
  await ria.waitFor(`typeof liveNow === "function" && liveNow()`, "connected again", 15000);
  await blocked();
  await ria.click("btn-mode");
  await ria.waitFor(`state.mode === "driver"`, "driver");
  await ria.waitFor(gone, "the rider's message gone", 5000);
  await ria.click("btn-mode");
  await ria.waitFor(`state.mode === "rider"`, "rider again");

  step("a message's copy, shown while the box is redrawn: gone after");
  await blocked();
  await settled();
  await ria.phone(844, 390);
  await settled();
  fine(await look(ria), "right", "turned with it up");
  check(await ria.eval(`document.getElementById("banner-was").classList.contains("hidden") && !document.querySelector("#banner-was .banner-close")`), "no second ✕ left behind");

  step("closed, then the next message works as ever: shown, and ends by itself");
  await ria.eval(`(document.querySelector("#banner .banner-close").click(), true)`);
  await ria.waitFor(hidden, "closed");
  await ria.eval(`(transientBanner("Saved", 1000), true)`);
  check(await ria.eval(`!${hidden} && document.getElementById("banner").textContent === "Saved"`), "the next message shown");
  await ria.waitFor(hidden, "and gone", 5000);

  step("not a 'no': no signal and 'only approximate' keep their own time, no ✕");
  for (const status of ["unavailable", "approximate"]) {
    await ria.eval(`(Object.defineProperty(loc, "status", { get: () => ${JSON.stringify(status)}, configurable: true }), onLocMessage("a location message"), true)`);
    check(await ria.eval(`document.getElementById("banner").textContent === "a location message" && !${closes}`), `${status}: no ✕`);
  }

  step("Android and a computer: the ✕ too");
  for (const [who, ua, touch] of [["BT-Stay2And", ANDROID, 5], ["BT-Stay2Pc", null, 0]]) {
    const p = await browser.person(who);
    if (ua) {
      await p.asDevice({ userAgent: ua, touchPoints: touch });
      await p.phone(360, 640);
    } else await p.desktop(1280, 720);
    await p.onEveryPage(REFUSED);
    await p.reload();
    await p.waitFor(`typeof liveNow === "function" && liveNow()`, `${who} connected`, 15000);
    await p.click("btn-hand");
    await p.waitFor(closes, `${who}: the message with its ✕`);
    await settled();
    fine(await look(p), "right", who);
    await p.eval(`(document.querySelector("#banner .banner-close").click(), true)`);
    await p.waitFor(hidden, `${who}: closed`);
  }
});
