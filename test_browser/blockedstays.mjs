// The "location is blocked" message that stays until closed (owner,
// 2026-12-30): the rider's ✋ too, its box on the smallest phone in the
// longest language, sideways, right to left, and never over a shift or
// another message. (iphoneno.mjs: past 12 s, its ✕, giving way to
// "Reconnecting…"; requestblocked.mjs: a ride)
import { journey, step, check } from "./cdp.mjs";
import { goOnline, bannerLike } from "./app.mjs";

const SAFARI_IPHONE =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.7 Mobile/15E148 Safari/604.1";
const REFUSED = `(() => {
  const no = (ok, err) => (setTimeout(() => err && err({ code: 1, message: "User denied Geolocation" }), 50), 999);
  const g = navigator.geolocation, watch = g.watchPosition.bind(g);
  g.watchPosition = (ok, err, o) => (sessionStorage.getItem("siteOk") ? watch(ok, err, o) : no(ok, err));
  g.getCurrentPosition = no;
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

await journey("blockedstays: the blocked message stays — readable on the smallest phone, any language, never over a shift", async (browser) => {
  const ria = await browser.person("BT-StayRia");
  await ria.asDevice({ userAgent: SAFARI_IPHONE, touchPoints: 5 });
  await ria.onEveryPage(REFUSED);
  const speak = async (lang) => {
    await ria.eval(`(document.cookie = "hoodride_lang=${lang}; path=/; SameSite=Lax", history.replaceState(null, "", "/"), true)`);
    // (from "/": /ml, a language's own address, stays in it)
    await ria.reload();
    await ria.waitFor(`typeof liveNow === "function" && liveNow() && document.documentElement.lang.startsWith("${lang}")`, `connected, in ${lang}`, 15000);
    await ria.click("btn-hand");
    await ria.waitFor(closes, `${lang}: the message with its ✕`);
    await settled();
  };

  step("a rider's ✋ refused: the steps stay, ✋ not up; the ✕ closes them");
  await ria.phone(390, 750);
  await speak("en");
  await bannerLike(ria, "📍 Location is blocked for Hood Ride — allow it to ask for a ride: in Safari, tap the Page Menu button");
  check(!(await ria.eval(`state.handRaised || loc.pending.hand`)), "her ✋ isn't up");
  fine(await look(ria), "right", "390 px, English");
  await ria.eval(`(document.querySelector("#banner .banner-close").click(), true)`);
  await ria.waitFor(`document.getElementById("banner").classList.contains("hidden")`, "closed");

  step("the smallest phone, the longest language: the text scrolls, the ✕ stays, nothing covers it");
  await ria.phone(320, 568);
  await speak("ml");
  const small = await look(ria);
  fine(small, "right", "320 px, Malayalam");
  check(small.scrolls, "(it's long enough to scroll here: else nothing proved)", small);

  step("…sideways");
  await ria.phone(568, 320);
  await settled();
  fine(await look(ria), "right", "568 × 320, Malayalam");

  step("right to left: the ✕ on the left");
  await ria.phone(320, 568);
  await speak("ar");
  fine(await look(ria), "left", "320 px, Arabic");

  step("another message meanwhile: shown, no ✕ on it, and it ends by itself");
  await speak("en");
  await ria.eval(`(transientBanner("Saved", 1200), true)`);
  check(await ria.eval(`document.getElementById("banner").textContent === "Saved" && !${closes} && !document.getElementById("banner").classList.contains("closes")`), "the new message alone");
  await ria.waitFor(`document.getElementById("banner").classList.contains("hidden")`, "gone after its own time", 5000);

  step("a driver refused mid-shift: no ✕ — 'Riders can't see you' has to come back");
  const dan = await browser.person("BT-StayDan");
  await dan.asDevice({ userAgent: SAFARI_IPHONE, touchPoints: 5 });
  await dan.onEveryPage(`(sessionStorage.setItem("siteOk", "1"), ${REFUSED}); (() => { const g = navigator.geolocation, w = g.watchPosition; g.watchPosition = (ok, err, o) => (window.__watchErr = err, w((pos) => ok({ coords: pos.coords, timestamp: Date.now() }), err, o)); })()`);
  await goOnline(dan);
  await dan.eval(`(window.__watchErr({ code: 1, message: "User denied Geolocation" }), true)`);
  await bannerLike(dan, "📍 Location is blocked for Hood Ride");
  check(!(await dan.eval(closes)), "not one that stays");
  await dan.waitFor(`document.getElementById("banner").textContent.startsWith("Riders can't see you")`, "the shift's own line back", 16000);
});
