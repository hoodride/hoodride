// The profile card's ✕ (owner, 2026-12-08): at the card's top-right
// corner, where people look for a close (Material, NN/g on bottom sheets) —
// it sat in the middle of the row, right after Message. Still in its own
// place beside Message, never over it (pinned to the corner it once
// overlapped Message's top-right: a tap there closed the card). A short card
// and a long one (the ride's: its trip, the number), a small phone upright
// and sideways. The demo. (styles.css .peer-card .card-close)
import { journey, step, check, BASE } from "./cdp.mjs";

// the ✕ against its card and Message: its top near the card's, at the
// card's end side, not touching Message
const where = `(() => {
  const card = document.getElementById("peer-card").getBoundingClientRect();
  const x = document.getElementById("peer-close").getBoundingClientRect();
  const m = document.getElementById("btn-msg").getBoundingClientRect();
  const apart = x.left >= m.right || x.right <= m.left || x.top >= m.bottom || x.bottom <= m.top;
  const rtl = getComputedStyle(document.getElementById("peer-card")).direction === "rtl";
  // (the room between them, and the ✕ from the card's end side — its left in RTL)
  const gap = Math.round(rtl ? m.left - x.right : x.left - m.right);
  const edge = Math.round(rtl ? x.left - card.left : card.right - x.right);
  return { top: Math.round(x.top - card.top), right: edge, gap, apart, cardH: Math.round(card.height), msgShown: m.width > 0 };
})()`;
const atCorner = (w) => w.top <= 8 && w.right <= 8 && w.apart && w.gap >= 4;

await journey("cardclose: the profile card's ✕ at its top-right corner, beside Message — never over it", async (browser) => {
  step("a small phone, a short card (a driver nearby): the ✕ at the top-right corner, apart from Message");
  const vic = await browser.visitor("BT-CardVic");
  await vic.phone(360, 640);
  await vic.goto(`${BASE}/?demo=1`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1`, "the demo", 15000);
  await vic.eval(`(openPeerCard(drivers[0]), true)`);
  await vic.waitFor(`!document.getElementById("peer-card").classList.contains("hidden")`, "the card");
  const short = await vic.eval(where);
  check(atCorner(short) && short.msgShown, "upright: the ✕ in the corner, apart from Message", short);

  step("sideways: the same");
  await vic.phone(640, 340);
  await vic.eval(`new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))`);
  const side = await vic.eval(where);
  check(atCorner(side), "sideways: the ✕ in the corner, apart from Message", side);

  // (round CB review, 2026-12-08) right to left: the ✕ at the top-LEFT —
  // its margins were left/right, not start/end: it touched Message there
  step("right to left: the ✕ at the top-left corner, apart from Message");
  await vic.eval(`(document.documentElement.dir = "rtl", true)`);
  await vic.eval(`new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))`);
  const rtl = await vic.eval(where);
  check(atCorner(rtl), "RTL: the ✕ in its corner, apart from Message", rtl);
  await vic.eval(`(document.documentElement.dir = "ltr", true)`);

  step("a long card — the ride's (its trip): the ✕ still at the top-right");
  await vic.phone(360, 640);
  await vic.click("btn-msg");
  await vic.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await vic.click("btn-ride-action");
  if (await vic.eval(`!document.getElementById("req-sheet").classList.contains("hidden")`)) {
    await vic.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-sheet").requestSubmit(), true)`);
  }
  await vic.waitFor(`state.ride && state.ride.status === "connected"`, "the pretend ride", 15000);
  await vic.eval(`(closeChat(), openPeerCard(state.ride.peer), true)`);
  await vic.waitFor(`!document.getElementById("peer-card").classList.contains("hidden")`, "the card");
  const long = await vic.eval(where);
  check(atCorner(long) && long.cardH > short.cardH, "the ride's longer card: the ✕ in the corner, apart from Message", [long, short.cardH]);
  check(vic.errors.length === 0, "no page errors", vic.errors);
  await vic.close();
});
